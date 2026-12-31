use bytes::BytesMut;
use hbb_common::{
    anyhow::{anyhow, bail},
    base64::{engine::general_purpose::STANDARD as BASE64_STANDARD, Engine},
    config::{self, Config, CONNECT_TIMEOUT},
    futures::{
        future::{select_ok, BoxFuture},
        FutureExt,
    },
    log,
    rand::{self, Rng, RngCore},
    tokio::{
        self,
        net::UdpSocket,
        sync::{mpsc, watch, Mutex, OwnedSemaphorePermit, Semaphore},
        time,
    },
    webrtc::WebRTCStream,
    ResultType, Stream,
};
use lazy_static::lazy_static;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{HashMap, HashSet},
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex as StdMutex,
    },
    time::{Duration, Instant},
};
use uuid::Uuid;

use super::{
    nat_probe::{
        build_l1_ipv6_candidates, collect_lan_candidates, is_public_unicast_ipv6,
        is_usable_public_stun_ipv4, maybe_synthesize_nat64_target,
        probe_socket_external_addr_with_nat64, probe_socket_external_ipv6_addrs, LocalNatProfile,
        NatProfileCache, UdpNatType, DEFAULT_NUMERIC_STUN_ADDRS,
    },
    signaling::{
        NatProfilePayload, SignalEnvelope, SignalSession, UpnpMappedPayload,
        MAX_TRICKLE_ICE_PER_SESSION,
    },
    upnp::{try_map_udp_port, PortMappingGuard},
};
use crate::kcp_stream::{KcpStream, KcpTuningProfile, KcpVibeOptions};
#[cfg(not(target_os = "ios"))]
use crate::server::{ConnectionMeta, ServerPtr};

pub const PUNCH_MAGIC: [u8; 4] = *b"VRP1";
pub const PUNCH_KIND_SYN: u8 = 1;
pub const PUNCH_KIND_ACK: u8 = 2;
pub const PUNCH_KIND_CONFIRM: u8 = 3;
pub const PUNCH_PACKET_LEN: usize = 36;
const PUNCH_NONCE_LEN: usize = 15;
const PUNCH_TAG_LEN: usize = 16;
const PUNCH_SECRET_LEN: usize = 32;

pub const BIRTHDAY_HARD_SOCKETS: usize = 256;
pub const BIRTHDAY_EASY_PORTS_PER_ROUND: usize = 512;
pub const BIRTHDAY_EASY_ROUNDS: usize = 2;
pub const PORT_PRED_WINDOW_HALF: i32 = 16;
pub const BIRTHDAY_COOLDOWN: Duration = Duration::from_secs(60);
const BIRTHDAY_HARD_PACE_DURATION: Duration = Duration::from_millis(400);
const BIRTHDAY_EASY_ROUND_PACE_DURATION: Duration = Duration::from_millis(500);
const PORT_PRED_PACE_DURATION: Duration = Duration::from_millis(240);
const MAX_BIRTHDAY_HARD_IPS: usize = 2;
const PUNCH_CONFIRM_TIMEOUT: Duration = Duration::from_millis(1500);
const PUNCH_SYNC_TIMEOUT: Duration = Duration::from_secs(4);
const L4_L5_TOTAL_TIMEOUT: Duration = Duration::from_secs(6);

const MAX_IN_FLIGHT_P2P_OFFERS: usize = 16;
const STAGE1_ANSWER_TIMEOUT: Duration = Duration::from_secs(5);
const STAGE1_CONTROLLED_TIMEOUT: Duration = Duration::from_secs(8);
const STAGE1_UDP_PUNCH_TIMEOUT: Duration = Duration::from_secs(4);
const STAGE1_WEBRTC_TIMEOUT_MS: u64 = 7_500;
const KCP_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(4);
const UDP_SYN_INTERVAL: Duration = Duration::from_millis(150);
const PK_WAIT_TIMEOUT: Duration = Duration::from_millis(2500);
const MAX_UDP_CANDIDATES_PER_LAYER: usize = 6;
const KCP_MIN_PACKET_LEN: usize = 8;

lazy_static! {
    static ref GLOBAL_BIRTHDAY_COOLDOWN: BirthdayCooldown = BirthdayCooldown::new();
}

pub fn global_birthday_cooldown() -> &'static BirthdayCooldown {
    &GLOBAL_BIRTHDAY_COOLDOWN
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SymmetricStrategy {
    PortPrediction {
        easy_is_local: bool,
        stride: i32,
    },
    BidirectionalPortPrediction {
        local_stride: i32,
        remote_stride: i32,
    },
    Birthday {
        easy_is_local: bool,
    },
}

/// Deterministic L4/L5 strategy selector from RFC 5780 UDP NAT profiles.
/// Never triggers packet storms on physically unreachable pairs (`EdmRand <-> EdmRand`,
/// `UdpBlocked`, or `Unknown`).
pub fn select_symmetric_strategy(
    local: UdpNatType,
    remote: UdpNatType,
) -> Option<SymmetricStrategy> {
    match (local, remote) {
        (UdpNatType::Eim, UdpNatType::EdmSeq { stride }) if stride != 0 && stride.abs() <= 4 => {
            Some(SymmetricStrategy::PortPrediction {
                easy_is_local: true,
                stride,
            })
        }
        (UdpNatType::EdmSeq { stride }, UdpNatType::Eim) if stride != 0 && stride.abs() <= 4 => {
            Some(SymmetricStrategy::PortPrediction {
                easy_is_local: false,
                stride,
            })
        }
        (UdpNatType::EdmSeq { stride: ls }, UdpNatType::EdmSeq { stride: rs })
            if ls != 0 && ls.abs() <= 4 && rs != 0 && rs.abs() <= 4 =>
        {
            Some(SymmetricStrategy::BidirectionalPortPrediction {
                local_stride: ls,
                remote_stride: rs,
            })
        }
        (UdpNatType::Eim, UdpNatType::EdmRand) | (UdpNatType::Eim, UdpNatType::EdmSeq { .. }) => {
            Some(SymmetricStrategy::Birthday {
                easy_is_local: true,
            })
        }
        (UdpNatType::EdmRand, UdpNatType::Eim) | (UdpNatType::EdmSeq { .. }, UdpNatType::Eim) => {
            Some(SymmetricStrategy::Birthday {
                easy_is_local: false,
            })
        }
        _ => None,
    }
}

/// Per-peer 60s cooldown guard preventing repeated L5 birthday sprays against the same peer.
pub struct BirthdayCooldown {
    entries: StdMutex<HashMap<String, Instant>>,
    cooldown: Duration,
}

impl BirthdayCooldown {
    pub fn new() -> Self {
        Self::with_duration(BIRTHDAY_COOLDOWN)
    }

    pub fn with_duration(cooldown: Duration) -> Self {
        Self {
            entries: StdMutex::new(HashMap::new()),
            cooldown,
        }
    }

    pub fn try_acquire(&self, peer_id: &str) -> bool {
        if peer_id.is_empty() {
            return false;
        }
        let now = Instant::now();
        let mut map = self.entries.lock().unwrap_or_else(|e| e.into_inner());
        map.retain(|_, ts| now.saturating_duration_since(*ts) < self.cooldown);
        if map.contains_key(peer_id) {
            return false;
        }
        map.insert(peer_id.to_owned(), now);
        true
    }

    #[cfg(test)]
    pub fn remaining(&self, peer_id: &str) -> Option<Duration> {
        let now = Instant::now();
        let map = self.entries.lock().unwrap_or_else(|e| e.into_inner());
        let ts = map.get(peer_id)?;
        let elapsed = now.saturating_duration_since(*ts);
        if elapsed < self.cooldown {
            Some(self.cooldown - elapsed)
        } else {
            None
        }
    }
}

impl Default for BirthdayCooldown {
    fn default() -> Self {
        Self::new()
    }
}

/// RAII guard owning up to `N = 256` UDP sockets and their spawned listener tasks.
/// Extracting a winner via `take_winner(idx)` or dropping the guard immediately aborts
/// every spawned listener task and releases all remaining sockets (< 1ms, 0 FD leak).
pub struct SocketPoolGuard {
    sockets: Vec<Option<Arc<UdpSocket>>>,
    tasks: Vec<tokio::task::JoinHandle<()>>,
}

impl SocketPoolGuard {
    pub fn new(sockets: Vec<Arc<UdpSocket>>) -> Self {
        Self {
            sockets: sockets.into_iter().map(Some).collect(),
            tasks: Vec::new(),
        }
    }

    pub fn len(&self) -> usize {
        self.sockets.len()
    }

    #[cfg(test)]
    pub fn active_count(&self) -> usize {
        self.sockets.iter().filter(|s| s.is_some()).count()
    }

    pub fn get(&self, idx: usize) -> Option<&Arc<UdpSocket>> {
        self.sockets.get(idx)?.as_ref()
    }

    pub fn push_task(&mut self, handle: tokio::task::JoinHandle<()>) {
        self.tasks.push(handle);
    }

    fn abort_and_release_remaining(&mut self) {
        for handle in self.tasks.drain(..) {
            handle.abort();
        }
        for slot in &mut self.sockets {
            slot.take();
        }
    }

    /// Extracts the winning socket at `idx` and immediately aborts & drops all other sockets.
    pub fn take_winner(&mut self, idx: usize) -> Option<Arc<UdpSocket>> {
        let winner = self.sockets.get_mut(idx)?.take();
        self.abort_and_release_remaining();
        winner
    }
}

impl Drop for SocketPoolGuard {
    fn drop(&mut self) {
        self.abort_and_release_remaining();
    }
}

pub fn generate_port_prediction_targets(ip: Ipv4Addr, predicted_port: u16) -> Vec<SocketAddr> {
    let center = predicted_port as i32;
    let lo = (center - PORT_PRED_WINDOW_HALF).max(1024);
    let hi = (center + PORT_PRED_WINDOW_HALF).min(65535);
    let mut out = Vec::with_capacity((hi - lo + 1).max(0) as usize);
    for port in lo..=hi {
        out.push(SocketAddr::new(IpAddr::V4(ip), port as u16));
    }
    out
}

pub fn generate_birthday_ports(total: usize) -> Vec<u16> {
    let cap = total.min(65535 - 1024 + 1);
    let mut rng = rand::thread_rng();
    let mut seen: HashSet<u16> = HashSet::with_capacity(cap);
    let mut out = Vec::with_capacity(cap);
    while out.len() < cap {
        let port = rng.gen_range(1024u16..=65535u16);
        if seen.insert(port) {
            out.push(port);
        }
    }
    out
}

pub fn build_birthday_target_rounds(hard_ips: &[Ipv4Addr]) -> Vec<Vec<SocketAddr>> {
    if hard_ips.is_empty() {
        return Vec::new();
    }
    let ips = &hard_ips[..hard_ips.len().min(MAX_BIRTHDAY_HARD_IPS)];
    let total_ports = BIRTHDAY_EASY_PORTS_PER_ROUND * BIRTHDAY_EASY_ROUNDS;
    let ports = generate_birthday_ports(total_ports);
    let mut rounds = Vec::with_capacity(BIRTHDAY_EASY_ROUNDS);
    for r in 0..BIRTHDAY_EASY_ROUNDS {
        let start = r * BIRTHDAY_EASY_PORTS_PER_ROUND;
        let slice = &ports[start..(start + BIRTHDAY_EASY_PORTS_PER_ROUND).min(ports.len())];
        let mut round_targets = Vec::with_capacity(slice.len());
        if ips.len() == 1 {
            for &p in slice {
                round_targets.push(SocketAddr::new(IpAddr::V4(ips[0]), p));
            }
        } else {
            // Split each 512-packet round evenly across the top 2 enterprise egress IPs.
            for (i, &p) in slice.iter().enumerate() {
                let ip = ips[i % ips.len()];
                round_targets.push(SocketAddr::new(IpAddr::V4(ip), p));
            }
        }
        rounds.push(round_targets);
    }
    rounds
}

/// RFC 2104 HMAC-SHA256 implemented over `sha2::Sha256` with zero extra crates.
pub fn hmac_sha256(key: &[u8], data: &[u8]) -> [u8; 32] {
    const BLOCK_SIZE: usize = 64;
    let mut k_block = [0u8; BLOCK_SIZE];
    if key.len() > BLOCK_SIZE {
        let digest = Sha256::digest(key);
        k_block[..32].copy_from_slice(&digest);
    } else {
        k_block[..key.len()].copy_from_slice(key);
    }

    let mut ipad = [0x36u8; BLOCK_SIZE];
    let mut opad = [0x5cu8; BLOCK_SIZE];
    for i in 0..BLOCK_SIZE {
        ipad[i] ^= k_block[i];
        opad[i] ^= k_block[i];
    }

    let mut inner = Sha256::new();
    inner.update(ipad);
    inner.update(data);
    let inner_hash = inner.finalize();

    let mut outer = Sha256::new();
    outer.update(opad);
    outer.update(inner_hash);
    let outer_hash = outer.finalize();

    let mut out = [0u8; 32];
    out.copy_from_slice(&outer_hash);
    out
}

/// Constant-time byte-slice equality (no early exit on content mismatch).
pub fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

/// Builds a 36-byte authenticated UDP punch packet:
/// `magic[4] = b"VRP1" | kind[1] | nonce[15] | hmac_tag[16]`
/// where `hmac_tag = HMAC-SHA256(secret, magic || kind || nonce || trace_id)[0..16]`.
pub fn build_punch_packet(
    kind: u8,
    nonce: &[u8; PUNCH_NONCE_LEN],
    secret: &[u8],
    trace_id: &str,
) -> [u8; PUNCH_PACKET_LEN] {
    let mut pkt = [0u8; PUNCH_PACKET_LEN];
    pkt[0..4].copy_from_slice(&PUNCH_MAGIC);
    pkt[4] = kind;
    pkt[5..20].copy_from_slice(nonce);

    let mut mac_input = Vec::with_capacity(20 + trace_id.len());
    mac_input.extend_from_slice(&pkt[0..20]);
    mac_input.extend_from_slice(trace_id.as_bytes());
    let mac = hmac_sha256(secret, &mac_input);
    pkt[20..36].copy_from_slice(&mac[..PUNCH_TAG_LEN]);
    pkt
}

/// Validates a 36-byte punch packet in constant time; returns its nonce if authentic.
pub fn verify_punch_packet(
    pkt: &[u8],
    expected_kind: u8,
    secret: &[u8],
    trace_id: &str,
) -> Option<[u8; PUNCH_NONCE_LEN]> {
    if pkt.len() != PUNCH_PACKET_LEN {
        return None;
    }
    if pkt[0..4] != PUNCH_MAGIC || pkt[4] != expected_kind {
        return None;
    }
    let mut mac_input = Vec::with_capacity(20 + trace_id.len());
    mac_input.extend_from_slice(&pkt[0..20]);
    mac_input.extend_from_slice(trace_id.as_bytes());
    let expected = hmac_sha256(secret, &mac_input);
    if !ct_eq(&pkt[20..36], &expected[..PUNCH_TAG_LEN]) {
        return None;
    }
    let mut nonce = [0u8; PUNCH_NONCE_LEN];
    nonce.copy_from_slice(&pkt[5..20]);
    Some(nonce)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct OfferPayload {
    webrtc_sdp_offer: String,
    session_key: String,
    punch_secret_b64: String,
    #[serde(default)]
    nat_profile: NatProfilePayload,
    #[serde(default)]
    upgrade_mode: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    ipv6_candidates: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct AnswerPayload {
    webrtc_sdp_answer: String,
    session_key: String,
    #[serde(default)]
    nat_profile: NatProfilePayload,
    #[serde(default)]
    lan_candidates: Vec<String>,
    #[serde(default)]
    ipv6_candidates: Vec<String>,
    #[serde(default)]
    upnp_candidate: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct IcePayload {
    #[serde(default)]
    session_key: String,
    candidate: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PunchPlanPayload {
    pub strategy: String,
    pub punch_secret_b64: String,
    pub controller_role: String,
    #[serde(default)]
    pub easy_endpoint: Option<String>,
    #[serde(default)]
    pub hard_ips: Vec<String>,
    #[serde(default)]
    pub predicted_port: Option<u16>,
    #[serde(default)]
    pub stride: Option<i32>,
    #[serde(default)]
    pub upgrade_mode: bool,
    #[serde(default)]
    pub start_after_ms: u64,
    #[serde(default)]
    pub capabilities: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PunchSyncPayload {
    pub ready: bool,
    #[serde(default)]
    pub reason: Option<String>,
    #[serde(default)]
    pub easy_endpoint: Option<String>,
    #[serde(default)]
    pub hard_ips: Vec<String>,
    #[serde(default)]
    pub predicted_port: Option<u16>,
    #[serde(default)]
    pub start_after_ms: u64,
    #[serde(default)]
    pub capabilities: Vec<String>,
}

/// RAII guard that calls `WebRTCStream::close_detached()` if dropped before adoption.
pub(crate) struct WebRtcGuard(Option<WebRTCStream>);

impl WebRtcGuard {
    pub(crate) fn new(stream: WebRTCStream) -> Self {
        Self(Some(stream))
    }

    pub(crate) fn stream(&self) -> Option<&WebRTCStream> {
        self.0.as_ref()
    }

    pub(crate) fn into_inner(mut self) -> Option<WebRTCStream> {
        self.0.take()
    }
}

impl Drop for WebRtcGuard {
    fn drop(&mut self) {
        if let Some(stream) = self.0.take() {
            stream.close_detached();
        }
    }
}

/// Extracts tri-state IPv6 UDP reachability from a peer's `NatProfilePayload`:
/// - `Some(true)`: peer confirmed IPv6 UDP STUN reachability;
/// - `Some(false)`: new peer (`bidir_ipv6_v1`) reported IPv6 UDP unreachable;
/// - `None`: legacy peer without `bidir_ipv6_v1` (treated conservatively as unknown/possibly reachable).
pub(crate) fn remote_ipv6_udp_reachable(profile: &NatProfilePayload) -> Option<bool> {
    if profile.ipv6_udp_reachable {
        Some(true)
    } else if profile.capabilities.iter().any(|c| c == CAP_BIDIR_IPV6_V1) {
        Some(false)
    } else {
        None
    }
}

pub(crate) fn record_remote_nat_profile_from_payload(
    peer_id: &str,
    profile: &NatProfilePayload,
) {
    let remote_nat = (!profile.udp_nat.is_empty()).then_some(profile.udp_nat.as_str());
    super::diag::update_remote_profile(
        peer_id,
        remote_nat,
        profile.port_stride,
        Some(profile.ipv6_ready),
        remote_ipv6_udp_reachable(profile),
        Some(profile.upnp_mapped.is_some()),
        profile.capabilities.clone(),
    );
}

pub const CAP_KCP_FEC_V1: &str = "kcp_fec_v1";
pub const CAP_INPUT_FASTPATH_V1: &str = "input_fastpath_v1";
pub const CAP_VIDEO_FRAME_UDP_V1: &str = "video_frame_udp_v1";
pub const CAP_BIDIR_IPV6_V1: &str = "bidir_ipv6_v1";

pub(crate) fn is_vibe_video_udp_enabled() -> bool {
    Config::get_option(base::config::keys::OPTION_VIBE_VIDEO_UDP) != "N"
}

pub(crate) fn vibe_p2p_capabilities_with_flags(
    allow_fast_input: bool,
    allow_video_udp: bool,
) -> Vec<String> {
    let mut caps = vec![
        "webrtc_ice_v1".to_owned(),
        "kcp_punch_v1".to_owned(),
        "birthday_v1".to_owned(),
        "hot_swap_v1".to_owned(),
        CAP_KCP_FEC_V1.to_owned(),
        CAP_BIDIR_IPV6_V1.to_owned(),
    ];
    if allow_fast_input {
        caps.push(CAP_INPUT_FASTPATH_V1.to_owned());
        if allow_video_udp {
            caps.push(CAP_VIDEO_FRAME_UDP_V1.to_owned());
        }
    }
    caps
}

pub(crate) fn vibe_p2p_capabilities_with_options(allow_fast_input: bool) -> Vec<String> {
    vibe_p2p_capabilities_with_flags(allow_fast_input, is_vibe_video_udp_enabled())
}

pub(crate) fn vibe_p2p_capabilities() -> Vec<String> {
    vibe_p2p_capabilities_with_options(true)
}

pub(crate) fn negotiate_kcp_vibe_options_with_local_video_udp(
    peer_caps: &[String],
    local_video_udp_enabled: bool,
) -> KcpVibeOptions {
    KcpVibeOptions {
        fec_enabled: peer_caps.iter().any(|c| c == CAP_KCP_FEC_V1),
        fast_input_enabled: peer_caps.iter().any(|c| c == CAP_INPUT_FASTPATH_V1),
        video_udp_enabled: local_video_udp_enabled
            && peer_caps.iter().any(|c| c == CAP_VIDEO_FRAME_UDP_V1),
        mtu_override: None,
    }
}

pub(crate) fn negotiate_kcp_vibe_options(peer_caps: &[String]) -> KcpVibeOptions {
    negotiate_kcp_vibe_options_with_local_video_udp(peer_caps, is_vibe_video_udp_enabled())
}

pub(crate) fn negotiate_stage1_controller_vibe_options_with_local_video_udp(
    peer_caps: &[String],
    allow_fast_input: bool,
    local_video_udp_enabled: bool,
) -> KcpVibeOptions {
    let mut opts =
        negotiate_kcp_vibe_options_with_local_video_udp(peer_caps, local_video_udp_enabled);
    if !allow_fast_input {
        opts.fast_input_enabled = false;
        opts.video_udp_enabled = false;
    }
    opts
}

/// Resolves `NatProfilePayload`'s optional Tailscale fields using the controlled server's fresh
/// cached config and real bound port when running in `--server`, or the local in-process config
/// when running on the controlling side.
pub(crate) fn resolve_nat_profile_tailscale_fields(
    local_cfg: &super::tailscale::VibeTailscaleConfig,
    server_cfg: Option<&super::tailscale::VibeTailscaleConfig>,
    active_port: Option<u16>,
    local_utun_ips: &[IpAddr],
) -> (Vec<String>, Option<u16>) {
    let effective_cfg = server_cfg.unwrap_or(local_cfg);
    if effective_cfg.policy_enum() == super::tailscale::VibeTailscalePolicy::Off
        || local_utun_ips.is_empty()
    {
        return (Vec::new(), None);
    }
    let port = if server_cfg.is_some() {
        // In `--server`, never advertise a stopped/disabled port when the listener is down.
        let Some(bound) = active_port else {
            return (Vec::new(), None);
        };
        Some(bound)
    } else {
        active_port.or(Some(effective_cfg.listen_port))
    };
    let ips = local_utun_ips
        .iter()
        .filter(|ip| ip.is_ipv4() || effective_cfg.prefer_ipv6_fallback)
        .map(|ip| ip.to_string())
        .collect::<Vec<_>>();
    if ips.is_empty() {
        (Vec::new(), None)
    } else {
        (ips, port)
    }
}

pub(crate) fn build_nat_profile_payload_with_options(
    profile: &LocalNatProfile,
    lan_candidates: &[SocketAddr],
    upnp_addr: Option<SocketAddr>,
    allow_fast_input: bool,
) -> NatProfilePayload {
    let local_cfg = super::tailscale::load_config();
    #[cfg(not(target_os = "ios"))]
    let (server_cfg, active_port) = (
        super::tailscale::listener::latest_server_config(),
        super::tailscale::listener::active_listening_port(),
    );
    #[cfg(target_os = "ios")]
    let (server_cfg, active_port): (Option<super::tailscale::VibeTailscaleConfig>, Option<u16>) =
        (None, None);

    let effective_policy = server_cfg
        .as_ref()
        .unwrap_or(&local_cfg)
        .policy_enum();
    let local_utun_ips = if effective_policy != super::tailscale::VibeTailscalePolicy::Off {
        super::tailscale::collect_local_tailscale_utun_ips()
    } else {
        Vec::new()
    };
    let (tailscale_ips, tailscale_port) = resolve_nat_profile_tailscale_fields(
        &local_cfg,
        server_cfg.as_ref(),
        active_port,
        &local_utun_ips,
    );

    NatProfilePayload {
        udp_nat: profile.udp_nat.as_wire_str().to_owned(),
        port_stride: profile.udp_nat.port_stride(),
        ipv6_ready: profile.has_any_ipv6(),
        ipv6_udp_reachable: profile.ipv6_udp_reachable,
        upnp_mapped: upnp_addr.map(|a| UpnpMappedPayload {
            ip: a.ip().to_string(),
            port: a.port(),
        }),
        external_ipv4s: profile.external_ipv4s.iter().map(|ip| ip.to_string()).collect(),
        lan_candidates: lan_candidates.iter().map(|a| a.to_string()).collect(),
        capabilities: vibe_p2p_capabilities_with_options(allow_fast_input),
        tailscale_ips,
        tailscale_port,
    }
}

pub(crate) fn build_nat_profile_payload(
    profile: &LocalNatProfile,
    lan_candidates: &[SocketAddr],
    upnp_addr: Option<SocketAddr>,
) -> NatProfilePayload {
    build_nat_profile_payload_with_options(profile, lan_candidates, upnp_addr, true)
}

enum SymmetricHit {
    GotAck {
        idx: usize,
        from: SocketAddr,
    },
    GotConfirm {
        idx: usize,
        from: SocketAddr,
    },
}

async fn send_confirm_twice(
    socket: &UdpSocket,
    target: SocketAddr,
    nonce: &[u8; PUNCH_NONCE_LEN],
    secret: &[u8],
    trace_id: &str,
) {
    let confirm = build_punch_packet(PUNCH_KIND_CONFIRM, nonce, secret, trace_id);
    let _ = socket.send_to(&confirm, target).await;
    time::sleep(Duration::from_millis(20)).await;
    let _ = socket.send_to(&confirm, target).await;
}

async fn complete_confirm_wait(
    socket: Arc<UdpSocket>,
    peer_addr: SocketAddr,
    our_nonce: &[u8; PUNCH_NONCE_LEN],
    peer_nonce: &[u8; PUNCH_NONCE_LEN],
    secret: &[u8],
    trace_id: &str,
) -> ResultType<(Arc<UdpSocket>, SocketAddr, Option<BytesMut>)> {
    complete_confirm_wait_cancellable(
        socket,
        peer_addr,
        our_nonce,
        peer_nonce,
        secret,
        trace_id,
        None,
    )
    .await
}

async fn complete_confirm_wait_cancellable(
    socket: Arc<UdpSocket>,
    peer_addr: SocketAddr,
    our_nonce: &[u8; PUNCH_NONCE_LEN],
    peer_nonce: &[u8; PUNCH_NONCE_LEN],
    secret: &[u8],
    trace_id: &str,
    mut cancel_rx: Option<&mut watch::Receiver<bool>>,
) -> ResultType<(Arc<UdpSocket>, SocketAddr, Option<BytesMut>)> {
    let ack = build_punch_packet(PUNCH_KIND_ACK, peer_nonce, secret, trace_id);
    let _ = socket.send_to(&ack, peer_addr).await;

    let deadline = time::Instant::now() + PUNCH_CONFIRM_TIMEOUT;
    let mut resend = time::interval(Duration::from_millis(100));
    resend.tick().await;
    let mut buf = [0u8; 1500];

    loop {
        if cancel_rx.as_ref().is_some_and(|rx| *rx.borrow()) {
            bail!("cancelled");
        }
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            bail!("symmetric punch CONFIRM timeout");
        }
        let cancel_fut = async {
            if let Some(rx) = cancel_rx.as_mut() {
                let _ = rx.changed().await;
            } else {
                std::future::pending::<()>().await;
            }
        };
        tokio::select! {
            _ = cancel_fut => {
                if cancel_rx.as_ref().is_some_and(|rx| *rx.borrow()) {
                    bail!("cancelled");
                }
            }
            _ = resend.tick() => {
                let _ = socket.send_to(&ack, peer_addr).await;
            }
            res = time::timeout(rem, socket.recv_from(&mut buf)) => {
                let (n, from) = res.map_err(|_| anyhow!("symmetric punch CONFIRM timeout"))??;
                if from != peer_addr {
                    continue;
                }
                if let Some(conf_nonce) = verify_punch_packet(&buf[..n], PUNCH_KIND_CONFIRM, secret, trace_id) {
                    if ct_eq(&conf_nonce, peer_nonce) {
                        socket.connect(peer_addr).await?;
                        return Ok((socket, peer_addr, None));
                    }
                    continue;
                }
                if let Some(ack_nonce) = verify_punch_packet(&buf[..n], PUNCH_KIND_ACK, secret, trace_id) {
                    if ct_eq(&ack_nonce, our_nonce) {
                        send_confirm_twice(&socket, peer_addr, our_nonce, secret, trace_id).await;
                        socket.connect(peer_addr).await?;
                        return Ok((socket, peer_addr, None));
                    }
                    continue;
                }
                if let Some(syn_nonce) = verify_punch_packet(&buf[..n], PUNCH_KIND_SYN, secret, trace_id) {
                    let re_ack = build_punch_packet(PUNCH_KIND_ACK, &syn_nonce, secret, trace_id);
                    let _ = socket.send_to(&re_ack, peer_addr).await;
                    continue;
                }
                // If peer already moved to KCP after sending CONFIRM (and CONFIRM was lost), accept it.
                if n >= KCP_MIN_PACKET_LEN && (n != PUNCH_PACKET_LEN || buf[0..4] != PUNCH_MAGIC) {
                    socket.connect(peer_addr).await?;
                    return Ok((socket, peer_addr, Some(BytesMut::from(&buf[..n]))));
                }
                log::trace!("vibe_p2p symmetric punch dropped unauthenticated datagram during confirm");
            }
        }
    }
}

/// Parses, filters to global unicast IPv6 with non-zero port, deduplicates, and caps remote L1
/// IPv6 signaling candidates at `MAX_UDP_CANDIDATES_PER_LAYER`.
pub(crate) fn parse_public_ipv6_candidates(raw: &[String]) -> Vec<SocketAddr> {
    let mut out = Vec::new();
    let mut seen: HashSet<SocketAddr> = HashSet::new();
    for s in raw {
        if out.len() >= MAX_UDP_CANDIDATES_PER_LAYER {
            break;
        }
        let Ok(addr) = s.trim().parse::<SocketAddr>() else {
            continue;
        };
        if let SocketAddr::V6(sa6) = addr {
            if sa6.port() > 0 && is_public_unicast_ipv6(*sa6.ip()) && seen.insert(addr) {
                out.push(addr);
            }
        }
    }
    out
}

/// Bidirectional simultaneous L1 IPv6 UDP punch over a single pre-bound `[::]:P` socket.
///
/// Periodically transmits HMAC-SHA256 authenticated `VRP1 SYN(our_nonce)` every 150ms to all
/// `remote_candidates` to punch through NPTv6 and RFC 6092 stateful IPv6 firewalls while listening
/// on the exact same socket.
///
/// Security & NPTv6 cross-prefix source learning:
/// Accepts inbound datagrams from any valid IPv6 address with non-zero port (supporting NPTv6
/// prefix rewriting where inbound `from.ip()` differs from advertised candidates) ONLY after
/// constant-time HMAC-SHA256 verification (`punch_secret` + `trace_id`) passes.
pub async fn execute_bidir_ipv6_punch(
    socket: Arc<UdpSocket>,
    remote_candidates: Vec<SocketAddr>,
    secret: &[u8],
    trace_id: &str,
    peer_supports_bidir: bool,
    mut cancel_rx: watch::Receiver<bool>,
    timeout_dur: Duration,
) -> ResultType<(Arc<UdpSocket>, SocketAddr, Option<BytesMut>)> {
    if remote_candidates.is_empty() {
        bail!("empty remote IPv6 candidates for bidir L1 punch");
    }
    let mut our_nonce = [0u8; PUNCH_NONCE_LEN];
    rand::thread_rng().fill_bytes(&mut our_nonce);
    let syn = build_punch_packet(PUNCH_KIND_SYN, &our_nonce, secret, trace_id);

    let deadline = time::Instant::now() + timeout_dur;
    let mut resend = time::interval(UDP_SYN_INTERVAL);
    let mut buf = [0u8; 1500];

    loop {
        if *cancel_rx.borrow() {
            bail!("cancelled");
        }
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            bail!("bidir IPv6 punch timeout");
        }
        tokio::select! {
            changed = cancel_rx.changed() => {
                if changed.is_err() || *cancel_rx.borrow() {
                    bail!("cancelled");
                }
            }
            _ = resend.tick() => {
                for &target in &remote_candidates {
                    if let Err(err) = socket.send_to(&syn, target).await {
                        log::trace!("vibe_p2p bidir_ipv6 SYN send error: {err}");
                    }
                }
            }
            res = time::timeout(rem, socket.recv_from(&mut buf)) => {
                let (n, from) = res.map_err(|_| anyhow!("bidir IPv6 punch timeout"))??;
                if !from.is_ipv6() || from.port() == 0 {
                    continue;
                }
                if let Some(ack_nonce) = verify_punch_packet(&buf[..n], PUNCH_KIND_ACK, secret, trace_id) {
                    if ct_eq(&ack_nonce, &our_nonce) {
                        if peer_supports_bidir {
                            send_confirm_twice(&socket, from, &our_nonce, secret, trace_id).await;
                        }
                        socket.connect(from).await?;
                        return Ok((socket, from, None));
                    }
                    continue;
                }
                if peer_supports_bidir {
                    if let Some(peer_nonce) =
                        verify_punch_packet(&buf[..n], PUNCH_KIND_SYN, secret, trace_id)
                    {
                        return complete_confirm_wait_cancellable(
                            socket,
                            from,
                            &our_nonce,
                            &peer_nonce,
                            secret,
                            trace_id,
                            Some(&mut cancel_rx),
                        )
                        .await;
                    }
                }
                log::trace!("vibe_p2p bidir_ipv6 dropped unauthenticated UDP datagram");
            }
        }
    }
}

/// Hard-side executor for L4 (1 socket) and L5 (`N = 256` sockets in `SocketPoolGuard`).
/// Smoothly paces `VRP1 SYN` across all sockets over `pace_duration`, halts immediately on first
/// valid HMAC collision, extracts & drops the other `N - 1` sockets via `pool.take_winner(idx)`,
/// and completes 3-way `SYN -> ACK -> CONFIRM` before returning the connected socket.
pub async fn execute_symmetric_hard_side(
    pool: &mut SocketPoolGuard,
    easy_endpoint: SocketAddr,
    secret: &[u8],
    trace_id: &str,
    pace_duration: Duration,
    total_timeout: Duration,
) -> ResultType<(Arc<UdpSocket>, SocketAddr, Option<BytesMut>)> {
    let n_socks = pool.len();
    if n_socks == 0 {
        bail!("empty hard-side socket pool");
    }
    let mut nonce_h = [0u8; PUNCH_NONCE_LEN];
    rand::thread_rng().fill_bytes(&mut nonce_h);
    let syn_pkt = build_punch_packet(PUNCH_KIND_SYN, &nonce_h, secret, trace_id);

    let (hit_tx, mut hit_rx) = mpsc::channel::<SymmetricHit>(8);
    let mut send_socks: Vec<Arc<UdpSocket>> = Vec::with_capacity(n_socks);
    for idx in 0..n_socks {
        let Some(sock) = pool.get(idx).cloned() else {
            continue;
        };
        send_socks.push(sock.clone());
        let tx = hit_tx.clone();
        let sec = secret.to_vec();
        let tid = trace_id.to_owned();
        let handle = tokio::spawn(async move {
            let mut buf = [0u8; 256];
            let mut acked_peer_nonce: Option<[u8; PUNCH_NONCE_LEN]> = None;
            loop {
                match sock.recv_from(&mut buf).await {
                    Ok((n, from)) => {
                        if let Some(ack_nonce) =
                            verify_punch_packet(&buf[..n], PUNCH_KIND_ACK, &sec, &tid)
                        {
                            if ct_eq(&ack_nonce, &nonce_h) {
                                let _ = tx.send(SymmetricHit::GotAck { idx, from }).await;
                                break;
                            }
                        } else if let Some(conf_nonce) =
                            verify_punch_packet(&buf[..n], PUNCH_KIND_CONFIRM, &sec, &tid)
                        {
                            if acked_peer_nonce.is_some_and(|pn| ct_eq(&conf_nonce, &pn)) {
                                let _ = tx.send(SymmetricHit::GotConfirm { idx, from }).await;
                                break;
                            }
                        } else if let Some(peer_nonce) =
                            verify_punch_packet(&buf[..n], PUNCH_KIND_SYN, &sec, &tid)
                        {
                            // Reply ACK without dropping sibling sockets yet: when multiple
                            // sockets collide simultaneously, the single-socket Easy side is the
                            // authoritative tie-breaker and commits one winner via ACK or CONFIRM.
                            acked_peer_nonce = Some(peer_nonce);
                            let ack = build_punch_packet(PUNCH_KIND_ACK, &peer_nonce, &sec, &tid);
                            let _ = sock.send_to(&ack, from).await;
                        } else {
                            log::trace!("vibe_p2p hard-side dropped unauthenticated UDP datagram");
                        }
                    }
                    Err(_) => break,
                }
            }
        });
        pool.push_task(handle);
    }
    drop(hit_tx);

    // Paced sender task: for N=256 spreads 256 SYN packets smoothly over `pace_duration` (~400ms,
    // ~640 pps); for N=1 (L4) resends periodically until collision or timeout.
    let sender_task = tokio::spawn(async move {
        if send_socks.len() == 1 {
            let mut tick = time::interval(Duration::from_millis(120));
            for _ in 0..32 {
                tick.tick().await;
                let _ = send_socks[0].send_to(&syn_pkt, easy_endpoint).await;
            }
            return;
        }
        let batch_size = 8usize;
        let batches = send_socks.len().div_ceil(batch_size).max(1);
        let step_us = (pace_duration.as_micros() / batches as u128).max(1_000) as u64;
        for (b_idx, chunk) in send_socks.chunks(batch_size).enumerate() {
            if b_idx > 0 {
                time::sleep(Duration::from_micros(step_us)).await;
            }
            for sock in chunk {
                let _ = sock.send_to(&syn_pkt, easy_endpoint).await;
            }
        }
    });
    pool.push_task(sender_task);

    let hit = time::timeout(total_timeout, hit_rx.recv())
        .await
        .map_err(|_| anyhow!("symmetric hard-side punch timeout"))?
        .ok_or_else(|| anyhow!("symmetric hard-side listeners ended"))?;

    match hit {
        SymmetricHit::GotAck { idx, from } => {
            let winner = pool
                .take_winner(idx)
                .ok_or_else(|| anyhow!("winning socket missing"))?;
            // Yield once so aborted listener tasks release their cloned Arc<UdpSocket> immediately.
            tokio::task::yield_now().await;
            send_confirm_twice(&winner, from, &nonce_h, secret, trace_id).await;
            winner.connect(from).await?;
            Ok((winner, from, None))
        }
        SymmetricHit::GotConfirm { idx, from } => {
            let winner = pool
                .take_winner(idx)
                .ok_or_else(|| anyhow!("winning socket missing"))?;
            tokio::task::yield_now().await;
            winner.connect(from).await?;
            Ok((winner, from, None))
        }
    }
}

/// Easy-side executor for L4 (33-port window) and L5 (2 rounds × 512 pseudo-random ports).
/// Concurrently paces outbound `VRP1 SYN` sprays while listening on `socket`, halting the
/// spray the instant a valid HMAC `SYN` or `ACK` arrives and completing 3-way `SYN -> ACK -> CONFIRM`.
pub async fn execute_symmetric_easy_side(
    socket: Arc<UdpSocket>,
    target_rounds: Vec<Vec<SocketAddr>>,
    secret: &[u8],
    trace_id: &str,
    round_pace_duration: Duration,
    total_timeout: Duration,
) -> ResultType<(Arc<UdpSocket>, SocketAddr, Option<BytesMut>)> {
    if target_rounds.is_empty() || target_rounds.iter().all(|r| r.is_empty()) {
        bail!("empty easy-side spray targets");
    }
    let mut nonce_e = [0u8; PUNCH_NONCE_LEN];
    rand::thread_rng().fill_bytes(&mut nonce_e);
    let syn_pkt = build_punch_packet(PUNCH_KIND_SYN, &nonce_e, secret, trace_id);

    let spray_sock = socket.clone();
    let _spray_guard = AbortOnDrop(tokio::spawn(async move {
        for (round_idx, targets) in target_rounds.into_iter().enumerate() {
            if targets.is_empty() {
                continue;
            }
            if round_idx > 0 {
                time::sleep(Duration::from_millis(80)).await;
            }
            let batch_size = 16usize;
            let batches = targets.len().div_ceil(batch_size).max(1);
            let step_us = (round_pace_duration.as_micros() / batches as u128).max(1_000) as u64;
            for (b_idx, chunk) in targets.chunks(batch_size).enumerate() {
                if b_idx > 0 {
                    time::sleep(Duration::from_micros(step_us)).await;
                }
                for &target in chunk {
                    let _ = spray_sock.send_to(&syn_pkt, target).await;
                }
            }
        }
    }));

    let deadline = time::Instant::now() + total_timeout;
    let mut buf = [0u8; 256];
    loop {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            bail!("symmetric easy-side punch timeout");
        }
        let (n, from) = time::timeout(rem, socket.recv_from(&mut buf))
            .await
            .map_err(|_| anyhow!("symmetric easy-side punch timeout"))??;
        if let Some(ack_nonce) = verify_punch_packet(&buf[..n], PUNCH_KIND_ACK, secret, trace_id) {
            if ct_eq(&ack_nonce, &nonce_e) {
                drop(_spray_guard);
                send_confirm_twice(&socket, from, &nonce_e, secret, trace_id).await;
                socket.connect(from).await?;
                return Ok((socket, from, None));
            }
        } else if let Some(peer_nonce) =
            verify_punch_packet(&buf[..n], PUNCH_KIND_SYN, secret, trace_id)
        {
            drop(_spray_guard);
            return complete_confirm_wait(socket, from, &nonce_e, &peer_nonce, secret, trace_id)
                .await;
        } else {
            log::trace!("vibe_p2p easy-side dropped unauthenticated UDP datagram");
        }
    }
}

#[cfg(unix)]
const TARGET_NOFILE_SOFT_LIMIT: u64 = 4096;
const MIN_FD_HEADROOM: usize = 128;
const MIN_BIRTHDAY_POOL_SOCKETS: usize = 64;

/// Raises the process soft `RLIMIT_NOFILE` limit to at least `4096` on Unix/macOS.
/// macOS LaunchServices launches GUI `.app` bundles with `rlim_cur = 256` (`rlim_max = unlimited`),
/// which would otherwise cause a 256-socket L5 birthday pool to hit `EMFILE` and crash other
/// threads (e.g. `frb_workerpool` creating a Tokio runtime in `ipc::get_config`).
pub fn ensure_nofile_soft_limit() -> Option<usize> {
    #[cfg(unix)]
    {
        use hbb_common::libc;
        // SAFETY: `getrlimit` / `setrlimit` on `RLIMIT_NOFILE` are standard POSIX syscalls taking
        // a valid stack-allocated `rlimit` struct; capped to 4096 (<= macOS OPEN_MAX 10240).
        unsafe {
            let mut rl = libc::rlimit {
                rlim_cur: 0,
                rlim_max: 0,
            };
            if libc::getrlimit(libc::RLIMIT_NOFILE, &mut rl) != 0 {
                return None;
            }
            let target = TARGET_NOFILE_SOFT_LIMIT.min(rl.rlim_max);
            if rl.rlim_cur < target {
                let prev = rl.rlim_cur;
                rl.rlim_cur = target;
                if libc::setrlimit(libc::RLIMIT_NOFILE, &rl) == 0 {
                    log::info!(
                        "vibe_p2p raised RLIMIT_NOFILE soft limit: {} -> {}",
                        prev,
                        rl.rlim_cur
                    );
                } else {
                    // Re-read current soft limit if OS rejected raising it.
                    let _ = libc::getrlimit(libc::RLIMIT_NOFILE, &mut rl);
                }
            }
            Some((rl.rlim_cur as usize).min(usize::MAX))
        }
    }
    #[cfg(not(unix))]
    {
        None
    }
}

#[cfg(unix)]
fn count_open_fds() -> usize {
    #[cfg(target_os = "macos")]
    const FD_DIR: &str = "/dev/fd";
    #[cfg(not(target_os = "macos"))]
    const FD_DIR: &str = "/proc/self/fd";

    std::fs::read_dir(FD_DIR)
        .map(|it| it.count())
        .unwrap_or(128)
}

/// Computes the safe socket pool size reserving at least `MIN_FD_HEADROOM` FDs for the rest of
/// the process (Flutter UI, IPC runtimes, video/audio, logs). Returns `None` if fewer than
/// `MIN_BIRTHDAY_POOL_SOCKETS` can be safely allocated without risking `EMFILE`.
pub fn compute_safe_pool_size(
    requested: usize,
    soft_limit: Option<usize>,
    open_fds: usize,
) -> Option<usize> {
    if requested == 0 {
        return None;
    }
    let cap = match soft_limit {
        Some(limit) => limit.saturating_sub(open_fds.saturating_add(MIN_FD_HEADROOM)),
        None => requested,
    };
    let effective = requested.min(cap);
    let min_required = MIN_BIRTHDAY_POOL_SOCKETS.min(requested);
    if effective < min_required {
        None
    } else {
        Some(effective)
    }
}

/// Opens up to `count` UDP sockets bound to `bind_ip:0` (supports IPv4 `0.0.0.0` or IPv6 `[::]`
/// for NAT64 cellular paths), strictly preserving FD headroom so the host process never hits `EMFILE`.
pub async fn bind_socket_pool_ip(bind_ip: IpAddr, count: usize) -> ResultType<SocketPoolGuard> {
    let soft_limit = ensure_nofile_soft_limit();
    #[cfg(unix)]
    let open_fds = count_open_fds();
    #[cfg(not(unix))]
    let open_fds = 0usize;

    let Some(safe_count) = compute_safe_pool_size(count, soft_limit, open_fds) else {
        bail!(
            "insufficient FD headroom for L5 socket pool (soft_limit={:?}, open_fds={}, reserve={})",
            soft_limit,
            open_fds,
            MIN_FD_HEADROOM
        );
    };

    let mut sockets = Vec::with_capacity(safe_count);
    for _ in 0..safe_count {
        match UdpSocket::bind(SocketAddr::new(bind_ip, 0)).await {
            Ok(sock) => sockets.push(Arc::new(sock)),
            Err(err) => {
                // Fail-closed: drop every socket already bound instead of leaving the process
                // pinned at 0 free FDs (which would crash concurrent Tokio/IPC callers).
                drop(sockets);
                return Err(err.into());
            }
        }
    }
    if sockets.is_empty() {
        bail!("failed to bind hard-side UDP socket pool");
    }
    Ok(SocketPoolGuard::new(sockets))
}

/// Opens up to `count` IPv4 UDP sockets bound to `bind_ip:0`.
#[allow(dead_code)]
pub async fn bind_socket_pool(bind_ip: Ipv4Addr, count: usize) -> ResultType<SocketPoolGuard> {
    bind_socket_pool_ip(IpAddr::V4(bind_ip), count).await
}

async fn bind_v4_or_nat64_socket(nat64_prefix: Option<[u8; 12]>) -> ResultType<Arc<UdpSocket>> {
    let bind_addr = if nat64_prefix.is_some() {
        "[::]:0"
    } else {
        "0.0.0.0:0"
    };
    Ok(Arc::new(UdpSocket::bind(bind_addr).await?))
}

async fn bind_hard_side_pool_for_nat64(
    nat64_prefix: Option<[u8; 12]>,
    count: usize,
) -> ResultType<SocketPoolGuard> {
    let bind_ip = if nat64_prefix.is_some() {
        IpAddr::V6(Ipv6Addr::UNSPECIFIED)
    } else {
        IpAddr::V4(Ipv4Addr::UNSPECIFIED)
    };
    bind_socket_pool_ip(bind_ip, count).await
}

pub(crate) fn synthesize_target_rounds(
    rounds: Vec<Vec<SocketAddr>>,
    nat64_prefix: Option<[u8; 12]>,
) -> Vec<Vec<SocketAddr>> {
    let Some(prefix) = nat64_prefix else {
        return rounds;
    };
    rounds
        .into_iter()
        .map(|round| {
            round
                .into_iter()
                .map(|addr| maybe_synthesize_nat64_target(Some(prefix), addr))
                .collect()
        })
        .collect()
}

/// Probes distinct public numeric STUN servers in parallel across pool sockets (bounded by
/// 450ms) so destination-hashed ECMP NAT pools (e.g. enterprise dual-egress gateways) reliably
/// surface all egress IPs, then merges with `profile.external_ipv4s` capped at `MAX_BIRTHDAY_HARD_IPS`.
async fn collect_hard_side_egress_ips(
    pool: &SocketPoolGuard,
    profile: &LocalNatProfile,
) -> Vec<Ipv4Addr> {
    let mut observed: Vec<Ipv4Addr> = Vec::new();
    let nat64_prefix = profile.nat64_prefix;
    let targets: Vec<SocketAddr> = DEFAULT_NUMERIC_STUN_ADDRS
        .iter()
        .filter_map(|s| s.parse::<SocketAddr>().ok())
        .map(|addr| maybe_synthesize_nat64_target(nat64_prefix, addr))
        .collect();

    let mut futs = Vec::with_capacity(targets.len());
    for (idx, target) in targets.into_iter().enumerate() {
        let Some(sock) = pool.get(idx).cloned() else {
            break;
        };
        futs.push(async move {
            let mut tx_id = [0u8; 12];
            rand::thread_rng().fill_bytes(&mut tx_id);
            let req = super::nat_probe::build_stun_binding_request(&tx_id);
            if sock.send_to(&req, target).await.is_err() {
                return None;
            }
            let mut buf = [0u8; 512];
            let Ok(Ok((n, _))) =
                time::timeout(Duration::from_millis(450), sock.recv_from(&mut buf)).await
            else {
                return None;
            };
            let mapped = super::nat_probe::parse_stun_binding_response(&buf[..n], &tx_id)?;
            match mapped.ip() {
                IpAddr::V4(v4) if is_usable_public_stun_ipv4(v4) => Some(v4),
                _ => None,
            }
        });
    }

    for maybe_ip in hbb_common::futures::future::join_all(futs).await {
        if let Some(v4) = maybe_ip {
            if !observed.contains(&v4) {
                observed.push(v4);
            }
        }
    }
    for &ip in &profile.external_ipv4s {
        if is_usable_public_stun_ipv4(ip) && !observed.contains(&ip) {
            observed.push(ip);
        }
    }
    observed.truncate(MAX_BIRTHDAY_HARD_IPS);
    observed
}

/// Controlled-side UDP punch handshake: waits for valid HMAC `SYN`, replies `ACK` (re-sending on
/// duplicate `SYN`), then waits for the first KCP packet and hands off to `KcpStream::accept`.
async fn accept_authenticated_udp_punch(
    socket: Arc<UdpSocket>,
    secret: Vec<u8>,
    trace_id: String,
    mut cancel_rx: watch::Receiver<bool>,
    timeout_dur: Duration,
) -> ResultType<(SocketAddr, Option<BytesMut>)> {
    let deadline = time::Instant::now() + timeout_dur;
    let mut buf = [0u8; 1500];

    // Phase 1: wait for a valid HMAC-authenticated VR_PUNCH_SYN.
    let peer_addr = loop {
        if *cancel_rx.borrow() {
            bail!("cancelled");
        }
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            bail!("udp punch SYN timeout");
        }
        tokio::select! {
            changed = cancel_rx.changed() => {
                if changed.is_err() || *cancel_rx.borrow() {
                    bail!("cancelled");
                }
            }
            res = time::timeout(rem, socket.recv_from(&mut buf)) => {
                let (n, from) = res.map_err(|_| anyhow!("udp punch SYN timeout"))??;
                if let Some(nonce) = verify_punch_packet(&buf[..n], PUNCH_KIND_SYN, &secret, &trace_id) {
                    let ack = build_punch_packet(PUNCH_KIND_ACK, &nonce, &secret, &trace_id);
                    let _ = socket.send_to(&ack, from).await;
                    break from;
                }
                log::trace!("vibe_p2p punch dropped unauthenticated UDP datagram");
            }
        }
    };

    socket.connect(peer_addr).await?;

    // Phase 2: wait briefly for the controller's first KCP handshake packet while re-ACKing
    // any retransmitted SYN packets if the first ACK was lost.
    let kcp_wait_deadline = time::Instant::now() + Duration::from_secs(2);
    loop {
        if *cancel_rx.borrow() {
            bail!("cancelled");
        }
        let rem = kcp_wait_deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            return Ok((peer_addr, None));
        }
        tokio::select! {
            changed = cancel_rx.changed() => {
                if changed.is_err() || *cancel_rx.borrow() {
                    bail!("cancelled");
                }
            }
            res = time::timeout(rem, socket.recv(&mut buf)) => {
                let Ok(Ok(n)) = res else {
                    return Ok((peer_addr, None));
                };
                if let Some(nonce) = verify_punch_packet(&buf[..n], PUNCH_KIND_SYN, &secret, &trace_id) {
                    let ack = build_punch_packet(PUNCH_KIND_ACK, &nonce, &secret, &trace_id);
                    let _ = socket.send(&ack).await;
                    continue;
                }
                if n >= KCP_MIN_PACKET_LEN && (n != PUNCH_PACKET_LEN || buf[0..4] != PUNCH_MAGIC) {
                    return Ok((peer_addr, Some(BytesMut::from(&buf[..n]))));
                }
            }
        }
    }
}

/// Controlling-side UDP punch handshake: sends HMAC `SYN` packets until a valid HMAC `ACK` arrives
/// from the target, then connects the socket for KCP.
async fn dial_authenticated_udp_punch(
    target: SocketAddr,
    secret: &[u8],
    trace_id: &str,
    timeout_dur: Duration,
) -> ResultType<Arc<UdpSocket>> {
    let bind_addr = if target.is_ipv6() {
        "[::]:0"
    } else {
        "0.0.0.0:0"
    };
    let socket = Arc::new(UdpSocket::bind(bind_addr).await?);
    let mut nonce = [0u8; PUNCH_NONCE_LEN];
    rand::thread_rng().fill_bytes(&mut nonce);
    let syn = build_punch_packet(PUNCH_KIND_SYN, &nonce, secret, trace_id);

    let deadline = time::Instant::now() + timeout_dur;
    let mut resend = time::interval(UDP_SYN_INTERVAL);
    let mut buf = [0u8; 256];

    loop {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            bail!("udp punch ACK timeout");
        }
        tokio::select! {
            _ = resend.tick() => {
                if let Err(err) = socket.send_to(&syn, target).await {
                    log::trace!("vibe_p2p punch SYN send error: {err}");
                }
            }
            res = time::timeout(rem, socket.recv_from(&mut buf)) => {
                let (n, from) = res.map_err(|_| anyhow!("udp punch ACK timeout"))??;
                if from.port() != target.port() {
                    continue;
                }
                if let Some(ack_nonce) = verify_punch_packet(&buf[..n], PUNCH_KIND_ACK, secret, trace_id) {
                    if ct_eq(&ack_nonce, &nonce) {
                        socket.connect(from).await?;
                        return Ok(socket);
                    }
                }
                log::trace!("vibe_p2p punch dropped invalid ACK datagram");
            }
        }
    }
}

#[cfg(not(target_os = "ios"))]
const WARM_RETRY_COOLDOWN: Duration = Duration::from_secs(60);

#[cfg(not(target_os = "ios"))]
struct ResetBoolOnDrop<'a>(&'a AtomicBool);

#[cfg(not(target_os = "ios"))]
impl Drop for ResetBoolOnDrop<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
    }
}

/// RAII cleanup guard for `ControlledResponder::ice_routes`.
/// Because `ice_routes` uses a non-async `StdMutex` (never held across `.await`), `Drop`
/// deterministically removes the route by channel identity on every exit path (validation error,
/// WebRTC setup error, send failure, task cancellation, or normal completion).
#[cfg(not(target_os = "ios"))]
struct IceRouteGuard {
    routes: Arc<StdMutex<HashMap<String, mpsc::Sender<String>>>>,
    trace_id: String,
    tx: mpsc::Sender<String>,
}

#[cfg(not(target_os = "ios"))]
impl IceRouteGuard {
    fn new(
        routes: Arc<StdMutex<HashMap<String, mpsc::Sender<String>>>>,
        trace_id: String,
        tx: mpsc::Sender<String>,
    ) -> Self {
        Self {
            routes,
            trace_id,
            tx,
        }
    }
}

#[cfg(not(target_os = "ios"))]
impl Drop for IceRouteGuard {
    fn drop(&mut self) {
        let mut guard = self.routes.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(existing) = guard.get(&self.trace_id) {
            if existing.same_channel(&self.tx) {
                guard.remove(&self.trace_id);
            }
        }
    }
}

#[cfg(not(target_os = "ios"))]
struct ActiveUpnpSlot {
    guard: PortMappingGuard,
    local_port: u16,
}

#[cfg(not(target_os = "ios"))]
pub struct ControlledResponder {
    server: ServerPtr,
    offer_slots: Arc<Semaphore>,
    ice_routes: Arc<StdMutex<HashMap<String, mpsc::Sender<String>>>>,
    upnp_slot: Arc<Mutex<Option<ActiveUpnpSlot>>>,
    upnp_use_sem: Arc<Semaphore>,
    warming: AtomicBool,
    last_warm_attempt: StdMutex<Option<Instant>>,
}

#[cfg(not(target_os = "ios"))]
impl ControlledResponder {
    pub fn new(server: ServerPtr) -> Self {
        Self {
            server,
            offer_slots: Arc::new(Semaphore::new(MAX_IN_FLIGHT_P2P_OFFERS)),
            ice_routes: Arc::new(StdMutex::new(HashMap::new())),
            upnp_slot: Arc::new(Mutex::new(None)),
            upnp_use_sem: Arc::new(Semaphore::new(1)),
            warming: AtomicBool::new(false),
            last_warm_attempt: StdMutex::new(None),
        }
    }

    /// Warms NAT profile and UPnP/PCP/NAT-PMP port mapping lazily, and validates/refreshes any
    /// existing UPnP mapping against the current gateway, local IP, and STUN public IPv4 so
    /// PPPoE IP rotations or Wi-Fi switches never leave stale public IPs advertised.
    pub async fn ensure_warm(&self) {
        self.ensure_warm_inner(false).await;
    }

    /// Invoked after a debounced OS network change (`SCDynamicStore`) to force single-flight
    /// refresh of both NAT profile and UPnP/PCP/NAT-PMP mapping, bypassing the 60s retry cooldown.
    pub async fn on_network_changed(&self) {
        self.ensure_warm_inner(true).await;
    }

    async fn ensure_warm_inner(&self, force: bool) {
        let gw_local = super::upnp::current_gateway_and_local_ipv4().await;
        let existing_stale = {
            let mut slot = self.upnp_slot.lock().await;
            if let Some(ref active) = *slot {
                let cached_ext_ip = super::global_nat_cache()
                    .cached()
                    .and_then(|p| p.external_ipv4);
                if !active.guard.matches_network(gw_local, cached_ext_ip) {
                    log::info!("vibe_p2p upnp: releasing stale/expired mapping after network change");
                    slot.take();
                    super::diag::set_local_upnp_ready(false);
                    true
                } else {
                    false
                }
            } else {
                false
            }
        };

        let has_valid_upnp = {
            let slot = self.upnp_slot.lock().await;
            slot.is_some()
        };
        if !force && has_valid_upnp && super::global_nat_cache().cached().is_some() {
            return;
        }
        if !force && !existing_stale {
            let last = self
                .last_warm_attempt
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if let Some(ts) = *last {
                if ts.elapsed() < WARM_RETRY_COOLDOWN {
                    return;
                }
            }
        }
        if self.warming.swap(true, Ordering::AcqRel) {
            return;
        }
        let _reset = ResetBoolOnDrop(&self.warming);
        {
            let mut last = self
                .last_warm_attempt
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            *last = Some(Instant::now());
        }

        let profile = super::global_nat_cache().get_or_probe().await;

        // Re-check existing mapping against the freshly probed STUN public IPv4 (catches PPPoE IP rotation).
        let needs_map = {
            let mut slot = self.upnp_slot.lock().await;
            if let Some(ref active) = *slot {
                if !active.guard.matches_network(gw_local, profile.external_ipv4) {
                    log::info!("vibe_p2p upnp: releasing mapping after STUN public IP change");
                    slot.take();
                    super::diag::set_local_upnp_ready(false);
                    true
                } else {
                    false
                }
            } else {
                true
            }
        };
        if !needs_map {
            return;
        }

        // Allocate an ephemeral UDP port and try PCP/NAT-PMP/UPnP-IGD mapping for it.
        let probe_port = match UdpSocket::bind("0.0.0.0:0").await {
            Ok(sock) => sock.local_addr().map(|a| a.port()).unwrap_or(0),
            Err(_) => 0,
        };
        if probe_port > 0 {
            if let Some(mut guard) = try_map_udp_port(probe_port, profile.external_ipv4).await {
                guard.start_renewal();
                let mut slot = self.upnp_slot.lock().await;
                if slot.is_none() {
                    *slot = Some(ActiveUpnpSlot {
                        guard,
                        local_port: probe_port,
                    });
                    super::diag::set_local_upnp_ready(true);
                }
            }
        }
    }

    async fn live_upnp_slot_for_profile(
        &self,
        stun_external_ipv4: Option<Ipv4Addr>,
    ) -> Option<(u16, SocketAddr)> {
        let mut slot = self.upnp_slot.lock().await;
        let active = slot.as_ref()?;
        let Some(ext_addr) = active.guard.external_addr() else {
            slot.take();
            return None;
        };
        if let Some(stun_ip) = stun_external_ipv4 {
            if ext_addr.ip() != IpAddr::V4(stun_ip) {
                log::info!("vibe_p2p upnp: suppressing & dropping mapping mismatched with latest STUN IP");
                slot.take();
                return None;
            }
        }
        Some((active.local_port, ext_addr))
    }

    /// Synchronously registers an ICE candidate buffer for `trace_id` BEFORE spawning `handle_offer`,
    /// returning `None` if `trace_id` is empty or already active (rejecting duplicate offers).
    fn register_ice_route(
        &self,
        trace_id: &str,
    ) -> Option<(mpsc::Receiver<String>, IceRouteGuard)> {
        if trace_id.is_empty() {
            return None;
        }
        let (tx, rx) = mpsc::channel::<String>(MAX_TRICKLE_ICE_PER_SESSION);
        let mut routes = self.ice_routes.lock().unwrap_or_else(|e| e.into_inner());
        if routes.contains_key(trace_id) {
            return None;
        }
        routes.insert(trace_id.to_owned(), tx.clone());
        Some((rx, IceRouteGuard::new(self.ice_routes.clone(), trace_id.to_owned(), tx)))
    }

    pub async fn handle_incoming_signal(
        self: &Arc<Self>,
        env: SignalEnvelope,
        out_tx: mpsc::Sender<SignalEnvelope>,
    ) {
        // P1-2: Never respond to offers, ICE, or nat_profile probes when controlled access is off.
        if super::signaling::is_controlled_service_disabled() {
            return;
        }
        match env.msg_type.as_str() {
            "offer" => {
                if env.trace_id.trim().is_empty() {
                    return;
                }
                let Ok(permit) = self.offer_slots.clone().try_acquire_owned() else {
                    log::debug!("vibe_p2p controlled responder busy (max in-flight offers reached)");
                    let reject = SignalEnvelope::new(
                        "reject",
                        env.trace_id,
                        Config::get_id(),
                        env.from_device,
                        serde_json::json!({"reason": "busy"}),
                    );
                    let _ = out_tx.try_send(reject);
                    return;
                };
                // P1-1: Register `ice_routes` synchronously BEFORE spawning `handle_offer` so
                // early `host`/`srflx` Trickle ICE frames arriving 0ms after `offer` are buffered
                // rather than silently dropped.
                let Some((remote_ice_rx, ice_route_guard)) = self.register_ice_route(&env.trace_id)
                else {
                    log::debug!("vibe_p2p controlled ignoring duplicate offer trace_id");
                    return;
                };
                let this = self.clone();
                tokio::spawn(async move {
                    if let Err(err) = this
                        .handle_offer(env, out_tx, permit, remote_ice_rx, ice_route_guard)
                        .await
                    {
                        log::debug!("vibe_p2p controlled offer ended: {err}");
                    }
                });
            }
            "ice" => {
                if let Ok(ice) = serde_json::from_value::<IcePayload>(env.payload) {
                    if !ice.candidate.is_empty() && !env.trace_id.is_empty() {
                        let tx = {
                            let routes = self.ice_routes.lock().unwrap_or_else(|e| e.into_inner());
                            routes.get(&env.trace_id).cloned()
                        };
                        if let Some(tx) = tx {
                            let _ = tx.try_send(ice.candidate);
                        }
                    }
                }
            }
            "nat_profile" => {
                // P1-2: Non-blocking stale-while-revalidate snapshot so `drive_controlled_ws`
                // never stalls on DNS/STUN I/O.
                let profile = super::global_nat_cache().snapshot_and_refresh_bg();
                let upnp_addr = self
                    .live_upnp_slot_for_profile(profile.external_ipv4)
                    .await
                    .map(|(_, ext)| ext);
                let lan_addrs: Vec<SocketAddr> = profile
                    .lan_ipv4s
                    .iter()
                    .map(|ip| SocketAddr::new(IpAddr::V4(*ip), 0))
                    .collect();
                let payload = build_nat_profile_payload(&profile, &lan_addrs, upnp_addr);
                if let Ok(val) = serde_json::to_value(payload) {
                    let reply = SignalEnvelope::new(
                        "nat_profile",
                        env.trace_id,
                        Config::get_id(),
                        env.from_device,
                        val,
                    );
                    let _ = out_tx.try_send(reply);
                }
            }
            "punch_plan" => {
                if env.trace_id.trim().is_empty() {
                    return;
                }
                let Ok(permit) = self.offer_slots.clone().try_acquire_owned() else {
                    let sync_rej = PunchSyncPayload {
                        ready: false,
                        reason: Some("busy".to_owned()),
                        easy_endpoint: None,
                        hard_ips: Vec::new(),
                        predicted_port: None,
                        start_after_ms: 0,
                        capabilities: Vec::new(),
                    };
                    if let Ok(val) = serde_json::to_value(sync_rej) {
                        let _ = out_tx.try_send(SignalEnvelope::new(
                            "punch_sync",
                            env.trace_id,
                            Config::get_id(),
                            env.from_device,
                            val,
                        ));
                    }
                    return;
                };
                let this = self.clone();
                tokio::spawn(async move {
                    if let Err(err) = this.handle_punch_plan(env, out_tx, permit).await {
                        log::debug!("vibe_p2p controlled punch_plan ended: {err}");
                    }
                });
            }
            "punch_sync" => {
                log::trace!("vibe_p2p controlled ignoring unsolicited punch_sync");
            }
            _ => {}
        }
    }

    async fn handle_punch_plan(
        self: Arc<Self>,
        env: SignalEnvelope,
        out_tx: mpsc::Sender<SignalEnvelope>,
        _permit: OwnedSemaphorePermit,
    ) -> ResultType<()> {
        let plan: PunchPlanPayload = serde_json::from_value(env.payload)
            .map_err(|e| anyhow!("invalid punch_plan payload: {e}"))?;
        let secret = BASE64_STANDARD
            .decode(plan.punch_secret_b64.trim())
            .map_err(|_| anyhow!("invalid punch_secret_b64 in punch_plan"))?;
        if secret.len() != PUNCH_SECRET_LEN {
            bail!("invalid punch secret length in punch_plan");
        }
        let my_id = Config::get_id();
        let peer_device = env.from_device.clone();
        let trace_id = env.trace_id.clone();

        let send_reject = |reason: &str| {
            let rej = PunchSyncPayload {
                ready: false,
                reason: Some(reason.to_owned()),
                easy_endpoint: None,
                hard_ips: Vec::new(),
                predicted_port: None,
                start_after_ms: 0,
                capabilities: Vec::new(),
            };
            if let Ok(val) = serde_json::to_value(rej) {
                let _ = out_tx.try_send(SignalEnvelope::new(
                    "punch_sync",
                    trace_id.clone(),
                    my_id.clone(),
                    peer_device.clone(),
                    val,
                ));
            }
        };

        if plan.strategy == "birthday" && !global_birthday_cooldown().try_acquire(&peer_device) {
            send_reject("cooldown");
            bail!("birthday punch rejected by 60s per-peer cooldown");
        }

        let profile = super::global_nat_cache().snapshot_and_refresh_bg();
        let nat64_prefix = profile.nat64_prefix;
        let (sock, peer_addr, init_pkt) =
            match (plan.strategy.as_str(), plan.controller_role.as_str()) {
                ("birthday", "easy") => {
                    let easy_ep: SocketAddr = plan
                        .easy_endpoint
                        .as_deref()
                        .and_then(|s| s.parse().ok())
                        .filter(|a: &SocketAddr| match a.ip() {
                            IpAddr::V4(v4) => is_usable_public_stun_ipv4(v4) && a.port() > 0,
                            IpAddr::V6(_) => false,
                        })
                        .ok_or_else(|| anyhow!("missing or invalid easy_endpoint"))?;

                    let mut pool =
                        bind_hard_side_pool_for_nat64(nat64_prefix, BIRTHDAY_HARD_SOCKETS).await?;
                    let hard_ips = collect_hard_side_egress_ips(&pool, &profile).await;
                    if hard_ips.is_empty() {
                        send_reject("no_egress_ip");
                        bail!("hard-side could not determine public egress IP");
                    }
                    let sync = PunchSyncPayload {
                        ready: true,
                        reason: None,
                        easy_endpoint: None,
                        hard_ips: hard_ips.iter().map(|ip| ip.to_string()).collect(),
                        predicted_port: None,
                        start_after_ms: 40,
                        capabilities: vibe_p2p_capabilities(),
                    };
                    out_tx
                        .send(SignalEnvelope::new(
                            "punch_sync",
                            trace_id.clone(),
                            my_id,
                            peer_device,
                            serde_json::to_value(sync)?,
                        ))
                        .await
                        .map_err(|_| anyhow!("signal channel closed before punch_sync"))?;
                    if plan.start_after_ms > 0 {
                        time::sleep(Duration::from_millis(plan.start_after_ms.min(500))).await;
                    }
                    execute_symmetric_hard_side(
                        &mut pool,
                        maybe_synthesize_nat64_target(nat64_prefix, easy_ep),
                        &secret,
                        &trace_id,
                        BIRTHDAY_HARD_PACE_DURATION,
                        L4_L5_TOTAL_TIMEOUT,
                    )
                    .await?
                }
                ("birthday", "hard") => {
                    let hard_ips: Vec<Ipv4Addr> = plan
                        .hard_ips
                        .iter()
                        .filter_map(|s| s.parse::<Ipv4Addr>().ok())
                        .filter(|ip| is_usable_public_stun_ipv4(*ip))
                        .take(MAX_BIRTHDAY_HARD_IPS)
                        .collect();
                    if hard_ips.is_empty() {
                        send_reject("no_hard_ips");
                        bail!("missing valid hard_ips in birthday punch_plan");
                    }
                    let sock = bind_v4_or_nat64_socket(nat64_prefix).await?;
                    let Some(easy_ep) =
                        probe_socket_external_addr_with_nat64(&sock, nat64_prefix).await
                    else {
                        send_reject("stun_failed");
                        bail!("easy-side failed to probe external STUN endpoint");
                    };
                    let sync = PunchSyncPayload {
                        ready: true,
                        reason: None,
                        easy_endpoint: Some(easy_ep.to_string()),
                        hard_ips: Vec::new(),
                        predicted_port: None,
                        start_after_ms: 40,
                        capabilities: vibe_p2p_capabilities(),
                    };
                    out_tx
                        .send(SignalEnvelope::new(
                            "punch_sync",
                            trace_id.clone(),
                            my_id,
                            peer_device,
                            serde_json::to_value(sync)?,
                        ))
                        .await
                        .map_err(|_| anyhow!("signal channel closed before punch_sync"))?;
                    // Give the remote Hard side ~180ms (cross-border WSS OWD + start of 256-socket
                    // outbound SYN pacing) so NAT pinholes open before Round 1 spray arrives.
                    time::sleep(Duration::from_millis(180)).await;
                    let rounds =
                        synthesize_target_rounds(build_birthday_target_rounds(&hard_ips), nat64_prefix);
                    execute_symmetric_easy_side(
                        sock,
                        rounds,
                        &secret,
                        &trace_id,
                        BIRTHDAY_EASY_ROUND_PACE_DURATION,
                        L4_L5_TOTAL_TIMEOUT,
                    )
                    .await?
                }
                ("port_pred", "easy") => {
                    let easy_ep: SocketAddr = plan
                        .easy_endpoint
                        .as_deref()
                        .and_then(|s| s.parse().ok())
                        .filter(|a: &SocketAddr| match a.ip() {
                            IpAddr::V4(v4) => is_usable_public_stun_ipv4(v4) && a.port() > 0,
                            IpAddr::V6(_) => false,
                        })
                        .ok_or_else(|| anyhow!("missing or invalid easy_endpoint"))?;
                    let stride = plan
                        .stride
                        .or_else(|| profile.udp_nat.port_stride())
                        .unwrap_or(1);
                    let sock = bind_v4_or_nat64_socket(nat64_prefix).await?;
                    let Some(base_ep) =
                        probe_socket_external_addr_with_nat64(&sock, nat64_prefix).await
                    else {
                        send_reject("stun_failed");
                        bail!("seq-side failed to probe external STUN endpoint");
                    };
                    let predicted = (base_ep.port() as i32 + stride).clamp(1024, 65535) as u16;
                    let sync = PunchSyncPayload {
                        ready: true,
                        reason: None,
                        easy_endpoint: None,
                        hard_ips: vec![base_ep.ip().to_string()],
                        predicted_port: Some(predicted),
                        start_after_ms: 30,
                        capabilities: vibe_p2p_capabilities(),
                    };
                    out_tx
                        .send(SignalEnvelope::new(
                            "punch_sync",
                            trace_id.clone(),
                            my_id,
                            peer_device,
                            serde_json::to_value(sync)?,
                        ))
                        .await
                        .map_err(|_| anyhow!("signal channel closed before punch_sync"))?;
                    let mut pool = SocketPoolGuard::new(vec![sock]);
                    execute_symmetric_hard_side(
                        &mut pool,
                        maybe_synthesize_nat64_target(nat64_prefix, easy_ep),
                        &secret,
                        &trace_id,
                        PORT_PRED_PACE_DURATION,
                        L4_L5_TOTAL_TIMEOUT,
                    )
                    .await?
                }
                ("port_pred", "hard") => {
                    let hard_ip = plan
                        .hard_ips
                        .iter()
                        .find_map(|s| s.parse::<Ipv4Addr>().ok())
                        .filter(|ip| is_usable_public_stun_ipv4(*ip))
                        .ok_or_else(|| anyhow!("missing valid hard_ip in port_pred"))?;
                    let predicted_port = plan
                        .predicted_port
                        .filter(|&p| p >= 1024)
                        .ok_or_else(|| anyhow!("missing predicted_port in port_pred"))?;
                    let sock = bind_v4_or_nat64_socket(nat64_prefix).await?;
                    let Some(easy_ep) =
                        probe_socket_external_addr_with_nat64(&sock, nat64_prefix).await
                    else {
                        send_reject("stun_failed");
                        bail!("easy-side failed to probe external STUN endpoint");
                    };
                    let sync = PunchSyncPayload {
                        ready: true,
                        reason: None,
                        easy_endpoint: Some(easy_ep.to_string()),
                        hard_ips: Vec::new(),
                        predicted_port: None,
                        start_after_ms: 30,
                        capabilities: vibe_p2p_capabilities(),
                    };
                    out_tx
                        .send(SignalEnvelope::new(
                            "punch_sync",
                            trace_id.clone(),
                            my_id,
                            peer_device,
                            serde_json::to_value(sync)?,
                        ))
                        .await
                        .map_err(|_| anyhow!("signal channel closed before punch_sync"))?;
                    time::sleep(Duration::from_millis(30)).await;
                    let window = generate_port_prediction_targets(hard_ip, predicted_port);
                    let rounds = synthesize_target_rounds(
                        vec![window.clone(), window.clone(), window],
                        nat64_prefix,
                    );
                    execute_symmetric_easy_side(
                        sock,
                        rounds,
                        &secret,
                        &trace_id,
                        PORT_PRED_PACE_DURATION,
                        L4_L5_TOTAL_TIMEOUT,
                    )
                    .await?
                }
                ("bi_port_pred", "seq") => {
                    let remote_ip = plan
                        .hard_ips
                        .iter()
                        .find_map(|s| s.parse::<Ipv4Addr>().ok())
                        .filter(|ip| is_usable_public_stun_ipv4(*ip))
                        .ok_or_else(|| anyhow!("missing valid remote_ip in bi_port_pred"))?;
                    let remote_pred = plan
                        .predicted_port
                        .filter(|&p| p >= 1024)
                        .ok_or_else(|| anyhow!("missing predicted_port in bi_port_pred"))?;
                    let local_stride = profile.udp_nat.port_stride().unwrap_or(1);
                    let sock = bind_v4_or_nat64_socket(nat64_prefix).await?;
                    let Some(base_ep) =
                        probe_socket_external_addr_with_nat64(&sock, nat64_prefix).await
                    else {
                        send_reject("stun_failed");
                        bail!("bi-seq side failed to probe external STUN endpoint");
                    };
                    let local_pred =
                        (base_ep.port() as i32 + local_stride).clamp(1024, 65535) as u16;
                    let sync = PunchSyncPayload {
                        ready: true,
                        reason: None,
                        easy_endpoint: None,
                        hard_ips: vec![base_ep.ip().to_string()],
                        predicted_port: Some(local_pred),
                        start_after_ms: 30,
                        capabilities: vibe_p2p_capabilities(),
                    };
                    out_tx
                        .send(SignalEnvelope::new(
                            "punch_sync",
                            trace_id.clone(),
                            my_id,
                            peer_device,
                            serde_json::to_value(sync)?,
                        ))
                        .await
                        .map_err(|_| anyhow!("signal channel closed before punch_sync"))?;
                    time::sleep(Duration::from_millis(30)).await;
                    let window = generate_port_prediction_targets(remote_ip, remote_pred);
                    let rounds = synthesize_target_rounds(
                        vec![window.clone(), window.clone(), window],
                        nat64_prefix,
                    );
                    execute_symmetric_easy_side(
                        sock,
                        rounds,
                        &secret,
                        &trace_id,
                        PORT_PRED_PACE_DURATION,
                        L4_L5_TOTAL_TIMEOUT,
                    )
                    .await?
                }
                _ => {
                    send_reject("unsupported_strategy");
                    bail!("unsupported punch_plan strategy");
                }
            };

        let vibe_options = negotiate_kcp_vibe_options(&plan.capabilities);
        let (kcp, stream) = KcpStream::accept_with_vibe_options(
            sock,
            KCP_HANDSHAKE_TIMEOUT,
            init_pkt,
            KcpTuningProfile::VibeP2p,
            vibe_options,
        )
        .await?;
        log::info!(
            "vibe_p2p controlled accepted transport=P2P/UDP strategy={} upgrade_mode={} fec={} fast_input={}",
            plan.strategy,
            plan.upgrade_mode,
            vibe_options.fec_enabled,
            vibe_options.fast_input_enabled
        );
        if plan.upgrade_mode {
            super::upgrade::handle_controlled_hot_swap(stream, Some(kcp)).await?;
        } else {
            crate::server::create_tcp_connection_with_kcp(
                self.server.clone(),
                stream,
                Some(kcp),
                peer_addr,
                true,
                ConnectionMeta::default(),
            )
            .await?;
        }
        Ok(())
    }

    async fn handle_offer(
        self: Arc<Self>,
        env: SignalEnvelope,
        out_tx: mpsc::Sender<SignalEnvelope>,
        offer_permit: OwnedSemaphorePermit,
        mut remote_ice_rx: mpsc::Receiver<String>,
        ice_route_guard: IceRouteGuard,
    ) -> ResultType<()> {
        let offer: OfferPayload = serde_json::from_value(env.payload)
            .map_err(|e| anyhow!("invalid offer payload: {e}"))?;
        let secret = BASE64_STANDARD
            .decode(offer.punch_secret_b64.trim())
            .map_err(|_| anyhow!("invalid punch_secret_b64"))?;
        if secret.len() != PUNCH_SECRET_LEN {
            bail!("invalid punch secret length");
        }
        let my_id = Config::get_id();
        let peer_device = env.from_device.clone();
        let trace_id = env.trace_id.clone();

        // P1-2: Never block `offer -> answer` on a 3.5s STUN/DNS refresh when the 300s cache
        // expires; return the stale snapshot immediately and refresh single-flight in background.
        let profile = super::global_nat_cache().snapshot_and_refresh_bg();
        let offer_v6_addrs = parse_public_ipv6_candidates(&offer.ipv6_candidates);
        let peer_supports_bidir_v6 = offer
            .nat_profile
            .capabilities
            .iter()
            .any(|c| c == CAP_BIDIR_IPV6_V1)
            && !offer_v6_addrs.is_empty();

        // Prepare L3 WebRTC answerer CONCURRENTLY with single-socket L1 IPv6 STUN reflexive probe
        // so IPv6 STUN adds zero serial TTFF latency.
        let prepare_l1_fut = async {
            let should_bind_v6 = profile.has_any_ipv6()
                || !offer_v6_addrs.is_empty()
                || (profile.udp_nat == UdpNatType::Unknown && offer.nat_profile.ipv6_ready);
            if !should_bind_v6 {
                return (None, Vec::new(), false);
            }
            let Ok(sock) = UdpSocket::bind("[::]:0").await else {
                return (None, Vec::new(), false);
            };
            let local_port = sock.local_addr().map(|a| a.port()).unwrap_or(0);
            if local_port == 0 {
                return (None, Vec::new(), false);
            }
            let sock = Arc::new(sock);
            let reflexive = probe_socket_external_ipv6_addrs(&sock).await;
            let stun_ok = !reflexive.is_empty();
            let cands = build_l1_ipv6_candidates(
                &reflexive,
                &profile.ipv6_addrs,
                local_port,
                MAX_UDP_CANDIDATES_PER_LAYER,
            );
            if cands.is_empty() && offer_v6_addrs.is_empty() {
                return (None, Vec::new(), false);
            }
            (Some(sock), cands, stun_ok)
        };

        let (webrtc_res, (l1_socket, ipv6_candidates, l1_v6_stun_ok)) = tokio::join!(
            WebRTCStream::new(&offer.webrtc_sdp_offer, false, CONNECT_TIMEOUT),
            prepare_l1_fut,
        );
        let webrtc_stream = webrtc_res?;
        let webrtc_answer = webrtc_stream.local_endpoint().to_owned();
        let webrtc_session_key = webrtc_stream.session_key().to_owned();
        let local_ice_rx = webrtc_stream.take_local_ice_rx();
        let webrtc_guard = WebRtcGuard::new(webrtc_stream);

        // Prepare L0 LAN/VPN UDP listener
        let l0_socket = UdpSocket::bind("0.0.0.0:0").await.ok().map(Arc::new);
        let lan_addrs = l0_socket
            .as_ref()
            .and_then(|s| s.local_addr().ok())
            .map(|a| collect_lan_candidates(a.port()))
            .unwrap_or_default();

        // Prepare L2 UPnP UDP listener if verified, non-expired mapping matches latest STUN IP
        let (l2_socket, l2_permit, upnp_addr) = {
            if let Some((local_port, ext_addr)) =
                self.live_upnp_slot_for_profile(profile.external_ipv4).await
            {
                if let Ok(permit) = self.upnp_use_sem.clone().try_acquire_owned() {
                    match UdpSocket::bind(("0.0.0.0", local_port)).await {
                        Ok(sock) => (Some(Arc::new(sock)), Some(permit), Some(ext_addr)),
                        Err(_) => (None, None, None),
                    }
                } else {
                    (None, None, None)
                }
            } else {
                (None, None, None)
            }
        };

        // Send answer envelope (`ice_route_guard` stays armed and cleans up on any exit path)
        let mut answer_nat_profile = build_nat_profile_payload(&profile, &lan_addrs, upnp_addr);
        if !ipv6_candidates.is_empty() {
            answer_nat_profile.ipv6_ready = true;
        }
        if l1_v6_stun_ok {
            answer_nat_profile.ipv6_udp_reachable = true;
        }
        let answer_payload = AnswerPayload {
            webrtc_sdp_answer: webrtc_answer,
            session_key: webrtc_session_key.clone(),
            nat_profile: answer_nat_profile,
            lan_candidates: lan_addrs.iter().map(|a| a.to_string()).collect(),
            ipv6_candidates,
            upnp_candidate: upnp_addr.map(|a| a.to_string()),
        };
        let answer_env = SignalEnvelope::new(
            "answer",
            trace_id.clone(),
            my_id.clone(),
            peer_device.clone(),
            serde_json::to_value(answer_payload)?,
        );
        if out_tx.send(answer_env).await.is_err() {
            bail!("signal channel closed before sending answer");
        }

        // Lifecycle signal for L3 ICE candidate forwarders only.
        // Do NOT mutually-exclude accepted legs via a controlled-side `claimed` flag: when L0/L1/L2/L3
        // complete within ~1ms (e.g. dual-stack LAN), uncoordinated winner selection would drop the
        // exact leg the controller's `select_ok` picked. Losing legs dropped by the controller hit EOF
        // in `create_tcp_connection::identity_handshake` and exit within milliseconds.
        let (l3_done_tx, l3_done_rx) = watch::channel(false);

        // Forward local WebRTC ICE candidates out over WSS
        if let Some(mut ice_rx) = local_ice_rx {
            let out_ice = out_tx.clone();
            let tid = trace_id.clone();
            let from_id = my_id.clone();
            let to_id = peer_device.clone();
            let sk = webrtc_session_key.clone();
            let mut cancel = l3_done_rx.clone();
            tokio::spawn(async move {
                let mut sent = 0usize;
                loop {
                    tokio::select! {
                        changed = cancel.changed() => {
                            if changed.is_err() || *cancel.borrow() {
                                break;
                            }
                        }
                        maybe_cand = ice_rx.recv() => {
                            let Some(candidate) = maybe_cand else {
                                break;
                            };
                            if sent >= MAX_TRICKLE_ICE_PER_SESSION {
                                break;
                            }
                            sent += 1;
                            let env = SignalEnvelope::new(
                                "ice",
                                tid.clone(),
                                from_id.clone(),
                                to_id.clone(),
                                serde_json::json!({
                                    "session_key": sk,
                                    "candidate": candidate,
                                }),
                            );
                            if out_ice.send(env).await.is_err() {
                                break;
                            }
                        }
                    }
                }
            });
        }

        // Forward incoming remote ICE candidates to the WebRTC answerer
        if let Some(webrtc_for_ice) = webrtc_guard.stream().cloned() {
            let mut cancel = l3_done_rx.clone();
            tokio::spawn(async move {
                loop {
                    tokio::select! {
                        changed = cancel.changed() => {
                            if changed.is_err() || *cancel.borrow() {
                                break;
                            }
                        }
                        maybe_cand = remote_ice_rx.recv() => {
                            let Some(cand) = maybe_cand else {
                                break;
                            };
                            if let Err(err) = webrtc_for_ice.add_remote_ice_candidate(&cand).await {
                                log::trace!("vibe_p2p controlled add_remote_ice_candidate: {err}");
                            }
                        }
                    }
                }
            });
        }

        let vibe_options = negotiate_kcp_vibe_options(&offer.nat_profile.capabilities);

        // Spawn L0 LAN/VPN listener
        if let Some(sock) = l0_socket {
            spawn_controlled_udp_leg(
                "P2P/LAN",
                sock,
                secret.clone(),
                trace_id.clone(),
                self.server.clone(),
                None,
                offer.upgrade_mode,
                vibe_options,
            );
        }

        // Spawn L1 IPv6 leg: bidirectional simultaneous VRP1 punching when peer supports
        // `bidir_ipv6_v1` and advertised IPv6 candidates; otherwise passive accept for 100%
        // backward compatibility with legacy controllers.
        if let Some(sock) = l1_socket {
            if peer_supports_bidir_v6 {
                spawn_controlled_bidir_ipv6_leg(
                    sock,
                    offer_v6_addrs,
                    secret.clone(),
                    trace_id.clone(),
                    self.server.clone(),
                    offer.upgrade_mode,
                    vibe_options,
                );
            } else {
                spawn_controlled_udp_leg(
                    "P2P/IPv6",
                    sock,
                    secret.clone(),
                    trace_id.clone(),
                    self.server.clone(),
                    None,
                    offer.upgrade_mode,
                    vibe_options,
                );
            }
        }

        // Spawn L2 UPnP listener
        if let Some(sock) = l2_socket {
            spawn_controlled_udp_leg(
                "P2P/UPnP",
                sock,
                secret,
                trace_id.clone(),
                self.server.clone(),
                l2_permit,
                offer.upgrade_mode,
                vibe_options,
            );
        }

        // Keep `webrtc_guard` armed across `wait_connected` so task cancellation always closes the pc.
        let l3_res = match webrtc_guard.stream().cloned() {
            Some(mut s) => Some(s.wait_connected(STAGE1_CONTROLLED_TIMEOUT.as_millis() as u64).await),
            None => None,
        };

        let _ = l3_done_tx.send(true);
        drop(ice_route_guard);

        match l3_res {
            Some(Ok(())) => {
                if let Some(webrtc_stream) = webrtc_guard.into_inner() {
                    drop(offer_permit);
                    let peer_addr = webrtc_stream.local_addr();
                    let stream_for_cleanup = webrtc_stream.clone();
                    log::info!(
                        "vibe_p2p controlled accepted transport=P2P/WebRTC upgrade_mode={}",
                        offer.upgrade_mode
                    );
                    if offer.upgrade_mode {
                        if let Err(err) = super::upgrade::handle_controlled_hot_swap(
                            Stream::WebRTC(webrtc_stream),
                            None,
                        )
                        .await
                        {
                            log::debug!("vibe_p2p controlled WebRTC hot-swap ended: {err}");
                            stream_for_cleanup.close().await;
                        }
                    } else {
                        if let Err(err) = crate::server::create_tcp_connection(
                            self.server.clone(),
                            Stream::WebRTC(webrtc_stream),
                            peer_addr,
                            true,
                            ConnectionMeta::default(),
                        )
                        .await
                        {
                            log::debug!("vibe_p2p controlled WebRTC session ended: {err}");
                        }
                        stream_for_cleanup.close().await;
                    }
                }
            }
            Some(Err(err)) => {
                log::debug!("vibe_p2p controlled WebRTC wait_connected ended: {err}");
                if let Some(s) = webrtc_guard.into_inner() {
                    s.close_detached_with(offer_permit);
                }
            }
            None => {
                drop(offer_permit);
            }
        }

        Ok(())
    }
}

#[cfg(not(target_os = "ios"))]
#[allow(clippy::too_many_arguments)]
fn spawn_controlled_bidir_ipv6_leg(
    socket: Arc<UdpSocket>,
    remote_candidates: Vec<SocketAddr>,
    secret: Vec<u8>,
    trace_id: String,
    server: ServerPtr,
    upgrade_mode: bool,
    vibe_options: KcpVibeOptions,
) {
    tokio::spawn(async move {
        let (_never_tx, never_rx) = watch::channel(false);
        let Ok((connected_sock, peer_addr, init_packet)) = execute_bidir_ipv6_punch(
            socket,
            remote_candidates,
            &secret,
            &trace_id,
            true,
            never_rx,
            STAGE1_CONTROLLED_TIMEOUT,
        )
        .await
        else {
            return;
        };

        let Ok((kcp, stream)) = KcpStream::accept_with_vibe_options(
            connected_sock,
            KCP_HANDSHAKE_TIMEOUT,
            init_packet,
            KcpTuningProfile::VibeP2p,
            vibe_options,
        )
        .await
        else {
            return;
        };

        log::info!(
            "vibe_p2p controlled accepted transport=P2P/IPv6 mode=bidir upgrade_mode={upgrade_mode} fec={} fast_input={}",
            vibe_options.fec_enabled,
            vibe_options.fast_input_enabled
        );
        if upgrade_mode {
            if let Err(err) = super::upgrade::handle_controlled_hot_swap(stream, Some(kcp)).await {
                log::debug!("vibe_p2p controlled P2P/IPv6 hot-swap ended: {err}");
            }
            return;
        }
        if let Err(err) = crate::server::create_tcp_connection_with_kcp(
            server,
            stream,
            Some(kcp),
            peer_addr,
            true,
            ConnectionMeta::default(),
        )
        .await
        {
            log::debug!("vibe_p2p controlled P2P/IPv6 session ended: {err}");
        }
    });
}

#[cfg(not(target_os = "ios"))]
#[allow(clippy::too_many_arguments)]
fn spawn_controlled_udp_leg(
    label: &'static str,
    socket: Arc<UdpSocket>,
    secret: Vec<u8>,
    trace_id: String,
    server: ServerPtr,
    upnp_permit: Option<OwnedSemaphorePermit>,
    upgrade_mode: bool,
    vibe_options: KcpVibeOptions,
) {
    tokio::spawn(async move {
        let _upnp_permit = upnp_permit;
        let (_never_tx, never_rx) = watch::channel(false);
        let Ok((peer_addr, init_packet)) = accept_authenticated_udp_punch(
            socket.clone(),
            secret,
            trace_id,
            never_rx,
            STAGE1_CONTROLLED_TIMEOUT,
        )
        .await
        else {
            return;
        };

        let Ok((kcp, stream)) = KcpStream::accept_with_vibe_options(
            socket,
            KCP_HANDSHAKE_TIMEOUT,
            init_packet,
            KcpTuningProfile::VibeP2p,
            vibe_options,
        )
        .await
        else {
            return;
        };

        log::info!(
            "vibe_p2p controlled accepted transport={label} upgrade_mode={upgrade_mode} fec={} fast_input={}",
            vibe_options.fec_enabled,
            vibe_options.fast_input_enabled
        );
        if upgrade_mode {
            if let Err(err) = super::upgrade::handle_controlled_hot_swap(stream, Some(kcp)).await {
                log::debug!("vibe_p2p controlled {label} hot-swap ended: {err}");
            }
            return;
        }
        // `kcp` and `_upnp_permit` stay alive for the full lifetime of `create_tcp_connection_with_kcp`.
        if let Err(err) = crate::server::create_tcp_connection_with_kcp(
            server,
            stream,
            Some(kcp),
            peer_addr,
            true,
            ConnectionMeta::default(),
        )
        .await
        {
            log::debug!("vibe_p2p controlled {label} session ended: {err}");
        }
    });
}

/// RAII guard that deterministically aborts a spawned background task on drop so outer
/// `select!` cancellation or early `?` returns never detach tasks holding `SignalSession`.
pub(crate) struct AbortOnDrop(pub(crate) tokio::task::JoinHandle<()>);

impl Drop for AbortOnDrop {
    fn drop(&mut self) {
        self.0.abort();
    }
}

pub struct VibeP2pResult {
    pub stream: Stream,
    pub kcp: Option<KcpStream>,
    pub stream_type: &'static str,
    pub signed_id_pk: Vec<u8>,
    pub remote_tailscale_ips: Vec<IpAddr>,
    pub remote_tailscale_port: Option<u16>,
}

pub(crate) struct Stage2Transport {
    pub stream: Stream,
    pub kcp: Option<KcpStream>,
    pub stream_type: &'static str,
}

struct P2pTransportWinner {
    stream: Stream,
    kcp: Option<KcpStream>,
    stream_type: &'static str,
}

struct RaceL0ToL3Output {
    winner: P2pTransportWinner,
    remote_tailscale_ips: Vec<IpAddr>,
    remote_tailscale_port: Option<u16>,
}

async fn wait_for_signed_id_pk(
    pk_rx: &mut watch::Receiver<Option<Vec<u8>>>,
    rs_pk_configured: bool,
) -> ResultType<Vec<u8>> {
    if let Some(pk) = pk_rx.borrow().clone() {
        if !pk.is_empty() {
            return Ok(pk);
        }
    }
    let deadline = time::Instant::now() + PK_WAIT_TIMEOUT;
    loop {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            break;
        }
        match time::timeout(rem, pk_rx.changed()).await {
            Ok(Ok(())) => {
                if let Some(pk) = pk_rx.borrow().clone() {
                    if !pk.is_empty() {
                        return Ok(pk);
                    }
                }
            }
            Ok(Err(_)) => {
                // Sender dropped (hbbs leg finished without providing pk).
                break;
            }
            Err(_) => break,
        }
    }
    if rs_pk_configured {
        bail!("signed_id_pk unavailable from hbbs; refusing unauthenticated P2P");
    }
    Ok(Vec::new())
}

async fn race_udp_candidates(
    candidates: Vec<SocketAddr>,
    secret: Vec<u8>,
    trace_id: String,
    stream_type: &'static str,
    vibe_options: KcpVibeOptions,
) -> ResultType<P2pTransportWinner> {
    if candidates.is_empty() {
        bail!("no candidates for {stream_type}");
    }
    let mut futs: Vec<BoxFuture<'_, ResultType<P2pTransportWinner>>> = Vec::new();
    for target in candidates.into_iter().take(MAX_UDP_CANDIDATES_PER_LAYER) {
        let sec = secret.clone();
        let tid = trace_id.clone();
        futs.push(
            async move {
                let sock =
                    dial_authenticated_udp_punch(target, &sec, &tid, STAGE1_UDP_PUNCH_TIMEOUT)
                        .await?;
                let (kcp, stream) = KcpStream::connect_with_vibe_options(
                    sock,
                    KCP_HANDSHAKE_TIMEOUT,
                    KcpTuningProfile::VibeP2p,
                    vibe_options,
                )
                .await?;
                Ok(P2pTransportWinner {
                    stream,
                    kcp: Some(kcp),
                    stream_type,
                })
            }
            .boxed(),
        );
    }
    let (winner, _rest) = select_ok(futs).await?;
    Ok(winner)
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct L0Candidates {
    pub tb_addrs: Vec<SocketAddr>,
    pub lan_addrs: Vec<SocketAddr>,
    pub overlay_addrs: Vec<SocketAddr>,
}

pub(crate) fn split_l0_candidates(raw_candidates: &[String], allow_tb: bool) -> L0Candidates {
    let mut out = L0Candidates::default();
    for raw in raw_candidates {
        let Ok(addr) = raw.parse::<SocketAddr>() else {
            continue;
        };
        if addr.port() == 0 {
            continue;
        }
        if let IpAddr::V4(v4) = addr.ip() {
            if allow_tb && super::nat_probe::is_thunderbolt_link_local_ipv4(v4) {
                out.tb_addrs.push(addr);
            } else {
                match super::nat_probe::is_usable_lan_or_vpn_ipv4(v4) {
                    Some(1) => out.lan_addrs.push(addr),
                    Some(2) => out.overlay_addrs.push(addr),
                    _ => {}
                }
            }
        }
    }
    out
}

#[cfg(test)]
pub(crate) fn split_l0_tb_and_lan_candidates(
    raw_candidates: &[String],
    allow_tb: bool,
) -> (Vec<SocketAddr>, Vec<SocketAddr>) {
    let split = split_l0_candidates(raw_candidates, allow_tb);
    (split.tb_addrs, split.lan_addrs)
}

#[allow(clippy::too_many_arguments)]
async fn race_l0_to_l3_inner(
    peer_id: &str,
    ws_url: &str,
    access_token: &str,
    my_device_id: &str,
    nat_cache: &NatProfileCache,
    upgrade_mode: bool,
    webrtc_timeout_ms: u64,
    record_diag: bool,
    allow_fast_input: bool,
) -> ResultType<RaceL0ToL3Output> {
    let stage_label = if upgrade_mode { "stage2" } else { "stage1" };
    // Non-default companion sessions (file transfer, terminal, port forward) pass `record_diag =
    // false` so empty `diag_peer` makes every `diag::*` call a guaranteed no-op without touching
    // the active desktop session's diagnostics.
    let diag_peer_id: &str = if record_diag { peer_id } else { "" };
    let signal_started = Instant::now();
    let trace_id = Uuid::new_v4().to_string();
    let mut punch_secret = [0u8; PUNCH_SECRET_LEN];
    rand::thread_rng().fill_bytes(&mut punch_secret);
    let punch_secret_b64 = BASE64_STANDARD.encode(punch_secret);

    let local_profile = nat_cache.snapshot_stale_ok().unwrap_or_default();

    // Concurrently prepare WebRTC offerer, WSS signaling session, AND single-socket L1 IPv6 STUN
    // reflexive discovery so IPv6 STUN never adds serial TTFF latency.
    let prepare_ctrl_l1_fut = async {
        let should_try_v6 =
            local_profile.has_any_ipv6() || local_profile.udp_nat == UdpNatType::Unknown;
        if !should_try_v6 {
            return (None, Vec::new(), false);
        }
        let Ok(sock) = UdpSocket::bind("[::]:0").await else {
            return (None, Vec::new(), false);
        };
        let local_port = sock.local_addr().map(|a| a.port()).unwrap_or(0);
        if local_port == 0 {
            return (None, Vec::new(), false);
        }
        let sock = Arc::new(sock);
        let reflexive = probe_socket_external_ipv6_addrs(&sock).await;
        let stun_ok = !reflexive.is_empty();
        let cands = build_l1_ipv6_candidates(
            &reflexive,
            &local_profile.ipv6_addrs,
            local_port,
            MAX_UDP_CANDIDATES_PER_LAYER,
        );
        if cands.is_empty() {
            return (None, Vec::new(), false);
        }
        (Some(sock), cands, stun_ok)
    };

    let (webrtc_res, session_res, (ctrl_l1_sock, ctrl_ipv6_candidates, ctrl_v6_stun_ok)) = tokio::join!(
        WebRTCStream::new("", false, CONNECT_TIMEOUT),
        SignalSession::connect(ws_url, access_token, my_device_id),
        prepare_ctrl_l1_fut,
    );
    // Wrap WebRTC in RAII guard BEFORE inspecting `session_res` so a signaling failure never leaks it.
    let webrtc = webrtc_res?;
    let offer_sdp = webrtc.local_endpoint().to_owned();
    let session_key = webrtc.session_key().to_owned();
    let local_ice_rx = webrtc.take_local_ice_rx();
    let webrtc_guard = WebRtcGuard::new(webrtc);

    let mut session = match session_res {
        Ok(s) => s,
        Err(err) => {
            super::diag::record_attempt(
                diag_peer_id,
                stage_label,
                "L3",
                "failed",
                signal_started.elapsed().as_millis() as u64,
                "signal_offline",
            );
            return Err(err);
        }
    };
    let out_tx = session.sender();

    let mut offer_nat_profile =
        build_nat_profile_payload_with_options(&local_profile, &[], None, allow_fast_input);
    if !ctrl_ipv6_candidates.is_empty() {
        offer_nat_profile.ipv6_ready = true;
    }
    if ctrl_v6_stun_ok {
        offer_nat_profile.ipv6_udp_reachable = true;
    }
    let offer_payload = OfferPayload {
        webrtc_sdp_offer: offer_sdp,
        session_key: session_key.clone(),
        punch_secret_b64,
        nat_profile: offer_nat_profile,
        upgrade_mode,
        ipv6_candidates: ctrl_ipv6_candidates,
    };
    let offer_env = SignalEnvelope::new(
        "offer",
        trace_id.clone(),
        my_device_id,
        peer_id,
        serde_json::to_value(offer_payload)?,
    );
    if let Err(err) = session.send(offer_env).await {
        super::diag::record_attempt(
            diag_peer_id,
            stage_label,
            "L3",
            "failed",
            signal_started.elapsed().as_millis() as u64,
            "signal_offline",
        );
        return Err(err);
    }

    // Forward controller's trickled ICE candidates while this attempt is alive.
    let ice_forward_task = local_ice_rx.map(|mut rx| {
        let tid = trace_id.clone();
        let from_id = my_device_id.to_owned();
        let to_id = peer_id.to_owned();
        let sk = session_key.clone();
        AbortOnDrop(tokio::spawn(async move {
            let mut sent = 0usize;
            while let Some(candidate) = rx.recv().await {
                if sent >= MAX_TRICKLE_ICE_PER_SESSION {
                    break;
                }
                sent += 1;
                let env = SignalEnvelope::new(
                    "ice",
                    tid.clone(),
                    from_id.clone(),
                    to_id.clone(),
                    serde_json::json!({
                        "session_key": sk,
                        "candidate": candidate,
                    }),
                );
                if out_tx.send(env).await.is_err() {
                    break;
                }
            }
        }))
    });

    // Wait for `answer` (or fail immediately on `reject`), buffering early remote `ice` messages.
    let mut pending_remote_ice: Vec<String> = Vec::new();
    let answer_deadline = time::Instant::now() + STAGE1_ANSWER_TIMEOUT;
    let answer: AnswerPayload = loop {
        let rem = answer_deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            super::diag::record_attempt(
                diag_peer_id,
                stage_label,
                "L3",
                "timeout",
                signal_started.elapsed().as_millis() as u64,
                "signal_timeout",
            );
            bail!("signal answer timeout");
        }
        let maybe_env = match time::timeout(rem, session.recv()).await {
            Ok(v) => v,
            Err(_) => {
                super::diag::record_attempt(
                    diag_peer_id,
                    stage_label,
                    "L3",
                    "timeout",
                    signal_started.elapsed().as_millis() as u64,
                    "signal_timeout",
                );
                bail!("signal answer timeout");
            }
        };
        let Some(env) = maybe_env else {
            super::diag::record_attempt(
                diag_peer_id,
                stage_label,
                "L3",
                "failed",
                signal_started.elapsed().as_millis() as u64,
                "signal_offline",
            );
            bail!("signal session closed before answer");
        };
        if env.trace_id != trace_id {
            continue;
        }
        match env.msg_type.as_str() {
            "reject" => {
                let reason = env
                    .payload
                    .get("reason")
                    .and_then(|v| v.as_str())
                    .unwrap_or("rejected");
                let reason_code = if reason.contains("offline") || reason.contains("not_connected") {
                    "signal_offline"
                } else {
                    "signal_rejected"
                };
                super::diag::record_attempt(
                    diag_peer_id,
                    stage_label,
                    "L3",
                    "failed",
                    signal_started.elapsed().as_millis() as u64,
                    reason_code,
                );
                bail!("signal rejected ({reason})");
            }
            "ice" => {
                if let Ok(ice) = serde_json::from_value::<IcePayload>(env.payload) {
                    if !ice.candidate.is_empty()
                        && pending_remote_ice.len() < MAX_TRICKLE_ICE_PER_SESSION
                    {
                        pending_remote_ice.push(ice.candidate);
                    }
                }
            }
            "answer" => {
                let parsed: AnswerPayload = serde_json::from_value(env.payload)
                    .map_err(|e| anyhow!("invalid answer payload: {e}"))?;
                break parsed;
            }
            _ => {}
        }
    };

    record_remote_nat_profile_from_payload(diag_peer_id, &answer.nat_profile);

    // Apply SDP answer and buffered ICE candidates to our guarded WebRTC offerer.
    let webrtc_ready = if let Some(webrtc) = webrtc_guard.stream() {
        if let Err(err) = webrtc.set_remote_endpoint(&answer.webrtc_sdp_answer).await {
            log::debug!("vibe_p2p set_remote_endpoint failed: {err}");
            false
        } else {
            for cand in pending_remote_ice.drain(..) {
                let _ = webrtc.add_remote_ice_candidate(&cand).await;
            }
            true
        }
    } else {
        false
    };

    // Continue forwarding incoming remote ICE candidates until this function returns or is dropped.
    let remote_ice_task = if webrtc_ready {
        webrtc_guard.stream().cloned().map(|webrtc_for_ice| {
            let tid = trace_id.clone();
            AbortOnDrop(tokio::spawn(async move {
                while let Some(env) = session.recv().await {
                    if env.trace_id == tid && env.msg_type == "ice" {
                        if let Ok(ice) = serde_json::from_value::<IcePayload>(env.payload) {
                            if !ice.candidate.is_empty() {
                                let _ = webrtc_for_ice.add_remote_ice_candidate(&ice.candidate).await;
                            }
                        }
                    }
                }
            }))
        })
    } else {
        None
    };

    // Assemble concurrent Stage 1 racing futures (L0, L1, L2, L3)
    let vibe_options = negotiate_stage1_controller_vibe_options_with_local_video_udp(
        &answer.nat_profile.capabilities,
        allow_fast_input,
        is_vibe_video_udp_enabled(),
    );
    let mut race_futs: Vec<BoxFuture<'_, ResultType<P2pTransportWinner>>> = Vec::new();
    let secret_vec = punch_secret.to_vec();

    // L0 Thunderbolt Bridge (`bridge0` 169.254/16), physical RFC 1918 LAN, and adjudicated
    // Tailscale overlay (`100.64.0.0/10` — strictly isolated from blind L0-LAN so DERP never
    // hijacks native L1-L5 racing).
    let l0 = split_l0_candidates(&answer.lan_candidates, true);
    let raw_tb_addrs = l0.tb_addrs;
    let lan_addrs = l0.lan_addrs;
    let overlay_addrs = l0.overlay_addrs;
    let tb_addrs = if !raw_tb_addrs.is_empty() && super::nat_probe::prefer_tb_bridge_enabled() {
        let local_has_tb =
            super::nat_probe::has_active_thunderbolt_bridge_ipv4(&local_profile.lan_ipv4s)
                || tokio::task::spawn_blocking(
                    super::nat_probe::has_local_active_thunderbolt_bridge,
                )
                .await
                .unwrap_or(false);
        if local_has_tb {
            raw_tb_addrs
        } else {
            Vec::new()
        }
    } else {
        Vec::new()
    };
    let has_tb_candidates = !tb_addrs.is_empty();
    let has_lan_candidates = !lan_addrs.is_empty() || has_tb_candidates;
    let ts_config = super::tailscale::load_config();
    let has_overlay_race = !overlay_addrs.is_empty()
        && ts_config.policy_enum() != super::tailscale::VibeTailscalePolicy::Off;
    if has_tb_candidates {
        let diag_peer = diag_peer_id.to_owned();
        let secret_tb = secret_vec.clone();
        let tid_tb = trace_id.clone();
        race_futs.push(
            async move {
                let t0 = Instant::now();
                let res =
                    race_udp_candidates(tb_addrs, secret_tb, tid_tb, "P2P/TB", vibe_options).await;
                let elapsed = t0.elapsed().as_millis() as u64;
                match &res {
                    Ok(_) => super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L0",
                        "succeeded",
                        elapsed,
                        "ok",
                    ),
                    Err(_) => super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L0",
                        "timeout",
                        elapsed,
                        "tb_punch_timeout",
                    ),
                }
                res
            }
            .boxed(),
        );
    }
    if !lan_addrs.is_empty() {
        let diag_peer = diag_peer_id.to_owned();
        let secret_lan = secret_vec.clone();
        let tid_lan = trace_id.clone();
        race_futs.push(
            async move {
                // Give Thunderbolt Bridge (~0.3ms) a 25ms head start so it wins cleanly as
                // `P2P/TB` without Wi-Fi/Ethernet racing ahead, while still succeeding within
                // ~30ms if the cable is unplugged or unreachable.
                if has_tb_candidates {
                    time::sleep(Duration::from_millis(25)).await;
                }
                let t0 = Instant::now();
                let res =
                    race_udp_candidates(lan_addrs, secret_lan, tid_lan, "P2P/LAN", vibe_options)
                        .await;
                let elapsed = t0.elapsed().as_millis() as u64;
                match &res {
                    Ok(_) => super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L0",
                        "succeeded",
                        elapsed,
                        "ok",
                    ),
                    Err(_) => super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L0",
                        "timeout",
                        elapsed,
                        "punch_timeout",
                    ),
                }
                res
            }
            .boxed(),
        );
    }
    if has_overlay_race {
        let diag_peer = diag_peer_id.to_owned();
        let secret_ts = secret_vec.clone();
        let tid_ts = trace_id.clone();
        race_futs.push(
            async move {
                if has_lan_candidates {
                    time::sleep(Duration::from_millis(40)).await;
                }
                let t0 = Instant::now();
                let snapshot = super::tailscale::global_tailscale_cache()
                    .get_or_probe()
                    .await;
                let mut adjudicated: Vec<(SocketAddr, &'static str)> = Vec::new();
                let mut wake_candidates: Vec<SocketAddr> = Vec::new();

                for addr in overlay_addrs.into_iter().take(MAX_UDP_CANDIDATES_PER_LAYER) {
                    let (peer_path, online) =
                        match super::tailscale::lookup_peer_by_ip(&snapshot, addr.ip()) {
                            Some(info) => {
                                (super::tailscale::classify_peer_info(info), info.online)
                            }
                            None => (super::tailscale::TailscalePeerPath::Unknown, false),
                        };
                    match super::tailscale::decide_l0_overlay_action(
                        &ts_config,
                        snapshot.detection_tier,
                        peer_path,
                        online,
                        None,
                    ) {
                        super::tailscale::L0OverlayDecision::Allow { stream_type } => {
                            adjudicated.push((addr, stream_type));
                        }
                        super::tailscale::L0OverlayDecision::WakeDiscoThenDecide => {
                            wake_candidates.push(addr);
                        }
                        super::tailscale::L0OverlayDecision::Deny => {}
                    }
                }

                if adjudicated.is_empty() && !wake_candidates.is_empty() {
                    let wake_deadline = time::Instant::now() + super::tailscale::DISCO_WAKE_BUDGET;
                    for addr in wake_candidates {
                        let rem = wake_deadline.saturating_duration_since(time::Instant::now());
                        if rem.is_zero() {
                            break;
                        }
                        let wake = super::tailscale::global_tailscale_cache()
                            .wake_peer_disco(addr.ip(), rem)
                            .await;
                        if let Some(stream_type) =
                            super::tailscale::decide_post_wake_l0_overlay(&ts_config, &wake)
                        {
                            adjudicated.push((addr, stream_type));
                            break;
                        }
                    }
                }

                if adjudicated.is_empty() {
                    super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L0",
                        "skipped",
                        t0.elapsed().as_millis() as u64,
                        "tailscale_overlay_denied",
                    );
                    bail!("tailscale overlay candidates denied by policy/path arbitration");
                }

                let mut dial_futs: Vec<BoxFuture<'_, ResultType<P2pTransportWinner>>> = Vec::new();
                for (target, stream_type) in adjudicated {
                    let sec = secret_ts.clone();
                    let tid = tid_ts.clone();
                    dial_futs.push(
                        async move {
                            let sock = dial_authenticated_udp_punch(
                                target,
                                &sec,
                                &tid,
                                STAGE1_UDP_PUNCH_TIMEOUT,
                            )
                            .await?;
                            let (kcp, stream) = KcpStream::connect_with_vibe_options(
                                sock,
                                KCP_HANDSHAKE_TIMEOUT,
                                KcpTuningProfile::VibeP2p,
                                vibe_options,
                            )
                            .await?;
                            Ok(P2pTransportWinner {
                                stream,
                                kcp: Some(kcp),
                                stream_type,
                            })
                        }
                        .boxed(),
                    );
                }
                let res = select_ok(dial_futs).await.map(|(winner, _)| winner);
                let elapsed = t0.elapsed().as_millis() as u64;
                match &res {
                    Ok(_) => super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L0",
                        "succeeded",
                        elapsed,
                        "ok",
                    ),
                    Err(_) => super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L0",
                        "timeout",
                        elapsed,
                        "tailscale_punch_timeout",
                    ),
                }
                res
            }
            .boxed(),
        );
    }
    if !has_lan_candidates && !has_overlay_race {
        super::diag::record_attempt(diag_peer_id, stage_label, "L0", "skipped", 0, "no_lan_match");
    }

    // L1 Public IPv6 (single-socket bidirectional simultaneous VRP1 punching with NPTv6 source
    // learning; tiny 60ms stagger when L0 LAN candidates exist so same-LAN wins cleanly)
    let v6_addrs = parse_public_ipv6_candidates(&answer.ipv6_candidates);
    let remote_supports_bidir_v6 = answer
        .nat_profile
        .capabilities
        .iter()
        .any(|c| c == CAP_BIDIR_IPV6_V1);
    if !v6_addrs.is_empty() {
        let secret_v6 = secret_vec.clone();
        let tid_v6 = trace_id.clone();
        let diag_peer = diag_peer_id.to_owned();
        let l1_sock_opt = ctrl_l1_sock;
        race_futs.push(
            async move {
                if has_lan_candidates {
                    time::sleep(Duration::from_millis(60)).await;
                }
                let t0 = Instant::now();
                let res = async {
                    let (sock, bidir) = match l1_sock_opt {
                        Some(sock) => (sock, remote_supports_bidir_v6),
                        None => (Arc::new(UdpSocket::bind("[::]:0").await?), false),
                    };
                    let (_never_tx, never_rx) = watch::channel(false);
                    let (connected_sock, _peer_addr, _init_pkt) = execute_bidir_ipv6_punch(
                        sock,
                        v6_addrs,
                        &secret_v6,
                        &tid_v6,
                        bidir,
                        never_rx,
                        STAGE1_UDP_PUNCH_TIMEOUT,
                    )
                    .await?;
                    let (kcp, stream) = KcpStream::connect_with_vibe_options(
                        connected_sock,
                        KCP_HANDSHAKE_TIMEOUT,
                        KcpTuningProfile::VibeP2p,
                        vibe_options,
                    )
                    .await?;
                    Ok(P2pTransportWinner {
                        stream,
                        kcp: Some(kcp),
                        stream_type: "P2P/IPv6",
                    })
                }
                .await;
                let elapsed = t0.elapsed().as_millis() as u64;
                match &res {
                    Ok(_) => super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L1",
                        "succeeded",
                        elapsed,
                        "ok",
                    ),
                    Err(_) => super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L1",
                        "timeout",
                        elapsed,
                        "punch_timeout",
                    ),
                }
                res
            }
            .boxed(),
        );
    } else {
        drop(ctrl_l1_sock);
        super::diag::record_attempt(
            diag_peer_id,
            stage_label,
            "L1",
            "skipped",
            0,
            "ipv6_not_ready",
        );
    }

    // L2 UPnP / PCP / NAT-PMP (supports NAT64 /96 transparent dialing from IPv6-only cellular;
    // tiny 60ms stagger when L0 LAN candidates exist)
    if let Some(upnp_addr) = answer
        .upnp_candidate
        .as_deref()
        .and_then(|s| s.parse::<SocketAddr>().ok())
        .filter(|a| match a.ip() {
            IpAddr::V4(v4) => super::upnp::is_public_ipv4(v4),
            IpAddr::V6(_) => false,
        })
    {
        let dial_upnp_addr = maybe_synthesize_nat64_target(local_profile.nat64_prefix, upnp_addr);
        let tid_upnp = trace_id.clone();
        let diag_peer = diag_peer_id.to_owned();
        race_futs.push(
            async move {
                if has_lan_candidates {
                    time::sleep(Duration::from_millis(60)).await;
                }
                let t0 = Instant::now();
                let res = race_udp_candidates(
                    vec![dial_upnp_addr],
                    secret_vec,
                    tid_upnp,
                    "P2P/UPnP",
                    vibe_options,
                )
                .await;
                let elapsed = t0.elapsed().as_millis() as u64;
                match &res {
                    Ok(_) => super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L2",
                        "succeeded",
                        elapsed,
                        "ok",
                    ),
                    Err(_) => super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L2",
                        "timeout",
                        elapsed,
                        "punch_timeout",
                    ),
                }
                res
            }
            .boxed(),
        );
    } else {
        super::diag::record_attempt(diag_peer_id, stage_label, "L2", "skipped", 0, "no_upnp");
    }

    // L3 WebRTC Direct ICE (strictly fail-closed on relayed/unknown candidate pair!)
    if webrtc_ready {
        let diag_peer = diag_peer_id.to_owned();
        race_futs.push(
            async move {
                let t0 = Instant::now();
                let guard = webrtc_guard;
                let mut stream = guard
                    .stream()
                    .cloned()
                    .ok_or_else(|| anyhow!("missing webrtc offerer"))?;
                if let Err(err) = stream.wait_connected(webrtc_timeout_ms).await {
                    super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L3",
                        "timeout",
                        t0.elapsed().as_millis() as u64,
                        "ice_timeout",
                    );
                    return Err(err);
                }
                if stream.is_relayed().await.unwrap_or(true) {
                    super::diag::record_attempt(
                        &diag_peer,
                        stage_label,
                        "L3",
                        "failed",
                        t0.elapsed().as_millis() as u64,
                        "ice_relayed_rejected",
                    );
                    bail!("WebRTC did not confirm direct ICE pair; rejecting in P2P leg");
                }
                let is_v6 = stream.is_remote_ipv6().await.unwrap_or(false);
                // Adopt ownership so WebRtcGuard does not close our winning stream on drop.
                let adopted = guard
                    .into_inner()
                    .ok_or_else(|| anyhow!("webrtc stream already taken"))?;
                let stream_type = if is_v6 { "P2P/IPv6" } else { "P2P/WebRTC" };
                super::diag::record_attempt(
                    &diag_peer,
                    stage_label,
                    "L3",
                    "succeeded",
                    t0.elapsed().as_millis() as u64,
                    "ok",
                );
                Ok(P2pTransportWinner {
                    stream: Stream::WebRTC(adopted),
                    kcp: None,
                    stream_type,
                })
            }
            .boxed(),
        );
    }

    if race_futs.is_empty() {
        drop(ice_forward_task);
        drop(remote_ice_task);
        bail!("no viable P2P candidates");
    }

    let remote_tailscale_ips: Vec<IpAddr> = answer
        .nat_profile
        .tailscale_ips
        .iter()
        .filter_map(|s| s.trim().parse::<IpAddr>().ok())
        .filter(|ip| super::tailscale::is_tailscale_ip(*ip))
        .collect();
    let remote_tailscale_port = answer.nat_profile.tailscale_port.filter(|&p| p >= 1024);

    let race_outcome = select_ok(race_futs).await;
    drop(ice_forward_task);
    drop(remote_ice_task);

    let (winner, _unfinished) = race_outcome?;
    Ok(RaceL0ToL3Output {
        winner,
        remote_tailscale_ips,
        remote_tailscale_port,
    })
}

/// Controlling-side Stage 1 P2P racing (`L0 LAN/VPN`, `L1 IPv6`, `L2 UPnP`, `L3 WebRTC Trickle ICE`).
#[allow(clippy::too_many_arguments)]
pub async fn race_l0_to_l3(
    peer_id: &str,
    key: &str,
    ws_url: &str,
    access_token: &str,
    my_device_id: &str,
    nat_cache: &NatProfileCache,
    mut pk_rx: watch::Receiver<Option<Vec<u8>>>,
    record_diag: bool,
    allow_fast_input: bool,
) -> ResultType<VibeP2pResult> {
    let started = Instant::now();
    let out = race_l0_to_l3_inner(
        peer_id,
        ws_url,
        access_token,
        my_device_id,
        nat_cache,
        false,
        STAGE1_WEBRTC_TIMEOUT_MS,
        record_diag,
        allow_fast_input,
    )
    .await?;
    let winner = out.winner;

    // Keep an RAII guard armed across `wait_for_signed_id_pk` so cancellation or error
    // always invokes `close_detached()` and never leaks the RTCPeerConnection in SESSIONS.
    let mut winner_webrtc_guard = match &winner.stream {
        Stream::WebRTC(ws) => Some(WebRtcGuard::new(ws.clone())),
        _ => None,
    };

    // Zero-trust gate: when rs_pk is configured, require hbbs-signed `signed_id_pk` so a
    // compromised signaling server can never MITM WebRTC DTLS fingerprints or KCP NaCl keys.
    let rs_pk_configured = crate::get_rs_pk(if key.is_empty() {
        config::RS_PUB_KEY
    } else {
        key
    })
    .is_some();

    let signed_id_pk = wait_for_signed_id_pk(&mut pk_rx, rs_pk_configured).await?;

    // Disarm guard only now that the winning stream is handed back to the caller.
    if let Some(guard) = winner_webrtc_guard.take() {
        let _ = guard.into_inner();
    }

    log::info!(
        "vibe_p2p Stage 1 won transport={} elapsed_ms={}",
        winner.stream_type,
        started.elapsed().as_millis()
    );
    Ok(VibeP2pResult {
        stream: winner.stream,
        kcp: winner.kcp,
        stream_type: winner.stream_type,
        signed_id_pk,
        remote_tailscale_ips: out.remote_tailscale_ips,
        remote_tailscale_port: out.remote_tailscale_port,
    })
}

/// Controlling-side Stage 2 `L0-L3` hot-swap race (`upgrade_mode = true`).
pub(crate) async fn race_l0_to_l3_upgrade(
    peer_id: &str,
    ws_url: &str,
    access_token: &str,
    my_device_id: &str,
    nat_cache: &NatProfileCache,
    timeout_dur: Duration,
) -> ResultType<Stage2Transport> {
    let timeout_ms = timeout_dur.as_millis().clamp(1000, 15_000) as u64;
    let out = time::timeout(
        timeout_dur,
        race_l0_to_l3_inner(
            peer_id,
            ws_url,
            access_token,
            my_device_id,
            nat_cache,
            true,
            timeout_ms,
            true,
            true,
        ),
    )
    .await
    .map_err(|_| anyhow!("Stage 2 L0-L3 race timeout"))??;
    let winner = out.winner;
    Ok(Stage2Transport {
        stream: winner.stream,
        kcp: winner.kcp,
        stream_type: winner.stream_type,
    })
}

async fn wait_for_punch_sync(
    session: &mut SignalSession,
    trace_id: &str,
) -> ResultType<PunchSyncPayload> {
    let deadline = time::Instant::now() + PUNCH_SYNC_TIMEOUT;
    loop {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            bail!("punch_sync timeout");
        }
        let maybe_env = time::timeout(rem, session.recv())
            .await
            .map_err(|_| anyhow!("punch_sync timeout"))?;
        let Some(env) = maybe_env else {
            bail!("signal closed before punch_sync");
        };
        if env.trace_id != trace_id {
            continue;
        }
        if env.msg_type == "reject" {
            bail!("punch_plan rejected by peer");
        }
        if env.msg_type == "punch_sync" {
            let sync: PunchSyncPayload = serde_json::from_value(env.payload)
                .map_err(|e| anyhow!("invalid punch_sync payload: {e}"))?;
            if !sync.ready {
                let reason = sync.reason.as_deref().unwrap_or("not_ready");
                bail!("peer declined punch_plan ({reason})");
            }
            return Ok(sync);
        }
    }
}

/// Controlling-side Stage 2 `L4` (Port Prediction) / `L5` (Birthday Attack) executor.
pub(crate) async fn run_symmetric_punch_upgrade(
    peer_id: &str,
    ws_url: &str,
    access_token: &str,
    my_device_id: &str,
    local_profile: &LocalNatProfile,
    strategy: SymmetricStrategy,
) -> ResultType<Stage2Transport> {
    let started = Instant::now();
    let layer = match strategy {
        SymmetricStrategy::Birthday { .. } => "L5",
        SymmetricStrategy::PortPrediction { .. }
        | SymmetricStrategy::BidirectionalPortPrediction { .. } => "L4",
    };
    let res = run_symmetric_punch_upgrade_inner(
        peer_id,
        ws_url,
        access_token,
        my_device_id,
        local_profile,
        strategy,
    )
    .await;
    let elapsed = started.elapsed().as_millis() as u64;
    match &res {
        Ok(_) => {
            super::diag::record_attempt(peer_id, "stage2", layer, "succeeded", elapsed, "ok");
        }
        Err(err) => {
            let msg = err.to_string();
            let (status, reason_code) = if msg.contains("punch_sync") {
                ("timeout", "signal_offline")
            } else if msg.contains("STUN probe") || msg.contains("egress IP") {
                ("failed", "stun_probe_failed")
            } else if msg.contains("signal") || msg.contains("WebSocket") {
                ("failed", "signal_offline")
            } else {
                ("timeout", "punch_timeout")
            };
            super::diag::record_attempt(peer_id, "stage2", layer, status, elapsed, reason_code);
        }
    }
    res
}

async fn run_symmetric_punch_upgrade_inner(
    peer_id: &str,
    ws_url: &str,
    access_token: &str,
    my_device_id: &str,
    local_profile: &LocalNatProfile,
    strategy: SymmetricStrategy,
) -> ResultType<Stage2Transport> {
    let started = Instant::now();
    let trace_id = Uuid::new_v4().to_string();
    let mut punch_secret = [0u8; PUNCH_SECRET_LEN];
    rand::thread_rng().fill_bytes(&mut punch_secret);
    let punch_secret_b64 = BASE64_STANDARD.encode(punch_secret);

    let mut session = SignalSession::connect(ws_url, access_token, my_device_id).await?;
    let nat64_prefix = local_profile.nat64_prefix;

    let (sock, peer_caps) = match strategy {
        SymmetricStrategy::Birthday { easy_is_local: true } => {
            let sock = bind_v4_or_nat64_socket(nat64_prefix).await?;
            let easy_ep = probe_socket_external_addr_with_nat64(&sock, nat64_prefix)
                .await
                .ok_or_else(|| anyhow!("L5 easy-side STUN probe failed"))?;
            let plan = PunchPlanPayload {
                strategy: "birthday".to_owned(),
                punch_secret_b64,
                controller_role: "easy".to_owned(),
                easy_endpoint: Some(easy_ep.to_string()),
                hard_ips: Vec::new(),
                predicted_port: None,
                stride: None,
                upgrade_mode: true,
                start_after_ms: 40,
                capabilities: vibe_p2p_capabilities(),
            };
            session
                .send(SignalEnvelope::new(
                    "punch_plan",
                    trace_id.clone(),
                    my_device_id,
                    peer_id,
                    serde_json::to_value(plan)?,
                ))
                .await?;
            let sync = wait_for_punch_sync(&mut session, &trace_id).await?;
            let hard_ips: Vec<Ipv4Addr> = sync
                .hard_ips
                .iter()
                .filter_map(|s| s.parse::<Ipv4Addr>().ok())
                .filter(|ip| is_usable_public_stun_ipv4(*ip))
                .take(MAX_BIRTHDAY_HARD_IPS)
                .collect();
            if hard_ips.is_empty() {
                bail!("peer punch_sync returned no usable hard_ips");
            }
            if sync.start_after_ms > 0 {
                time::sleep(Duration::from_millis(sync.start_after_ms.min(500))).await;
            }
            let rounds =
                synthesize_target_rounds(build_birthday_target_rounds(&hard_ips), nat64_prefix);
            let (connected, _, _) = execute_symmetric_easy_side(
                sock,
                rounds,
                &punch_secret,
                &trace_id,
                BIRTHDAY_EASY_ROUND_PACE_DURATION,
                L4_L5_TOTAL_TIMEOUT,
            )
            .await?;
            (connected, sync.capabilities)
        }
        SymmetricStrategy::Birthday {
            easy_is_local: false,
        } => {
            let mut pool =
                bind_hard_side_pool_for_nat64(nat64_prefix, BIRTHDAY_HARD_SOCKETS).await?;
            let hard_ips = collect_hard_side_egress_ips(&pool, local_profile).await;
            if hard_ips.is_empty() {
                bail!("L5 hard-side could not determine public egress IP");
            }
            log::info!(
                "vibe_p2p L5 birthday starting role=hard sockets={} egress_ips={} nat64={}",
                pool.len(),
                hard_ips.len(),
                nat64_prefix.is_some()
            );
            let plan = PunchPlanPayload {
                strategy: "birthday".to_owned(),
                punch_secret_b64,
                controller_role: "hard".to_owned(),
                easy_endpoint: None,
                hard_ips: hard_ips.iter().map(|ip| ip.to_string()).collect(),
                predicted_port: None,
                stride: None,
                upgrade_mode: true,
                start_after_ms: 40,
                capabilities: vibe_p2p_capabilities(),
            };
            session
                .send(SignalEnvelope::new(
                    "punch_plan",
                    trace_id.clone(),
                    my_device_id,
                    peer_id,
                    serde_json::to_value(plan)?,
                ))
                .await?;
            let sync = wait_for_punch_sync(&mut session, &trace_id).await?;
            let easy_ep: SocketAddr = sync
                .easy_endpoint
                .as_deref()
                .and_then(|s| s.parse().ok())
                .filter(|a: &SocketAddr| match a.ip() {
                    IpAddr::V4(v4) => is_usable_public_stun_ipv4(v4) && a.port() > 0,
                    IpAddr::V6(_) => false,
                })
                .ok_or_else(|| anyhow!("peer punch_sync returned invalid easy_endpoint"))?;
            let (connected, _, _) = execute_symmetric_hard_side(
                &mut pool,
                maybe_synthesize_nat64_target(nat64_prefix, easy_ep),
                &punch_secret,
                &trace_id,
                BIRTHDAY_HARD_PACE_DURATION,
                L4_L5_TOTAL_TIMEOUT,
            )
            .await?;
            (connected, sync.capabilities)
        }
        SymmetricStrategy::PortPrediction {
            easy_is_local: true,
            stride,
        } => {
            let sock = bind_v4_or_nat64_socket(nat64_prefix).await?;
            let easy_ep = probe_socket_external_addr_with_nat64(&sock, nat64_prefix)
                .await
                .ok_or_else(|| anyhow!("L4 easy-side STUN probe failed"))?;
            let plan = PunchPlanPayload {
                strategy: "port_pred".to_owned(),
                punch_secret_b64,
                controller_role: "easy".to_owned(),
                easy_endpoint: Some(easy_ep.to_string()),
                hard_ips: Vec::new(),
                predicted_port: None,
                stride: Some(stride),
                upgrade_mode: true,
                start_after_ms: 30,
                capabilities: vibe_p2p_capabilities(),
            };
            session
                .send(SignalEnvelope::new(
                    "punch_plan",
                    trace_id.clone(),
                    my_device_id,
                    peer_id,
                    serde_json::to_value(plan)?,
                ))
                .await?;
            let sync = wait_for_punch_sync(&mut session, &trace_id).await?;
            let hard_ip = sync
                .hard_ips
                .iter()
                .find_map(|s| s.parse::<Ipv4Addr>().ok())
                .filter(|ip| is_usable_public_stun_ipv4(*ip))
                .ok_or_else(|| anyhow!("peer punch_sync missing hard_ip"))?;
            let predicted = sync
                .predicted_port
                .filter(|&p| p >= 1024)
                .ok_or_else(|| anyhow!("peer punch_sync missing predicted_port"))?;
            let window = generate_port_prediction_targets(hard_ip, predicted);
            let rounds = synthesize_target_rounds(
                vec![window.clone(), window.clone(), window],
                nat64_prefix,
            );
            let (connected, _, _) = execute_symmetric_easy_side(
                sock,
                rounds,
                &punch_secret,
                &trace_id,
                PORT_PRED_PACE_DURATION,
                L4_L5_TOTAL_TIMEOUT,
            )
            .await?;
            (connected, sync.capabilities)
        }
        SymmetricStrategy::PortPrediction {
            easy_is_local: false,
            stride,
        } => {
            let sock = bind_v4_or_nat64_socket(nat64_prefix).await?;
            let base_ep = probe_socket_external_addr_with_nat64(&sock, nat64_prefix)
                .await
                .ok_or_else(|| anyhow!("L4 seq-side STUN probe failed"))?;
            let predicted = (base_ep.port() as i32 + stride).clamp(1024, 65535) as u16;
            let plan = PunchPlanPayload {
                strategy: "port_pred".to_owned(),
                punch_secret_b64,
                controller_role: "hard".to_owned(),
                easy_endpoint: None,
                hard_ips: vec![base_ep.ip().to_string()],
                predicted_port: Some(predicted),
                stride: Some(stride),
                upgrade_mode: true,
                start_after_ms: 30,
                capabilities: vibe_p2p_capabilities(),
            };
            session
                .send(SignalEnvelope::new(
                    "punch_plan",
                    trace_id.clone(),
                    my_device_id,
                    peer_id,
                    serde_json::to_value(plan)?,
                ))
                .await?;
            let sync = wait_for_punch_sync(&mut session, &trace_id).await?;
            let easy_ep: SocketAddr = sync
                .easy_endpoint
                .as_deref()
                .and_then(|s| s.parse().ok())
                .filter(|a: &SocketAddr| match a.ip() {
                    IpAddr::V4(v4) => is_usable_public_stun_ipv4(v4) && a.port() > 0,
                    IpAddr::V6(_) => false,
                })
                .ok_or_else(|| anyhow!("peer punch_sync missing easy_endpoint"))?;
            let mut pool = SocketPoolGuard::new(vec![sock]);
            let (connected, _, _) = execute_symmetric_hard_side(
                &mut pool,
                maybe_synthesize_nat64_target(nat64_prefix, easy_ep),
                &punch_secret,
                &trace_id,
                PORT_PRED_PACE_DURATION,
                L4_L5_TOTAL_TIMEOUT,
            )
            .await?;
            (connected, sync.capabilities)
        }
        SymmetricStrategy::BidirectionalPortPrediction { local_stride, .. } => {
            let sock = bind_v4_or_nat64_socket(nat64_prefix).await?;
            let base_ep = probe_socket_external_addr_with_nat64(&sock, nat64_prefix)
                .await
                .ok_or_else(|| anyhow!("L4 bi-seq STUN probe failed"))?;
            let local_pred = (base_ep.port() as i32 + local_stride).clamp(1024, 65535) as u16;
            let plan = PunchPlanPayload {
                strategy: "bi_port_pred".to_owned(),
                punch_secret_b64,
                controller_role: "seq".to_owned(),
                easy_endpoint: None,
                hard_ips: vec![base_ep.ip().to_string()],
                predicted_port: Some(local_pred),
                stride: Some(local_stride),
                upgrade_mode: true,
                start_after_ms: 30,
                capabilities: vibe_p2p_capabilities(),
            };
            session
                .send(SignalEnvelope::new(
                    "punch_plan",
                    trace_id.clone(),
                    my_device_id,
                    peer_id,
                    serde_json::to_value(plan)?,
                ))
                .await?;
            let sync = wait_for_punch_sync(&mut session, &trace_id).await?;
            let remote_ip = sync
                .hard_ips
                .iter()
                .find_map(|s| s.parse::<Ipv4Addr>().ok())
                .filter(|ip| is_usable_public_stun_ipv4(*ip))
                .ok_or_else(|| anyhow!("peer punch_sync missing remote_ip"))?;
            let remote_pred = sync
                .predicted_port
                .filter(|&p| p >= 1024)
                .ok_or_else(|| anyhow!("peer punch_sync missing remote predicted_port"))?;
            let window = generate_port_prediction_targets(remote_ip, remote_pred);
            let rounds = synthesize_target_rounds(
                vec![window.clone(), window.clone(), window],
                nat64_prefix,
            );
            let (connected, _, _) = execute_symmetric_easy_side(
                sock,
                rounds,
                &punch_secret,
                &trace_id,
                PORT_PRED_PACE_DURATION,
                L4_L5_TOTAL_TIMEOUT,
            )
            .await?;
            (connected, sync.capabilities)
        }
    };

    let vibe_options = negotiate_kcp_vibe_options(&peer_caps);
    let (kcp, stream) = KcpStream::connect_with_vibe_options(
        sock,
        KCP_HANDSHAKE_TIMEOUT,
        KcpTuningProfile::VibeP2p,
        vibe_options,
    )
    .await?;
    log::info!(
        "vibe_p2p Stage 2 symmetric punch won transport=P2P/UDP strategy={:?} elapsed_ms={} fec={} fast_input={}",
        strategy,
        started.elapsed().as_millis(),
        vibe_options.fec_enabled,
        vibe_options.fast_input_enabled
    );
    Ok(Stage2Transport {
        stream,
        kcp: Some(kcp),
        stream_type: "P2P/UDP",
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hmac_sha256_rfc4231_test_vector_1_and_2() {
        // RFC 4231 Test Case 1: Key = 20 bytes of 0x0b, Data = "Hi There"
        let key1 = [0x0bu8; 20];
        let mac1 = hmac_sha256(&key1, b"Hi There");
        assert_eq!(
            hex::encode(mac1),
            "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"
        );

        // RFC 4231 Test Case 2: Key = "Jefe", Data = "what do ya want for nothing?"
        let mac2 = hmac_sha256(b"Jefe", b"what do ya want for nothing?");
        assert_eq!(
            hex::encode(mac2),
            "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
        );
    }

    #[test]
    fn punch_packet_encode_verify_and_forgery_rejection() {
        let secret = [0x42u8; 32];
        let nonce = [0x7au8; PUNCH_NONCE_LEN];
        let trace_id = "trace-abc-123";

        let syn = build_punch_packet(PUNCH_KIND_SYN, &nonce, &secret, trace_id);
        assert_eq!(syn.len(), PUNCH_PACKET_LEN);
        assert_eq!(
            verify_punch_packet(&syn, PUNCH_KIND_SYN, &secret, trace_id),
            Some(nonce)
        );
        // Wrong kind
        assert_eq!(
            verify_punch_packet(&syn, PUNCH_KIND_ACK, &secret, trace_id),
            None
        );
        // Wrong trace_id
        assert_eq!(
            verify_punch_packet(&syn, PUNCH_KIND_SYN, &secret, "other-trace"),
            None
        );
        // Wrong secret
        assert_eq!(
            verify_punch_packet(&syn, PUNCH_KIND_SYN, &[0x99u8; 32], trace_id),
            None
        );
        // Tampered tag byte
        let mut tampered = syn;
        tampered[35] ^= 0x01;
        assert_eq!(
            verify_punch_packet(&tampered, PUNCH_KIND_SYN, &secret, trace_id),
            None
        );
        // Tampered nonce byte
        let mut tampered_nonce = syn;
        tampered_nonce[10] ^= 0x80;
        assert_eq!(
            verify_punch_packet(&tampered_nonce, PUNCH_KIND_SYN, &secret, trace_id),
            None
        );
        // Truncated packet
        assert_eq!(
            verify_punch_packet(&syn[..35], PUNCH_KIND_SYN, &secret, trace_id),
            None
        );
    }

    #[tokio::test]
    async fn loopback_udp_authenticated_syn_ack_handshake() {
        let listener = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let listen_addr = listener.local_addr().unwrap();
        let secret = vec![0x55u8; 32];
        let trace_id = "loopback-trace-1".to_owned();
        let (_cancel_tx, cancel_rx) = watch::channel(false);

        // Send a forged garbage packet first to verify it is silently dropped.
        let attacker = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        attacker.send_to(b"forged-garbage-datagram", listen_addr).await.unwrap();

        let accept_task = tokio::spawn(accept_authenticated_udp_punch(
            listener.clone(),
            secret.clone(),
            trace_id.clone(),
            cancel_rx,
            Duration::from_secs(3),
        ));

        let client_sock = dial_authenticated_udp_punch(
            listen_addr,
            &secret,
            &trace_id,
            Duration::from_secs(3),
        )
        .await
        .unwrap();
        // Send a mock initial KCP payload (> 8 bytes, non-VRP1) so Phase 2 returns immediately.
        let fake_kcp = b"KCP_INIT_PAYLOAD_1234";
        client_sock.send(fake_kcp).await.unwrap();

        let (peer_addr, init_pkt) = accept_task.await.unwrap().unwrap();
        assert_eq!(peer_addr, client_sock.local_addr().unwrap());
        assert_eq!(init_pkt.as_deref(), Some(&fake_kcp[..]));
    }

    #[tokio::test]
    async fn abort_on_drop_cancels_spawned_signal_task_and_drops_owned_resource() {
        let (tx, mut rx) = mpsc::channel::<()>(1);
        let fut = async move {
            let _guard = AbortOnDrop(tokio::spawn(async move {
                let _held_session_token = tx;
                std::future::pending::<()>().await;
            }));
            std::future::pending::<()>().await;
        };
        // Simulate outer select! timeout cancelling race_l0_to_l3 mid-flight.
        let _ = time::timeout(Duration::from_millis(20), fut).await;
        // Spawned task must be aborted immediately so `_held_session_token` drops and closes rx.
        let recv_res = time::timeout(Duration::from_millis(200), rx.recv()).await;
        assert!(matches!(recv_res, Ok(None)));
    }

    #[cfg(not(target_os = "ios"))]
    #[tokio::test]
    async fn controlled_responder_buffers_zero_ms_early_ice_and_cleans_route_on_drop() {
        let server = crate::server::new_for_test();
        let responder = Arc::new(ControlledResponder::new(server));

        // Synchronously register route before handle_offer starts (exact contract of offer branch).
        let (mut rx, guard) = responder
            .register_ice_route("trace-early-ice")
            .expect("first registration must succeed");

        // Duplicate offer with the same trace_id must be rejected without clobbering active route.
        assert!(responder.register_ice_route("trace-early-ice").is_none());

        // Deliver two early Trickle ICE candidates 0ms later (before handle_offer has even polled).
        let (out_tx, _out_rx) = mpsc::channel(8);
        for cand in ["candidate:host-1", "candidate:srflx-2"] {
            let ice_env = SignalEnvelope::new(
                "ice",
                "trace-early-ice",
                "111222333",
                "222333444",
                serde_json::json!({
                    "session_key": "fp-1",
                    "candidate": cand,
                }),
            );
            responder
                .handle_incoming_signal(ice_env, out_tx.clone())
                .await;
        }

        assert_eq!(rx.recv().await.as_deref(), Some("candidate:host-1"));
        assert_eq!(rx.recv().await.as_deref(), Some("candidate:srflx-2"));

        // Dropping IceRouteGuard deterministically cleans up the route for reuse.
        drop(guard);
        assert!(responder.register_ice_route("trace-early-ice").is_some());
    }

    #[test]
    fn select_symmetric_strategy_matrix_and_cooldown() {
        assert_eq!(
            select_symmetric_strategy(UdpNatType::Eim, UdpNatType::EdmSeq { stride: 2 }),
            Some(SymmetricStrategy::PortPrediction {
                easy_is_local: true,
                stride: 2,
            })
        );
        assert_eq!(
            select_symmetric_strategy(UdpNatType::EdmSeq { stride: -1 }, UdpNatType::Eim),
            Some(SymmetricStrategy::PortPrediction {
                easy_is_local: false,
                stride: -1,
            })
        );
        assert_eq!(
            select_symmetric_strategy(
                UdpNatType::EdmSeq { stride: 1 },
                UdpNatType::EdmSeq { stride: 2 }
            ),
            Some(SymmetricStrategy::BidirectionalPortPrediction {
                local_stride: 1,
                remote_stride: 2,
            })
        );
        assert_eq!(
            select_symmetric_strategy(UdpNatType::Eim, UdpNatType::EdmRand),
            Some(SymmetricStrategy::Birthday {
                easy_is_local: true,
            })
        );
        assert_eq!(
            select_symmetric_strategy(UdpNatType::EdmRand, UdpNatType::Eim),
            Some(SymmetricStrategy::Birthday {
                easy_is_local: false,
            })
        );
        // Zero packet storm on physically unreachable or non-symmetric pairs
        assert_eq!(
            select_symmetric_strategy(UdpNatType::EdmRand, UdpNatType::EdmRand),
            None
        );
        assert_eq!(
            select_symmetric_strategy(UdpNatType::UdpBlocked, UdpNatType::Eim),
            None
        );
        assert_eq!(
            select_symmetric_strategy(UdpNatType::Eim, UdpNatType::UdpBlocked),
            None
        );
        assert_eq!(
            select_symmetric_strategy(UdpNatType::Eim, UdpNatType::Unknown),
            None
        );
        assert_eq!(
            select_symmetric_strategy(UdpNatType::Eim, UdpNatType::Eim),
            None
        );

        // 60s per-peer cooldown enforcement
        let cd = BirthdayCooldown::with_duration(Duration::from_secs(60));
        assert!(cd.try_acquire("peer-A"));
        assert!(!cd.try_acquire("peer-A"));
        assert!(cd.remaining("peer-A").is_some());
        assert!(cd.try_acquire("peer-B"));
        assert!(!cd.try_acquire(""));
    }

    #[test]
    fn confirm_packet_hmac_forgery_rejected() {
        let secret = [0x33u8; 32];
        let nonce = [0x11u8; PUNCH_NONCE_LEN];
        let tid = "confirm-trace";
        let conf = build_punch_packet(PUNCH_KIND_CONFIRM, &nonce, &secret, tid);
        assert_eq!(
            verify_punch_packet(&conf, PUNCH_KIND_CONFIRM, &secret, tid),
            Some(nonce)
        );
        assert_eq!(
            verify_punch_packet(&conf, PUNCH_KIND_ACK, &secret, tid),
            None
        );
        let mut forged = conf;
        forged[22] ^= 0xff;
        assert_eq!(
            verify_punch_packet(&forged, PUNCH_KIND_CONFIRM, &secret, tid),
            None
        );
    }

    /// Mock Cone NAT (EIM + APDF) over the full unprivileged port space (1024..=65535).
    struct MockConeNat {
        ext_ip: Ipv4Addr,
        ext_port: u16,
        pinholes: HashSet<SocketAddr>,
    }

    impl MockConeNat {
        fn new(ext_ip: Ipv4Addr, ext_port: u16) -> Self {
            Self {
                ext_ip,
                ext_port,
                pinholes: HashSet::new(),
            }
        }

        fn ext_endpoint(&self) -> SocketAddr {
            SocketAddr::new(IpAddr::V4(self.ext_ip), self.ext_port)
        }

        fn send_outbound(&mut self, dst: SocketAddr) -> SocketAddr {
            self.pinholes.insert(dst);
            self.ext_endpoint()
        }

        fn allow_inbound(&self, src: SocketAddr, dst: SocketAddr) -> bool {
            dst == self.ext_endpoint() && self.pinholes.contains(&src)
        }
    }

    /// Mock Sequential Symmetric NAT (EDM_SEQ + APDF) over full R = 64,511 space.
    struct MockSymSeqNat {
        ext_ip: Ipv4Addr,
        stride: i32,
        next_port: i32,
        mappings: HashMap<(usize, SocketAddr), u16>,
    }

    impl MockSymSeqNat {
        fn new(ext_ip: Ipv4Addr, base_port: u16, stride: i32) -> Self {
            Self {
                ext_ip,
                stride,
                next_port: base_port as i32,
                mappings: HashMap::new(),
            }
        }

        fn probe_stun(&mut self) -> SocketAddr {
            let p = self.next_port.clamp(1024, 65535) as u16;
            self.next_port += self.stride;
            SocketAddr::new(IpAddr::V4(self.ext_ip), p)
        }

        fn simulate_background_traffic(&mut self, delta_flows: i32) {
            self.next_port = (self.next_port + delta_flows * self.stride).clamp(1024, 65535);
        }

        fn send_outbound(&mut self, local_sock_idx: usize, dst: SocketAddr) -> SocketAddr {
            let port = *self
                .mappings
                .entry((local_sock_idx, dst))
                .or_insert_with(|| {
                    let p = self.next_port.clamp(1024, 65535) as u16;
                    self.next_port += self.stride;
                    p
                });
            SocketAddr::new(IpAddr::V4(self.ext_ip), port)
        }

        fn allow_inbound(&self, src: SocketAddr, dst: SocketAddr) -> Option<usize> {
            if dst.ip() != IpAddr::V4(self.ext_ip) {
                return None;
            }
            self.mappings
                .iter()
                .find(|(&(_, mapped_dst), &ext_port)| mapped_dst == src && ext_port == dst.port())
                .map(|(&(idx, _), _)| idx)
        }
    }

    /// Mock Random Symmetric NAT (EDM_RAND + APDF) over full R = 64,511 (1024..=65535) space.
    struct MockSymRandNat {
        ext_ip: Ipv4Addr,
        used_ports: HashSet<u16>,
        mappings: HashMap<(usize, SocketAddr), u16>,
    }

    impl MockSymRandNat {
        fn new(ext_ip: Ipv4Addr) -> Self {
            Self {
                ext_ip,
                used_ports: HashSet::new(),
                mappings: HashMap::new(),
            }
        }

        fn send_outbound(
            &mut self,
            local_sock_idx: usize,
            dst: SocketAddr,
            rng: &mut impl Rng,
        ) -> SocketAddr {
            let port = *self
                .mappings
                .entry((local_sock_idx, dst))
                .or_insert_with(|| loop {
                    let p = rng.gen_range(1024u16..=65535u16);
                    if self.used_ports.insert(p) {
                        break p;
                    }
                });
            SocketAddr::new(IpAddr::V4(self.ext_ip), port)
        }

        fn allow_inbound(&self, src: SocketAddr, dst: SocketAddr) -> Option<usize> {
            if dst.ip() != IpAddr::V4(self.ext_ip) {
                return None;
            }
            self.mappings
                .iter()
                .find(|(&(_, mapped_dst), &ext_port)| mapped_dst == src && ext_port == dst.port())
                .map(|(&(idx, _), _)| idx)
        }
    }

    #[test]
    fn mock_double_nat_eim_vs_edm_seq_port_prediction_succeeds_ge_90_pct() {
        let mut rng = rand::thread_rng();
        let trials = 100usize;
        let mut successes = 0usize;

        for _ in 0..trials {
            let stride = if rng.gen_bool(0.5) { 1 } else { 2 };
            let base = rng.gen_range(10_000u16..55_000u16);
            let mut easy_nat = MockConeNat::new(Ipv4Addr::new(198, 51, 100, 10), 40_000);
            let mut seq_nat = MockSymSeqNat::new(Ipv4Addr::new(203, 0, 113, 20), base, stride);

            let stun_obs = seq_nat.probe_stun();
            let s_pred = (stun_obs.port() as i32 + stride).clamp(1024, 65535) as u16;
            // Realistic NAT background churn (0..=4 concurrent flows before punch fires)
            seq_nat.simulate_background_traffic(rng.gen_range(0..=4));

            // Sequential side opens pinhole toward Easy endpoint
            let seq_ext = seq_nat.send_outbound(0, easy_nat.ext_endpoint());
            // Easy side sprays 33-port window [S_pred - 16 ..= S_pred + 16]
            let targets = generate_port_prediction_targets(Ipv4Addr::new(203, 0, 113, 20), s_pred);
            assert_eq!(targets.len(), 33);
            let mut hit = false;
            for dst in targets {
                let easy_src = easy_nat.send_outbound(dst);
                if seq_nat.allow_inbound(easy_src, dst).is_some()
                    && easy_nat.allow_inbound(seq_ext, easy_nat.ext_endpoint())
                {
                    hit = true;
                    break;
                }
            }
            if hit {
                successes += 1;
            }
        }
        assert!(
            successes >= 90,
            "EIM <-> EDM_SEQ port prediction success rate too low: {successes}/{trials}"
        );
    }

    #[test]
    fn mock_double_nat_eim_vs_edm_rand_birthday_succeeds_ge_95_pct_over_full_port_space() {
        let mut rng = rand::thread_rng();
        let trials = 120usize;
        let mut successes = 0usize;
        let hard_ip = Ipv4Addr::new(203, 0, 113, 42);
        let easy_ip = Ipv4Addr::new(198, 51, 100, 7);

        for _ in 0..trials {
            let mut easy_nat = MockConeNat::new(easy_ip, 45_000);
            let mut hard_nat = MockSymRandNat::new(hard_ip);

            // Hard side opens N = 256 sockets and sends SYN to Easy endpoint -> 256 random ports in R=64511
            let mut hard_ext_addrs = Vec::with_capacity(BIRTHDAY_HARD_SOCKETS);
            for idx in 0..BIRTHDAY_HARD_SOCKETS {
                hard_ext_addrs.push(hard_nat.send_outbound(idx, easy_nat.ext_endpoint(), &mut rng));
            }

            // Easy side sprays M = 1024 distinct pseudo-random ports (2 rounds x 512)
            let rounds = build_birthday_target_rounds(&[hard_ip]);
            assert_eq!(rounds.len(), 2);
            assert_eq!(rounds[0].len(), 512);
            assert_eq!(rounds[1].len(), 512);

            let mut hit = false;
            'rounds: for round in rounds {
                for dst in round {
                    let easy_src = easy_nat.send_outbound(dst);
                    if let Some(win_idx) = hard_nat.allow_inbound(easy_src, dst) {
                        if easy_nat.allow_inbound(hard_ext_addrs[win_idx], easy_nat.ext_endpoint())
                        {
                            hit = true;
                            break 'rounds;
                        }
                    }
                }
            }
            if hit {
                successes += 1;
            }
        }
        // Mathematical collision probability is 1 - exp(-256*1024/64511) = 98.3%.
        assert!(
            successes * 100 >= trials * 95,
            "EIM <-> EDM_RAND birthday success rate below 95%: {successes}/{trials}"
        );
    }

    #[test]
    fn stage1_answer_nat_profile_populates_remote_diagnostics_without_stage2() {
        let peer = "900100301";
        super::super::diag::reset_peer_diag(peer);
        let payload = NatProfilePayload {
            udp_nat: "edm_seq".to_owned(),
            port_stride: Some(2),
            ipv6_ready: true,
            upnp_mapped: Some(UpnpMappedPayload {
                ip: "203.0.113.10".to_owned(),
                port: 51234,
            }),
            lan_candidates: vec!["192.168.1.20:51234".to_owned()],
            external_ipv4s: vec!["203.0.113.10".to_owned()],
            capabilities: vec!["webrtc_ice_v1".to_owned(), "hot_swap_v1".to_owned()],
            ..Default::default()
        };

        record_remote_nat_profile_from_payload(peer, &payload);

        let snap = super::super::diag::get_diagnostic_snapshot(peer);
        assert_eq!(snap.remote_nat.as_deref(), Some("edm_seq"));
        assert_eq!(snap.remote_stride, Some(2));
        assert_eq!(snap.remote_ipv6_ready, Some(true));
        assert_eq!(snap.remote_upnp_ready, Some(true));
        assert_eq!(
            snap.remote_capabilities,
            vec!["webrtc_ice_v1".to_owned(), "hot_swap_v1".to_owned()]
        );
    }

    #[test]
    fn nat_profile_payload_uses_server_cached_config_and_active_port() {
        let ts_v4 = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 20));
        let ts_v6: IpAddr = "fd7a:115c:a1e0::20".parse().unwrap();
        let utun_ips = vec![ts_v4, ts_v6];

        let stale_local_auto = super::super::tailscale::VibeTailscaleConfig::default();
        let server_off = super::super::tailscale::VibeTailscaleConfig {
            policy: "off".to_owned(),
            ..Default::default()
        };
        let server_custom_port = super::super::tailscale::VibeTailscaleConfig {
            policy: "auto".to_owned(),
            listen_port: 21125,
            prefer_ipv6_fallback: false,
            ..Default::default()
        };

        // 1. In `--server`, server_cfg = Off suppresses broadcast even if stale local_cfg is Auto.
        let (ips, port) = resolve_nat_profile_tailscale_fields(
            &stale_local_auto,
            Some(&server_off),
            Some(21120),
            &utun_ips,
        );
        assert!(ips.is_empty());
        assert_eq!(port, None);

        // 2. In `--server`, active_port = None suppresses stale/dead port broadcast.
        let (ips, port) = resolve_nat_profile_tailscale_fields(
            &stale_local_auto,
            Some(&server_custom_port),
            None,
            &utun_ips,
        );
        assert!(ips.is_empty());
        assert_eq!(port, None);

        // 3. In `--server`, active_port = Some(21125) broadcasts fresh port & respects prefer_ipv6_fallback=false.
        let (ips, port) = resolve_nat_profile_tailscale_fields(
            &stale_local_auto,
            Some(&server_custom_port),
            Some(21125),
            &utun_ips,
        );
        assert_eq!(ips, vec![ts_v4.to_string()]);
        assert_eq!(port, Some(21125));

        // 4. In controller/UI process (`server_cfg = None`), uses local_cfg & configured port.
        let (ips, port) =
            resolve_nat_profile_tailscale_fields(&stale_local_auto, None, None, &utun_ips);
        assert_eq!(ips, vec![ts_v4.to_string(), ts_v6.to_string()]);
        assert_eq!(port, Some(21120));
    }

    #[test]
    fn compute_safe_pool_size_preserves_fd_headroom_and_nofile_limit_raises() {
        // Under macOS default GUI soft limit (256) with 120 open FDs, reserving 128 FDs leaves
        // only 8 (< 64 minimum): must refuse cleanly instead of exhausting process FDs (EMFILE).
        assert_eq!(compute_safe_pool_size(256, Some(256), 120), None);
        // With 320 soft limit and 100 open FDs, reserve 128 -> safe cap = 92 sockets.
        assert_eq!(compute_safe_pool_size(256, Some(320), 100), Some(92));
        // After raising soft limit to 4096 with 120 open FDs -> full 256 sockets allowed.
        assert_eq!(compute_safe_pool_size(256, Some(4096), 120), Some(256));
        #[cfg(unix)]
        {
            let raised = ensure_nofile_soft_limit().expect("getrlimit must succeed on Unix");
            assert!(
                raised >= 4096,
                "RLIMIT_NOFILE soft limit must be >= 4096 after ensure_nofile_soft_limit (got {raised})"
            );
        }
    }

    #[tokio::test]
    async fn socket_pool_guard_zero_leaked_sockets_and_3way_hmac_handshake() {
        let secret = [0x77u8; 32];
        let trace_id = "birthday-loopback-3way";

        // Easy side single socket
        let easy_sock = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let easy_addr = easy_sock.local_addr().unwrap();

        // Hard side full N = 256 real UDP sockets in SocketPoolGuard
        let mut pool = bind_socket_pool(Ipv4Addr::LOCALHOST, BIRTHDAY_HARD_SOCKETS)
            .await
            .unwrap();
        assert_eq!(pool.len(), BIRTHDAY_HARD_SOCKETS);

        // Track weak references to ALL 256 sockets so we can prove 0 leaked sockets!
        let weak_socks: Vec<std::sync::Weak<UdpSocket>> = (0..pool.len())
            .map(|i| Arc::downgrade(pool.get(i).unwrap()))
            .collect();
        let target_hard_addr = pool.get(137).unwrap().local_addr().unwrap();

        // Inject forged SYN/ACK/CONFIRM datagrams before/during handshake to ensure rejection.
        let attacker = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let forged_syn = build_punch_packet(PUNCH_KIND_SYN, &[1u8; PUNCH_NONCE_LEN], &[0x11u8; 32], trace_id);
        let forged_ack = build_punch_packet(PUNCH_KIND_ACK, &[2u8; PUNCH_NONCE_LEN], &[0x11u8; 32], trace_id);
        let forged_conf = build_punch_packet(PUNCH_KIND_CONFIRM, &[3u8; PUNCH_NONCE_LEN], &[0x11u8; 32], trace_id);
        let _ = attacker.send_to(&forged_syn, easy_addr).await;
        let _ = attacker.send_to(&forged_ack, easy_addr).await;
        let _ = attacker.send_to(&forged_conf, target_hard_addr).await;

        let hard_fut = execute_symmetric_hard_side(
            &mut pool,
            easy_addr,
            &secret,
            trace_id,
            Duration::from_millis(80),
            Duration::from_secs(3),
        );
        let easy_fut = execute_symmetric_easy_side(
            easy_sock,
            vec![vec![target_hard_addr]],
            &secret,
            trace_id,
            Duration::from_millis(20),
            Duration::from_secs(3),
        );

        let (hard_res, easy_res) = tokio::join!(hard_fut, easy_fut);
        let (hard_win, _, _) = hard_res.expect("hard-side 3-way handshake must succeed");
        let (easy_win, _, _) = easy_res.expect("easy-side 3-way handshake must succeed");

        // All 255 losing sockets must be immediately released (< 1ms), leaving ONLY 1 winner alive.
        assert_eq!(pool.active_count(), 0);
        // One extra yield lets any already-aborted Tokio task drop cleanly on multi-thread/current-thread.
        tokio::task::yield_now().await;
        let alive_after_win = weak_socks.iter().filter(|w| w.strong_count() > 0).count();
        assert_eq!(
            alive_after_win, 1,
            "expected exactly 1 winning socket alive and 255 released, got {alive_after_win}"
        );

        // Verify KcpStream VibeP2p profile connects cleanly over the winning punched sockets.
        let (accept_res, connect_res) = tokio::join!(
            KcpStream::accept_with_profile(
                hard_win,
                Duration::from_secs(3),
                None,
                KcpTuningProfile::VibeP2p
            ),
            KcpStream::connect_with_profile(
                easy_win,
                Duration::from_secs(3),
                KcpTuningProfile::VibeP2p
            ),
        );
        let (_k1, mut s1) = accept_res.expect("KCP accept over punched socket");
        let (_k2, mut s2) = connect_res.expect("KCP connect over punched socket");
        s2.send_bytes(bytes::Bytes::from_static(b"punched-ok"))
            .await
            .unwrap();
        let got = s1.next_timeout(3000).await.unwrap().unwrap();
        assert_eq!(&got[..], b"punched-ok");

        // Also verify SocketPoolGuard Drop on timeout leaks 0 sockets.
        let timeout_pool = bind_socket_pool(Ipv4Addr::LOCALHOST, 32).await.unwrap();
        let timeout_weaks: Vec<std::sync::Weak<UdpSocket>> = (0..timeout_pool.len())
            .map(|i| Arc::downgrade(timeout_pool.get(i).unwrap()))
            .collect();
        drop(timeout_pool);
        assert_eq!(
            timeout_weaks.iter().filter(|w| w.strong_count() > 0).count(),
            0,
            "SocketPoolGuard drop leaked sockets"
        );
    }

    #[test]
    fn capability_negotiation_and_legacy_punch_payload_backwards_compat() {
        let caps = vibe_p2p_capabilities_with_flags(true, true);
        assert!(caps.iter().any(|c| c == CAP_KCP_FEC_V1));
        assert!(caps.iter().any(|c| c == CAP_INPUT_FASTPATH_V1));
        assert!(caps.iter().any(|c| c == CAP_VIDEO_FRAME_UDP_V1));

        let full = negotiate_kcp_vibe_options_with_local_video_udp(&caps, true);
        assert!(full.fec_enabled);
        assert!(full.fast_input_enabled);
        assert!(full.video_udp_enabled);

        // Escape switch (`vibe-video-udp = N`): neither advertises nor negotiates VRV1.
        let caps_no_vrv1 = vibe_p2p_capabilities_with_flags(true, false);
        assert!(caps_no_vrv1.iter().any(|c| c == CAP_INPUT_FASTPATH_V1));
        assert!(!caps_no_vrv1.iter().any(|c| c == CAP_VIDEO_FRAME_UDP_V1));
        let disabled_local = negotiate_kcp_vibe_options_with_local_video_udp(&caps, false);
        assert!(disabled_local.fec_enabled);
        assert!(disabled_local.fast_input_enabled);
        assert!(!disabled_local.video_udp_enabled);
        let disabled_remote = negotiate_kcp_vibe_options_with_local_video_udp(&caps_no_vrv1, true);
        assert!(!disabled_remote.video_udp_enabled);

        let legacy = negotiate_kcp_vibe_options(&[
            "webrtc_ice_v1".to_owned(),
            "kcp_punch_v1".to_owned(),
            "hot_swap_v1".to_owned(),
        ]);
        assert!(!legacy.fec_enabled);
        assert!(!legacy.fast_input_enabled);
        assert!(!legacy.video_udp_enabled);

        // Old peer JSON omitting `capabilities` deserializes cleanly to empty Vec
        let old_plan: PunchPlanPayload = serde_json::from_value(serde_json::json!({
            "strategy": "birthday",
            "punch_secret_b64": "AAAA",
            "controller_role": "easy",
            "upgrade_mode": true
        }))
        .unwrap();
        assert!(old_plan.capabilities.is_empty());

        let old_sync: PunchSyncPayload = serde_json::from_value(serde_json::json!({
            "ready": true
        }))
        .unwrap();
        assert!(old_sync.capabilities.is_empty());

        // Non-desktop Stage 1 sessions (`allow_fast_input = false`) omit `input_fastpath_v1`
        // while keeping `kcp_fec_v1` and `hot_swap_v1`.
        let non_desktop = build_nat_profile_payload_with_options(
            &LocalNatProfile::default(),
            &[],
            None,
            false,
        );
        assert!(!non_desktop.capabilities.iter().any(|c| c == CAP_INPUT_FASTPATH_V1));
        assert!(non_desktop.capabilities.iter().any(|c| c == CAP_KCP_FEC_V1));
        assert!(non_desktop.capabilities.iter().any(|c| c == "hot_swap_v1"));
        let negotiated_non_desktop = negotiate_kcp_vibe_options(&non_desktop.capabilities);
        assert!(negotiated_non_desktop.fec_enabled);
        assert!(!negotiated_non_desktop.fast_input_enabled);
        assert!(!negotiated_non_desktop.video_udp_enabled);

        // Stage 1 controller negotiating against a full-capability controlled answer in a
        // non-desktop session (`allow_fast_input = false`) must clear BOTH fast_input and
        // video_udp so VRF1 KCP FEC stays symmetric with the controlled side.
        let ctrl_non_desktop =
            negotiate_stage1_controller_vibe_options_with_local_video_udp(&caps, false, true);
        assert!(ctrl_non_desktop.fec_enabled);
        assert!(!ctrl_non_desktop.fast_input_enabled);
        assert!(!ctrl_non_desktop.video_udp_enabled);

        let ctrl_desktop =
            negotiate_stage1_controller_vibe_options_with_local_video_udp(&caps, true, true);
        assert!(ctrl_desktop.fec_enabled);
        assert!(ctrl_desktop.fast_input_enabled);
        assert!(ctrl_desktop.video_udp_enabled);
    }

    #[test]
    fn split_l0_tb_and_lan_candidates_separates_thunderbolt_and_lan_cleanly() {
        let raw = vec![
            "169.254.12.34:51234".to_owned(),
            "169.254.0.0:51234".to_owned(),     // network addr -> rejected
            "169.254.255.255:51234".to_owned(), // broadcast -> rejected
            "192.168.1.20:51234".to_owned(),
            "10.0.1.5:51234".to_owned(),
            "100.64.0.20:51234".to_owned(),     // Tailscale overlay -> isolated from blind L0-LAN!
            "169.254.20.30:0".to_owned(),       // port 0 -> rejected
            "8.8.8.8:51234".to_owned(),         // public IP -> rejected
        ];

        let split = split_l0_candidates(&raw, true);
        assert_eq!(
            split.tb_addrs,
            vec!["169.254.12.34:51234".parse::<SocketAddr>().unwrap()]
        );
        assert_eq!(
            split.lan_addrs,
            vec![
                "192.168.1.20:51234".parse::<SocketAddr>().unwrap(),
                "10.0.1.5:51234".parse::<SocketAddr>().unwrap(),
            ]
        );
        assert_eq!(
            split.overlay_addrs,
            vec!["100.64.0.20:51234".parse::<SocketAddr>().unwrap()]
        );

        let (tb, lan) = split_l0_tb_and_lan_candidates(&raw, true);
        assert_eq!(tb, split.tb_addrs);
        assert_eq!(lan, split.lan_addrs);

        let (tb_off, lan_off) = split_l0_tb_and_lan_candidates(&raw, false);
        assert!(tb_off.is_empty());
        assert_eq!(lan_off, split.lan_addrs);
    }

    #[test]
    fn bidir_ipv6_capability_offer_payload_compat_and_nat64_target_rounds() {
        let caps = vibe_p2p_capabilities();
        assert!(caps.iter().any(|c| c == CAP_BIDIR_IPV6_V1));

        // Legacy OfferPayload without `ipv6_candidates` deserializes cleanly.
        let legacy_offer: OfferPayload = serde_json::from_value(serde_json::json!({
            "webrtc_sdp_offer": "v=0",
            "session_key": "sk-1",
            "punch_secret_b64": "AAAA",
            "nat_profile": {
                "udp_nat": "eim",
                "ipv6_ready": true,
                "capabilities": ["hot_swap_v1"]
            }
        }))
        .unwrap();
        assert!(legacy_offer.ipv6_candidates.is_empty());
        assert_eq!(remote_ipv6_udp_reachable(&legacy_offer.nat_profile), None);
        let serialized_legacy = serde_json::to_string(&legacy_offer).unwrap();
        assert!(!serialized_legacy.contains("ipv6_candidates"));

        // New OfferPayload with `ipv6_candidates` and `bidir_ipv6_v1` round-trips cleanly.
        let new_offer = OfferPayload {
            webrtc_sdp_offer: "v=0".to_owned(),
            session_key: "sk-2".to_owned(),
            punch_secret_b64: "BBBB".to_owned(),
            nat_profile: NatProfilePayload {
                udp_nat: "udp_blocked".to_owned(),
                ipv6_ready: true,
                ipv6_udp_reachable: true,
                capabilities: vec![CAP_BIDIR_IPV6_V1.to_owned()],
                ..Default::default()
            },
            upgrade_mode: true,
            ipv6_candidates: vec!["[2404:f801:8050:1::abcd]:51234".to_owned()],
        };
        assert_eq!(remote_ipv6_udp_reachable(&new_offer.nat_profile), Some(true));
        let json = serde_json::to_string(&new_offer).unwrap();
        assert!(json.contains("ipv6_candidates"));
        let parsed: OfferPayload = serde_json::from_str(&json).unwrap();
        assert_eq!(parsed.ipv6_candidates, new_offer.ipv6_candidates);

        // NAT64 target round synthesis transforms IPv4 targets into RFC 6052 /96 IPv6 targets.
        let wkp = [0x00, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0];
        let v4_rounds = vec![vec![
            "203.0.113.10:40000".parse::<SocketAddr>().unwrap(),
            "198.51.100.7:51234".parse::<SocketAddr>().unwrap(),
        ]];
        let nat64_rounds = synthesize_target_rounds(v4_rounds.clone(), Some(wkp));
        assert_eq!(
            nat64_rounds,
            vec![vec![
                "[64:ff9b::cb00:710a]:40000".parse::<SocketAddr>().unwrap(),
                "[64:ff9b::c633:6407]:51234".parse::<SocketAddr>().unwrap(),
            ]]
        );
        assert_eq!(synthesize_target_rounds(v4_rounds.clone(), None), v4_rounds);
    }

    /// (a) Real `[::1]` IPv6 UDP loopback: simultaneous crossed `VRP1 SYN` convergence on single
    /// pre-bound sockets, forged packet rejection, and full bidirectional KCP data exchange.
    #[tokio::test]
    async fn loopback_ipv6_bidir_simultaneous_syn_cross_and_kcp_exchange() {
        let sock_ctrl = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());
        let sock_host = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());
        let addr_ctrl = sock_ctrl.local_addr().unwrap();
        let addr_host = sock_host.local_addr().unwrap();

        let secret = [0x61u8; PUNCH_SECRET_LEN];
        let trace_id = "ipv6-bidir-cross-a";
        let (_cancel_tx, cancel_rx) = watch::channel(false);

        // Inject forged VRP1 packets from an attacker socket to prove HMAC enforcement.
        let attacker = UdpSocket::bind("[::1]:0").await.unwrap();
        let forged_syn = build_punch_packet(
            PUNCH_KIND_SYN,
            &[0xaa; PUNCH_NONCE_LEN],
            &[0x99u8; PUNCH_SECRET_LEN],
            trace_id,
        );
        let _ = attacker.send_to(&forged_syn, addr_ctrl).await;
        let _ = attacker.send_to(&forged_syn, addr_host).await;

        let ctrl_fut = execute_bidir_ipv6_punch(
            sock_ctrl.clone(),
            vec![addr_host],
            &secret,
            trace_id,
            true,
            cancel_rx.clone(),
            Duration::from_secs(3),
        );
        let host_fut = execute_bidir_ipv6_punch(
            sock_host.clone(),
            vec![addr_ctrl],
            &secret,
            trace_id,
            true,
            cancel_rx,
            Duration::from_secs(3),
        );

        let (ctrl_res, host_res) = tokio::join!(ctrl_fut, host_fut);
        let (ctrl_win, ctrl_peer, _) = ctrl_res.expect("controller bidir IPv6 punch must succeed");
        let (host_win, host_peer, host_init) = host_res.expect("host bidir IPv6 punch must succeed");

        // Single-socket invariant: exact same pre-bound ports & Arcs preserved through KCP.
        assert_eq!(ctrl_win.local_addr().unwrap(), addr_ctrl);
        assert_eq!(host_win.local_addr().unwrap(), addr_host);
        assert_eq!(ctrl_peer, addr_host);
        assert_eq!(host_peer, addr_ctrl);

        let opts = KcpVibeOptions::default();
        let (kcp_ctrl, kcp_host) = tokio::join!(
            KcpStream::connect_with_vibe_options(
                ctrl_win,
                Duration::from_secs(3),
                KcpTuningProfile::VibeP2p,
                opts
            ),
            KcpStream::accept_with_vibe_options(
                host_win,
                Duration::from_secs(3),
                host_init,
                KcpTuningProfile::VibeP2p,
                opts
            ),
        );
        let (_kc, mut s_ctrl) = kcp_ctrl.expect("IPv6 KCP connect");
        let (_kh, mut s_host) = kcp_host.expect("IPv6 KCP accept");

        s_ctrl
            .send_bytes(bytes::Bytes::from_static(b"ipv6-bidir-c2s"))
            .await
            .unwrap();
        let got_host = s_host.next_timeout(3000).await.unwrap().unwrap();
        assert_eq!(&got_host[..], b"ipv6-bidir-c2s");

        s_host
            .send_bytes(bytes::Bytes::from_static(b"ipv6-bidir-s2c"))
            .await
            .unwrap();
        let got_ctrl = s_ctrl.next_timeout(3000).await.unwrap().unwrap();
        assert_eq!(&got_ctrl[..], b"ipv6-bidir-s2c");
    }

    /// (b) Real `[::1]` IPv6 UDP loopback: simulates a one-sided RFC 6092 stateful IPv6 firewall
    /// dropping all controller -> host packets until the host actively sends outbound to open the
    /// pinhole, proving bidirectional punching succeeds where unidirectional L1 would time out.
    #[tokio::test]
    async fn loopback_ipv6_bidir_punches_through_one_sided_stateful_firewall() {
        let sock_ctrl = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());
        let sock_host = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());
        let fw_ext = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());
        let fw_int = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());

        let addr_ctrl = sock_ctrl.local_addr().unwrap();
        let addr_host = sock_host.local_addr().unwrap();
        let fw_ext_addr = fw_ext.local_addr().unwrap();
        let fw_int_addr = fw_int.local_addr().unwrap();

        let dropped_before_pinhole = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let dropped_c = dropped_before_pinhole.clone();
        let pinhole_open = Arc::new(AtomicBool::new(false));
        let pinhole_c = pinhole_open.clone();

        // Stateful firewall proxy: blocks ext->int until host sends int->ext to open pinhole.
        let fw_task = AbortOnDrop(tokio::spawn(async move {
            let mut ext_buf = [0u8; 2048];
            let mut int_buf = [0u8; 2048];
            loop {
                tokio::select! {
                    res = fw_ext.recv_from(&mut ext_buf) => {
                        let Ok((n, from)) = res else { break; };
                        if from != addr_ctrl {
                            continue;
                        }
                        if pinhole_c.load(Ordering::Acquire) {
                            let _ = fw_int.send_to(&ext_buf[..n], addr_host).await;
                        } else {
                            dropped_c.fetch_add(1, Ordering::Relaxed);
                        }
                    }
                    res = fw_int.recv_from(&mut int_buf) => {
                        let Ok((n, from)) = res else { break; };
                        if from != addr_host {
                            continue;
                        }
                        pinhole_c.store(true, Ordering::Release);
                        let _ = fw_ext.send_to(&int_buf[..n], addr_ctrl).await;
                    }
                }
            }
        }));

        let secret = [0x62u8; PUNCH_SECRET_LEN];
        let trace_id = "ipv6-bidir-fw-b";
        let (_cancel_tx, cancel_rx) = watch::channel(false);

        // Controller starts immediately and hits the closed stateful firewall first.
        let ctrl_fut = execute_bidir_ipv6_punch(
            sock_ctrl.clone(),
            vec![fw_ext_addr],
            &secret,
            trace_id,
            true,
            cancel_rx.clone(),
            Duration::from_secs(3),
        );
        // Host starts 180ms later (guaranteeing >=1 controller SYN is dropped by the firewall!),
        // then sends outbound through `fw_int_addr` to punch open the pinhole!
        let host_fut = async {
            time::sleep(Duration::from_millis(180)).await;
            execute_bidir_ipv6_punch(
                sock_host.clone(),
                vec![fw_int_addr],
                &secret,
                trace_id,
                true,
                cancel_rx,
                Duration::from_secs(3),
            )
            .await
        };

        let (ctrl_res, host_res) = tokio::join!(ctrl_fut, host_fut);
        assert!(
            dropped_before_pinhole.load(Ordering::Relaxed) >= 1,
            "stateful firewall must have dropped >=1 initial controller SYN before pinhole opened"
        );
        let (ctrl_win, _, _) = ctrl_res.expect("controller must punch through after pinhole opens");
        let (host_win, _, host_init) = host_res.expect("host must punch through stateful firewall");

        let opts = KcpVibeOptions::default();
        let (kcp_ctrl, kcp_host) = tokio::join!(
            KcpStream::connect_with_vibe_options(
                ctrl_win,
                Duration::from_secs(3),
                KcpTuningProfile::VibeP2p,
                opts
            ),
            KcpStream::accept_with_vibe_options(
                host_win,
                Duration::from_secs(3),
                host_init,
                KcpTuningProfile::VibeP2p,
                opts
            ),
        );
        let (_kc, mut s_ctrl) = kcp_ctrl.expect("KCP connect through stateful firewall");
        let (_kh, mut s_host) = kcp_host.expect("KCP accept through stateful firewall");
        s_ctrl
            .send_bytes(bytes::Bytes::from_static(b"fw-punched-ok"))
            .await
            .unwrap();
        let got = s_host.next_timeout(3000).await.unwrap().unwrap();
        assert_eq!(&got[..], b"fw-punched-ok");
        drop(fw_task);
    }

    /// (c) Real `[::1]` IPv6 UDP loopback: simulates NPTv6 cross-prefix source address rewriting
    /// where the advertised candidate endpoint differs from the actual inbound source endpoint.
    /// Proves forged datagrams from the alternate source are rejected while HMAC-authenticated
    /// datagrams trigger source learning, complete 3-way handshake, and carry KCP traffic.
    #[tokio::test]
    async fn loopback_ipv6_bidir_nptv6_cross_source_hmac_learning_and_forgery_rejection() {
        let sock_ctrl = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());
        let sock_host_npt_egress = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());
        // Unused blackhole socket representing an unreachable pre-NPTv6 advertised candidate.
        let unreachable_advertised = UdpSocket::bind("[::1]:0").await.unwrap();

        let addr_ctrl = sock_ctrl.local_addr().unwrap();
        let addr_host_real = sock_host_npt_egress.local_addr().unwrap();
        let addr_advertised_stale = unreachable_advertised.local_addr().unwrap();
        assert_ne!(addr_host_real, addr_advertised_stale);

        let secret = [0x63u8; PUNCH_SECRET_LEN];
        let trace_id = "ipv6-bidir-nptv6-c";
        let (_cancel_tx, cancel_rx) = watch::channel(false);

        // First send a forged SYN from an attacker socket with wrong secret -> MUST NOT be learned!
        let attacker = UdpSocket::bind("[::1]:0").await.unwrap();
        let forged = build_punch_packet(
            PUNCH_KIND_SYN,
            &[0x55; PUNCH_NONCE_LEN],
            &[0x00u8; PUNCH_SECRET_LEN],
            trace_id,
        );
        let _ = attacker.send_to(&forged, addr_ctrl).await;

        // Controller only knows the stale/pre-NPTv6 candidate (`addr_advertised_stale`),
        // while Host punches outbound from its real NPTv6-rewritten egress (`addr_host_real`).
        let ctrl_fut = execute_bidir_ipv6_punch(
            sock_ctrl.clone(),
            vec![addr_advertised_stale],
            &secret,
            trace_id,
            true,
            cancel_rx.clone(),
            Duration::from_secs(3),
        );
        let host_fut = execute_bidir_ipv6_punch(
            sock_host_npt_egress.clone(),
            vec![addr_ctrl],
            &secret,
            trace_id,
            true,
            cancel_rx,
            Duration::from_secs(3),
        );

        let (ctrl_res, host_res) = tokio::join!(ctrl_fut, host_fut);
        let (ctrl_win, learned_peer, _) =
            ctrl_res.expect("controller must learn HMAC-verified NPTv6 source address");
        let (host_win, _, host_init) = host_res.expect("host NPTv6 egress must converge");

        assert_eq!(
            learned_peer, addr_host_real,
            "controller must lock onto the real HMAC-verified NPTv6 source, never the stale candidate or attacker"
        );

        let opts = KcpVibeOptions::default();
        let (kcp_ctrl, kcp_host) = tokio::join!(
            KcpStream::connect_with_vibe_options(
                ctrl_win,
                Duration::from_secs(3),
                KcpTuningProfile::VibeP2p,
                opts
            ),
            KcpStream::accept_with_vibe_options(
                host_win,
                Duration::from_secs(3),
                host_init,
                KcpTuningProfile::VibeP2p,
                opts
            ),
        );
        let (_kc, mut s_ctrl) = kcp_ctrl.expect("NPTv6 learned KCP connect");
        let (_kh, mut s_host) = kcp_host.expect("NPTv6 learned KCP accept");
        s_ctrl
            .send_bytes(bytes::Bytes::from_static(b"nptv6-learned-ok"))
            .await
            .unwrap();
        let got = s_host.next_timeout(3000).await.unwrap().unwrap();
        assert_eq!(&got[..], b"nptv6-learned-ok");
    }

    /// (d) Real `[::1]` IPv6 UDP loopback: verifies 100% new <-> legacy compatibility in BOTH
    /// directions (new controller <-> legacy passive controlled, and legacy controller <-> new
    /// controlled degrading to passive accept) including KCP stream exchange.
    #[tokio::test]
    async fn loopback_ipv6_new_and_legacy_bidirectional_compatibility() {
        let secret = [0x64u8; PUNCH_SECRET_LEN];
        let opts = KcpVibeOptions::default();

        // Direction 1: New controller (`peer_supports_bidir = false`) <-> Legacy controlled (`accept_authenticated_udp_punch`)
        {
            let sock_ctrl = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());
            let sock_legacy_host = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());
            let addr_host = sock_legacy_host.local_addr().unwrap();
            let trace_id = "ipv6-compat-new-ctrl-old-host";
            let (_cancel_tx, cancel_rx) = watch::channel(false);

            let host_task = tokio::spawn(accept_authenticated_udp_punch(
                sock_legacy_host.clone(),
                secret.to_vec(),
                trace_id.to_owned(),
                cancel_rx.clone(),
                Duration::from_secs(3),
            ));

            let (ctrl_win, ctrl_peer, _) = execute_bidir_ipv6_punch(
                sock_ctrl,
                vec![addr_host],
                &secret,
                trace_id,
                false, // legacy host lacks `bidir_ipv6_v1`
                cancel_rx,
                Duration::from_secs(3),
            )
            .await
            .expect("new controller must succeed against legacy controlled");
            assert_eq!(ctrl_peer, addr_host);

            let connect_fut = KcpStream::connect_with_vibe_options(
                ctrl_win,
                Duration::from_secs(3),
                KcpTuningProfile::VibeP2p,
                opts,
            );
            let accept_fut = async {
                let (_peer_addr, init_pkt) = host_task.await.unwrap().unwrap();
                KcpStream::accept_with_vibe_options(
                    sock_legacy_host,
                    Duration::from_secs(3),
                    init_pkt,
                    KcpTuningProfile::VibeP2p,
                    opts,
                )
                .await
            };
            let (kc_res, kh_res) = tokio::join!(connect_fut, accept_fut);
            let (_kc, mut s_ctrl) = kc_res.expect("compat-1 KCP connect");
            let (_kh, mut s_host) = kh_res.expect("compat-1 KCP accept");
            s_ctrl
                .send_bytes(bytes::Bytes::from_static(b"compat-new-to-old"))
                .await
                .unwrap();
            let got = s_host.next_timeout(3000).await.unwrap().unwrap();
            assert_eq!(&got[..], b"compat-new-to-old");
        }

        // Direction 2: Legacy controller (`dial_authenticated_udp_punch`) <-> New controlled (passive fallback)
        {
            let sock_new_host = Arc::new(UdpSocket::bind("[::1]:0").await.unwrap());
            let addr_host = sock_new_host.local_addr().unwrap();
            let trace_id = "ipv6-compat-old-ctrl-new-host";
            let (_cancel_tx, cancel_rx) = watch::channel(false);

            let host_task = tokio::spawn(accept_authenticated_udp_punch(
                sock_new_host.clone(),
                secret.to_vec(),
                trace_id.to_owned(),
                cancel_rx,
                Duration::from_secs(3),
            ));

            let legacy_ctrl_sock = dial_authenticated_udp_punch(
                addr_host,
                &secret,
                trace_id,
                Duration::from_secs(3),
            )
            .await
            .expect("legacy controller must succeed against new controlled fallback");

            let connect_fut = KcpStream::connect_with_vibe_options(
                legacy_ctrl_sock,
                Duration::from_secs(3),
                KcpTuningProfile::VibeP2p,
                opts,
            );
            let accept_fut = async {
                let (_peer_addr, init_pkt) = host_task.await.unwrap().unwrap();
                KcpStream::accept_with_vibe_options(
                    sock_new_host,
                    Duration::from_secs(3),
                    init_pkt,
                    KcpTuningProfile::VibeP2p,
                    opts,
                )
                .await
            };
            let (kc_res, kh_res) = tokio::join!(connect_fut, accept_fut);
            let (_kc, mut s_ctrl) = kc_res.expect("compat-2 KCP connect");
            let (_kh, mut s_host) = kh_res.expect("compat-2 KCP accept");
            s_ctrl
                .send_bytes(bytes::Bytes::from_static(b"compat-old-to-new"))
                .await
                .unwrap();
            let got = s_host.next_timeout(3000).await.unwrap().unwrap();
            assert_eq!(&got[..], b"compat-old-to-new");
        }
    }
}

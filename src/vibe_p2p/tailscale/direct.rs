use base::message_proto::{message, Message, PublicKey};
use hbb_common::{
    anyhow::{anyhow, bail},
    bytes::BytesMut,
    log,
    protobuf::Message as _,
    rand::{self, RngCore},
    sodiumoxide::crypto::sign,
    tcp::{kx_version_for, KxTranscript},
    tokio::{
        self,
        net::UdpSocket,
        sync::oneshot,
        time,
    },
    ResultType, Stream,
};
use lazy_static::lazy_static;
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    fmt,
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::{Arc, Mutex as StdMutex},
    time::Duration,
};
use uuid::Uuid;

use super::{
    cache::{
        global_peer_cache, pk_fingerprint_short, CacheUpsertError, TailscalePeerCache, TrustSource,
    },
    probe::{
        collect_local_tailscale_utun_ips, is_tailscale_ip, mask_tailscale_ip, TailscalePeerPath,
    },
};
use crate::{
    kcp_stream::{KcpStream, KcpTuningProfile, KcpVibeOptions},
    vibe_p2p::{
        fast_input::FastInputKeyMaterial,
        punch::{ct_eq, is_vibe_video_udp_enabled},
    },
};

pub const VRTS_MAGIC: [u8; 4] = *b"VRTS";
pub const VRTS_VERSION: u8 = 1;

pub const VRTS_KIND_HELLO: u8 = 1;
pub const VRTS_KIND_ACCEPT: u8 = 2;
pub const VRTS_KIND_GO: u8 = 3;
#[allow(dead_code)]
pub const VRTS_KIND_DISCOVER_REQ: u8 = 4;
#[allow(dead_code)]
pub const VRTS_KIND_DISCOVER_RSP: u8 = 5;

/// Fixed minimum length of `VRTS1_HELLO` (128 B) ensuring `VRTS1_ACCEPT` (81 B <= 96 B) is
/// strictly smaller, preventing UDP amplification mathematically.
pub const VRTS_HELLO_MIN_LEN: usize = 128;
pub const VRTS_HELLO_MAX_LEN: usize = 512;
pub const VRTS_ACCEPT_LEN: usize = 81;
pub const VRTS_GO_LEN: usize = 22;

/// Tailscale WireGuard `utun` MTU is 1280 B; 1160 B leaves headroom for IPv6 (40 B) + UDP (8 B)
/// + KCP/VRV1/VRF1 headers without outer WireGuard fragmentation.
pub const TAILSCALE_KCP_MTU: u16 = 1160;

pub const VRTS_CAP_VRI1: u32 = 1 << 0;
pub const VRTS_CAP_VRV1: u32 = 1 << 1;
pub const VRTS_CAP_VRF1: u32 = 1 << 2;
pub const VRTS_CAP_HOT_SWAP: u32 = 1 << 3;
pub const VRTS_CAP_MANUAL_TOFU: u32 = 1 << 4;
pub const VRTS_CAP_UPGRADE_MODE: u32 = 1 << 5;
#[allow(dead_code)]
pub const VRTS_DEFAULT_CAPS: u32 =
    VRTS_CAP_VRI1 | VRTS_CAP_VRV1 | VRTS_CAP_VRF1 | VRTS_CAP_HOT_SWAP;

pub const MAX_PENDING_TOFU: usize = 32;
const HELLO_RETRY_INTERVAL: Duration = Duration::from_millis(100);
const GO_RETRANSMIT_DELAY: Duration = Duration::from_millis(15);
const INIT_PKT_PEEK_WINDOW: Duration = Duration::from_millis(120);
const SIGNED_ID_READ_TIMEOUT: Duration = Duration::from_secs(10);
const PUBLIC_KEY_SEND_TIMEOUT: Duration = Duration::from_secs(5);
const KCP_CONNECT_TIMEOUT: Duration = Duration::from_secs(5);

lazy_static! {
    static ref GLOBAL_TOFU_REGISTRY: TofuPendingRegistry = TofuPendingRegistry::new();
}

#[allow(dead_code)]
pub fn global_tofu_registry() -> &'static TofuPendingRegistry {
    &GLOBAL_TOFU_REGISTRY
}

/// Computes `SHA-256("vrts-id\0" || peer_id)[..16]` so outer handshake headers never expose
/// plaintext peer IDs on the wire.
pub fn device_id_hash(peer_id: &str) -> [u8; 16] {
    let mut hasher = Sha256::new();
    hasher.update(b"vrts-id\0");
    hasher.update(peer_id.trim().as_bytes());
    let digest = hasher.finalize();
    let mut out = [0u8; 16];
    out.copy_from_slice(&digest[..16]);
    out
}

pub fn is_vrts_go_packet(buf: &[u8]) -> bool {
    buf.len() == VRTS_GO_LEN
        && buf[0..4] == VRTS_MAGIC
        && buf[4] == VRTS_VERSION
        && buf[5] == VRTS_KIND_GO
}

pub fn ts_path_to_wire(path: TailscalePeerPath) -> u8 {
    match path {
        TailscalePeerPath::Direct => 1,
        TailscalePeerPath::PeerRelay => 2,
        TailscalePeerPath::Derp => 3,
        TailscalePeerPath::Offline | TailscalePeerPath::Unknown => 0,
    }
}

pub fn ts_path_from_wire(code: u8) -> TailscalePeerPath {
    match code {
        1 => TailscalePeerPath::Direct,
        2 => TailscalePeerPath::PeerRelay,
        3 => TailscalePeerPath::Derp,
        _ => TailscalePeerPath::Unknown,
    }
}

pub fn encode_derp_region(region: &str) -> [u8; 4] {
    let mut out = [0u8; 4];
    for (slot, b) in out.iter_mut().zip(
        region
            .trim()
            .bytes()
            .filter(|b| b.is_ascii_alphanumeric() || *b == b'-'),
    ) {
        *slot = b.to_ascii_lowercase();
    }
    out
}

pub fn decode_derp_region(code: &[u8; 4]) -> Option<String> {
    let end = code.iter().position(|&b| b == 0).unwrap_or(code.len());
    if end == 0 {
        return None;
    }
    let slice = &code[..end];
    if !slice
        .iter()
        .all(|b| b.is_ascii_alphanumeric() || *b == b'-')
    {
        return None;
    }
    std::str::from_utf8(slice).ok().map(str::to_owned)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VrtsHello {
    pub client_nonce: [u8; 16],
    pub target_device_id_hash: [u8; 16],
    pub client_caps: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VrtsAccept {
    pub echo_client_nonce: [u8; 16],
    pub server_nonce: [u8; 16],
    pub session_port: u16,
    pub host_observed_ts_path: u8,
    pub derp_region_code: [u8; 4],
    pub server_caps: u32,
    pub host_sign_pk: [u8; 32],
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VrtsGo {
    pub echo_server_nonce: [u8; 16],
}

pub fn encode_hello(msg: &VrtsHello) -> [u8; VRTS_HELLO_MIN_LEN] {
    let mut out = [0u8; VRTS_HELLO_MIN_LEN];
    out[0..4].copy_from_slice(&VRTS_MAGIC);
    out[4] = VRTS_VERSION;
    out[5] = VRTS_KIND_HELLO;
    out[6..22].copy_from_slice(&msg.client_nonce);
    out[22..38].copy_from_slice(&msg.target_device_id_hash);
    out[38..42].copy_from_slice(&msg.client_caps.to_be_bytes());
    out
}

pub fn decode_hello(buf: &[u8]) -> Option<VrtsHello> {
    if buf.len() < VRTS_HELLO_MIN_LEN || buf.len() > VRTS_HELLO_MAX_LEN {
        return None;
    }
    if buf[0..4] != VRTS_MAGIC || buf[4] != VRTS_VERSION || buf[5] != VRTS_KIND_HELLO {
        return None;
    }
    let mut client_nonce = [0u8; 16];
    let mut target_device_id_hash = [0u8; 16];
    client_nonce.copy_from_slice(&buf[6..22]);
    target_device_id_hash.copy_from_slice(&buf[22..38]);
    let client_caps = u32::from_be_bytes([buf[38], buf[39], buf[40], buf[41]]);
    Some(VrtsHello {
        client_nonce,
        target_device_id_hash,
        client_caps,
    })
}

pub fn encode_accept(msg: &VrtsAccept) -> [u8; VRTS_ACCEPT_LEN] {
    let mut out = [0u8; VRTS_ACCEPT_LEN];
    out[0..4].copy_from_slice(&VRTS_MAGIC);
    out[4] = VRTS_VERSION;
    out[5] = VRTS_KIND_ACCEPT;
    out[6..22].copy_from_slice(&msg.echo_client_nonce);
    out[22..38].copy_from_slice(&msg.server_nonce);
    out[38..40].copy_from_slice(&msg.session_port.to_be_bytes());
    out[40] = if msg.host_observed_ts_path <= 3 {
        msg.host_observed_ts_path
    } else {
        0
    };
    out[41..45].copy_from_slice(&msg.derp_region_code);
    out[45..49].copy_from_slice(&msg.server_caps.to_be_bytes());
    out[49..81].copy_from_slice(&msg.host_sign_pk);
    out
}

pub fn decode_accept(buf: &[u8]) -> Option<VrtsAccept> {
    if buf.len() != VRTS_ACCEPT_LEN {
        return None;
    }
    if buf[0..4] != VRTS_MAGIC || buf[4] != VRTS_VERSION || buf[5] != VRTS_KIND_ACCEPT {
        return None;
    }
    let mut echo_client_nonce = [0u8; 16];
    let mut server_nonce = [0u8; 16];
    let mut derp_region_code = [0u8; 4];
    let mut host_sign_pk = [0u8; 32];
    echo_client_nonce.copy_from_slice(&buf[6..22]);
    server_nonce.copy_from_slice(&buf[22..38]);
    let session_port = u16::from_be_bytes([buf[38], buf[39]]);
    let host_observed_ts_path = buf[40];
    if host_observed_ts_path > 3 {
        return None;
    }
    derp_region_code.copy_from_slice(&buf[41..45]);
    let server_caps = u32::from_be_bytes([buf[45], buf[46], buf[47], buf[48]]);
    host_sign_pk.copy_from_slice(&buf[49..81]);
    Some(VrtsAccept {
        echo_client_nonce,
        server_nonce,
        session_port,
        host_observed_ts_path,
        derp_region_code,
        server_caps,
        host_sign_pk,
    })
}

pub fn encode_go(msg: &VrtsGo) -> [u8; VRTS_GO_LEN] {
    let mut out = [0u8; VRTS_GO_LEN];
    out[0..4].copy_from_slice(&VRTS_MAGIC);
    out[4] = VRTS_VERSION;
    out[5] = VRTS_KIND_GO;
    out[6..22].copy_from_slice(&msg.echo_server_nonce);
    out
}

pub fn decode_go(buf: &[u8]) -> Option<VrtsGo> {
    if buf.len() != VRTS_GO_LEN {
        return None;
    }
    if buf[0..4] != VRTS_MAGIC || buf[4] != VRTS_VERSION || buf[5] != VRTS_KIND_GO {
        return None;
    }
    let mut echo_server_nonce = [0u8; 16];
    echo_server_nonce.copy_from_slice(&buf[6..22]);
    Some(VrtsGo { echo_server_nonce })
}

pub fn local_vrts_caps(allow_fast_input: bool, manual_tofu: bool) -> u32 {
    let mut caps = VRTS_CAP_VRF1 | VRTS_CAP_HOT_SWAP;
    if allow_fast_input {
        caps |= VRTS_CAP_VRI1;
        if is_vibe_video_udp_enabled() {
            caps |= VRTS_CAP_VRV1;
        }
    }
    if manual_tofu {
        caps |= VRTS_CAP_MANUAL_TOFU;
    }
    caps
}

pub fn negotiate_tailscale_kcp_options_with_local_video_udp(
    client_caps: u32,
    server_caps: u32,
    local_video_udp_enabled: bool,
) -> KcpVibeOptions {
    let common = client_caps & server_caps;
    KcpVibeOptions {
        fec_enabled: (common & VRTS_CAP_VRF1) != 0,
        fast_input_enabled: (common & VRTS_CAP_VRI1) != 0,
        video_udp_enabled: local_video_udp_enabled && (common & VRTS_CAP_VRV1) != 0,
        mtu_override: Some(TAILSCALE_KCP_MTU),
    }
}

pub fn negotiate_tailscale_kcp_options(client_caps: u32, server_caps: u32) -> KcpVibeOptions {
    negotiate_tailscale_kcp_options_with_local_video_udp(
        client_caps,
        server_caps,
        is_vibe_video_udp_enabled(),
    )
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TofuRequest {
    pub trace_id: String,
    pub peer_id: String,
    pub ts_ip_masked: String,
    pub pk_fingerprint: String,
    pub host_observed_ts_path: TailscalePeerPath,
}

pub type TofuRequestCallback = Arc<dyn Fn(TofuRequest) + Send + Sync>;

pub struct TofuPendingRegistry {
    pending: StdMutex<HashMap<String, oneshot::Sender<bool>>>,
}

pub struct TofuPendingGuard<'a> {
    registry: &'a TofuPendingRegistry,
    trace_id: String,
}

impl Drop for TofuPendingGuard<'_> {
    fn drop(&mut self) {
        let mut guard = self
            .registry
            .pending
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        guard.remove(&self.trace_id);
    }
}

impl TofuPendingRegistry {
    pub fn new() -> Self {
        Self {
            pending: StdMutex::new(HashMap::new()),
        }
    }

    pub fn register_pending(
        &self,
        trace_id: String,
    ) -> Result<(oneshot::Receiver<bool>, TofuPendingGuard<'_>), TailscaleDirectError> {
        let mut guard = self.pending.lock().unwrap_or_else(|e| e.into_inner());
        if guard.len() >= MAX_PENDING_TOFU {
            guard.retain(|_, tx| !tx.is_closed());
        }
        if guard.len() >= MAX_PENDING_TOFU {
            return Err(TailscaleDirectError::HandshakeFailed(
                "too many pending TOFU confirmations".to_owned(),
            ));
        }
        let (tx, rx) = oneshot::channel();
        guard.insert(trace_id.clone(), tx);
        Ok((
            rx,
            TofuPendingGuard {
                registry: self,
                trace_id,
            },
        ))
    }

    #[allow(dead_code)]
    pub fn resolve_decision(&self, trace_id: &str, accept: bool) -> bool {
        let tx = {
            let mut guard = self.pending.lock().unwrap_or_else(|e| e.into_inner());
            guard.remove(trace_id)
        };
        match tx {
            Some(sender) => sender.send(accept).is_ok(),
            None => false,
        }
    }

    #[cfg(test)]
    pub fn pending_count(&self) -> usize {
        self.pending
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .len()
    }
}

impl Default for TofuPendingRegistry {
    fn default() -> Self {
        Self::new()
    }
}

#[allow(dead_code)]
#[derive(Clone)]
pub enum TailscaleAuthMode {
    Pinned {
        expected_peer_id: String,
        pinned_pk: [u8; 32],
    },
    Tofu {
        expected_peer_id: Option<String>,
        timeout: Duration,
        on_request: TofuRequestCallback,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TailscaleDirectError {
    Timeout(String),
    HandshakeFailed(String),
    PublicKeyChanged {
        peer_id: String,
        expected_fp: String,
        observed_fp: String,
    },
    IdentityVerificationFailed(String),
    TofuRejected {
        peer_id: String,
    },
    TofuTimeout {
        peer_id: String,
    },
    Io(String),
}

impl fmt::Display for TailscaleDirectError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Timeout(msg) => write!(f, "VRTS1 timeout: {msg}"),
            Self::HandshakeFailed(msg) => write!(f, "VRTS1 handshake failed: {msg}"),
            Self::PublicKeyChanged {
                peer_id,
                expected_fp,
                observed_fp,
            } => write!(
                f,
                "Tailscale pinned public key changed for peer {peer_id} (expected={expected_fp}, observed={observed_fp})"
            ),
            Self::IdentityVerificationFailed(msg) => {
                write!(f, "VRTS1 identity verification failed: {msg}")
            }
            Self::TofuRejected { peer_id } => {
                write!(f, "user rejected first-time Tailscale trust for peer {peer_id}")
            }
            Self::TofuTimeout { peer_id } => {
                write!(f, "first-time Tailscale trust prompt timed out for peer {peer_id}")
            }
            Self::Io(msg) => write!(f, "VRTS1 I/O error: {msg}"),
        }
    }
}

impl std::error::Error for TailscaleDirectError {}

#[allow(dead_code)]
pub struct TailscaleDirectConnection {
    pub stream: Stream,
    pub kcp: KcpStream,
    pub peer_id: String,
    pub peer_sign_pk: [u8; 32],
    pub peer_addr: SocketAddr,
    pub host_observed_ts_path: TailscalePeerPath,
    pub derp_region: Option<String>,
    pub negotiated_options: KcpVibeOptions,
}

pub struct TailscaleHotSwapTransport {
    pub stream: Stream,
    pub kcp: KcpStream,
    pub host_observed_ts_path: TailscalePeerPath,
    pub derp_region: Option<String>,
}

/// Dials a controlled host over Tailscale in Stage 2 hot-swap mode (`VRTS_CAP_UPGRADE_MODE`),
/// performing fail-fast Ed25519 PK check on `VRTS1_ACCEPT`, sending `VRTS1_GO`, and establishing
/// `KcpStream (VibeP2p, mtu = 1160)` for `upgrade.rs` to run E2EE + quality gate + `VRP2` 3-way.
pub async fn dial_vrts1_for_hot_swap(
    target: SocketAddr,
    expected_peer_id: &str,
    pinned_pk: &[u8; 32],
    allow_fast_input: bool,
    handshake_timeout: Duration,
) -> Result<TailscaleHotSwapTransport, TailscaleDirectError> {
    dial_vrts1_for_hot_swap_inner(
        target,
        expected_peer_id,
        pinned_pk,
        allow_fast_input,
        handshake_timeout,
        false,
    )
    .await
}

#[cfg(test)]
pub(crate) async fn dial_vrts1_for_hot_swap_for_test(
    target: SocketAddr,
    expected_peer_id: &str,
    pinned_pk: &[u8; 32],
    allow_fast_input: bool,
    handshake_timeout: Duration,
) -> Result<TailscaleHotSwapTransport, TailscaleDirectError> {
    dial_vrts1_for_hot_swap_inner(
        target,
        expected_peer_id,
        pinned_pk,
        allow_fast_input,
        handshake_timeout,
        true,
    )
    .await
}

async fn dial_vrts1_for_hot_swap_inner(
    target: SocketAddr,
    expected_peer_id: &str,
    pinned_pk: &[u8; 32],
    allow_fast_input: bool,
    handshake_timeout: Duration,
    allow_non_ts_target: bool,
) -> Result<TailscaleHotSwapTransport, TailscaleDirectError> {
    if target.port() < 1024 {
        return Err(TailscaleDirectError::HandshakeFailed(
            "target port must be >= 1024".to_owned(),
        ));
    }
    if expected_peer_id.trim().is_empty() {
        return Err(TailscaleDirectError::HandshakeFailed(
            "hot-swap requires non-empty expected_peer_id".to_owned(),
        ));
    }
    if pinned_pk.iter().all(|&b| b == 0) {
        return Err(TailscaleDirectError::IdentityVerificationFailed(
            "pinned public key is all zeros".to_owned(),
        ));
    }

    let client_caps = local_vrts_caps(allow_fast_input, false) | VRTS_CAP_UPGRADE_MODE;
    let target_device_id_hash = device_id_hash(expected_peer_id);
    let sock = Arc::new(bind_client_udp_socket_for_target(target, allow_non_ts_target).await?);

    let mut client_nonce = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut client_nonce);
    let hello_pkt = encode_hello(&VrtsHello {
        client_nonce,
        target_device_id_hash,
        client_caps,
    });

    let deadline = time::Instant::now() + handshake_timeout;
    let mut recv_buf = [0u8; 256];
    let mut retry_tick = time::interval(HELLO_RETRY_INTERVAL);
    retry_tick.set_missed_tick_behavior(time::MissedTickBehavior::Delay);

    let (accept, session_addr) = loop {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            return Err(TailscaleDirectError::Timeout(
                "no VRTS1_ACCEPT before hot-swap deadline".to_owned(),
            ));
        }

        tokio::select! {
            _ = retry_tick.tick() => {
                if let Err(err) = sock.send_to(&hello_pkt, target).await {
                    log::trace!("VRTS1_HELLO (upgrade) send error: {err}");
                }
            }
            _ = time::sleep(rem) => {
                return Err(TailscaleDirectError::Timeout(
                    "no VRTS1_ACCEPT before hot-swap deadline".to_owned(),
                ));
            }
            res = sock.recv_from(&mut recv_buf) => {
                let Ok((n, from)) = res else {
                    continue;
                };
                if from.ip() != target.ip() {
                    continue;
                }
                let Some(acc) = decode_accept(&recv_buf[..n]) else {
                    continue;
                };
                if acc.session_port < 1024 || from.port() != acc.session_port {
                    continue;
                }
                if !ct_eq(&acc.echo_client_nonce, &client_nonce) {
                    continue;
                }
                break (acc, from);
            }
        }
    };

    if accept.host_sign_pk.iter().all(|&b| b == 0) {
        return Err(TailscaleDirectError::IdentityVerificationFailed(
            "host advertised all-zero Ed25519 public key".to_owned(),
        ));
    }
    if !ct_eq(&accept.host_sign_pk, pinned_pk) {
        return Err(TailscaleDirectError::PublicKeyChanged {
            peer_id: expected_peer_id.trim().to_owned(),
            expected_fp: pk_fingerprint_short(pinned_pk),
            observed_fp: pk_fingerprint_short(&accept.host_sign_pk),
        });
    }

    sock.connect(session_addr)
        .await
        .map_err(|e| TailscaleDirectError::Io(e.to_string()))?;
    let go_pkt = encode_go(&VrtsGo {
        echo_server_nonce: accept.server_nonce,
    });
    sock.send(&go_pkt)
        .await
        .map_err(|e| TailscaleDirectError::Io(e.to_string()))?;
    time::sleep(GO_RETRANSMIT_DELAY).await;
    let _ = sock.send(&go_pkt).await;

    let negotiated_options = negotiate_tailscale_kcp_options(client_caps, accept.server_caps);
    let kcp_timeout = handshake_timeout.max(KCP_CONNECT_TIMEOUT);
    let (kcp, stream) = KcpStream::connect_with_vibe_options(
        sock,
        kcp_timeout,
        KcpTuningProfile::VibeP2p,
        negotiated_options,
    )
    .await
    .map_err(|e| TailscaleDirectError::HandshakeFailed(format!("KCP connect failed: {e}")))?;

    Ok(TailscaleHotSwapTransport {
        stream,
        kcp,
        host_observed_ts_path: ts_path_from_wire(accept.host_observed_ts_path),
        derp_region: decode_derp_region(&accept.derp_region_code),
    })
}

async fn bind_client_udp_socket_for_target(
    target: SocketAddr,
    allow_non_ts_target: bool,
) -> Result<UdpSocket, TailscaleDirectError> {
    if !allow_non_ts_target && !is_tailscale_ip(target.ip()) {
        return Err(TailscaleDirectError::HandshakeFailed(
            "target address is not a Tailscale IP".to_owned(),
        ));
    }
    if target.ip().is_loopback() {
        let bind_ip = match target.ip() {
            IpAddr::V4(_) => IpAddr::V4(Ipv4Addr::LOCALHOST),
            IpAddr::V6(_) => IpAddr::V6(Ipv6Addr::LOCALHOST),
        };
        return UdpSocket::bind(SocketAddr::new(bind_ip, 0))
            .await
            .map_err(|e| TailscaleDirectError::Io(e.to_string()));
    }

    // Prefer binding the matching local Tailscale utun IP so egress always uses the utun route.
    let local_ts_ips = collect_local_tailscale_utun_ips();
    let matching_local = local_ts_ips
        .into_iter()
        .find(|ip| ip.is_ipv4() == target.is_ipv4());
    if let Some(local_ip) = matching_local {
        if let Ok(sock) = UdpSocket::bind(SocketAddr::new(local_ip, 0)).await {
            return Ok(sock);
        }
    }

    // Fallback for platforms without local interface enumeration (e.g. iOS): outgoing ephemeral
    // socket routed by the OS over the Tailscale tunnel.
    let fallback_bind = match target {
        SocketAddr::V4(_) => SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 0),
        SocketAddr::V6(_) => SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), 0),
    };
    UdpSocket::bind(fallback_bind)
        .await
        .map_err(|e| TailscaleDirectError::Io(e.to_string()))
}

/// Dials a controlled host directly over Tailscale via `VRTS1`, establishes `KcpStream`
/// (`VibeP2p`, `mtu = 1160`), and enforces fail-closed Ed25519 PK pinning / TOFU + NaCl E2EE.
#[allow(dead_code)]
pub async fn dial_vrts1_and_secure(
    target: SocketAddr,
    auth: TailscaleAuthMode,
    allow_fast_input: bool,
    handshake_timeout: Duration,
) -> Result<TailscaleDirectConnection, TailscaleDirectError> {
    dial_vrts1_and_secure_inner(
        target,
        auth,
        allow_fast_input,
        handshake_timeout,
        global_peer_cache(),
        global_tofu_registry(),
        false,
    )
    .await
}

#[cfg(test)]
pub(crate) async fn dial_vrts1_and_secure_for_test(
    target: SocketAddr,
    auth: TailscaleAuthMode,
    allow_fast_input: bool,
    handshake_timeout: Duration,
    cache: &TailscalePeerCache,
    tofu_registry: &TofuPendingRegistry,
) -> Result<TailscaleDirectConnection, TailscaleDirectError> {
    dial_vrts1_and_secure_inner(
        target,
        auth,
        allow_fast_input,
        handshake_timeout,
        cache,
        tofu_registry,
        true,
    )
    .await
}

async fn dial_vrts1_and_secure_inner(
    target: SocketAddr,
    auth: TailscaleAuthMode,
    allow_fast_input: bool,
    handshake_timeout: Duration,
    cache: &TailscalePeerCache,
    tofu_registry: &TofuPendingRegistry,
    allow_non_ts_target: bool,
) -> Result<TailscaleDirectConnection, TailscaleDirectError> {
    if target.port() < 1024 {
        return Err(TailscaleDirectError::HandshakeFailed(
            "target port must be >= 1024".to_owned(),
        ));
    }

    let (target_device_id_hash, client_caps) = match &auth {
        TailscaleAuthMode::Pinned {
            expected_peer_id,
            pinned_pk,
        } => {
            if expected_peer_id.trim().is_empty() {
                return Err(TailscaleDirectError::HandshakeFailed(
                    "pinned mode requires non-empty expected_peer_id".to_owned(),
                ));
            }
            if pinned_pk.iter().all(|&b| b == 0) {
                return Err(TailscaleDirectError::IdentityVerificationFailed(
                    "pinned public key is all zeros".to_owned(),
                ));
            }
            (
                device_id_hash(expected_peer_id),
                local_vrts_caps(allow_fast_input, false),
            )
        }
        TailscaleAuthMode::Tofu {
            expected_peer_id, ..
        } => match expected_peer_id.as_deref().map(str::trim) {
            Some(pid) if !pid.is_empty() => (
                device_id_hash(pid),
                local_vrts_caps(allow_fast_input, false),
            ),
            _ => ([0u8; 16], local_vrts_caps(allow_fast_input, true)),
        },
    };

    let sock = Arc::new(bind_client_udp_socket_for_target(target, allow_non_ts_target).await?);

    let mut client_nonce = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut client_nonce);
    let hello_pkt = encode_hello(&VrtsHello {
        client_nonce,
        target_device_id_hash,
        client_caps,
    });

    // Phase 1: VRTS1_HELLO -> VRTS1_ACCEPT
    let deadline = time::Instant::now() + handshake_timeout;
    let mut recv_buf = [0u8; 256];
    let mut retry_tick = time::interval(HELLO_RETRY_INTERVAL);
    retry_tick.set_missed_tick_behavior(time::MissedTickBehavior::Delay);

    let (accept, session_addr) = loop {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            return Err(TailscaleDirectError::Timeout(
                "no VRTS1_ACCEPT before handshake deadline".to_owned(),
            ));
        }

        tokio::select! {
            _ = retry_tick.tick() => {
                if let Err(err) = sock.send_to(&hello_pkt, target).await {
                    log::trace!("VRTS1_HELLO send error: {err}");
                }
            }
            _ = time::sleep(rem) => {
                return Err(TailscaleDirectError::Timeout(
                    "no VRTS1_ACCEPT before handshake deadline".to_owned(),
                ));
            }
            res = sock.recv_from(&mut recv_buf) => {
                let Ok((n, from)) = res else {
                    continue;
                };
                if from.ip() != target.ip() {
                    continue;
                }
                let Some(acc) = decode_accept(&recv_buf[..n]) else {
                    continue;
                };
                if acc.session_port < 1024 || from.port() != acc.session_port {
                    continue;
                }
                if !ct_eq(&acc.echo_client_nonce, &client_nonce) {
                    continue;
                }
                break (acc, from);
            }
        }
    };

    // Fail-fast PK check before even sending VRTS1_GO or establishing KCP.
    if accept.host_sign_pk.iter().all(|&b| b == 0) {
        return Err(TailscaleDirectError::IdentityVerificationFailed(
            "host advertised all-zero Ed25519 public key".to_owned(),
        ));
    }
    match &auth {
        TailscaleAuthMode::Pinned {
            expected_peer_id,
            pinned_pk,
        } => {
            if !ct_eq(&accept.host_sign_pk, pinned_pk) {
                return Err(TailscaleDirectError::PublicKeyChanged {
                    peer_id: expected_peer_id.clone(),
                    expected_fp: pk_fingerprint_short(pinned_pk),
                    observed_fp: pk_fingerprint_short(&accept.host_sign_pk),
                });
            }
        }
        TailscaleAuthMode::Tofu {
            expected_peer_id: Some(expected_pid),
            ..
        } if !expected_pid.trim().is_empty() => {
            if let Some(existing_pk) = cache.get_pinned_pk(expected_pid) {
                if !ct_eq(&existing_pk, &accept.host_sign_pk) {
                    return Err(TailscaleDirectError::PublicKeyChanged {
                        peer_id: expected_pid.trim().to_owned(),
                        expected_fp: pk_fingerprint_short(&existing_pk),
                        observed_fp: pk_fingerprint_short(&accept.host_sign_pk),
                    });
                }
            }
        }
        TailscaleAuthMode::Tofu { .. } => {}
    }

    // Phase 2: Lock 4-tuple on ephemeral session port + send VRTS1_GO twice + open KcpStream
    sock.connect(session_addr)
        .await
        .map_err(|e| TailscaleDirectError::Io(e.to_string()))?;
    let go_pkt = encode_go(&VrtsGo {
        echo_server_nonce: accept.server_nonce,
    });
    sock.send(&go_pkt)
        .await
        .map_err(|e| TailscaleDirectError::Io(e.to_string()))?;
    time::sleep(GO_RETRANSMIT_DELAY).await;
    let _ = sock.send(&go_pkt).await;

    let negotiated_options = negotiate_tailscale_kcp_options(client_caps, accept.server_caps);
    let kcp_timeout = handshake_timeout.max(KCP_CONNECT_TIMEOUT);
    let (kcp, mut stream) = KcpStream::connect_with_vibe_options(
        sock,
        kcp_timeout,
        KcpTuningProfile::VibeP2p,
        negotiated_options,
    )
    .await
    .map_err(|e| TailscaleDirectError::HandshakeFailed(format!("KCP connect failed: {e}")))?;

    // Phase 3: Fail-closed SignedId verification -> (optional TOFU gate) -> PublicKey + NaCl E2EE
    let host_observed_ts_path = ts_path_from_wire(accept.host_observed_ts_path);
    let derp_region = decode_derp_region(&accept.derp_region_code);

    let signed_id_bytes = time::timeout(SIGNED_ID_READ_TIMEOUT, stream.next())
        .await
        .map_err(|_| TailscaleDirectError::Timeout("timed out waiting for host SignedId".to_owned()))?
        .ok_or_else(|| {
            TailscaleDirectError::IdentityVerificationFailed(
                "connection closed before host SignedId".to_owned(),
            )
        })?
        .map_err(|e| TailscaleDirectError::Io(e.to_string()))?;

    let msg_in = Message::parse_from_bytes(&signed_id_bytes).map_err(|_| {
        TailscaleDirectError::IdentityVerificationFailed("malformed SignedId frame".to_owned())
    })?;
    let Some(message::Union::SignedId(si)) = msg_in.union else {
        return Err(TailscaleDirectError::IdentityVerificationFailed(
            "expected SignedId from host, refusing plaintext downgrade".to_owned(),
        ));
    };

    let (verified_peer_id, verified_sign_pk, their_pk_b, kx_version, is_tofu_mode) = match auth {
        TailscaleAuthMode::Pinned {
            expected_peer_id,
            pinned_pk,
        } => {
            let sign_pk = sign::PublicKey(pinned_pk);
            let (id, their_pk_b, _signed_fp, kx_version) =
                crate::decode_id_pk_dtls(&si.id, &sign_pk).map_err(|_| {
                    TailscaleDirectError::IdentityVerificationFailed(
                        "SignedId Ed25519 signature mismatch against pinned key".to_owned(),
                    )
                })?;
            if id != expected_peer_id {
                return Err(TailscaleDirectError::IdentityVerificationFailed(format!(
                    "SignedId peer_id mismatch (expected={expected_peer_id}, observed={id})"
                )));
            }
            (id, pinned_pk, their_pk_b, kx_version, false)
        }
        TailscaleAuthMode::Tofu {
            expected_peer_id,
            timeout: tofu_timeout,
            on_request,
        } => {
            // Verify SignedId against accept.host_sign_pk proving Ed25519 private key possession.
            let candidate_pk = accept.host_sign_pk;
            let sign_pk = sign::PublicKey(candidate_pk);
            let (id, their_pk_b, _signed_fp, kx_version) =
                crate::decode_id_pk_dtls(&si.id, &sign_pk).map_err(|_| {
                    TailscaleDirectError::IdentityVerificationFailed(
                        "SignedId signature failed against host_sign_pk".to_owned(),
                    )
                })?;
            if id.trim().is_empty() {
                return Err(TailscaleDirectError::IdentityVerificationFailed(
                    "host SignedId contained empty peer_id".to_owned(),
                ));
            }
            if let Some(exp) = expected_peer_id.as_deref().map(str::trim) {
                if !exp.is_empty() && id != exp {
                    return Err(TailscaleDirectError::IdentityVerificationFailed(format!(
                        "SignedId peer_id mismatch (expected={exp}, observed={id})"
                    )));
                }
            }

            // Fail-closed: if this verified peer_id already has a DIFFERENT pinned key, block!
            if let Some(existing_pk) = cache.get_pinned_pk(&id) {
                if !ct_eq(&existing_pk, &candidate_pk) {
                    return Err(TailscaleDirectError::PublicKeyChanged {
                        peer_id: id,
                        expected_fp: pk_fingerprint_short(&existing_pk),
                        observed_fp: pk_fingerprint_short(&candidate_pk),
                    });
                }
            }

            // Suspend on user TOFU confirmation gate exposing masked IP + short fingerprint.
            let trace_id = format!("vrts-tofu-{}", Uuid::new_v4().simple());
            let (decision_rx, _guard) = tofu_registry.register_pending(trace_id.clone())?;
            let req = TofuRequest {
                trace_id,
                peer_id: id.clone(),
                ts_ip_masked: mask_tailscale_ip(target.ip()),
                pk_fingerprint: pk_fingerprint_short(&candidate_pk),
                host_observed_ts_path,
            };
            (on_request)(req);

            match time::timeout(tofu_timeout, decision_rx).await {
                Ok(Ok(true)) => {}
                Ok(Ok(false)) | Ok(Err(_)) => {
                    return Err(TailscaleDirectError::TofuRejected { peer_id: id });
                }
                Err(_) => {
                    return Err(TailscaleDirectError::TofuTimeout { peer_id: id });
                }
            }

            (id, candidate_pk, their_pk_b, kx_version, true)
        }
    };

    // Complete NaCl PublicKey exchange and enforce split-key E2EE.
    let (asymmetric_value, symmetric_value, key) = crate::create_symmetric_key_msg(their_pk_b);
    let picked = kx_version_for(kx_version);
    let mut msg_out = Message::new();
    msg_out.set_public_key(PublicKey {
        asymmetric_value: asymmetric_value.clone(),
        symmetric_value,
        kx_version: picked,
        ..Default::default()
    });
    time::timeout(PUBLIC_KEY_SEND_TIMEOUT, stream.send(&msg_out))
        .await
        .map_err(|_| TailscaleDirectError::Timeout("timed out sending PublicKey".to_owned()))?
        .map_err(|e| TailscaleDirectError::Io(e.to_string()))?;

    let key_mat = FastInputKeyMaterial::from_handshake(&key, &asymmetric_value, &their_pk_b);
    stream
        .set_negotiated_key(
            key,
            true,
            &KxTranscript {
                initiator_pk: &asymmetric_value,
                responder_pk: &their_pk_b,
                advertised: kx_version,
                picked,
            },
        )
        .map_err(|e| {
            TailscaleDirectError::IdentityVerificationFailed(format!(
                "failed to install negotiated E2EE key: {e}"
            ))
        })?;

    if !stream.is_secured() {
        return Err(TailscaleDirectError::IdentityVerificationFailed(
            "stream failed to enter secured E2EE state".to_owned(),
        ));
    }

    if let Some(ref km) = key_mat {
        kcp.arm_fast_input(km, true);
        kcp.arm_video_channel(km, true);
    }

    // Pin/refresh cache ONLY after stream.is_secured() == true.
    let cache_trust = if is_tofu_mode {
        TrustSource::TofuUserApproved
    } else {
        // Passing TofuUserApproved preserves existing RsPkVerified without promoting Tofu entries.
        TrustSource::TofuUserApproved
    };
    let merged_ips = merge_peer_tailscale_ips(cache, &verified_peer_id, target.ip());
    if let Err(err) = cache.upsert_verified(
        stream.is_secured(),
        &verified_peer_id,
        &verified_sign_pk,
        &merged_ips,
        target.port(),
        None,
        "",
        cache_trust,
    ) {
        if let CacheUpsertError::PublicKeyChanged {
            peer_id,
            existing_fingerprint,
            candidate_fingerprint,
        } = err
        {
            return Err(TailscaleDirectError::PublicKeyChanged {
                peer_id,
                expected_fp: existing_fingerprint,
                observed_fp: candidate_fingerprint,
            });
        }
        return Err(TailscaleDirectError::IdentityVerificationFailed(
            err.to_string(),
        ));
    }

    Ok(TailscaleDirectConnection {
        stream,
        kcp,
        peer_id: verified_peer_id,
        peer_sign_pk: verified_sign_pk,
        peer_addr: session_addr,
        host_observed_ts_path,
        derp_region,
        negotiated_options,
    })
}

fn merge_peer_tailscale_ips(
    cache: &TailscalePeerCache,
    peer_id: &str,
    active_ip: IpAddr,
) -> Vec<IpAddr> {
    let mut merged = vec![active_ip];
    if let Some(existing) = cache.get(peer_id) {
        for ip in existing.parsed_tailscale_ips() {
            if ip != active_ip && !merged.contains(&ip) {
                merged.push(ip);
            }
        }
    }
    merged
}

/// Completes the controlled-side ephemeral `VRTS1` session socket handshake:
/// sends `VRTS1_ACCEPT` strictly ONCE on the connected session socket (`81 / 128 = 0.63x < 1x`
/// anti-amplification), waits for `VRTS1_GO` (verifying `server_nonce`), skips duplicate
/// `VRTS1_GO`, and hands the socket to `KcpStream`.
pub async fn complete_controlled_vrts1_session(
    session_sock: Arc<UdpSocket>,
    client_addr: SocketAddr,
    expected_server_nonce: [u8; 16],
    accept_bytes: [u8; VRTS_ACCEPT_LEN],
    kcp_opts: KcpVibeOptions,
    go_timeout: Duration,
    kcp_timeout: Duration,
) -> ResultType<(KcpStream, Stream)> {
    session_sock.connect(client_addr).await?;
    session_sock.send(&accept_bytes).await?;

    let deadline = time::Instant::now() + go_timeout;
    let mut buf = [0u8; 2048];
    let mut got_go = false;

    while !got_go {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            bail!("VRTS1_GO timeout on controlled session socket");
        }
        match time::timeout(rem, session_sock.recv(&mut buf)).await {
            Ok(Ok(n)) => {
                if let Some(go) = decode_go(&buf[..n]) {
                    if ct_eq(&go.echo_server_nonce, &expected_server_nonce) {
                        got_go = true;
                    }
                }
            }
            Ok(Err(err)) => return Err(err.into()),
            Err(_) => bail!("VRTS1_GO timeout on controlled session socket"),
        }
    }

    // Peek briefly for the first KCP init packet while skipping duplicate VRTS1_GO packets.
    let peek_deadline = time::Instant::now() + INIT_PKT_PEEK_WINDOW;
    let mut init_packet: Option<BytesMut> = None;
    loop {
        let rem = peek_deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            break;
        }
        match time::timeout(rem, session_sock.recv(&mut buf)).await {
            Ok(Ok(n)) if n > 0 => {
                if is_vrts_go_packet(&buf[..n]) {
                    continue;
                }
                init_packet = Some(BytesMut::from(&buf[..n]));
                break;
            }
            Ok(Ok(_)) => continue,
            Ok(Err(err)) => return Err(anyhow!("VRTS1 session socket recv error: {err}")),
            Err(_) => break,
        }
    }

    KcpStream::accept_with_vibe_options(
        session_sock,
        kcp_timeout,
        init_packet,
        KcpTuningProfile::VibeP2p,
        kcp_opts,
    )
    .await
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use base::message_proto::SignedId;
    use bytes::Bytes;
    use hbb_common::{
        rendezvous_proto::IdPk,
        sodiumoxide::crypto::box_,
        tcp::{self, Encrypt},
    };

    /// Test-only replica of `crate::server::identity_handshake` using an isolated Ed25519 keypair
    /// so parallel loopback tests never touch global `Config`.
    pub(crate) async fn run_test_host_identity_handshake(
        stream: &mut Stream,
        kcp: &KcpStream,
        host_peer_id: &str,
        host_sk: &sign::SecretKey,
    ) -> ResultType<()> {
        let (our_pk_b, our_sk_b) = box_::gen_keypair();
        let advertised = tcp::KX_VERSION_LATEST;
        let mut msg_out = Message::new();
        msg_out.set_signed_id(SignedId {
            id: sign::sign(
                &IdPk {
                    id: host_peer_id.to_owned(),
                    pk: Bytes::from(our_pk_b.0.to_vec()),
                    dtls_fingerprint: String::new(),
                    kx_version: advertised,
                    ..Default::default()
                }
                .write_to_bytes()
                .unwrap_or_default(),
                host_sk,
            )
            .into(),
            ..Default::default()
        });
        stream.send(&msg_out).await?;

        let Some(res) = time::timeout(Duration::from_secs(5), stream.next()).await? else {
            bail!("test host closed before PublicKey");
        };
        let bytes = res?;
        let msg_in = Message::parse_from_bytes(&bytes)?;
        let Some(message::Union::PublicKey(pk)) = msg_in.union else {
            bail!("test host expected PublicKey");
        };
        let key = Encrypt::decode(&pk.symmetric_value, &pk.asymmetric_value, &our_sk_b)?;
        let key_mat = FastInputKeyMaterial::from_handshake(&key, &pk.asymmetric_value, &our_pk_b.0);
        stream.set_negotiated_key(
            key,
            false,
            &KxTranscript {
                initiator_pk: &pk.asymmetric_value,
                responder_pk: &our_pk_b.0,
                advertised,
                picked: pk.kx_version,
            },
        )?;
        if stream.is_secured() {
            if let Some(ref km) = key_mat {
                kcp.arm_fast_input(km, false);
                kcp.arm_video_channel(km, false);
            }
        }
        Ok(())
    }

    #[test]
    fn wire_codec_roundtrip_and_anti_amplification_bounds() {
        assert_eq!(VRTS_HELLO_MIN_LEN, 128);
        assert_eq!(VRTS_ACCEPT_LEN, 81);
        assert!(VRTS_ACCEPT_LEN <= 96);
        assert!(VRTS_ACCEPT_LEN < VRTS_HELLO_MIN_LEN);
        assert_eq!(VRTS_GO_LEN, 22);

        let hello = VrtsHello {
            client_nonce: [0xA5; 16],
            target_device_id_hash: device_id_hash("900111222"),
            client_caps: VRTS_DEFAULT_CAPS,
        };
        let enc_h = encode_hello(&hello);
        assert_eq!(enc_h.len(), VRTS_HELLO_MIN_LEN);
        assert_eq!(decode_hello(&enc_h), Some(hello));
        // Anti-amplification: reject packets shorter than 128 B.
        assert_eq!(decode_hello(&enc_h[..127]), None);
        assert_eq!(decode_hello(&enc_h[..42]), None);

        let accept = VrtsAccept {
            echo_client_nonce: [0xA5; 16],
            server_nonce: [0x5A; 16],
            session_port: 51234,
            host_observed_ts_path: ts_path_to_wire(TailscalePeerPath::Direct),
            derp_region_code: encode_derp_region("hkg"),
            server_caps: VRTS_DEFAULT_CAPS,
            host_sign_pk: [0x33; 32],
        };
        let enc_a = encode_accept(&accept);
        assert_eq!(enc_a.len(), VRTS_ACCEPT_LEN);
        assert_eq!(decode_accept(&enc_a), Some(accept));
        assert_eq!(decode_derp_region(&accept.derp_region_code).as_deref(), Some("hkg"));
        assert_eq!(decode_accept(&enc_a[..80]), None);

        // Invalid path code (>3) rejected.
        let mut bad_accept = enc_a;
        bad_accept[40] = 4;
        assert_eq!(decode_accept(&bad_accept), None);

        let go = VrtsGo {
            echo_server_nonce: [0x5A; 16],
        };
        let enc_g = encode_go(&go);
        assert_eq!(enc_g.len(), VRTS_GO_LEN);
        assert!(is_vrts_go_packet(&enc_g));
        assert_eq!(decode_go(&enc_g), Some(go));
        assert_eq!(decode_go(&enc_g[..21]), None);
    }

    #[test]
    fn kcp_options_negotiation_sets_mtu_1160() {
        let opts = negotiate_tailscale_kcp_options_with_local_video_udp(
            VRTS_DEFAULT_CAPS,
            VRTS_DEFAULT_CAPS,
            true,
        );
        assert_eq!(opts.mtu_override, Some(TAILSCALE_KCP_MTU));
        assert!(opts.fec_enabled);
        assert!(opts.fast_input_enabled);
        assert!(opts.video_udp_enabled);

        let no_vid = negotiate_tailscale_kcp_options_with_local_video_udp(
            VRTS_DEFAULT_CAPS,
            VRTS_DEFAULT_CAPS,
            false,
        );
        assert_eq!(no_vid.mtu_override, Some(TAILSCALE_KCP_MTU));
        assert!(!no_vid.video_udp_enabled);
        assert!(no_vid.fast_input_enabled);
    }

    #[tokio::test]
    async fn loopback_vrts1_pinned_e2ee_and_bidirectional_messages() {
        let (host_pk, host_sk) = sign::gen_keypair();
        let host_id = "900777001";
        let expected_hash = device_id_hash(host_id);

        let listen_sock = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let listen_addr = listen_sock.local_addr().unwrap();

        let host_task = tokio::spawn(async move {
            let mut buf = [0u8; 512];
            let (n, client_addr) = listen_sock.recv_from(&mut buf).await.unwrap();
            let hello = decode_hello(&buf[..n]).expect("valid VRTS1_HELLO");
            assert!(ct_eq(&hello.target_device_id_hash, &expected_hash));

            let session_sock = Arc::new(
                UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
                    .await
                    .unwrap(),
            );
            let session_port = session_sock.local_addr().unwrap().port();
            let server_nonce = [0x77; 16];
            let server_caps = VRTS_DEFAULT_CAPS;
            let accept = encode_accept(&VrtsAccept {
                echo_client_nonce: hello.client_nonce,
                server_nonce,
                session_port,
                host_observed_ts_path: ts_path_to_wire(TailscalePeerPath::Direct),
                derp_region_code: [0u8; 4],
                server_caps,
                host_sign_pk: host_pk.0,
            });
            let kcp_opts = negotiate_tailscale_kcp_options(hello.client_caps, server_caps);
            let (kcp, mut stream) = complete_controlled_vrts1_session(
                session_sock,
                client_addr,
                server_nonce,
                accept,
                kcp_opts,
                Duration::from_secs(3),
                Duration::from_secs(5),
            )
            .await
            .expect("host VRTS1 session accept");

            run_test_host_identity_handshake(&mut stream, &kcp, host_id, &host_sk)
                .await
                .expect("host identity handshake");
            assert!(stream.is_secured(), "host stream MUST be E2EE secured");

            // Bidirectional encrypted application message exchange (NaCl split-key E2EE).
            let raw_in = stream
                .next_timeout(3_000)
                .await
                .expect("recv encrypted client msg")
                .expect("decrypt client msg");
            let parsed_in = Message::parse_from_bytes(&raw_in).expect("parse client msg");
            assert!(matches!(
                parsed_in.union,
                Some(message::Union::TestDelay(td)) if td.time == 1001
            ));
            let mut reply_msg = Message::new();
            reply_msg.set_test_delay(base::message_proto::TestDelay {
                time: 2002,
                ..Default::default()
            });
            stream.send(&reply_msg).await.expect("send encrypted host reply");
            // Keep kcp alive briefly so client receives the KCP packet cleanly.
            time::sleep(Duration::from_millis(80)).await;
        });

        let cache = TailscalePeerCache::new_in_memory();
        let tofu = TofuPendingRegistry::new();
        let mut conn = dial_vrts1_and_secure_for_test(
            listen_addr,
            TailscaleAuthMode::Pinned {
                expected_peer_id: host_id.to_owned(),
                pinned_pk: host_pk.0,
            },
            true,
            Duration::from_secs(3),
            &cache,
            &tofu,
        )
        .await
        .expect("controller pinned VRTS1 connect");

        assert!(conn.stream.is_secured(), "controller stream MUST be E2EE secured");
        assert_eq!(conn.peer_id, host_id);
        assert_eq!(conn.peer_sign_pk, host_pk.0);
        assert_eq!(conn.host_observed_ts_path, TailscalePeerPath::Direct);
        assert_eq!(conn.negotiated_options.mtu_override, Some(TAILSCALE_KCP_MTU));

        let mut req_msg = Message::new();
        req_msg.set_test_delay(base::message_proto::TestDelay {
            time: 1001,
            ..Default::default()
        });
        conn.stream
            .send(&req_msg)
            .await
            .expect("send encrypted app message");
        let reply = conn
            .stream
            .next_timeout(3_000)
            .await
            .expect("recv encrypted host reply")
            .expect("decrypt host reply");
        let parsed_reply = Message::parse_from_bytes(&reply).expect("parse host reply");
        assert!(matches!(
            parsed_reply.union,
            Some(message::Union::TestDelay(td)) if td.time == 2002
        ));

        host_task.await.unwrap();
    }

    #[tokio::test]
    async fn pinned_pk_mismatch_fails_closed_without_plaintext_or_cache_overwrite() {
        let (pinned_pk, _pinned_sk) = sign::gen_keypair();
        let (rogue_pk, _rogue_sk) = sign::gen_keypair();
        let host_id = "900777002";

        let cache = TailscalePeerCache::new_in_memory();
        cache
            .upsert_verified(
                true,
                host_id,
                &pinned_pk.0,
                &[IpAddr::V4(Ipv4Addr::new(100, 64, 0, 22))],
                21120,
                None,
                "trusted-mac",
                TrustSource::RsPkVerified,
            )
            .unwrap();

        let listen_sock = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let listen_addr = listen_sock.local_addr().unwrap();

        let rogue_host = tokio::spawn(async move {
            let mut buf = [0u8; 512];
            let (n, client_addr) = listen_sock.recv_from(&mut buf).await.unwrap();
            let hello = decode_hello(&buf[..n]).unwrap();
            let session_sock =
                UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
                    .await
                    .unwrap();
            let session_port = session_sock.local_addr().unwrap().port();
            let accept = encode_accept(&VrtsAccept {
                echo_client_nonce: hello.client_nonce,
                server_nonce: [0x22; 16],
                session_port,
                host_observed_ts_path: 1,
                derp_region_code: [0u8; 4],
                server_caps: VRTS_DEFAULT_CAPS,
                host_sign_pk: rogue_pk.0,
            });
            session_sock.send_to(&accept, client_addr).await.unwrap();
        });

        let tofu = TofuPendingRegistry::new();
        let res = dial_vrts1_and_secure_for_test(
            listen_addr,
            TailscaleAuthMode::Pinned {
                expected_peer_id: host_id.to_owned(),
                pinned_pk: pinned_pk.0,
            },
            true,
            Duration::from_secs(2),
            &cache,
            &tofu,
        )
        .await;

        assert!(matches!(
            res,
            Err(TailscaleDirectError::PublicKeyChanged {
                ref peer_id,
                ref expected_fp,
                ref observed_fp,
            }) if peer_id == host_id
                && expected_fp == &pk_fingerprint_short(&pinned_pk.0)
                && observed_fp == &pk_fingerprint_short(&rogue_pk.0)
        ));
        // Cache MUST remain untouched.
        assert_eq!(cache.get_pinned_pk(host_id), Some(pinned_pk.0));
        rogue_host.await.unwrap();
    }

    async fn spawn_one_shot_vrts1_host(
        host_id: &'static str,
        host_pk: sign::PublicKey,
        host_sk: sign::SecretKey,
    ) -> (SocketAddr, tokio::task::JoinHandle<bool>) {
        let listen_sock = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let listen_addr = listen_sock.local_addr().unwrap();
        let handle = tokio::spawn(async move {
            let mut buf = [0u8; 512];
            let Ok(Ok((n, client_addr))) =
                time::timeout(Duration::from_secs(3), listen_sock.recv_from(&mut buf)).await
            else {
                return false;
            };
            let Some(hello) = decode_hello(&buf[..n]) else {
                return false;
            };
            let session_sock = Arc::new(
                UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
                    .await
                    .unwrap(),
            );
            let session_port = session_sock.local_addr().unwrap().port();
            let server_nonce = [0x88; 16];
            let accept = encode_accept(&VrtsAccept {
                echo_client_nonce: hello.client_nonce,
                server_nonce,
                session_port,
                host_observed_ts_path: ts_path_to_wire(TailscalePeerPath::Direct),
                derp_region_code: [0u8; 4],
                server_caps: VRTS_DEFAULT_CAPS,
                host_sign_pk: host_pk.0,
            });
            let kcp_opts = negotiate_tailscale_kcp_options(hello.client_caps, VRTS_DEFAULT_CAPS);
            let Ok((kcp, mut stream)) = complete_controlled_vrts1_session(
                session_sock,
                client_addr,
                server_nonce,
                accept,
                kcp_opts,
                Duration::from_secs(2),
                Duration::from_secs(3),
            )
            .await
            else {
                return false;
            };
            run_test_host_identity_handshake(&mut stream, &kcp, host_id, &host_sk)
                .await
                .is_ok()
                && stream.is_secured()
        });
        (listen_addr, handle)
    }

    #[tokio::test]
    async fn tofu_approve_pins_reject_does_not_pin_and_mismatched_cache_fails_closed() {
        let (host_pk, host_sk) = sign::gen_keypair();
        let host_id = "900777003";

        // 1. TOFU Approve -> succeeds, E2EE secured, and pins key in cache.
        let (addr1, host1) = spawn_one_shot_vrts1_host(host_id, host_pk, host_sk.clone()).await;
        let cache = TailscalePeerCache::new_in_memory();
        let tofu = Arc::new(TofuPendingRegistry::new());
        let tofu_cb = tofu.clone();
        let expected_fp = pk_fingerprint_short(&host_pk.0);
        let fp_check = expected_fp.clone();
        let conn = dial_vrts1_and_secure_for_test(
            addr1,
            TailscaleAuthMode::Tofu {
                expected_peer_id: None,
                timeout: Duration::from_secs(3),
                on_request: Arc::new(move |req| {
                    assert_eq!(req.peer_id, host_id);
                    assert_eq!(req.pk_fingerprint, fp_check);
                    assert!(!req.ts_ip_masked.contains("127.0.0.1"));
                    assert!(tofu_cb.resolve_decision(&req.trace_id, true));
                }),
            },
            true,
            Duration::from_secs(3),
            &cache,
            &tofu,
        )
        .await
        .expect("TOFU approve should succeed");
        assert!(conn.stream.is_secured());
        assert_eq!(cache.get_pinned_pk(host_id), Some(host_pk.0));
        assert_eq!(tofu.pending_count(), 0);
        assert!(host1.await.unwrap());

        // 2. TOFU Reject -> fails closed without pinning in fresh cache.
        let (addr2, host2) = spawn_one_shot_vrts1_host(host_id, host_pk, host_sk.clone()).await;
        let fresh_cache = TailscalePeerCache::new_in_memory();
        let tofu_reject_cb = tofu.clone();
        let reject_res = dial_vrts1_and_secure_for_test(
            addr2,
            TailscaleAuthMode::Tofu {
                expected_peer_id: None,
                timeout: Duration::from_secs(3),
                on_request: Arc::new(move |req| {
                    assert!(tofu_reject_cb.resolve_decision(&req.trace_id, false));
                }),
            },
            true,
            Duration::from_secs(3),
            &fresh_cache,
            &tofu,
        )
        .await;
        assert!(matches!(
            reject_res,
            Err(TailscaleDirectError::TofuRejected { ref peer_id }) if peer_id == host_id
        ));
        assert!(fresh_cache.get_pinned_pk(host_id).is_none());
        assert_eq!(tofu.pending_count(), 0);
        let _ = host2.await;

        // 3. Existing pinned key mismatch MUST fail closed even in TOFU mode (unknown expected_peer_id)!
        let (rogue_pk, rogue_sk) = sign::gen_keypair();
        let (addr3, host3) = spawn_one_shot_vrts1_host(host_id, rogue_pk, rogue_sk).await;
        let prompt_fired = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let prompt_fired_cb = prompt_fired.clone();
        let mismatch_res = dial_vrts1_and_secure_for_test(
            addr3,
            TailscaleAuthMode::Tofu {
                expected_peer_id: None,
                timeout: Duration::from_secs(2),
                on_request: Arc::new(move |_req| {
                    prompt_fired_cb.store(true, std::sync::atomic::Ordering::SeqCst);
                }),
            },
            true,
            Duration::from_secs(3),
            &cache, // already has host_pk pinned for host_id!
            &tofu,
        )
        .await;
        assert!(matches!(
            mismatch_res,
            Err(TailscaleDirectError::PublicKeyChanged { ref peer_id, .. }) if peer_id == host_id
        ));
        assert!(
            !prompt_fired.load(std::sync::atomic::Ordering::SeqCst),
            "mismatched existing pinned key must fail closed before TOFU prompt"
        );
        assert_eq!(cache.get_pinned_pk(host_id), Some(host_pk.0));
        let _ = host3.await;
    }

    #[tokio::test]
    async fn single_hello_without_go_sends_strictly_one_accept_anti_amplification() {
        let (host_pk, _host_sk) = sign::gen_keypair();
        let host_id = "900777004";

        let listen_sock = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();
        let listen_addr = listen_sock.local_addr().unwrap();
        let client_sock = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .unwrap();

        let go_timeout = Duration::from_millis(550);
        let host_task = tokio::spawn(async move {
            let mut buf = [0u8; 512];
            let (n, client_addr) = listen_sock.recv_from(&mut buf).await.unwrap();
            let hello = decode_hello(&buf[..n]).expect("valid VRTS1_HELLO");

            let session_sock = Arc::new(
                UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
                    .await
                    .unwrap(),
            );
            let session_port = session_sock.local_addr().unwrap().port();
            let server_nonce = [0x44; 16];
            let accept = encode_accept(&VrtsAccept {
                echo_client_nonce: hello.client_nonce,
                server_nonce,
                session_port,
                host_observed_ts_path: ts_path_to_wire(TailscalePeerPath::Direct),
                derp_region_code: [0u8; 4],
                server_caps: VRTS_DEFAULT_CAPS,
                host_sign_pk: host_pk.0,
            });
            let kcp_opts = negotiate_tailscale_kcp_options(hello.client_caps, VRTS_DEFAULT_CAPS);
            complete_controlled_vrts1_session(
                session_sock,
                client_addr,
                server_nonce,
                accept,
                kcp_opts,
                go_timeout,
                Duration::from_secs(2),
            )
            .await
        });

        let hello_pkt = encode_hello(&VrtsHello {
            client_nonce: [0x99; 16],
            target_device_id_hash: device_id_hash(host_id),
            client_caps: VRTS_DEFAULT_CAPS,
        });
        assert_eq!(hello_pkt.len(), VRTS_HELLO_MIN_LEN);
        client_sock.send_to(&hello_pkt, listen_addr).await.unwrap();

        // Intentionally never send VRTS1_GO; collect every datagram until past go_timeout.
        let mut accept_count = 0usize;
        let mut total_bytes = 0usize;
        let mut recv_buf = [0u8; 512];
        let collect_deadline = time::Instant::now() + go_timeout + Duration::from_millis(120);
        loop {
            let rem = collect_deadline.saturating_duration_since(time::Instant::now());
            if rem.is_zero() {
                break;
            }
            match time::timeout(rem, client_sock.recv_from(&mut recv_buf)).await {
                Ok(Ok((n, _from))) => {
                    assert!(
                        decode_accept(&recv_buf[..n]).is_some(),
                        "unexpected non-ACCEPT datagram"
                    );
                    accept_count += 1;
                    total_bytes += n;
                }
                Ok(Err(err)) => panic!("unexpected recv error: {err}"),
                Err(_) => break,
            }
        }

        assert_eq!(accept_count, 1, "MUST send strictly 1 VRTS1_ACCEPT per HELLO");
        assert_eq!(total_bytes, VRTS_ACCEPT_LEN);
        assert!(
            total_bytes < VRTS_HELLO_MIN_LEN,
            "strict < 1x anti-amplification violated: {total_bytes} >= {VRTS_HELLO_MIN_LEN}"
        );
        assert!(
            host_task.await.unwrap().is_err(),
            "controlled session must time out when VRTS1_GO is never sent"
        );
    }

    #[tokio::test]
    async fn ipv4_dial_upsert_preserves_previously_cached_tailscale_ipv6() {
        let (host_pk, host_sk) = sign::gen_keypair();
        let host_id = "900777005";
        let ts_v4 = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 55));
        let ts_v6 = IpAddr::V6(Ipv6Addr::new(0xfd7a, 0x115c, 0xa1e0, 0, 0, 0, 0, 0x55));

        let cache = TailscalePeerCache::new_in_memory();
        cache
            .upsert_verified(
                true,
                host_id,
                &host_pk.0,
                &[ts_v6],
                21120,
                Some("node-dual-stack"),
                "dual-stack-mac",
                TrustSource::RsPkVerified,
            )
            .unwrap();

        // 1. Direct IPv4 upsert merges with existing IPv6: IPv4 first, IPv6 preserved & deduped.
        let merged = merge_peer_tailscale_ips(&cache, host_id, ts_v4);
        assert_eq!(merged, vec![ts_v4, ts_v6]);
        cache
            .upsert_verified(
                true,
                host_id,
                &host_pk.0,
                &merged,
                21120,
                None,
                "",
                TrustSource::TofuUserApproved,
            )
            .unwrap();
        let entry = cache.get(host_id).expect("cached entry");
        assert_eq!(entry.parsed_tailscale_ips(), vec![ts_v4, ts_v6]);

        // Re-merging IPv4 when both IPv4 and IPv6 are already cached stays deduplicated with IPv4 first.
        let merged_again = merge_peer_tailscale_ips(&cache, host_id, ts_v4);
        assert_eq!(merged_again, vec![ts_v4, ts_v6]);

        // 2. Full dial_vrts1_and_secure_for_test also preserves previously cached dual-stack IPs.
        let (addr, host_handle) = spawn_one_shot_vrts1_host(host_id, host_pk, host_sk).await;
        let tofu = TofuPendingRegistry::new();
        let conn = dial_vrts1_and_secure_for_test(
            addr,
            TailscaleAuthMode::Pinned {
                expected_peer_id: host_id.to_owned(),
                pinned_pk: host_pk.0,
            },
            true,
            Duration::from_secs(3),
            &cache,
            &tofu,
        )
        .await
        .expect("pinned dial should succeed");
        assert!(conn.stream.is_secured());
        assert!(host_handle.await.unwrap());
        let after_dial = cache.get(host_id).expect("cached entry after dial");
        assert_eq!(after_dial.parsed_tailscale_ips(), vec![ts_v4, ts_v6]);
    }
}

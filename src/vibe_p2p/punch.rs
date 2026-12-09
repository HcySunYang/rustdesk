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
    rand::{self, RngCore},
    tokio::{
        self,
        net::UdpSocket,
        sync::{mpsc, watch, Mutex, OwnedSemaphorePermit, Semaphore},
        time,
    },
    webrtc::WebRTCStream,
    ResultType, Stream,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex as StdMutex,
    },
    time::{Duration, Instant},
};
use uuid::Uuid;

use super::{
    nat_probe::{collect_lan_candidates, LocalNatProfile, NatProfileCache},
    signaling::{
        NatProfilePayload, SignalEnvelope, SignalSession, UpnpMappedPayload,
        MAX_TRICKLE_ICE_PER_SESSION,
    },
    upnp::{try_map_udp_port, PortMappingGuard},
};
use crate::kcp_stream::KcpStream;
#[cfg(not(target_os = "ios"))]
use crate::server::{ConnectionMeta, ServerPtr};

pub const PUNCH_MAGIC: [u8; 4] = *b"VRP1";
pub const PUNCH_KIND_SYN: u8 = 1;
pub const PUNCH_KIND_ACK: u8 = 2;
pub const PUNCH_PACKET_LEN: usize = 36;
const PUNCH_NONCE_LEN: usize = 15;
const PUNCH_TAG_LEN: usize = 16;
const PUNCH_SECRET_LEN: usize = 32;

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

/// RAII guard that calls `WebRTCStream::close_detached()` if dropped before adoption.
struct WebRtcGuard(Option<WebRTCStream>);

impl WebRtcGuard {
    fn new(stream: WebRTCStream) -> Self {
        Self(Some(stream))
    }

    fn stream(&self) -> Option<&WebRTCStream> {
        self.0.as_ref()
    }

    fn into_inner(mut self) -> Option<WebRTCStream> {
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

fn build_nat_profile_payload(
    profile: &LocalNatProfile,
    lan_candidates: &[SocketAddr],
    upnp_addr: Option<SocketAddr>,
) -> NatProfilePayload {
    NatProfilePayload {
        udp_nat: profile.udp_nat.as_wire_str().to_owned(),
        port_stride: profile.udp_nat.port_stride(),
        ipv6_ready: !profile.ipv6_addrs.is_empty(),
        upnp_mapped: upnp_addr.map(|a| UpnpMappedPayload {
            ip: a.ip().to_string(),
            port: a.port(),
        }),
        lan_candidates: lan_candidates.iter().map(|a| a.to_string()).collect(),
        capabilities: vec!["webrtc_ice_v1".to_owned(), "kcp_punch_v1".to_owned()],
    }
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
        if has_valid_upnp && super::global_nat_cache().cached().is_some() {
            return;
        }
        if !existing_stale {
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
                let payload = build_nat_profile_payload(&profile, &[], upnp_addr);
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
            _ => {}
        }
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

        // Prepare L3 WebRTC answerer
        let webrtc_stream =
            WebRTCStream::new(&offer.webrtc_sdp_offer, false, CONNECT_TIMEOUT).await?;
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

        // Prepare L1 IPv6 UDP listener if global unicast IPv6 is present
        let (l1_socket, ipv6_candidates) = if !profile.ipv6_addrs.is_empty() {
            match UdpSocket::bind("[::]:0").await {
                Ok(sock) => {
                    let port = sock.local_addr().map(|a| a.port()).unwrap_or(0);
                    if port > 0 {
                        let cands: Vec<String> = profile
                            .ipv6_addrs
                            .iter()
                            .map(|ip| SocketAddr::new(IpAddr::V6(*ip), port).to_string())
                            .collect();
                        (Some(Arc::new(sock)), cands)
                    } else {
                        (None, Vec::new())
                    }
                }
                Err(_) => (None, Vec::new()),
            }
        } else {
            (None, Vec::new())
        };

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
        let answer_payload = AnswerPayload {
            webrtc_sdp_answer: webrtc_answer,
            session_key: webrtc_session_key.clone(),
            nat_profile: build_nat_profile_payload(&profile, &lan_addrs, upnp_addr),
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

        // Spawn L0 LAN/VPN listener
        if let Some(sock) = l0_socket {
            spawn_controlled_udp_leg(
                "P2P/LAN",
                sock,
                secret.clone(),
                trace_id.clone(),
                self.server.clone(),
                None,
            );
        }

        // Spawn L1 IPv6 listener
        if let Some(sock) = l1_socket {
            spawn_controlled_udp_leg(
                "P2P/IPv6",
                sock,
                secret.clone(),
                trace_id.clone(),
                self.server.clone(),
                None,
            );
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
                    log::info!("vibe_p2p controlled accepted transport=P2P/WebRTC");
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
fn spawn_controlled_udp_leg(
    label: &'static str,
    socket: Arc<UdpSocket>,
    secret: Vec<u8>,
    trace_id: String,
    server: ServerPtr,
    upnp_permit: Option<OwnedSemaphorePermit>,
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

        let Ok((_kcp, stream)) =
            KcpStream::accept(socket, KCP_HANDSHAKE_TIMEOUT, init_packet).await
        else {
            return;
        };

        log::info!("vibe_p2p controlled accepted transport={label}");
        // `_kcp` and `_upnp_permit` stay alive for the full lifetime of `create_tcp_connection`.
        if let Err(err) = crate::server::create_tcp_connection(
            server,
            stream,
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
struct AbortOnDrop(tokio::task::JoinHandle<()>);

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
}

struct P2pTransportWinner {
    stream: Stream,
    kcp: Option<KcpStream>,
    stream_type: &'static str,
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
                let (kcp, stream) = KcpStream::connect(sock, KCP_HANDSHAKE_TIMEOUT).await?;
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

/// Controlling-side Stage 1 P2P racing (`L0 LAN/VPN`, `L1 IPv6`, `L2 UPnP`, `L3 WebRTC Trickle ICE`).
pub async fn race_l0_to_l3(
    peer_id: &str,
    key: &str,
    ws_url: &str,
    access_token: &str,
    my_device_id: &str,
    nat_cache: &NatProfileCache,
    mut pk_rx: watch::Receiver<Option<Vec<u8>>>,
) -> ResultType<VibeP2pResult> {
    let started = Instant::now();
    let trace_id = Uuid::new_v4().to_string();
    let mut punch_secret = [0u8; PUNCH_SECRET_LEN];
    rand::thread_rng().fill_bytes(&mut punch_secret);
    let punch_secret_b64 = BASE64_STANDARD.encode(punch_secret);

    let local_profile = nat_cache.snapshot_stale_ok().unwrap_or_default();

    let webrtc = WebRTCStream::new("", false, CONNECT_TIMEOUT).await?;
    let offer_sdp = webrtc.local_endpoint().to_owned();
    let session_key = webrtc.session_key().to_owned();
    let local_ice_rx = webrtc.take_local_ice_rx();
    let webrtc_guard = WebRtcGuard::new(webrtc);

    let mut session = SignalSession::connect(ws_url, access_token, my_device_id).await?;
    let out_tx = session.sender();

    let offer_payload = OfferPayload {
        webrtc_sdp_offer: offer_sdp,
        session_key: session_key.clone(),
        punch_secret_b64,
        nat_profile: build_nat_profile_payload(&local_profile, &[], None),
    };
    let offer_env = SignalEnvelope::new(
        "offer",
        trace_id.clone(),
        my_device_id,
        peer_id,
        serde_json::to_value(offer_payload)?,
    );
    session.send(offer_env).await?;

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
            bail!("signal answer timeout");
        }
        let maybe_env = time::timeout(rem, session.recv())
            .await
            .map_err(|_| anyhow!("signal answer timeout"))?;
        let Some(env) = maybe_env else {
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
    let mut race_futs: Vec<BoxFuture<'_, ResultType<P2pTransportWinner>>> = Vec::new();
    let secret_vec = punch_secret.to_vec();

    // L0 LAN / Overlay VPN
    let lan_addrs: Vec<SocketAddr> = answer
        .lan_candidates
        .iter()
        .filter_map(|s| s.parse::<SocketAddr>().ok())
        .filter(|a| match a.ip() {
            IpAddr::V4(v4) => super::nat_probe::is_usable_lan_or_vpn_ipv4(v4).is_some(),
            IpAddr::V6(_) => false,
        })
        .collect();
    let has_lan_candidates = !lan_addrs.is_empty();
    if has_lan_candidates {
        race_futs.push(
            race_udp_candidates(lan_addrs, secret_vec.clone(), trace_id.clone(), "P2P/LAN").boxed(),
        );
    }

    // L1 Public IPv6 (tiny 60ms stagger when L0 LAN candidates exist so same-LAN wins cleanly)
    let v6_addrs: Vec<SocketAddr> = answer
        .ipv6_candidates
        .iter()
        .filter_map(|s| s.parse::<SocketAddr>().ok())
        .filter(|a| match a.ip() {
            IpAddr::V6(v6) => super::nat_probe::is_public_unicast_ipv6(v6),
            IpAddr::V4(_) => false,
        })
        .collect();
    if !v6_addrs.is_empty() {
        let secret_v6 = secret_vec.clone();
        let tid_v6 = trace_id.clone();
        race_futs.push(
            async move {
                if has_lan_candidates {
                    time::sleep(Duration::from_millis(60)).await;
                }
                race_udp_candidates(v6_addrs, secret_v6, tid_v6, "P2P/IPv6").await
            }
            .boxed(),
        );
    }

    // L2 UPnP / PCP / NAT-PMP (tiny 60ms stagger when L0 LAN candidates exist)
    if let Some(upnp_addr) = answer
        .upnp_candidate
        .as_deref()
        .and_then(|s| s.parse::<SocketAddr>().ok())
        .filter(|a| match a.ip() {
            IpAddr::V4(v4) => super::upnp::is_public_ipv4(v4),
            IpAddr::V6(_) => false,
        })
    {
        let tid_upnp = trace_id.clone();
        race_futs.push(
            async move {
                if has_lan_candidates {
                    time::sleep(Duration::from_millis(60)).await;
                }
                race_udp_candidates(vec![upnp_addr], secret_vec, tid_upnp, "P2P/UPnP").await
            }
            .boxed(),
        );
    }

    // L3 WebRTC Direct ICE (strictly fail-closed on relayed/unknown candidate pair!)
    if webrtc_ready {
        race_futs.push(
            async move {
                let guard = webrtc_guard;
                let mut stream = guard
                    .stream()
                    .cloned()
                    .ok_or_else(|| anyhow!("missing webrtc offerer"))?;
                stream.wait_connected(STAGE1_WEBRTC_TIMEOUT_MS).await?;
                if stream.is_relayed().await.unwrap_or(true) {
                    bail!("WebRTC did not confirm direct ICE pair; rejecting in P2P leg");
                }
                let is_v6 = stream.is_remote_ipv6().await.unwrap_or(false);
                // Adopt ownership so WebRtcGuard does not close our winning stream on drop.
                let adopted = guard
                    .into_inner()
                    .ok_or_else(|| anyhow!("webrtc stream already taken"))?;
                let stream_type = if is_v6 { "P2P/IPv6" } else { "P2P/WebRTC" };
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
        bail!("no viable Stage 1 P2P candidates");
    }

    let race_outcome = select_ok(race_futs).await;
    drop(ice_forward_task);
    drop(remote_ice_task);

    let (winner, _unfinished) = race_outcome?;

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
}

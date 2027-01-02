use base::message_proto::{message, Message, PublicKey};
use hbb_common::{
    anyhow::{anyhow, bail},
    config::{Config, LocalConfig, CONNECT_TIMEOUT},
    log,
    protobuf::Message as _,
    rand::{self, RngCore},
    sodiumoxide::crypto::sign,
    tcp,
    tokio::{
        self,
        sync::{mpsc, watch},
        time,
    },
    ResultType, Stream,
};
use lazy_static::lazy_static;
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{
        atomic::{AtomicU32, AtomicU64, Ordering},
        Arc, Mutex as StdMutex, Once,
    },
    time::{Duration, Instant},
};
use uuid::Uuid;

use super::{
    nat_probe::{
        is_usable_lan_or_vpn_ipv4, is_usable_public_stun_ipv4, LocalNatProfile, UdpNatType,
    },
    punch::{
        build_nat_profile_payload, ct_eq, global_birthday_cooldown, hmac_sha256,
        race_l0_to_l3_upgrade, run_symmetric_punch_upgrade, select_symmetric_strategy,
        AbortOnDrop, Stage2Transport, SymmetricStrategy, WebRtcGuard,
    },
    signaling::{NatProfilePayload, SignalEnvelope, SignalSession},
};
use crate::kcp_stream::KcpStream;

pub const VRP2_MAGIC: [u8; 4] = *b"VRP2";
pub const VRP2_PROBE_REQ: u8 = 1;
pub const VRP2_PROBE_RSP: u8 = 2;
pub const VRP2_SWITCH_STREAM: u8 = 3;
pub const VRP2_SWITCH_ACK: u8 = 4;
pub const VRP2_SWITCH_COMMIT: u8 = 5;

const VRP2_PROBE_LEN: usize = 14;
const VRP2_PROBE_NONCE_LEN: usize = 8;
const VRP2_SWITCH_NONCE_LEN: usize = 12;
const VRP2_HMAC_LEN: usize = 32;
const VRP2_SWITCH_ACK_LEN: usize = 4 + 1 + 8 + 4 + VRP2_SWITCH_NONCE_LEN + VRP2_HMAC_LEN;
const VRP2_SWITCH_COMMIT_LEN: usize = VRP2_SWITCH_ACK_LEN;

const QUALITY_GATE_PROBE_COUNT: u8 = 3;
const QUALITY_GATE_PROBE_TIMEOUT: Duration = Duration::from_millis(600);
const SWITCH_ACK_TIMEOUT: Duration = Duration::from_millis(1_000);
const SWITCH_COMMIT_TIMEOUT: Duration = Duration::from_millis(1_500);
const STAGE2_SETTLE_DELAY: Duration = Duration::from_secs(2);
const STAGE2_L0_L3_TIMEOUT: Duration = Duration::from_secs(8);
const STAGE2_L0_L3_FAST_TIMEOUT: Duration = Duration::from_millis(2_500);
const STAGE2_PROFILE_QUERY_TIMEOUT: Duration = Duration::from_secs(3);
const CONTROLLED_HOT_SWAP_TIMEOUT: Duration = Duration::from_secs(6);
const STAGE2_E2EE_READ_TIMEOUT: Duration = Duration::from_secs(6);
const DELAYED_DROP_DURATION: Duration = Duration::from_millis(1_500);
const STAGE2_TAILSCALE_RECHECK_INTERVAL: Duration = Duration::from_secs(15);
const STAGE2_TAILSCALE_DIAL_TIMEOUT: Duration = Duration::from_millis(2_500);
const TAILSCALE_MONITOR_INTERVAL: Duration = Duration::from_secs(15);
const TAILSCALE_PROBE_STALE_AGE: Duration = Duration::from_secs(14);
pub(crate) const NETWORK_CHANGE_DEBOUNCE: Duration = Duration::from_secs(2);
pub(crate) const WAKE_RECONNECT_DEBOUNCE: Duration = Duration::from_millis(400);
const MAX_CONTROLLED_PROBE_ECHOES: usize = 8;
const HOT_SWAP_HANDSHAKE_MAX_PACKET: usize = 64 * 1024;
const STEADY_BACKOFF_SECS: [u64; 3] = [60, 180, 600];

lazy_static! {
    static ref GLOBAL_HOT_SWAP_REGISTRY: Arc<HotSwapRegistry> = Arc::new(HotSwapRegistry::new());
    static ref NETWORK_CHANGE_CHANNEL: (watch::Sender<u64>, watch::Receiver<u64>) =
        watch::channel(0u64);
}

static NEXT_REGISTRATION_TOKEN: AtomicU64 = AtomicU64::new(1);
static NETWORK_MONITOR_ONCE: Once = Once::new();

#[cfg(target_os = "macos")]
extern "C" {
    fn MacStartNetworkChangeMonitor(callback: extern "C" fn());
}

#[cfg(target_os = "macos")]
extern "C" fn on_macos_network_changed() {
    notify_network_changed();
}

/// Starts the idempotent macOS `SCDynamicStore` network change monitor (no-op on other targets)
/// and raises the process `RLIMIT_NOFILE` soft limit early so GUI apps never hit macOS's 256 cap.
pub fn ensure_network_change_monitor_started() {
    let _ = super::punch::ensure_nofile_soft_limit();
    NETWORK_MONITOR_ONCE.call_once(|| {
        #[cfg(target_os = "macos")]
        unsafe {
            MacStartNetworkChangeMonitor(on_macos_network_changed);
        }
    });
}

/// Pure, non-blocking network-change signal: softly marks the NAT profile stale (preserving the
/// previous snapshot for stale-while-revalidate readers) and bumps `NETWORK_CHANGE_CHANNEL` so
/// debounced listeners on live runtimes perform single-flight NAT + UPnP refresh.
pub fn notify_network_changed() {
    super::global_nat_cache().mark_stale();
    super::tailscale::global_tailscale_cache().mark_stale();
    NETWORK_CHANGE_CHANNEL
        .0
        .send_modify(|gen| *gen = gen.wrapping_add(1));
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    crate::vibe_kvm::session::notify_network_or_wake_changed();
}

pub fn subscribe_network_changes() -> watch::Receiver<u64> {
    NETWORK_CHANGE_CHANNEL.0.subscribe()
}

/// Awaits a wake/network change notification and coalesces rapid bursts over `debounce`.
/// Returns `false` if the sender has been closed.
pub(crate) async fn wait_network_change_debounced(
    net_rx: &mut watch::Receiver<u64>,
    debounce: Duration,
) -> bool {
    if net_rx.changed().await.is_err() {
        return false;
    }
    time::sleep(debounce).await;
    let _ = net_rx.borrow_and_update();
    true
}

/// Derives a 32-byte zero-trust hot-swap binding key from values exchanged exclusively inside
/// the already-E2EE Stage 1 session (never exposed to `/api/vr/signal`).
pub fn compute_hot_swap_bind_key(
    controller_id: &str,
    controlled_id: &str,
    session_id: u64,
    salt: &str,
    challenge: &str,
) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(b"vr-hotswap-v1\0");
    hasher.update((controller_id.len() as u32).to_be_bytes());
    hasher.update(controller_id.as_bytes());
    hasher.update((controlled_id.len() as u32).to_be_bytes());
    hasher.update(controlled_id.as_bytes());
    hasher.update(session_id.to_be_bytes());
    hasher.update((salt.len() as u32).to_be_bytes());
    hasher.update(salt.as_bytes());
    hasher.update((challenge.len() as u32).to_be_bytes());
    hasher.update(challenge.as_bytes());
    let digest = hasher.finalize();
    let mut out = [0u8; 32];
    out.copy_from_slice(&digest);
    out
}

pub fn encode_probe_frame(kind: u8, seq: u8, nonce: &[u8; VRP2_PROBE_NONCE_LEN]) -> [u8; VRP2_PROBE_LEN] {
    let mut out = [0u8; VRP2_PROBE_LEN];
    out[0..4].copy_from_slice(&VRP2_MAGIC);
    out[4] = kind;
    out[5] = seq;
    out[6..14].copy_from_slice(nonce);
    out
}

pub fn decode_probe_frame(bytes: &[u8], expected_kind: u8) -> Option<(u8, [u8; VRP2_PROBE_NONCE_LEN])> {
    if bytes.len() != VRP2_PROBE_LEN || bytes[0..4] != VRP2_MAGIC || bytes[4] != expected_kind {
        return None;
    }
    let seq = bytes[5];
    let mut nonce = [0u8; VRP2_PROBE_NONCE_LEN];
    nonce.copy_from_slice(&bytes[6..14]);
    Some((seq, nonce))
}

fn compute_switch_req_mac(
    bind_key: &[u8; 32],
    controller_id: &str,
    session_id: u64,
    epoch: u32,
    nonce: &[u8; VRP2_SWITCH_NONCE_LEN],
) -> [u8; VRP2_HMAC_LEN] {
    let mut input = Vec::with_capacity(14 + 2 + controller_id.len() + 8 + 4 + VRP2_SWITCH_NONCE_LEN);
    input.extend_from_slice(b"vr-switch-req\0");
    input.extend_from_slice(&(controller_id.len() as u16).to_be_bytes());
    input.extend_from_slice(controller_id.as_bytes());
    input.extend_from_slice(&session_id.to_be_bytes());
    input.extend_from_slice(&epoch.to_be_bytes());
    input.extend_from_slice(nonce);
    hmac_sha256(bind_key, &input)
}

fn compute_switch_ack_mac(
    bind_key: &[u8; 32],
    session_id: u64,
    epoch: u32,
    nonce: &[u8; VRP2_SWITCH_NONCE_LEN],
) -> [u8; VRP2_HMAC_LEN] {
    let mut input = Vec::with_capacity(14 + 8 + 4 + VRP2_SWITCH_NONCE_LEN);
    input.extend_from_slice(b"vr-switch-ack\0");
    input.extend_from_slice(&session_id.to_be_bytes());
    input.extend_from_slice(&epoch.to_be_bytes());
    input.extend_from_slice(nonce);
    hmac_sha256(bind_key, &input)
}

fn compute_switch_commit_mac(
    bind_key: &[u8; 32],
    session_id: u64,
    epoch: u32,
    nonce: &[u8; VRP2_SWITCH_NONCE_LEN],
) -> [u8; VRP2_HMAC_LEN] {
    let mut input = Vec::with_capacity(17 + 8 + 4 + VRP2_SWITCH_NONCE_LEN);
    input.extend_from_slice(b"vr-switch-commit\0");
    input.extend_from_slice(&session_id.to_be_bytes());
    input.extend_from_slice(&epoch.to_be_bytes());
    input.extend_from_slice(nonce);
    hmac_sha256(bind_key, &input)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SwitchStreamFrame {
    pub controller_id: String,
    pub session_id: u64,
    pub epoch: u32,
    pub nonce: [u8; VRP2_SWITCH_NONCE_LEN],
    pub hmac_tag: [u8; VRP2_HMAC_LEN],
}

pub fn encode_switch_stream_frame(
    controller_id: &str,
    session_id: u64,
    epoch: u32,
    nonce: &[u8; VRP2_SWITCH_NONCE_LEN],
    bind_key: &[u8; 32],
) -> ResultType<Vec<u8>> {
    let id_bytes = controller_id.as_bytes();
    if id_bytes.is_empty() || id_bytes.len() > 256 {
        bail!("invalid controller_id length for VRP2_SWITCH_STREAM");
    }
    let tag = compute_switch_req_mac(bind_key, controller_id, session_id, epoch, nonce);
    let mut out =
        Vec::with_capacity(4 + 1 + 2 + id_bytes.len() + 8 + 4 + VRP2_SWITCH_NONCE_LEN + VRP2_HMAC_LEN);
    out.extend_from_slice(&VRP2_MAGIC);
    out.push(VRP2_SWITCH_STREAM);
    out.extend_from_slice(&(id_bytes.len() as u16).to_be_bytes());
    out.extend_from_slice(id_bytes);
    out.extend_from_slice(&session_id.to_be_bytes());
    out.extend_from_slice(&epoch.to_be_bytes());
    out.extend_from_slice(nonce);
    out.extend_from_slice(&tag);
    Ok(out)
}

pub fn decode_switch_stream_frame(bytes: &[u8]) -> Option<SwitchStreamFrame> {
    let min_len = 4 + 1 + 2 + 8 + 4 + VRP2_SWITCH_NONCE_LEN + VRP2_HMAC_LEN;
    if bytes.len() < min_len || bytes[0..4] != VRP2_MAGIC || bytes[4] != VRP2_SWITCH_STREAM {
        return None;
    }
    let id_len = u16::from_be_bytes([bytes[5], bytes[6]]) as usize;
    if id_len == 0 || id_len > 256 || bytes.len() != min_len + id_len {
        return None;
    }
    let id_start = 7;
    let id_end = id_start + id_len;
    let controller_id = std::str::from_utf8(&bytes[id_start..id_end]).ok()?.to_owned();
    let session_id = u64::from_be_bytes(bytes[id_end..id_end + 8].try_into().ok()?);
    let epoch = u32::from_be_bytes(bytes[id_end + 8..id_end + 12].try_into().ok()?);
    let mut nonce = [0u8; VRP2_SWITCH_NONCE_LEN];
    nonce.copy_from_slice(&bytes[id_end + 12..id_end + 24]);
    let mut hmac_tag = [0u8; VRP2_HMAC_LEN];
    hmac_tag.copy_from_slice(&bytes[id_end + 24..id_end + 56]);
    Some(SwitchStreamFrame {
        controller_id,
        session_id,
        epoch,
        nonce,
        hmac_tag,
    })
}

pub fn encode_switch_ack_frame(
    session_id: u64,
    epoch: u32,
    nonce: &[u8; VRP2_SWITCH_NONCE_LEN],
    bind_key: &[u8; 32],
) -> [u8; VRP2_SWITCH_ACK_LEN] {
    let tag = compute_switch_ack_mac(bind_key, session_id, epoch, nonce);
    let mut out = [0u8; VRP2_SWITCH_ACK_LEN];
    out[0..4].copy_from_slice(&VRP2_MAGIC);
    out[4] = VRP2_SWITCH_ACK;
    out[5..13].copy_from_slice(&session_id.to_be_bytes());
    out[13..17].copy_from_slice(&epoch.to_be_bytes());
    out[17..29].copy_from_slice(nonce);
    out[29..61].copy_from_slice(&tag);
    out
}

pub fn verify_switch_ack_frame(
    bytes: &[u8],
    expected_session_id: u64,
    expected_epoch: u32,
    expected_nonce: &[u8; VRP2_SWITCH_NONCE_LEN],
    bind_key: &[u8; 32],
) -> bool {
    if bytes.len() != VRP2_SWITCH_ACK_LEN || bytes[0..4] != VRP2_MAGIC || bytes[4] != VRP2_SWITCH_ACK
    {
        return false;
    }
    let Ok(sid_bytes): Result<[u8; 8], _> = bytes[5..13].try_into() else {
        return false;
    };
    let Ok(epoch_bytes): Result<[u8; 4], _> = bytes[13..17].try_into() else {
        return false;
    };
    let session_id = u64::from_be_bytes(sid_bytes);
    let epoch = u32::from_be_bytes(epoch_bytes);
    if session_id != expected_session_id
        || epoch != expected_epoch
        || !ct_eq(&bytes[17..29], expected_nonce)
    {
        return false;
    }
    let expected_tag = compute_switch_ack_mac(bind_key, session_id, epoch, expected_nonce);
    ct_eq(&bytes[29..61], &expected_tag)
}

pub fn encode_switch_commit_frame(
    session_id: u64,
    epoch: u32,
    nonce: &[u8; VRP2_SWITCH_NONCE_LEN],
    bind_key: &[u8; 32],
) -> [u8; VRP2_SWITCH_COMMIT_LEN] {
    let tag = compute_switch_commit_mac(bind_key, session_id, epoch, nonce);
    let mut out = [0u8; VRP2_SWITCH_COMMIT_LEN];
    out[0..4].copy_from_slice(&VRP2_MAGIC);
    out[4] = VRP2_SWITCH_COMMIT;
    out[5..13].copy_from_slice(&session_id.to_be_bytes());
    out[13..17].copy_from_slice(&epoch.to_be_bytes());
    out[17..29].copy_from_slice(nonce);
    out[29..61].copy_from_slice(&tag);
    out
}

pub fn verify_switch_commit_frame(
    bytes: &[u8],
    expected_session_id: u64,
    expected_epoch: u32,
    expected_nonce: &[u8; VRP2_SWITCH_NONCE_LEN],
    bind_key: &[u8; 32],
) -> bool {
    if bytes.len() != VRP2_SWITCH_COMMIT_LEN
        || bytes[0..4] != VRP2_MAGIC
        || bytes[4] != VRP2_SWITCH_COMMIT
    {
        return false;
    }
    let Ok(sid_bytes): Result<[u8; 8], _> = bytes[5..13].try_into() else {
        return false;
    };
    let Ok(epoch_bytes): Result<[u8; 4], _> = bytes[13..17].try_into() else {
        return false;
    };
    let session_id = u64::from_be_bytes(sid_bytes);
    let epoch = u32::from_be_bytes(epoch_bytes);
    if session_id != expected_session_id
        || epoch != expected_epoch
        || !ct_eq(&bytes[17..29], expected_nonce)
    {
        return false;
    }
    let expected_tag = compute_switch_commit_mac(bind_key, session_id, epoch, expected_nonce);
    ct_eq(&bytes[29..61], &expected_tag)
}

pub const HEALTHY_BACKUP_RELAY_RTT_THRESHOLD_MS: u32 = 110;
pub const HEALTHY_BACKUP_RELAY_MAX_DELTA_MS: u32 = 25;

/// Bidirectional Stage 2 quality gate threshold:
/// - Always requires 3/3 probes (0% loss).
/// - When currently on a healthy high-bandwidth backup relay (`relay_rtt_ms > 0 && < 110ms`),
///   requires `p2p_rtt_ms <= relay_rtt_ms + 25` (no `max(150)` floor!) so Stage 2 never degrades
///   a fast Tokyo/HK backup relay into a slower cross-border P2P link.
/// - Otherwise (default primary relay, or degraded backup relay >= 110ms), keeps the permissive
///   escape gate `p2p_rtt_ms <= max(relay_rtt_ms + 80, 150)`.
pub fn quality_gate_allows_for_relay(
    received_probes: u8,
    p2p_rtt_ms: u32,
    relay_rtt_ms: u32,
    is_backup_relay: bool,
) -> bool {
    if received_probes != QUALITY_GATE_PROBE_COUNT {
        return false;
    }
    if is_backup_relay && relay_rtt_ms > 0 && relay_rtt_ms < HEALTHY_BACKUP_RELAY_RTT_THRESHOLD_MS {
        p2p_rtt_ms <= relay_rtt_ms.saturating_add(HEALTHY_BACKUP_RELAY_MAX_DELTA_MS)
    } else {
        let max_allowed = relay_rtt_ms.saturating_add(80).max(150);
        p2p_rtt_ms <= max_allowed
    }
}

/// Quality gate threshold for the default relay path (delegates to `quality_gate_allows_for_relay`).
#[allow(dead_code)]
pub fn quality_gate_allows(received_probes: u8, p2p_rtt_ms: u32, relay_rtt_ms: u32) -> bool {
    quality_gate_allows_for_relay(received_probes, p2p_rtt_ms, relay_rtt_ms, false)
}

/// Runs the 3-packet authenticated echo quality gate on the controlling side with relay-aware
/// thresholds and structured static rejection reason codes (`"gate_loss"`,
/// `"gate_backup_relay_better"`, `"gate_rtt_high"`).
pub async fn run_controller_quality_gate_for_relay(
    stream: &mut Stream,
    relay_rtt_ms: u32,
    is_backup_relay: bool,
) -> Result<u32, (&'static str, String)> {
    let mut rtt_sum_ms: u64 = 0;
    let mut received: u8 = 0;

    for seq in 0..QUALITY_GATE_PROBE_COUNT {
        let mut nonce = [0u8; VRP2_PROBE_NONCE_LEN];
        rand::thread_rng().fill_bytes(&mut nonce);
        let req = encode_probe_frame(VRP2_PROBE_REQ, seq, &nonce);
        let sent_at = Instant::now();
        stream
            .send_raw(req.to_vec())
            .await
            .map_err(|e| ("gate_loss", format!("Stage 2 quality gate send #{seq} failed: {e}")))?;

        let Some(res) = stream
            .next_timeout(QUALITY_GATE_PROBE_TIMEOUT.as_millis() as u64)
            .await
        else {
            return Err((
                "gate_loss",
                format!("Stage 2 quality gate probe #{seq} timed out"),
            ));
        };
        let bytes = res
            .map_err(|e| ("gate_loss", format!("Stage 2 quality gate recv #{seq} failed: {e}")))?;
        let Some((rsp_seq, rsp_nonce)) = decode_probe_frame(&bytes, VRP2_PROBE_RSP) else {
            return Err((
                "gate_loss",
                "Stage 2 quality gate received invalid probe response".to_owned(),
            ));
        };
        if rsp_seq != seq || !ct_eq(&rsp_nonce, &nonce) {
            return Err((
                "gate_loss",
                "Stage 2 quality gate probe nonce/seq mismatch".to_owned(),
            ));
        }
        rtt_sum_ms = rtt_sum_ms.saturating_add(sent_at.elapsed().as_millis() as u64);
        received += 1;
    }

    let avg_rtt_ms = (rtt_sum_ms / QUALITY_GATE_PROBE_COUNT as u64).min(u32::MAX as u64) as u32;
    if !quality_gate_allows_for_relay(received, avg_rtt_ms, relay_rtt_ms, is_backup_relay) {
        let reason_code = if is_backup_relay
            && relay_rtt_ms > 0
            && relay_rtt_ms < HEALTHY_BACKUP_RELAY_RTT_THRESHOLD_MS
        {
            "gate_backup_relay_better"
        } else {
            "gate_rtt_high"
        };
        return Err((
            reason_code,
            format!(
                "Stage 2 quality gate rejected ({reason_code}): probes={received}/3 p2p_rtt_ms={avg_rtt_ms} relay_rtt_ms={relay_rtt_ms} is_backup_relay={is_backup_relay}"
            ),
        ));
    }
    Ok(avg_rtt_ms)
}

/// Runs the 3-packet authenticated echo quality gate on the controlling side (default relay mode).
#[allow(dead_code)]
pub async fn run_controller_quality_gate(
    stream: &mut Stream,
    relay_rtt_ms: u32,
) -> ResultType<u32> {
    run_controller_quality_gate_for_relay(stream, relay_rtt_ms, false)
        .await
        .map_err(|(_, msg)| anyhow!(msg))
}

/// Executes the 3-way Make-Before-Break switch handshake on the controlling side:
/// `VRP2_SWITCH_STREAM` -> wait up to `ack_timeout` (1000ms) for HMAC-verified `VRP2_SWITCH_ACK`
/// -> send HMAC-verified `VRP2_SWITCH_COMMIT`.
///
/// If `ACK` times out or fails verification, `COMMIT` is never sent, the new P2P stream is
/// dropped, and neither side touches the live Relay stream.
pub async fn run_controller_switch_handshake(
    stream: &mut Stream,
    controller_id: &str,
    session_id: u64,
    epoch: u32,
    bind_key: &[u8; 32],
    ack_timeout: Duration,
) -> ResultType<()> {
    run_controller_switch_handshake_checked(
        stream,
        controller_id,
        session_id,
        epoch,
        bind_key,
        ack_timeout,
        || false,
    )
    .await
}

/// Same 3-way Make-Before-Break handshake as `run_controller_switch_handshake`, but checks
/// `should_abort_before_commit` right before sending `VRP2_SWITCH_STREAM` AND right before
/// sending the irreversible `VRP2_SWITCH_COMMIT`. If aborted before `COMMIT`, the controlled
/// side never touches the live Relay stream.
pub async fn run_controller_switch_handshake_checked<F>(
    stream: &mut Stream,
    controller_id: &str,
    session_id: u64,
    epoch: u32,
    bind_key: &[u8; 32],
    ack_timeout: Duration,
    should_abort_before_commit: F,
) -> ResultType<()>
where
    F: Fn() -> bool,
{
    if should_abort_before_commit() {
        bail!("hot-swap aborted before VRP2_SWITCH_STREAM (temp force relay)");
    }
    let mut nonce = [0u8; VRP2_SWITCH_NONCE_LEN];
    rand::thread_rng().fill_bytes(&mut nonce);
    let req = encode_switch_stream_frame(controller_id, session_id, epoch, &nonce, bind_key)?;
    stream.send_raw(req).await?;

    let Some(res) = stream.next_timeout(ack_timeout.as_millis() as u64).await else {
        bail!("VRP2_SWITCH_ACK timed out");
    };
    let bytes = res?;
    if !verify_switch_ack_frame(&bytes, session_id, epoch, &nonce, bind_key) {
        bail!("VRP2_SWITCH_ACK verification failed");
    }

    if should_abort_before_commit() {
        bail!("hot-swap aborted before VRP2_SWITCH_COMMIT (temp force relay)");
    }

    let commit = encode_switch_commit_frame(session_id, epoch, &nonce, bind_key);
    stream.send_raw(commit.to_vec()).await?;
    Ok(())
}

/// Controlled-side helper: echoes quality probes and reads the subsequent `VRP2_SWITCH_STREAM`.
pub async fn run_controlled_probe_and_read_switch(
    stream: &mut Stream,
    timeout_dur: Duration,
) -> ResultType<SwitchStreamFrame> {
    let deadline = time::Instant::now() + timeout_dur;
    let mut probes_echoed = 0usize;

    loop {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            bail!("controlled hot-swap probe/switch timeout");
        }
        let Some(res) = stream.next_timeout(rem.as_millis() as u64).await else {
            bail!("controlled hot-swap probe/switch timeout");
        };
        let bytes = res?;
        if let Some((seq, nonce)) = decode_probe_frame(&bytes, VRP2_PROBE_REQ) {
            if probes_echoed >= MAX_CONTROLLED_PROBE_ECHOES {
                bail!("too many hot-swap probes");
            }
            probes_echoed += 1;
            let rsp = encode_probe_frame(VRP2_PROBE_RSP, seq, &nonce);
            stream.send_raw(rsp.to_vec()).await?;
            continue;
        }
        if let Some(frame) = decode_switch_stream_frame(&bytes) {
            return Ok(frame);
        }
        bail!("unexpected frame during controlled hot-swap handshake");
    }
}

/// Sends the HMAC-authenticated `VRP2_SWITCH_ACK` on the candidate Stage 2 stream.
pub async fn send_switch_ack(
    stream: &mut Stream,
    session_id: u64,
    epoch: u32,
    nonce: &[u8; VRP2_SWITCH_NONCE_LEN],
    bind_key: &[u8; 32],
) -> ResultType<()> {
    let ack = encode_switch_ack_frame(session_id, epoch, nonce, bind_key);
    stream.send_raw(ack.to_vec()).await
}

/// Waits up to `commit_timeout` (1500ms > controller's 1000ms ACK timeout) for an HMAC-verified
/// `VRP2_SWITCH_COMMIT` before touching `Connection::start`.
pub async fn wait_for_switch_commit(
    stream: &mut Stream,
    session_id: u64,
    epoch: u32,
    nonce: &[u8; VRP2_SWITCH_NONCE_LEN],
    bind_key: &[u8; 32],
    commit_timeout: Duration,
) -> ResultType<()> {
    let Some(res) = stream
        .next_timeout(commit_timeout.as_millis() as u64)
        .await
    else {
        bail!("VRP2_SWITCH_COMMIT timed out (keeping Relay untouched)");
    };
    let bytes = res?;
    if !verify_switch_commit_frame(&bytes, session_id, epoch, nonce, bind_key) {
        bail!("VRP2_SWITCH_COMMIT verification failed");
    }
    Ok(())
}

/// Delays teardown of the replaced Relay/P2P transport by `1500 ms` (> `SWITCH_ACK_TIMEOUT`)
/// so trailing in-flight packets drain cleanly without triggering spurious peer-reset errors.
pub fn delayed_drop_transport(old_stream: Stream, old_kcp: Option<KcpStream>) {
    tokio::spawn(async move {
        time::sleep(DELAYED_DROP_DURATION).await;
        if let Stream::WebRTC(ref ws) = old_stream {
            ws.clone().close_detached();
        }
        drop(old_stream);
        drop(old_kcp);
    });
}

/// Committed hot-swap payload delivered to a live `Connection::start` loop only AFTER
/// the full 3-way `Prepare -> ACK -> Commit` handshake has succeeded.
pub struct HotSwapInbound {
    pub stream: Stream,
    pub kcp: Option<KcpStream>,
    pub epoch: u32,
}

struct HotSwapEntry {
    token: u64,
    bind_key: [u8; 32],
    last_epoch: u32,
    swap_tx: mpsc::Sender<HotSwapInbound>,
}

/// Registry mapping live authorized `(controller_device_id, session_id)` pairs to their
/// zero-trust binding key, monotonic anti-replay epoch, and `Connection::start` swap channel.
pub struct HotSwapRegistry {
    entries: StdMutex<HashMap<(String, u64), HotSwapEntry>>,
}

impl HotSwapRegistry {
    pub fn new() -> Self {
        Self {
            entries: StdMutex::new(HashMap::new()),
        }
    }

    pub fn register(
        self: &Arc<Self>,
        controller_id: String,
        session_id: u64,
        bind_key: [u8; 32],
    ) -> (mpsc::Receiver<HotSwapInbound>, HotSwapRegistrationGuard) {
        let token = NEXT_REGISTRATION_TOKEN.fetch_add(1, Ordering::Relaxed);
        let (swap_tx, swap_rx) = mpsc::channel::<HotSwapInbound>(2);
        let key = (controller_id, session_id);
        {
            let mut map = self.entries.lock().unwrap_or_else(|e| e.into_inner());
            map.insert(
                key.clone(),
                HotSwapEntry {
                    token,
                    bind_key,
                    last_epoch: 0,
                    swap_tx,
                },
            );
        }
        let guard = HotSwapRegistrationGuard {
            registry: self.clone(),
            key,
            token,
        };
        (swap_rx, guard)
    }

    /// Phase 1 (Prepare): verifies session existence, constant-time HMAC, and monotonic `epoch`
    /// without delivering anything to `Connection::start` yet.
    pub fn verify_prepare(&self, frame: &SwitchStreamFrame) -> ResultType<[u8; 32]> {
        let mut map = self.entries.lock().unwrap_or_else(|e| e.into_inner());
        let Some(entry) = map.get_mut(&(frame.controller_id.clone(), frame.session_id)) else {
            bail!("hot-swap session not found");
        };
        if entry.swap_tx.is_closed() {
            bail!("hot-swap target connection closed");
        }
        let expected_tag = compute_switch_req_mac(
            &entry.bind_key,
            &frame.controller_id,
            frame.session_id,
            frame.epoch,
            &frame.nonce,
        );
        if !ct_eq(&frame.hmac_tag, &expected_tag) {
            bail!("hot-swap HMAC verification failed");
        }
        if frame.epoch <= entry.last_epoch {
            bail!(
                "hot-swap replay rejected (epoch={} <= last_epoch={})",
                frame.epoch,
                entry.last_epoch
            );
        }
        entry.last_epoch = frame.epoch;
        Ok(entry.bind_key)
    }

    /// Phase 3 (Commit): resolves the live `Connection::start` delivery channel only after the
    /// controller has confirmed receipt of `VRP2_SWITCH_ACK` via `VRP2_SWITCH_COMMIT`.
    pub fn lookup_commit_sender(
        &self,
        controller_id: &str,
        session_id: u64,
    ) -> ResultType<mpsc::Sender<HotSwapInbound>> {
        let map = self.entries.lock().unwrap_or_else(|e| e.into_inner());
        let Some(entry) = map.get(&(controller_id.to_owned(), session_id)) else {
            bail!("hot-swap session closed before commit");
        };
        if entry.swap_tx.is_closed() {
            bail!("hot-swap target connection closed before commit");
        }
        Ok(entry.swap_tx.clone())
    }

    #[cfg(test)]
    pub fn contains(&self, controller_id: &str, session_id: u64) -> bool {
        let map = self.entries.lock().unwrap_or_else(|e| e.into_inner());
        map.contains_key(&(controller_id.to_owned(), session_id))
    }
}

impl Default for HotSwapRegistry {
    fn default() -> Self {
        Self::new()
    }
}

/// RAII guard held by `Connection` in `src/server/connection.rs` so the session's hot-swap
/// entry is deterministically unregistered when `Connection::start` exits.
pub struct HotSwapRegistrationGuard {
    registry: Arc<HotSwapRegistry>,
    key: (String, u64),
    token: u64,
}

impl Drop for HotSwapRegistrationGuard {
    fn drop(&mut self) {
        let mut map = self
            .registry
            .entries
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if let Some(existing) = map.get(&self.key) {
            if existing.token == self.token {
                map.remove(&self.key);
            }
        }
    }
}

pub fn global_hot_swap_registry() -> &'static Arc<HotSwapRegistry> {
    &GLOBAL_HOT_SWAP_REGISTRY
}

/// Registers an authorized remote desktop connection in the global `HotSwapRegistry`.
pub fn register_controlled_hot_swap(
    controller_id: &str,
    session_id: u64,
    salt: &str,
    challenge: &str,
) -> Option<(mpsc::Receiver<HotSwapInbound>, HotSwapRegistrationGuard)> {
    let controlled_id = Config::get_id();
    if controller_id.is_empty() || controlled_id.is_empty() || session_id == 0 {
        return None;
    }
    let bind_key =
        compute_hot_swap_bind_key(controller_id, &controlled_id, session_id, salt, challenge);
    Some(
        global_hot_swap_registry().register(controller_id.to_owned(), session_id, bind_key),
    )
}

pub async fn handle_controlled_hot_swap_with_registry(
    registry: &HotSwapRegistry,
    stream: Stream,
    kcp: Option<KcpStream>,
    run_identity_handshake: bool,
) -> ResultType<()> {
    handle_controlled_hot_swap_with_commit_timeout(
        registry,
        stream,
        kcp,
        run_identity_handshake,
        SWITCH_COMMIT_TIMEOUT,
    )
    .await
}

async fn handle_controlled_hot_swap_with_commit_timeout(
    registry: &HotSwapRegistry,
    mut stream: Stream,
    kcp: Option<KcpStream>,
    run_identity_handshake: bool,
    commit_timeout: Duration,
) -> ResultType<()> {
    let mut webrtc_guard = match &stream {
        Stream::WebRTC(ws) => Some(WebRtcGuard::new(ws.clone())),
        _ => None,
    };
    stream.set_max_packet_length(HOT_SWAP_HANDSHAKE_MAX_PACKET);

    let mut fast_input_key = None;
    if run_identity_handshake {
        #[cfg(not(target_os = "ios"))]
        {
            fast_input_key = crate::server::identity_handshake(&mut stream, true).await?;
        }
        if !stream.is_secured() {
            bail!("Stage 2 hot-swap rejected unsecured transport");
        }
    }

    // 1. Prepare: echo quality probes, read VRP2_SWITCH_STREAM, verify HMAC & monotonic epoch.
    let frame = run_controlled_probe_and_read_switch(&mut stream, CONTROLLED_HOT_SWAP_TIMEOUT).await?;
    let bind_key = registry.verify_prepare(&frame)?;

    // 2. ACK: send VRP2_SWITCH_ACK outside Connection::start without touching the live Relay.
    send_switch_ack(&mut stream, frame.session_id, frame.epoch, &frame.nonce, &bind_key).await?;

    // 3. Commit: wait for controller's VRP2_SWITCH_COMMIT (timeout 1500ms > controller 1000ms).
    // If ACK was lost/delayed past controller timeout, controller never sends COMMIT and this
    // task drops the candidate P2P stream cleanly while live Relay stays 100% untouched.
    wait_for_switch_commit(
        &mut stream,
        frame.session_id,
        frame.epoch,
        &frame.nonce,
        &bind_key,
        commit_timeout,
    )
    .await?;

    let swap_tx = registry.lookup_commit_sender(&frame.controller_id, frame.session_id)?;
    stream.set_max_packet_length(usize::MAX);

    if stream.is_secured() {
        if let (Some(kcp_ref), Some(key_mat)) = (kcp.as_ref(), fast_input_key.as_ref()) {
            kcp_ref.arm_fast_input(key_mat, false);
            kcp_ref.arm_video_channel(key_mat, false);
        }
    }
    drop(fast_input_key);

    // Disarm guard right before transferring ownership to the live Connection loop.
    if let Some(guard) = webrtc_guard.take() {
        let _ = guard.into_inner();
    }

    swap_tx
        .send(HotSwapInbound {
            stream,
            kcp,
            epoch: frame.epoch,
        })
        .await
        .map_err(|_| anyhow!("target connection closed before hot-swap delivery"))?;
    Ok(())
}

#[cfg(not(target_os = "ios"))]
pub async fn handle_controlled_hot_swap(
    stream: Stream,
    kcp: Option<KcpStream>,
) -> ResultType<()> {
    handle_controlled_hot_swap_with_registry(global_hot_swap_registry(), stream, kcp, true).await
}

/// Fail-closed Stage 2 controller-side E2EE handshake pinned strictly to Stage 1's verified
/// 32-byte Ed25519 peer public key (`expected_peer_pk`). Never falls back to plaintext.
pub async fn secure_connection_with_expected_pk(
    peer_id: &str,
    expected_peer_pk: &[u8; 32],
    conn: &mut Stream,
) -> ResultType<Option<super::fast_input::FastInputKeyMaterial>> {
    let sign_pk = sign::PublicKey(*expected_peer_pk);
    let is_webrtc = conn.is_webrtc();
    let Some(res) = conn
        .next_timeout(STAGE2_E2EE_READ_TIMEOUT.as_millis() as u64)
        .await
    else {
        bail!("Stage 2 E2EE SignedId read timeout");
    };
    let bytes = res?;
    let msg_in = Message::parse_from_bytes(&bytes)
        .map_err(|e| anyhow!("Stage 2 E2EE malformed SignedId: {e}"))?;
    let Some(message::Union::SignedId(si)) = msg_in.union else {
        bail!("Stage 2 E2EE expected SignedId message");
    };
    let (id, their_pk_b, signed_fp, kx_version) = crate::common::decode_id_pk_dtls(&si.id, &sign_pk)
        .map_err(|_| anyhow!("Stage 2 E2EE SignedId signature verification failed"))?;
    if id != peer_id {
        bail!("Stage 2 E2EE peer id mismatch");
    }
    if is_webrtc {
        let actual_fp = conn
            .dtls_fingerprint(false)
            .await
            .ok_or_else(|| anyhow!("Stage 2 WebRTC DTLS fingerprint unavailable"))?;
        if !crate::common::dtls_fingerprint_bound(&signed_fp, &actual_fp) {
            bail!("Stage 2 WebRTC DTLS fingerprint mismatch (possible MITM)");
        }
    }
    let (asymmetric_value, symmetric_value, key) = crate::common::create_symmetric_key_msg(their_pk_b);
    let picked = if is_webrtc {
        0
    } else {
        tcp::kx_version_for(kx_version)
    };
    let mut msg_out = Message::new();
    msg_out.set_public_key(PublicKey {
        asymmetric_value: asymmetric_value.clone(),
        symmetric_value,
        kx_version: picked,
        ..Default::default()
    });
    time::timeout(Duration::from_millis(CONNECT_TIMEOUT), conn.send(&msg_out))
        .await
        .map_err(|_| anyhow!("Stage 2 E2EE PublicKey send timeout"))??;
    let key_mat = if !is_webrtc {
        super::fast_input::FastInputKeyMaterial::from_handshake(
            &key,
            &asymmetric_value,
            &their_pk_b,
        )
    } else {
        None
    };
    conn.set_negotiated_key(
        key,
        true,
        &tcp::KxTranscript {
            initiator_pk: &asymmetric_value,
            responder_pk: &their_pk_b,
            advertised: kx_version,
            picked,
        },
    )?;
    Ok(if conn.is_secured() { key_mat } else { None })
}

/// Session binding parameters unlocked once Stage 1 completes `LoginRequest` + `PeerInfo`.
#[derive(Debug, Clone)]
pub struct HotSwapSessionContext {
    pub session_id: u64,
    pub salt: String,
    pub challenge: String,
}

pub struct UpgradedTransport {
    pub stream: Stream,
    pub kcp: Option<KcpStream>,
    pub stream_type: &'static str,
}

pub enum UpgradeEvent {
    State(&'static str),
    Swapped(UpgradedTransport),
    PathUpdated {
        stream_type: &'static str,
    },
}

/// RAII handle that deterministically aborts the background `P2pUpgrader` task when `io_loop` exits.
pub struct UpgraderGuard {
    _abort: AbortOnDrop,
}

async fn query_remote_nat_profile(
    peer_id: &str,
    ws_url: &str,
    access_token: &str,
    my_device_id: &str,
) -> ResultType<NatProfilePayload> {
    let mut session = SignalSession::connect(ws_url, access_token, my_device_id).await?;
    let trace_id = Uuid::new_v4().to_string();
    let local_profile = super::global_nat_cache()
        .snapshot_stale_ok()
        .unwrap_or_default();
    let payload = build_nat_profile_payload(&local_profile, &[], None);
    session
        .send(SignalEnvelope::new(
            "nat_profile",
            trace_id.clone(),
            my_device_id,
            peer_id,
            serde_json::to_value(payload)?,
        ))
        .await?;

    let deadline = time::Instant::now() + STAGE2_PROFILE_QUERY_TIMEOUT;
    loop {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            bail!("remote nat_profile query timeout");
        }
        let maybe_env = time::timeout(rem, session.recv())
            .await
            .map_err(|_| anyhow!("remote nat_profile query timeout"))?;
        let Some(env) = maybe_env else {
            bail!("signal session closed during nat_profile query");
        };
        if env.trace_id != trace_id {
            continue;
        }
        if env.msg_type == "reject" {
            bail!("remote peer rejected nat_profile query");
        }
        if env.msg_type == "nat_profile" {
            let remote: NatProfilePayload = serde_json::from_value(env.payload)
                .map_err(|e| anyhow!("invalid remote nat_profile: {e}"))?;
            return Ok(remote);
        }
    }
}

fn parse_candidate_ipv4(raw: &str) -> Option<Ipv4Addr> {
    if let Ok(SocketAddr::V4(v4)) = raw.trim().parse::<SocketAddr>() {
        return Some(*v4.ip());
    }
    match raw.trim().parse::<IpAddr>().ok()? {
        IpAddr::V4(v4) => Some(v4),
        IpAddr::V6(_) => None,
    }
}

fn is_tailscale_overlay_plausible(
    remote_overlay_ips: &[Ipv4Addr],
    ts_config: &super::tailscale::VibeTailscaleConfig,
    ts_snapshot: Option<&super::tailscale::TailscaleStatusSnapshot>,
) -> bool {
    let policy = ts_config.policy_enum();
    if policy == super::tailscale::VibeTailscalePolicy::Off {
        return false;
    }
    let Some(snap) = ts_snapshot else {
        return true;
    };
    if snap.detection_tier == super::tailscale::DetectionTier::NotInstalled || !snap.running {
        return false;
    }
    if snap.detection_tier == super::tailscale::DetectionTier::InterfaceOnly {
        return policy == super::tailscale::VibeTailscalePolicy::StrictTailscale;
    }

    for &ip in remote_overlay_ips {
        let Some(peer) = super::tailscale::lookup_peer_by_ip(snap, IpAddr::V4(ip)) else {
            continue;
        };
        if !peer.online {
            continue;
        }
        match super::tailscale::classify_peer_info(peer) {
            super::tailscale::TailscalePeerPath::Direct => return true,
            super::tailscale::TailscalePeerPath::PeerRelay => {
                if policy == super::tailscale::VibeTailscalePolicy::StrictTailscale
                    || (policy == super::tailscale::VibeTailscalePolicy::Auto
                        && ts_config.allow_peer_relay)
                {
                    return true;
                }
            }
            super::tailscale::TailscalePeerPath::Derp => {
                if matches!(
                    policy,
                    super::tailscale::VibeTailscalePolicy::StrictTailscale
                        | super::tailscale::VibeTailscalePolicy::Auto
                ) {
                    return true;
                }
            }
            super::tailscale::TailscalePeerPath::Offline
            | super::tailscale::TailscalePeerPath::Unknown => {}
        }
    }
    false
}

/// Returns `true` only when both peers plausibly share a direct L0 path:
/// - Both peers hold an active Thunderbolt Bridge link-local (`169.254.0.0/16`) candidate
///   (when `OPTION_VIBE_KVM_PREFER_TB_BRIDGE` is enabled); OR
/// - Both peers hold an overlay VPN (`100.64.0.0/10`, e.g. Tailscale/Headscale) address AND
///   the local Tailscale policy & snapshot permit trying that overlay path; OR
/// - Both peers hold RFC 1918 LAN addresses in the same `/24` (or same `/16` when sharing a
///   public egress IP or operating on an isolated intranet without public `external_ipv4s`)
///   AND do not have known disjoint public WAN egress pools.
pub(crate) fn has_plausible_lan_or_overlay_path_with_tailscale(
    local: &LocalNatProfile,
    remote: &NatProfilePayload,
    ts_config: &super::tailscale::VibeTailscaleConfig,
    ts_snapshot: Option<&super::tailscale::TailscaleStatusSnapshot>,
) -> bool {
    // Rule 0: Direct physical Thunderbolt Bridge cable (`169.254.0.0/16`) works regardless of
    // WAN egress differences or absent internet.
    if super::nat_probe::prefer_tb_bridge_enabled() {
        let local_tb = super::nat_probe::has_active_thunderbolt_bridge_ipv4(&local.lan_ipv4s);
        let remote_tb = remote
            .lan_candidates
            .iter()
            .filter_map(|raw| parse_candidate_ipv4(raw))
            .any(super::nat_probe::is_thunderbolt_link_local_ipv4);
        if local_tb && remote_tb {
            return true;
        }
    }

    let mut local_rfc1918 = Vec::new();
    let mut local_overlay = false;
    for &ip in &local.lan_ipv4s {
        match is_usable_lan_or_vpn_ipv4(ip) {
            Some(1) => local_rfc1918.push(ip),
            Some(2) => local_overlay = true,
            _ => {}
        }
    }

    let mut remote_rfc1918 = Vec::new();
    let mut remote_overlay_ips = Vec::new();
    for raw in &remote.lan_candidates {
        if let Some(ip) = parse_candidate_ipv4(raw) {
            match is_usable_lan_or_vpn_ipv4(ip) {
                Some(1) => remote_rfc1918.push(ip),
                Some(2) => remote_overlay_ips.push(ip),
                _ => {}
            }
        }
    }

    // Rule 1: Both peers have 100.64.0.0/10 overlay VPN addresses, gated by Tailscale policy
    // and live peer path status so `off`, `NotInstalled`, or `direct_only + Derp` never falsely
    // force `has_lan = true`.
    if local_overlay
        && !remote_overlay_ips.is_empty()
        && is_tailscale_overlay_plausible(&remote_overlay_ips, ts_config, ts_snapshot)
    {
        return true;
    }

    if local_rfc1918.is_empty() || remote_rfc1918.is_empty() {
        return false;
    }

    // Rule 2: Reject distinct WAN sites that happen to reuse overlapping RFC 1918 ranges
    // (e.g. Home A `192.168.1.x` vs Home B `192.168.1.x` behind different public IPv4s).
    let remote_ext_ips: Vec<Ipv4Addr> = remote
        .external_ipv4s
        .iter()
        .filter_map(|s| s.trim().parse::<Ipv4Addr>().ok())
        .filter(|ip| is_usable_public_stun_ipv4(*ip))
        .collect();
    let known_disjoint_wan = !local.external_ipv4s.is_empty()
        && !remote_ext_ips.is_empty()
        && !local.external_ipv4s.iter().any(|ip| remote_ext_ips.contains(ip));
    if known_disjoint_wan {
        return false;
    }

    let shared_wan_or_intranet = local.external_ipv4s.is_empty()
        || remote_ext_ips.is_empty()
        || local.external_ipv4s.iter().any(|ip| remote_ext_ips.contains(ip));

    for l in &local_rfc1918 {
        let lo = l.octets();
        for r in &remote_rfc1918 {
            let ro = r.octets();
            if lo[0..3] == ro[0..3] {
                return true;
            }
            if shared_wan_or_intranet && lo[0..2] == ro[0..2] {
                return true;
            }
        }
    }
    false
}

#[cfg(test)]
pub(crate) fn has_plausible_lan_or_overlay_path(
    local: &LocalNatProfile,
    remote: &NatProfilePayload,
) -> bool {
    has_plausible_lan_or_overlay_path_with_tailscale(
        local,
        remote,
        &super::tailscale::VibeTailscaleConfig::default(),
        None,
    )
}

pub(crate) fn has_ipv6_udp_path(local: &LocalNatProfile, remote: &NatProfilePayload) -> bool {
    if !local.has_ipv6_udp_candidate() || !remote.ipv6_ready {
        return false;
    }
    !matches!(super::punch::remote_ipv6_udp_reachable(remote), Some(false))
}

fn is_physically_unreachable(
    local_nat: UdpNatType,
    remote_nat: UdpNatType,
    has_ipv6: bool,
    has_upnp: bool,
    has_lan: bool,
) -> bool {
    if has_lan || has_ipv6 {
        return false;
    }
    if local_nat == UdpNatType::UdpBlocked || remote_nat == UdpNatType::UdpBlocked {
        return true;
    }
    local_nat == UdpNatType::EdmRand && remote_nat == UdpNatType::EdmRand && !has_upnp
}

fn should_try_stage2_l0_l3(
    local_nat: UdpNatType,
    remote_nat: UdpNatType,
    has_ipv6: bool,
    has_upnp: bool,
    has_lan: bool,
) -> bool {
    if has_lan || has_ipv6 {
        return true;
    }
    if local_nat == UdpNatType::UdpBlocked || remote_nat == UdpNatType::UdpBlocked {
        return false;
    }
    if has_upnp {
        return true;
    }
    matches!(
        (local_nat, remote_nat),
        (UdpNatType::Eim, UdpNatType::Eim)
            | (UdpNatType::Eim, UdpNatType::Unknown)
            | (UdpNatType::Unknown, UdpNatType::Eim)
            | (UdpNatType::Unknown, UdpNatType::Unknown)
    )
}

struct Stage2TailscaleCandidate {
    transport: Stage2Transport,
    peer_path: &'static str,
    derp_region: Option<String>,
}

/// Gates Stage 2 `VRTS1` candidate acceptance when the local controller only has Tier 3
/// `DetectionTier::InterfaceOnly` visibility (e.g., iOS sandbox with active Tailscale `utun`),
/// relying on the controlled Mac's `host_observed_ts_path` report.
fn accept_interface_only_stage2_host_path(
    cfg: &super::tailscale::VibeTailscaleConfig,
    host_observed: super::tailscale::TailscalePeerPath,
) -> Option<&'static str> {
    use super::tailscale::{TailscalePeerPath, VibeTailscalePolicy};
    match cfg.policy_enum() {
        VibeTailscalePolicy::Off => None,
        VibeTailscalePolicy::StrictTailscale => match host_observed {
            TailscalePeerPath::Direct => Some("P2P/TS"),
            TailscalePeerPath::PeerRelay => Some("P2P/TS-Relay"),
            TailscalePeerPath::Derp
            | TailscalePeerPath::Unknown
            | TailscalePeerPath::Offline => Some("TS/DERP"),
        },
        VibeTailscalePolicy::Auto => match host_observed {
            TailscalePeerPath::Direct => Some("P2P/TS"),
            TailscalePeerPath::PeerRelay if cfg.allow_peer_relay => Some("P2P/TS-Relay"),
            TailscalePeerPath::PeerRelay
            | TailscalePeerPath::Derp
            | TailscalePeerPath::Unknown
            | TailscalePeerPath::Offline => None,
        },
        VibeTailscalePolicy::DirectOnly => match host_observed {
            TailscalePeerPath::Direct => Some("P2P/TS"),
            TailscalePeerPath::PeerRelay
            | TailscalePeerPath::Derp
            | TailscalePeerPath::Unknown
            | TailscalePeerPath::Offline => None,
        },
    }
}

/// Zero-server Stage 2 Tailscale probe & `VRTS1` (`VRTS_CAP_UPGRADE_MODE`) dialer.
/// Works even when `vr/api` signaling is absent/offline.
async fn try_stage2_tailscale_candidate(
    peer_id: &str,
    expected_peer_pk: &[u8; 32],
    extra_ts_ips: &[IpAddr],
    extra_ts_port: Option<u16>,
) -> Option<Stage2TailscaleCandidate> {
    let ts_cfg = super::tailscale::load_config();
    if ts_cfg.policy_enum() == super::tailscale::VibeTailscalePolicy::Off {
        return None;
    }

    let cached_entry = super::tailscale::global_peer_cache().get(peer_id);
    let has_any_ip = cached_entry
        .as_ref()
        .is_some_and(|e| !e.parsed_tailscale_ips().is_empty())
        || !extra_ts_ips.is_empty();
    if !has_any_ip {
        return None;
    }

    if super::tailscale::global_tailscale_cache().cached().is_none()
        && !super::tailscale::has_tailscale_installation_markers()
    {
        return None;
    }

    let snap = super::tailscale::global_tailscale_cache()
        .force_probe_if_stale(TAILSCALE_PROBE_STALE_AGE)
        .await;
    if !snap.installed || !snap.running {
        return None;
    }

    let (mut candidate_ips, mut matched_peer) = match cached_entry.as_ref() {
        Some(entry) => super::tailscale::resolve_peer_candidate_ips(
            entry,
            Some(&snap),
            ts_cfg.prefer_ipv6_fallback,
        ),
        None => (Vec::new(), None),
    };
    for &ip in extra_ts_ips {
        if super::tailscale::is_tailscale_ip(ip)
            && (ip.is_ipv4() || ts_cfg.prefer_ipv6_fallback)
            && !candidate_ips.contains(&ip)
        {
            candidate_ips.push(ip);
        }
    }
    if matched_peer.is_none() {
        matched_peer = candidate_ips
            .iter()
            .find_map(|ip| super::tailscale::lookup_peer_by_ip(&snap, *ip))
            .cloned();
    }

    let &primary_ip = candidate_ips.first()?;
    let listen_port = extra_ts_port
        .filter(|&p| p >= 1024)
        .or_else(|| {
            cached_entry
                .as_ref()
                .map(|e| e.listen_port)
                .filter(|&p| p >= 1024)
        })
        .unwrap_or(ts_cfg.listen_port);

    let local_path = matched_peer
        .as_ref()
        .map(super::tailscale::classify_peer_info)
        .unwrap_or(super::tailscale::TailscalePeerPath::Unknown);
    let peer_online = matched_peer.as_ref().is_some_and(|p| p.online);

    let decision = super::tailscale::decide_l0_overlay_action(
        &ts_cfg,
        snap.detection_tier,
        local_path,
        peer_online,
        None,
    );

    let interface_only_probe =
        snap.detection_tier == super::tailscale::DetectionTier::InterfaceOnly
            && matches!(
                ts_cfg.policy_enum(),
                super::tailscale::VibeTailscalePolicy::Auto
                    | super::tailscale::VibeTailscalePolicy::DirectOnly
            );

    let effective_local_path = match decision {
        super::tailscale::L0OverlayDecision::Allow { .. } => local_path,
        super::tailscale::L0OverlayDecision::WakeDiscoThenDecide => {
            // Only wake when peer is PeerRelay (unmeasured RTT) or cold Derp to see if Direct opens.
            let wake = super::tailscale::global_tailscale_cache()
                .wake_peer_disco(primary_ip, super::tailscale::DISCO_WAKE_BUDGET)
                .await;
            if super::tailscale::decide_post_wake_l0_overlay(&ts_cfg, &wake).is_none() {
                return None;
            }
            wake.path
        }
        super::tailscale::L0OverlayDecision::Deny if interface_only_probe => {
            super::tailscale::TailscalePeerPath::Unknown
        }
        super::tailscale::L0OverlayDecision::Deny => return None,
    };

    // Never hot-swap an active hbbr session into a slow DERP relay unless strict_tailscale.
    if effective_local_path == super::tailscale::TailscalePeerPath::Derp
        && ts_cfg.policy_enum() != super::tailscale::VibeTailscalePolicy::StrictTailscale
    {
        return None;
    }

    let started = Instant::now();
    for ip in candidate_ips {
        let target = SocketAddr::new(ip, listen_port);
        match super::tailscale::dial_vrts1_for_hot_swap(
            target,
            peer_id,
            expected_peer_pk,
            true,
            STAGE2_TAILSCALE_DIAL_TIMEOUT,
        )
        .await
        {
            Ok(ts) => {
                let stream_type =
                    if snap.detection_tier == super::tailscale::DetectionTier::InterfaceOnly {
                        let Some(accepted) = accept_interface_only_stage2_host_path(
                            &ts_cfg,
                            ts.host_observed_ts_path,
                        ) else {
                            super::diag::record_attempt(
                                peer_id,
                                "stage2",
                                "L0-TS",
                                "rejected",
                                started.elapsed().as_millis() as u64,
                                "ts_interface_only_host_path_rejected",
                            );
                            continue;
                        };
                        accepted
                    } else {
                        super::tailscale::classify_ts_stream_type(
                            effective_local_path,
                            ts.host_observed_ts_path,
                        )
                    };
                let peer_path = super::tailscale::stream_type_to_peer_path_str(stream_type);
                let derp_region = if stream_type == "TS/DERP" {
                    matched_peer
                        .as_ref()
                        .map(|p| p.relay.trim().to_owned())
                        .filter(|s| !s.is_empty())
                        .or(ts.derp_region)
                } else {
                    None
                };
                super::diag::record_attempt(
                    peer_id,
                    "stage2",
                    "L0-TS",
                    "succeeded",
                    started.elapsed().as_millis() as u64,
                    "ok",
                );
                return Some(Stage2TailscaleCandidate {
                    transport: Stage2Transport {
                        stream: ts.stream,
                        kcp: Some(ts.kcp),
                        stream_type,
                    },
                    peer_path,
                    derp_region,
                });
            }
            Err(super::tailscale::TailscaleDirectError::PublicKeyChanged { .. }) => {
                super::diag::record_attempt(
                    peer_id,
                    "stage2",
                    "L0-TS",
                    "failed",
                    started.elapsed().as_millis() as u64,
                    "pk_changed_blocked",
                );
                return None;
            }
            Err(err) => {
                log::debug!("vibe_p2p Stage 2 Tailscale VRTS1 dial failed: {err}");
            }
        }
    }

    super::diag::record_attempt(
        peer_id,
        "stage2",
        "L0-TS",
        "failed",
        started.elapsed().as_millis() as u64,
        "ts_stage2_dial_failed",
    );
    None
}

/// Spawns the background Stage 2 Make-Before-Break `P2pUpgrader` for an active Relay desktop
/// session. Returns `(event_rx, guard)` — dropping `guard` aborts the task immediately.
pub fn spawn_p2p_upgrader(
    peer_id: String,
    expected_peer_pk: [u8; 32],
    relay_rtt_ms: Arc<AtomicU32>,
    is_backup_relay: bool,
    mut ready_rx: watch::Receiver<Option<HotSwapSessionContext>>,
) -> (mpsc::Receiver<UpgradeEvent>, UpgraderGuard) {
    ensure_network_change_monitor_started();
    let (event_tx, event_rx) = mpsc::channel::<UpgradeEvent>(8);

    let handle = tokio::spawn(async move {
        let mut net_rx = subscribe_network_changes();
        let mut retry_rx = super::diag::subscribe_manual_retry();
        let mut temp_relay_rx = super::diag::subscribe_temp_force_relay();
        let _ = net_rx.borrow_and_update();
        let _ = retry_rx.borrow_and_update();
        let _ = temp_relay_rx.borrow_and_update();

        // Wait until Stage 1 LoginRequest + PeerInfo completes (so session_id & Hash are live).
        let ctx = loop {
            if let Some(ctx) = ready_rx.borrow().clone() {
                break ctx;
            }
            if ready_rx.changed().await.is_err() {
                return;
            }
        };

        if !super::diag::is_temp_force_relay(&peer_id) {
            let settle_deadline = time::Instant::now() + STAGE2_SETTLE_DELAY;
            loop {
                tokio::select! {
                    _ = time::sleep_until(settle_deadline) => break,
                    changed = temp_relay_rx.changed() => {
                        if changed.is_err() {
                            return;
                        }
                        let _ = temp_relay_rx.borrow_and_update();
                        if super::diag::is_temp_force_relay(&peer_id) {
                            break;
                        }
                    }
                    changed = retry_rx.changed() => {
                        if changed.is_err() {
                            return;
                        }
                        if retry_rx.borrow_and_update().0 == peer_id {
                            break;
                        }
                    }
                }
            }
        }

        let my_id = Config::get_id();
        if my_id.is_empty() || peer_id.is_empty() || peer_id == my_id {
            return;
        }
        let bind_key =
            compute_hot_swap_bind_key(&my_id, &peer_id, ctx.session_id, &ctx.salt, &ctx.challenge);
        let mut epoch: u32 = 1;
        let mut backoff_idx: usize = 0;
        let mut next_vibe_p2p_at: Option<time::Instant> = None;
        let mut vibe_p2p_unreachable = false;

        loop {
            if super::diag::is_temp_force_relay(&peer_id) {
                let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                super::diag::set_stage(&peer_id, "force_relay");
                loop {
                    if temp_relay_rx.changed().await.is_err() {
                        return;
                    }
                    let _ = temp_relay_rx.borrow_and_update();
                    if !super::diag::is_temp_force_relay(&peer_id) {
                        backoff_idx = 0;
                        next_vibe_p2p_at = None;
                        vibe_p2p_unreachable = false;
                        super::diag::set_stage(&peer_id, "stage2");
                        break;
                    }
                }
                continue;
            }

            let ws_url_opt = super::resolve_signal_ws_url();
            let access_token = LocalConfig::get_option("access_token").trim().to_owned();
            let has_vibe_p2p_signal = ws_url_opt.is_some()
                && !access_token.is_empty()
                && super::is_vibe_p2p_enabled_local();
            let ts_stage2_enabled =
                super::tailscale::can_attempt_stage2_tailscale_upgrade(&peer_id);

            if !has_vibe_p2p_signal && !ts_stage2_enabled {
                return;
            }

            let mut candidate_transport: Option<Stage2Transport> = None;
            let mut candidate_layer = "L3";
            let mut candidate_ts_meta: Option<(&'static str, Option<String>)> = None;
            let mut unreachable = vibe_p2p_unreachable;
            let mut ran_vibe_p2p_this_round = false;

            // Step 0: Zero-Server Tailscale Stage 2 probe & VRTS1 upgrade (works even without vr/api).
            if ts_stage2_enabled {
                let Some(ts_res) = run_cancellable_by_temp_force_relay(
                    &peer_id,
                    &mut temp_relay_rx,
                    try_stage2_tailscale_candidate(&peer_id, &expected_peer_pk, &[], None),
                )
                .await
                else {
                    let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                    continue;
                };
                if let Some(ts_cand) = ts_res {
                    super::diag::set_stage(&peer_id, "stage2");
                    let _ = event_tx.send(UpgradeEvent::State("upgrading")).await;
                    candidate_layer = "L0-TS";
                    candidate_ts_meta = Some((ts_cand.peer_path, ts_cand.derp_region));
                    candidate_transport = Some(ts_cand.transport);
                }
            }

            let vibe_p2p_due = has_vibe_p2p_signal
                && !vibe_p2p_unreachable
                && next_vibe_p2p_at.map_or(true, |at| time::Instant::now() >= at);

            if candidate_transport.is_none() && vibe_p2p_due {
                ran_vibe_p2p_this_round = true;
                let Some(ws_url) = ws_url_opt else {
                    return;
                };

                super::diag::set_stage(&peer_id, "stage2");
                let _ = event_tx.send(UpgradeEvent::State("upgrading")).await;

                let profile_started = Instant::now();
                let Some(profile_res) = run_cancellable_by_temp_force_relay(
                    &peer_id,
                    &mut temp_relay_rx,
                    query_remote_nat_profile(&peer_id, &ws_url, &access_token, &my_id),
                )
                .await
                else {
                    let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                    continue;
                };
                let remote_profile = match profile_res {
                    Ok(p) => p,
                    Err(err) => {
                        log::debug!("vibe_p2p Stage 2 nat_profile query failed: {err}");
                        super::diag::record_attempt(
                            &peer_id,
                            "stage2",
                            "L3",
                            "failed",
                            profile_started.elapsed().as_millis() as u64,
                            "signal_offline",
                        );
                        next_vibe_p2p_at = Some(advance_vibe_p2p_backoff(
                            &mut backoff_idx,
                            time::Instant::now(),
                        ));
                        let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                        if !wait_for_stage2_trigger_with_tailscale(
                            &peer_id,
                            &mut net_rx,
                            &mut retry_rx,
                            &mut temp_relay_rx,
                            &mut backoff_idx,
                            &mut next_vibe_p2p_at,
                            &mut vibe_p2p_unreachable,
                            false,
                            ts_stage2_enabled,
                        )
                        .await
                        {
                            return;
                        }
                        continue;
                    }
                };

                super::diag::update_remote_profile(
                    &peer_id,
                    Some(&remote_profile.udp_nat),
                    remote_profile.port_stride,
                    Some(remote_profile.ipv6_ready),
                    super::punch::remote_ipv6_udp_reachable(&remote_profile),
                    Some(remote_profile.upnp_mapped.is_some()),
                    remote_profile.capabilities.clone(),
                );

                // Backward compatibility: older hosts without `hot_swap_v1` stay cleanly on Relay.
                if !remote_profile.capabilities.iter().any(|c| c == "hot_swap_v1") {
                    log::info!("vibe_p2p Stage 2 skipped: remote host lacks hot_swap_v1 capability");
                    super::diag::update_reachability(&peer_id, true, Some("remote_no_hot_swap"));
                    super::diag::set_stage(&peer_id, "steady");
                    vibe_p2p_unreachable = true;
                    let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                    if !wait_for_stage2_trigger_with_tailscale(
                        &peer_id,
                        &mut net_rx,
                        &mut retry_rx,
                        &mut temp_relay_rx,
                        &mut backoff_idx,
                        &mut next_vibe_p2p_at,
                        &mut vibe_p2p_unreachable,
                        true,
                        ts_stage2_enabled,
                    )
                    .await
                    {
                        return;
                    }
                    continue;
                }

                // Only re-probe VRTS1 when signaling brought a genuinely new Tailscale IP or port
                // not already attempted in Step 0 (prevents duplicate 1.2s disco wake in one round).
                if ts_stage2_enabled && !remote_profile.tailscale_ips.is_empty() {
                    let extra_ips: Vec<IpAddr> = remote_profile
                        .tailscale_ips
                        .iter()
                        .filter_map(|s| s.trim().parse::<IpAddr>().ok())
                        .filter(|ip| super::tailscale::is_tailscale_ip(*ip))
                        .collect();
                    let cached_entry = super::tailscale::global_peer_cache().get(&peer_id);
                    if has_new_remote_tailscale_endpoints(
                        cached_entry.as_ref(),
                        &extra_ips,
                        remote_profile.tailscale_port,
                    ) {
                        let Some(ts_res) = run_cancellable_by_temp_force_relay(
                            &peer_id,
                            &mut temp_relay_rx,
                            try_stage2_tailscale_candidate(
                                &peer_id,
                                &expected_peer_pk,
                                &extra_ips,
                                remote_profile.tailscale_port,
                            ),
                        )
                        .await
                        else {
                            let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                            continue;
                        };
                        if let Some(ts_cand) = ts_res {
                            candidate_layer = "L0-TS";
                            candidate_ts_meta = Some((ts_cand.peer_path, ts_cand.derp_region));
                            candidate_transport = Some(ts_cand.transport);
                        }
                    }
                }

                if candidate_transport.is_none() {
                    let Some(local_profile) = run_cancellable_by_temp_force_relay(
                        &peer_id,
                        &mut temp_relay_rx,
                        super::global_nat_cache().get_or_probe(),
                    )
                    .await
                    else {
                        let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                        continue;
                    };
                    let remote_nat =
                        UdpNatType::from_wire(&remote_profile.udp_nat, remote_profile.port_stride);
                    let has_ipv6 = has_ipv6_udp_path(&local_profile, &remote_profile);
                    let has_upnp = remote_profile.upnp_mapped.is_some();
                    let ts_config = super::tailscale::load_config();
                    let both_have_overlay = local_profile
                        .lan_ipv4s
                        .iter()
                        .any(|ip| is_usable_lan_or_vpn_ipv4(*ip) == Some(2))
                        && remote_profile
                            .lan_candidates
                            .iter()
                            .filter_map(|raw| parse_candidate_ipv4(raw))
                            .any(|ip| is_usable_lan_or_vpn_ipv4(ip) == Some(2));
                    let ts_snapshot = if both_have_overlay
                        && ts_config.policy_enum() != super::tailscale::VibeTailscalePolicy::Off
                    {
                        let Some(snap) = run_cancellable_by_temp_force_relay(
                            &peer_id,
                            &mut temp_relay_rx,
                            super::tailscale::global_tailscale_cache().get_or_probe(),
                        )
                        .await
                        else {
                            let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                            continue;
                        };
                        Some(snap)
                    } else {
                        None
                    };
                    let has_lan = has_plausible_lan_or_overlay_path_with_tailscale(
                        &local_profile,
                        &remote_profile,
                        &ts_config,
                        ts_snapshot.as_ref(),
                    );
                    unreachable = is_physically_unreachable(
                        local_profile.udp_nat,
                        remote_nat,
                        has_ipv6,
                        has_upnp,
                        has_lan,
                    );
                    vibe_p2p_unreachable = unreachable;
                    if unreachable {
                        let reason = if local_profile.udp_nat == UdpNatType::UdpBlocked
                            || remote_nat == UdpNatType::UdpBlocked
                        {
                            "udp_blocked"
                        } else {
                            "dual_edm_rand_no_ipv6_upnp"
                        };
                        super::diag::update_reachability(&peer_id, true, Some(reason));
                    } else {
                        super::diag::update_reachability(&peer_id, false, None);
                    }
                    log::info!(
                        "vibe_p2p Stage 2 plan: local_nat={} remote_nat={} nat64={} ipv6={} ipv6_port_preserved={} upnp={} lan={} unreachable={}",
                        local_profile.udp_nat.as_wire_str(),
                        remote_nat.as_wire_str(),
                        local_profile.nat64_prefix.is_some(),
                        has_ipv6,
                        local_profile.ipv6_port_preserved,
                        has_upnp,
                        has_lan,
                        unreachable
                    );

                    let symmetric_strategy =
                        select_symmetric_strategy(local_profile.udp_nat, remote_nat);
                    if !unreachable {
                        if should_try_stage2_l0_l3(
                            local_profile.udp_nat,
                            remote_nat,
                            has_ipv6,
                            has_upnp,
                            has_lan,
                        ) {
                            let l0_l3_timeout = if symmetric_strategy.is_some() {
                                STAGE2_L0_L3_FAST_TIMEOUT
                            } else {
                                STAGE2_L0_L3_TIMEOUT
                            };
                            let Some(l0_l3_res) = run_cancellable_by_temp_force_relay(
                                &peer_id,
                                &mut temp_relay_rx,
                                race_l0_to_l3_upgrade(
                                    &peer_id,
                                    &ws_url,
                                    &access_token,
                                    &my_id,
                                    super::global_nat_cache(),
                                    l0_l3_timeout,
                                ),
                            )
                            .await
                            else {
                                let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                                continue;
                            };
                            match l0_l3_res {
                                Ok(t) => {
                                    candidate_layer = match t.stream_type {
                                        "P2P/TB" | "P2P/LAN" | "P2P/TS" | "P2P/TS-Relay"
                                        | "TS/DERP" => "L0",
                                        "P2P/IPv6" => "L1",
                                        "P2P/UPnP" => "L2",
                                        _ => "L3",
                                    };
                                    candidate_transport = Some(t);
                                }
                                Err(err) => {
                                    log::debug!("vibe_p2p Stage 2 L0-L3 did not succeed: {err}");
                                }
                            }
                        }

                        if candidate_transport.is_none() {
                            if let Some(strategy) = symmetric_strategy {
                                let birthday_fallback = match strategy {
                                    SymmetricStrategy::PortPrediction { easy_is_local, .. } => {
                                        let Some(l4_res) = run_cancellable_by_temp_force_relay(
                                            &peer_id,
                                            &mut temp_relay_rx,
                                            run_symmetric_punch_upgrade(
                                                &peer_id,
                                                &ws_url,
                                                &access_token,
                                                &my_id,
                                                &local_profile,
                                                strategy,
                                            ),
                                        )
                                        .await
                                        else {
                                            let _ =
                                                event_tx.send(UpgradeEvent::State("idle")).await;
                                            continue;
                                        };
                                        match l4_res {
                                            Ok(t) => {
                                                candidate_layer = "L4";
                                                candidate_transport = Some(t);
                                                None
                                            }
                                            Err(err) => {
                                                log::debug!(
                                                    "vibe_p2p Stage 2 L4 port_pred failed: {err}"
                                                );
                                                Some(SymmetricStrategy::Birthday { easy_is_local })
                                            }
                                        }
                                    }
                                    SymmetricStrategy::BidirectionalPortPrediction { .. } => {
                                        let Some(l4_res) = run_cancellable_by_temp_force_relay(
                                            &peer_id,
                                            &mut temp_relay_rx,
                                            run_symmetric_punch_upgrade(
                                                &peer_id,
                                                &ws_url,
                                                &access_token,
                                                &my_id,
                                                &local_profile,
                                                strategy,
                                            ),
                                        )
                                        .await
                                        else {
                                            let _ =
                                                event_tx.send(UpgradeEvent::State("idle")).await;
                                            continue;
                                        };
                                        match l4_res {
                                            Ok(t) => {
                                                candidate_layer = "L4";
                                                candidate_transport = Some(t);
                                            }
                                            Err(err) => {
                                                log::debug!(
                                                    "vibe_p2p Stage 2 L4 bi_port_pred failed: {err}"
                                                );
                                            }
                                        }
                                        None
                                    }
                                    SymmetricStrategy::Birthday { easy_is_local } => {
                                        Some(SymmetricStrategy::Birthday { easy_is_local })
                                    }
                                };

                                if candidate_transport.is_none() {
                                    if let Some(b_strat) = birthday_fallback {
                                        let remote_supports_birthday = remote_profile
                                            .capabilities
                                            .iter()
                                            .any(|c| c == "birthday_v1");
                                        if !remote_supports_birthday {
                                            super::diag::record_attempt(
                                                &peer_id,
                                                "stage2",
                                                "L5",
                                                "skipped",
                                                0,
                                                "remote_no_birthday",
                                            );
                                        } else if !global_birthday_cooldown().try_acquire(&peer_id)
                                        {
                                            super::diag::record_attempt(
                                                &peer_id,
                                                "stage2",
                                                "L5",
                                                "cooldown",
                                                0,
                                                "birthday_cooldown",
                                            );
                                        } else {
                                            let Some(l5_res) = run_cancellable_by_temp_force_relay(
                                                &peer_id,
                                                &mut temp_relay_rx,
                                                run_symmetric_punch_upgrade(
                                                    &peer_id,
                                                    &ws_url,
                                                    &access_token,
                                                    &my_id,
                                                    &local_profile,
                                                    b_strat,
                                                ),
                                            )
                                            .await
                                            else {
                                                let _ = event_tx
                                                    .send(UpgradeEvent::State("idle"))
                                                    .await;
                                                continue;
                                            };
                                            match l5_res {
                                                Ok(t) => {
                                                    candidate_layer = "L5";
                                                    candidate_transport = Some(t);
                                                }
                                                Err(err) => {
                                                    log::debug!(
                                                        "vibe_p2p Stage 2 L5 birthday punch failed: {err}"
                                                    );
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if super::diag::is_temp_force_relay(&peer_id) {
                drop(candidate_transport);
                let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                continue;
            }

            if let Some(mut transport) = candidate_transport {
                let mut webrtc_guard = match &transport.stream {
                    Stream::WebRTC(ws) => Some(WebRtcGuard::new(ws.clone())),
                    _ => None,
                };
                let current_epoch = epoch;
                epoch = epoch.saturating_add(1);
                let live_relay_rtt = {
                    let live = relay_rtt_ms.load(Ordering::Relaxed);
                    if live == 0 && is_backup_relay {
                        super::diag::cached_backup_relay_rtt_ms().unwrap_or(0)
                    } else {
                        live
                    }
                };
                let swap_started = Instant::now();

                // E2EE handshake + 3-packet quality gate are fully cancellable by temp_force_relay.
                let pre_commit_fut = async {
                    let fast_input_key = match secure_connection_with_expected_pk(
                        &peer_id,
                        &expected_peer_pk,
                        &mut transport.stream,
                    )
                    .await
                    {
                        Ok(k) => k,
                        Err(err) => {
                            return Err(("failed", "e2ee_handshake_failed", err.to_string()));
                        }
                    };
                    let p2p_rtt = match run_controller_quality_gate_for_relay(
                        &mut transport.stream,
                        live_relay_rtt,
                        is_backup_relay,
                    )
                    .await
                    {
                        Ok(rtt) => rtt,
                        Err((reason_code, msg)) => {
                            return Err(("rejected_gate", reason_code, msg));
                        }
                    };
                    Ok((p2p_rtt, fast_input_key))
                };

                let Some(pre_commit_res) = run_cancellable_by_temp_force_relay(
                    &peer_id,
                    &mut temp_relay_rx,
                    pre_commit_fut,
                )
                .await
                else {
                    drop(webrtc_guard);
                    drop(transport);
                    let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                    continue;
                };

                let swap_result: Result<
                    (u32, Option<super::fast_input::FastInputKeyMaterial>),
                    (&'static str, &'static str, String),
                > = match pre_commit_res {
                    Ok((p2p_rtt, fast_input_key)) => {
                        // Final check right before sending VRP2_SWITCH_STREAM and again right
                        // before sending VRP2_SWITCH_COMMIT so an in-flight toggle never commits
                        // a hot-swap against user intent.
                        match run_controller_switch_handshake_checked(
                            &mut transport.stream,
                            &my_id,
                            ctx.session_id,
                            current_epoch,
                            &bind_key,
                            SWITCH_ACK_TIMEOUT,
                            || super::diag::is_temp_force_relay(&peer_id),
                        )
                        .await
                        {
                            Ok(()) => Ok((p2p_rtt, fast_input_key)),
                            Err(err) => Err(("failed", "hot_swap_ack_timeout", err.to_string())),
                        }
                    }
                    Err(e) => Err(e),
                };

                if super::diag::is_temp_force_relay(&peer_id) && swap_result.is_err() {
                    drop(webrtc_guard);
                    drop(transport);
                    let _ = event_tx.send(UpgradeEvent::State("idle")).await;
                    continue;
                }

                match swap_result {
                    Ok((p2p_rtt, fast_input_key)) => {
                        if transport.stream.is_secured() {
                            if let (Some(kcp), Some(key_mat)) =
                                (transport.kcp.as_ref(), fast_input_key.as_ref())
                            {
                                kcp.arm_fast_input(key_mat, true);
                                kcp.arm_video_channel(key_mat, true);
                            }
                        }
                        drop(fast_input_key);
                        if let Some(guard) = webrtc_guard.take() {
                            let _ = guard.into_inner();
                        }
                        log::info!(
                            "vibe_p2p Stage 2 Make-Before-Break hot-swap succeeded transport={} p2p_rtt_ms={} relay_rtt_ms={} epoch={}",
                            transport.stream_type,
                            p2p_rtt,
                            live_relay_rtt,
                            current_epoch
                        );
                        if let Some((peer_path, derp_region)) = candidate_ts_meta.take() {
                            super::diag::update_tailscale_state(
                                &peer_id,
                                Some(peer_path),
                                derp_region.as_deref(),
                                false,
                            );
                        }
                        super::diag::set_stage(&peer_id, "steady");
                        let _ = event_tx
                            .send(UpgradeEvent::Swapped(UpgradedTransport {
                                stream: transport.stream,
                                kcp: transport.kcp,
                                stream_type: transport.stream_type,
                            }))
                            .await;
                        return;
                    }
                    Err((status, reason_code, err_msg)) => {
                        super::diag::record_attempt(
                            &peer_id,
                            "stage2",
                            candidate_layer,
                            status,
                            swap_started.elapsed().as_millis() as u64,
                            reason_code,
                        );
                        log::info!(
                            "vibe_p2p Stage 2 hot-swap aborted (keeping Relay): {err_msg}"
                        );
                        // `webrtc_guard` & `transport` drop cleanly here; old Relay is untouched.
                    }
                }
            }

            if ran_vibe_p2p_this_round && !unreachable {
                next_vibe_p2p_at = Some(advance_vibe_p2p_backoff(
                    &mut backoff_idx,
                    time::Instant::now(),
                ));
            }

            let _ = event_tx.send(UpgradeEvent::State("idle")).await;
            super::diag::set_stage(&peer_id, if unreachable && !ts_stage2_enabled { "steady" } else { "stage2" });
            if !wait_for_stage2_trigger_with_tailscale(
                &peer_id,
                &mut net_rx,
                &mut retry_rx,
                &mut temp_relay_rx,
                &mut backoff_idx,
                &mut next_vibe_p2p_at,
                &mut vibe_p2p_unreachable,
                unreachable,
                ts_stage2_enabled,
            )
            .await
            {
                return;
            }
        }
    });

    (
        event_rx,
        UpgraderGuard {
            _abort: AbortOnDrop(handle),
        },
    )
}

fn advance_vibe_p2p_backoff(backoff_idx: &mut usize, now: time::Instant) -> time::Instant {
    let wait_secs = STEADY_BACKOFF_SECS[(*backoff_idx).min(STEADY_BACKOFF_SECS.len() - 1)];
    *backoff_idx = (*backoff_idx + 1).min(STEADY_BACKOFF_SECS.len() - 1);
    now + Duration::from_secs(wait_secs)
}

fn compute_stage2_wait_deadline(
    now: time::Instant,
    backoff_idx: &mut usize,
    next_vibe_p2p_at: &mut Option<time::Instant>,
    physically_unreachable: bool,
    ts_stage2_enabled: bool,
) -> Option<time::Instant> {
    if physically_unreachable {
        return ts_stage2_enabled.then_some(now + STAGE2_TAILSCALE_RECHECK_INTERVAL);
    }

    let valid_vibe_dl = match *next_vibe_p2p_at {
        Some(v_dl) if v_dl > now => Some(v_dl),
        Some(_) => {
            // Never return an already-expired deadline (which would spin in a 0ms tight loop).
            let refreshed = advance_vibe_p2p_backoff(backoff_idx, now);
            *next_vibe_p2p_at = Some(refreshed);
            Some(refreshed)
        }
        None if !ts_stage2_enabled => {
            let refreshed = advance_vibe_p2p_backoff(backoff_idx, now);
            *next_vibe_p2p_at = Some(refreshed);
            Some(refreshed)
        }
        None => None,
    };

    if ts_stage2_enabled {
        let ts_dl = now + STAGE2_TAILSCALE_RECHECK_INTERVAL;
        Some(match valid_vibe_dl {
            Some(v_dl) if v_dl < ts_dl => v_dl,
            _ => ts_dl,
        })
    } else {
        valid_vibe_dl
    }
}

#[allow(clippy::too_many_arguments)]
async fn wait_for_stage2_trigger_with_tailscale(
    peer_id: &str,
    net_rx: &mut watch::Receiver<u64>,
    retry_rx: &mut watch::Receiver<(String, u64)>,
    temp_relay_rx: &mut watch::Receiver<u64>,
    backoff_idx: &mut usize,
    next_vibe_p2p_at: &mut Option<time::Instant>,
    vibe_p2p_unreachable: &mut bool,
    physically_unreachable: bool,
    ts_stage2_enabled: bool,
) -> bool {
    let deadline = compute_stage2_wait_deadline(
        time::Instant::now(),
        backoff_idx,
        next_vibe_p2p_at,
        physically_unreachable,
        ts_stage2_enabled,
    );

    loop {
        let sleep_fut = async {
            match deadline {
                Some(dl) => time::sleep_until(dl).await,
                None => std::future::pending::<()>().await,
            }
        };

        tokio::select! {
            changed = net_rx.changed() => {
                if changed.is_err() {
                    return false;
                }
                time::sleep(NETWORK_CHANGE_DEBOUNCE).await;
                let _ = net_rx.borrow_and_update();
                *backoff_idx = 0;
                *next_vibe_p2p_at = None;
                *vibe_p2p_unreachable = false;
                return true;
            }
            changed = retry_rx.changed() => {
                if changed.is_err() {
                    return false;
                }
                let target_peer = retry_rx.borrow_and_update().0.clone();
                if target_peer == peer_id {
                    *backoff_idx = 0;
                    *next_vibe_p2p_at = None;
                    *vibe_p2p_unreachable = false;
                    return true;
                }
            }
            changed = temp_relay_rx.changed() => {
                if changed.is_err() {
                    return false;
                }
                let _ = temp_relay_rx.borrow_and_update();
                if !super::diag::is_temp_force_relay(peer_id) {
                    *backoff_idx = 0;
                    *next_vibe_p2p_at = None;
                    *vibe_p2p_unreachable = false;
                }
                return true;
            }
            _ = sleep_fut => {
                return true;
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct TailscaleMonitorTransition {
    pub new_stream_type: &'static str,
    pub peer_path: &'static str,
    pub derp_region: Option<String>,
    pub changed: bool,
    pub should_probe_native_p2p: bool,
}

/// Pure decision function for the 15s active-Tailscale degradation & recovery monitor.
pub(crate) fn evaluate_tailscale_monitor_transition(
    current_stream_type: &'static str,
    current_derp_region: Option<&str>,
    observed_path: super::tailscale::TailscalePeerPath,
    observed_derp_region: Option<&str>,
    policy: super::tailscale::VibeTailscalePolicy,
) -> TailscaleMonitorTransition {
    let new_stream_type = match observed_path {
        super::tailscale::TailscalePeerPath::Direct => "P2P/TS",
        super::tailscale::TailscalePeerPath::PeerRelay => "P2P/TS-Relay",
        super::tailscale::TailscalePeerPath::Derp => "TS/DERP",
        super::tailscale::TailscalePeerPath::Offline
        | super::tailscale::TailscalePeerPath::Unknown => current_stream_type,
    };
    let peer_path = super::tailscale::stream_type_to_peer_path_str(new_stream_type);
    let derp_region = if new_stream_type == "TS/DERP" {
        observed_derp_region
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| s.to_ascii_lowercase())
    } else {
        None
    };

    let changed = new_stream_type != current_stream_type
        || derp_region.as_deref() != current_derp_region;
    let degraded_to_derp =
        current_stream_type != "TS/DERP" && new_stream_type == "TS/DERP";
    let should_probe_native_p2p = degraded_to_derp
        && matches!(
            policy,
            super::tailscale::VibeTailscalePolicy::Auto
                | super::tailscale::VibeTailscalePolicy::DirectOnly
        );

    TailscaleMonitorTransition {
        new_stream_type,
        peer_path,
        derp_region,
        changed,
        should_probe_native_p2p,
    }
}

/// Returns `true` only when `remote_profile` provides a Tailscale IP or valid listening port not
/// already present in `cached_entry`, preventing duplicate `disco` wake probes in the same Stage 2
/// round after Step 0 already tried the cached endpoints.
pub(crate) fn has_new_remote_tailscale_endpoints(
    cached_entry: Option<&super::tailscale::TailscalePeerCacheEntry>,
    extra_ips: &[IpAddr],
    extra_port: Option<u16>,
) -> bool {
    if extra_ips.is_empty() {
        return false;
    }
    let Some(entry) = cached_entry else {
        return true;
    };
    let cached_ips = entry.parsed_tailscale_ips();
    if extra_ips.iter().any(|ip| !cached_ips.contains(ip)) {
        return true;
    }
    extra_port
        .filter(|&p| p >= 1024)
        .is_some_and(|p| p != entry.listen_port)
}

/// Never sends manual Tailscale IP / MagicDNS (`*.ts.net`) targets to `vr/api` signaling.
pub(crate) fn should_probe_native_derp_escape(
    peer_id: &str,
    transition: &TailscaleMonitorTransition,
) -> bool {
    transition.should_probe_native_p2p
        && super::tailscale::parse_manual_tailscale_target(peer_id).is_none()
}

/// Spawns the lightweight 15s degradation & recovery monitor for active Tailscale sessions
/// (`"P2P/TS"`, `"P2P/TS-Relay"`, `"TS/DERP"`). Automatically aborted on drop when `io_loop` exits.
pub fn spawn_tailscale_path_monitor(
    peer_id: String,
    expected_peer_pk: Option<[u8; 32]>,
    initial_stream_type: &'static str,
    relay_rtt_ms: Arc<AtomicU32>,
    is_policy_relay: bool,
    ready_rx: watch::Receiver<Option<HotSwapSessionContext>>,
) -> (mpsc::Receiver<UpgradeEvent>, UpgraderGuard) {
    ensure_network_change_monitor_started();
    let (event_tx, event_rx) = mpsc::channel::<UpgradeEvent>(8);

    let handle = tokio::spawn(async move {
        let mut net_rx = subscribe_network_changes();
        let _ = net_rx.borrow_and_update();

        let mut current_stream_type = initial_stream_type;
        let mut current_derp_region: Option<String> = None;
        let mut degradation_probe_attempted = false;
        let mut epoch: u32 = 100;

        loop {
            tokio::select! {
                _ = time::sleep(TAILSCALE_MONITOR_INTERVAL) => {}
                changed = net_rx.changed() => {
                    if changed.is_err() {
                        return;
                    }
                    time::sleep(NETWORK_CHANGE_DEBOUNCE).await;
                    let _ = net_rx.borrow_and_update();
                }
            }

            let ts_cfg = super::tailscale::load_config();
            let snap = super::tailscale::global_tailscale_cache()
                .force_probe_if_stale(TAILSCALE_PROBE_STALE_AGE)
                .await;
            if !snap.installed || !snap.running {
                continue;
            }

            let matched_peer = super::tailscale::global_peer_cache()
                .get(&peer_id)
                .and_then(|entry| {
                    super::tailscale::resolve_peer_candidate_ips(
                        &entry,
                        Some(&snap),
                        ts_cfg.prefer_ipv6_fallback,
                    )
                    .1
                })
                .or_else(|| match super::tailscale::parse_manual_tailscale_target(&peer_id) {
                    Some(super::tailscale::ManualTailscaleTarget::Ip { ip, .. }) => {
                        super::tailscale::lookup_peer_by_ip(&snap, ip).cloned()
                    }
                    Some(super::tailscale::ManualTailscaleTarget::MagicDns { host, .. }) => {
                        super::tailscale::lookup_peer_by_dns_name(&snap, &host).cloned()
                    }
                    None => None,
                });
            let Some(ts_peer) = matched_peer else {
                continue;
            };

            let observed_path = super::tailscale::classify_peer_info(&ts_peer);
            let observed_region = if observed_path == super::tailscale::TailscalePeerPath::Derp {
                let r = ts_peer.relay.trim();
                (!r.is_empty()).then_some(r)
            } else {
                None
            };

            let transition = evaluate_tailscale_monitor_transition(
                current_stream_type,
                current_derp_region.as_deref(),
                observed_path,
                observed_region,
                ts_cfg.policy_enum(),
            );

            let zero_server = super::diag::is_tailscale_zero_server(&peer_id);
            super::diag::update_tailscale_state(
                &peer_id,
                Some(transition.peer_path),
                transition.derp_region.as_deref(),
                zero_server,
            );

            if transition.changed {
                current_stream_type = transition.new_stream_type;
                current_derp_region = transition.derp_region.clone();
                if current_stream_type == "P2P/TS" {
                    degradation_probe_attempted = false;
                }
                if event_tx
                    .send(UpgradeEvent::PathUpdated {
                        stream_type: transition.new_stream_type,
                    })
                    .await
                    .is_err()
                {
                    return;
                }
            }

            // One-shot background native L1-L5 hot-swap escape when degraded from P2P/TS into DERP
            // under `auto` or `direct_only` (strict_tailscale and manual IP/*.ts.net targets stay
            // 100% zero-server and never leak to vr/api signaling).
            if should_probe_native_derp_escape(&peer_id, &transition)
                && !degradation_probe_attempted
                && !is_policy_relay
                && !super::diag::is_temp_force_relay(&peer_id)
                && super::diag::path_switch_cooldown_remaining_ms(&peer_id) == 0
                && super::is_enabled_for_client(is_policy_relay)
            {
                let (Some(peer_pk), Some(ctx)) = (expected_peer_pk, ready_rx.borrow().clone())
                else {
                    continue;
                };
                let Some(ws_url) = super::resolve_signal_ws_url() else {
                    continue;
                };
                let access_token = LocalConfig::get_option("access_token").trim().to_owned();
                let my_id = Config::get_id();
                if access_token.is_empty() || my_id.is_empty() || my_id == peer_id {
                    continue;
                }

                degradation_probe_attempted = true;
                let candidate = match race_l0_to_l3_upgrade(
                    &peer_id,
                    &ws_url,
                    &access_token,
                    &my_id,
                    super::global_nat_cache(),
                    STAGE2_L0_L3_FAST_TIMEOUT,
                )
                .await
                {
                    Ok(t) if !super::tailscale::is_tailscale_stream_type(t.stream_type) => t,
                    _ => continue,
                };

                let mut transport = candidate;
                let mut webrtc_guard = match &transport.stream {
                    Stream::WebRTC(ws) => Some(WebRtcGuard::new(ws.clone())),
                    _ => None,
                };
                let Ok(fast_input_key) = secure_connection_with_expected_pk(
                    &peer_id,
                    &peer_pk,
                    &mut transport.stream,
                )
                .await
                else {
                    continue;
                };
                let live_derp_rtt = relay_rtt_ms.load(Ordering::Relaxed);
                // Strict comparison (`is_backup_relay = true`) ensures we only swap out of
                // Tailscale DERP when native P2P genuinely beats the live DERP RTT!
                let Ok(p2p_rtt) = run_controller_quality_gate_for_relay(
                    &mut transport.stream,
                    live_derp_rtt,
                    true,
                )
                .await
                else {
                    continue;
                };
                let bind_key = compute_hot_swap_bind_key(
                    &my_id,
                    &peer_id,
                    ctx.session_id,
                    &ctx.salt,
                    &ctx.challenge,
                );
                let current_epoch = epoch;
                epoch = epoch.saturating_add(1);
                if run_controller_switch_handshake_checked(
                    &mut transport.stream,
                    &my_id,
                    ctx.session_id,
                    current_epoch,
                    &bind_key,
                    SWITCH_ACK_TIMEOUT,
                    || super::diag::is_temp_force_relay(&peer_id),
                )
                .await
                .is_err()
                {
                    continue;
                }

                if transport.stream.is_secured() {
                    if let (Some(kcp), Some(key_mat)) =
                        (transport.kcp.as_ref(), fast_input_key.as_ref())
                    {
                        kcp.arm_fast_input(key_mat, true);
                        kcp.arm_video_channel(key_mat, true);
                    }
                }
                drop(fast_input_key);
                if let Some(guard) = webrtc_guard.take() {
                    let _ = guard.into_inner();
                }
                log::info!(
                    "vibe_p2p Tailscale DERP escape hot-swap succeeded transport={} p2p_rtt_ms={} derp_rtt_ms={}",
                    transport.stream_type,
                    p2p_rtt,
                    live_derp_rtt
                );
                super::diag::update_tailscale_state(
                    &peer_id,
                    Some(transition.peer_path),
                    transition.derp_region.as_deref(),
                    false,
                );
                let _ = event_tx
                    .send(UpgradeEvent::Swapped(UpgradedTransport {
                        stream: transport.stream,
                        kcp: transport.kcp,
                        stream_type: transport.stream_type,
                    }))
                    .await;
                return;
            }
        }
    });

    (
        event_rx,
        UpgraderGuard {
            _abort: AbortOnDrop(handle),
        },
    )
}

async fn wait_until_temp_force_relay_enabled(
    peer_id: &str,
    temp_relay_rx: &mut watch::Receiver<u64>,
) {
    loop {
        if super::diag::is_temp_force_relay(peer_id) {
            return;
        }
        if temp_relay_rx.changed().await.is_err() {
            std::future::pending::<()>().await;
        }
        let _ = temp_relay_rx.borrow_and_update();
    }
}

async fn run_cancellable_by_temp_force_relay<F, T>(
    peer_id: &str,
    temp_relay_rx: &mut watch::Receiver<u64>,
    fut: F,
) -> Option<T>
where
    F: std::future::Future<Output = T>,
{
    if super::diag::is_temp_force_relay(peer_id) {
        return None;
    }
    tokio::select! {
        biased;
        _ = wait_until_temp_force_relay_enabled(peer_id, temp_relay_rx) => None,
        out = fut => Some(out),
    }
}

#[cfg(test)]
#[allow(dead_code)]
async fn wait_for_stage2_trigger(
    peer_id: &str,
    net_rx: &mut watch::Receiver<u64>,
    retry_rx: &mut watch::Receiver<(String, u64)>,
    temp_relay_rx: &mut watch::Receiver<u64>,
    backoff_idx: &mut usize,
    physically_unreachable: bool,
) -> bool {
    wait_for_stage2_trigger_with_debounce(
        peer_id,
        net_rx,
        retry_rx,
        temp_relay_rx,
        backoff_idx,
        physically_unreachable,
        NETWORK_CHANGE_DEBOUNCE,
    )
    .await
}

#[cfg(test)]
async fn wait_for_stage2_trigger_with_debounce(
    peer_id: &str,
    net_rx: &mut watch::Receiver<u64>,
    retry_rx: &mut watch::Receiver<(String, u64)>,
    temp_relay_rx: &mut watch::Receiver<u64>,
    backoff_idx: &mut usize,
    physically_unreachable: bool,
    debounce: Duration,
) -> bool {
    let deadline = if physically_unreachable {
        None
    } else {
        let wait_secs = STEADY_BACKOFF_SECS[(*backoff_idx).min(STEADY_BACKOFF_SECS.len() - 1)];
        *backoff_idx = (*backoff_idx + 1).min(STEADY_BACKOFF_SECS.len() - 1);
        Some(time::Instant::now() + Duration::from_secs(wait_secs))
    };

    loop {
        let sleep_fut = async {
            match deadline {
                Some(dl) => time::sleep_until(dl).await,
                None => std::future::pending::<()>().await,
            }
        };

        tokio::select! {
            changed = net_rx.changed() => {
                if changed.is_err() {
                    return false;
                }
                time::sleep(debounce).await;
                let _ = net_rx.borrow_and_update();
                *backoff_idx = 0;
                return true;
            }
            changed = retry_rx.changed() => {
                if changed.is_err() {
                    return false;
                }
                let target_peer = retry_rx.borrow_and_update().0.clone();
                if target_peer == peer_id {
                    *backoff_idx = 0;
                    return true;
                }
            }
            changed = temp_relay_rx.changed() => {
                if changed.is_err() {
                    return false;
                }
                let _ = temp_relay_rx.borrow_and_update();
                if !super::diag::is_temp_force_relay(peer_id) {
                    *backoff_idx = 0;
                }
                return true;
            }
            _ = sleep_fut => {
                return true;
            }
        }
    }
}

#[cfg(test)]
async fn wait_for_retry_or_network_change_with_debounce(
    net_rx: &mut watch::Receiver<u64>,
    backoff_idx: &mut usize,
    physically_unreachable: bool,
    debounce: Duration,
) -> bool {
    if physically_unreachable {
        // Sleep indefinitely until the OS reports a network change; zero wasted retries.
        if net_rx.changed().await.is_err() {
            return false;
        }
        time::sleep(debounce).await;
        // Consume all burst callbacks that landed during the debounce window so one OS
        // network transition triggers strictly one Stage 2 re-probe.
        let _ = net_rx.borrow_and_update();
        *backoff_idx = 0;
        return true;
    }

    let wait_secs = STEADY_BACKOFF_SECS[(*backoff_idx).min(STEADY_BACKOFF_SECS.len() - 1)];
    *backoff_idx = (*backoff_idx + 1).min(STEADY_BACKOFF_SECS.len() - 1);
    tokio::select! {
        changed = net_rx.changed() => {
            if changed.is_err() {
                return false;
            }
            time::sleep(debounce).await;
            let _ = net_rx.borrow_and_update();
            *backoff_idx = 0;
            true
        }
        _ = time::sleep(Duration::from_secs(wait_secs)) => true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::message_proto::TestDelay;
    use bytes::Bytes;
    use hbb_common::{
        bytes_codec::BytesCodec,
        sodiumoxide::crypto::secretbox,
        tcp::{DynTcpStream, FramedStream},
        tokio::net::{TcpListener, TcpStream, UdpSocket},
        tokio_util::codec::Framed,
    };
    use crate::kcp_stream::KcpTuningProfile;

    async fn loopback_stream_pair() -> (Stream, Stream) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (cli_res, srv_res) = tokio::join!(TcpStream::connect(addr), listener.accept());
        let cli = cli_res.unwrap();
        let (srv, _) = srv_res.unwrap();
        let cli_addr = cli.local_addr().unwrap();
        let srv_addr = srv.local_addr().unwrap();
        let make = |sock: TcpStream, local_addr| {
            Stream::Tcp(FramedStream(
                Framed::new(DynTcpStream(Box::new(sock)), BytesCodec::new()),
                local_addr,
                None,
                0,
            ))
        };
        (make(cli, cli_addr), make(srv, srv_addr))
    }

    #[test]
    fn quality_gate_threshold_pass_and_fail_cases() {
        // Requires 3/3 probes (0% loss)
        assert!(!quality_gate_allows(2, 20, 80));
        assert!(!quality_gate_allows(0, 0, 80));

        // Threshold = max(relay_rtt + 80, 150) for default primary relay
        assert!(quality_gate_allows(3, 150, 50)); // max(130, 150) = 150 -> pass
        assert!(!quality_gate_allows(3, 151, 50)); // 151 > 150 -> fail
        assert!(quality_gate_allows(3, 260, 180)); // max(260, 150) = 260 -> pass
        assert!(!quality_gate_allows(3, 261, 180)); // 261 > 260 -> fail
        assert!(quality_gate_allows_for_relay(3, 165, 85, false)); // default relay: max(165, 150) = 165 -> pass
        assert!(quality_gate_allows_for_relay(3, 280, 200, false)); // default relay: 280 <= 280 -> pass

        // Healthy backup relay (< 110ms): strict p2p_rtt <= relay_rtt + 25 (no 150ms floor!)
        assert!(!quality_gate_allows_for_relay(3, 165, 85, true)); // 165 > 110 -> reject!
        assert!(!quality_gate_allows_for_relay(3, 111, 85, true)); // 111 > 110 -> reject!
        assert!(quality_gate_allows_for_relay(3, 110, 85, true)); // 110 <= 110 -> pass
        assert!(!quality_gate_allows_for_relay(2, 80, 85, true)); // 2/3 probes -> reject (loss)

        // Degraded backup relay (>= 110ms): falls back to normal escape gate max(relay + 80, 150)
        assert!(quality_gate_allows_for_relay(3, 220, 140, true)); // 220 <= 140 + 80 -> pass
        assert!(!quality_gate_allows_for_relay(3, 221, 140, true)); // 221 > 220 -> fail
    }

    #[tokio::test]
    async fn quality_gate_for_relay_returns_structured_reason_codes() {
        // 1. Healthy backup relay (85ms) rejecting slower P2P (~135ms) -> "gate_backup_relay_better"
        let (mut cli, mut srv) = loopback_stream_pair().await;
        let srv_task = tokio::spawn(async move {
            for _ in 0..3 {
                let bytes = srv.next_timeout(2000).await.unwrap().unwrap();
                let (seq, nonce) = decode_probe_frame(&bytes, VRP2_PROBE_REQ).unwrap();
                time::sleep(Duration::from_millis(135)).await;
                let rsp = encode_probe_frame(VRP2_PROBE_RSP, seq, &nonce);
                srv.send_bytes(Bytes::copy_from_slice(&rsp)).await.unwrap();
            }
        });
        let err = run_controller_quality_gate_for_relay(&mut cli, 85, true)
            .await
            .unwrap_err();
        assert_eq!(err.0, "gate_backup_relay_better");
        srv_task.await.unwrap();

        // 2. Default relay (50ms) rejecting high RTT (~180ms) -> "gate_rtt_high"
        let (mut cli, mut srv) = loopback_stream_pair().await;
        let srv_task = tokio::spawn(async move {
            for _ in 0..3 {
                let bytes = srv.next_timeout(2000).await.unwrap().unwrap();
                let (seq, nonce) = decode_probe_frame(&bytes, VRP2_PROBE_REQ).unwrap();
                time::sleep(Duration::from_millis(180)).await;
                let rsp = encode_probe_frame(VRP2_PROBE_RSP, seq, &nonce);
                srv.send_bytes(Bytes::copy_from_slice(&rsp)).await.unwrap();
            }
        });
        let err = run_controller_quality_gate_for_relay(&mut cli, 50, false)
            .await
            .unwrap_err();
        assert_eq!(err.0, "gate_rtt_high");
        srv_task.await.unwrap();

        // 3. Probe timeout / packet loss -> "gate_loss"
        let (mut cli, mut srv) = loopback_stream_pair().await;
        let srv_task = tokio::spawn(async move {
            let _ = srv.next_timeout(1000).await;
        });
        let err = run_controller_quality_gate_for_relay(&mut cli, 85, true)
            .await
            .unwrap_err();
        assert_eq!(err.0, "gate_loss");
        srv_task.await.unwrap();
    }

    #[tokio::test]
    async fn quality_gate_end_to_end_pass_and_high_rtt_or_loss_fail() {
        // Case 1: fast loopback passes 3/3 probes with 0% loss
        let (mut cli, mut srv) = loopback_stream_pair().await;
        let srv_task = tokio::spawn(async move {
            for _ in 0..3 {
                let bytes = srv.next_timeout(2000).await.unwrap().unwrap();
                let (seq, nonce) = decode_probe_frame(&bytes, VRP2_PROBE_REQ).unwrap();
                let rsp = encode_probe_frame(VRP2_PROBE_RSP, seq, &nonce);
                srv.send_bytes(Bytes::copy_from_slice(&rsp)).await.unwrap();
            }
        });
        let p2p_rtt = run_controller_quality_gate(&mut cli, 80)
            .await
            .expect("fast loopback quality gate must pass");
        assert!(p2p_rtt <= 150);
        srv_task.await.unwrap();

        // Case 2: high RTT (> max(50 + 30, 150) = 150ms) fails gate
        let (mut cli, mut srv) = loopback_stream_pair().await;
        let srv_task = tokio::spawn(async move {
            for _ in 0..3 {
                let bytes = srv.next_timeout(2000).await.unwrap().unwrap();
                let (seq, nonce) = decode_probe_frame(&bytes, VRP2_PROBE_REQ).unwrap();
                time::sleep(Duration::from_millis(180)).await;
                let rsp = encode_probe_frame(VRP2_PROBE_RSP, seq, &nonce);
                srv.send_bytes(Bytes::copy_from_slice(&rsp)).await.unwrap();
            }
        });
        let err = run_controller_quality_gate(&mut cli, 50).await;
        assert!(err.is_err(), "high-RTT path must fail quality gate");
        srv_task.await.unwrap();

        // Case 3: packet loss (peer drops probe #2) fails gate
        let (mut cli, mut srv) = loopback_stream_pair().await;
        let srv_task = tokio::spawn(async move {
            let bytes = srv.next_timeout(2000).await.unwrap().unwrap();
            let (seq, nonce) = decode_probe_frame(&bytes, VRP2_PROBE_REQ).unwrap();
            let rsp = encode_probe_frame(VRP2_PROBE_RSP, seq, &nonce);
            srv.send_bytes(Bytes::copy_from_slice(&rsp)).await.unwrap();
            // Intentionally drop probe #1 (never reply)
            let _ = srv.next_timeout(1000).await;
        });
        let err = run_controller_quality_gate(&mut cli, 80).await;
        assert!(err.is_err(), "lossy path must fail quality gate");
        srv_task.await.unwrap();
    }

    #[tokio::test]
    async fn hot_swap_loopback_success_wrong_key_anti_replay_ack_timeout_and_guard_cleanup() {
        let registry = Arc::new(HotSwapRegistry::new());
        let controller_id = "111222333";
        let controlled_id = "444555666";
        let session_id = 987_654_321u64;
        let bind_key = compute_hot_swap_bind_key(
            controller_id,
            controlled_id,
            session_id,
            "salt-xyz",
            "chal-999",
        );

        let (mut swap_rx, guard) =
            registry.register(controller_id.to_owned(), session_id, bind_key);
        assert!(registry.contains(controller_id, session_id));

        // 1. Wrong bind_key MUST be rejected before touching the active Relay session.
        {
            let (mut cli, srv) = loopback_stream_pair().await;
            let reg_c = registry.clone();
            let srv_handle = tokio::spawn(async move {
                handle_controlled_hot_swap_with_registry(&reg_c, srv, None, false).await
            });
            let wrong_key = compute_hot_swap_bind_key(
                controller_id,
                controlled_id,
                session_id,
                "wrong-salt",
                "chal-999",
            );
            run_controller_quality_gate(&mut cli, 80).await.unwrap();
            let cli_res = run_controller_switch_handshake(
                &mut cli,
                controller_id,
                session_id,
                1,
                &wrong_key,
                Duration::from_millis(300),
            )
            .await;
            assert!(cli_res.is_err());
            assert!(srv_handle.await.unwrap().is_err());
            assert!(swap_rx.try_recv().is_err());
        }

        // 2. Valid 3-way Prepare -> ACK -> Commit hot-swap at epoch=1 succeeds end-to-end
        //    and seamlessly carries post-swap frames ordered right after COMMIT!
        {
            let (mut cli, srv) = loopback_stream_pair().await;
            let reg_c = registry.clone();
            let srv_handle = tokio::spawn(async move {
                handle_controlled_hot_swap_with_registry(&reg_c, srv, None, false).await
            });
            let cli_handle = tokio::spawn(async move {
                run_controller_quality_gate(&mut cli, 80).await?;
                run_controller_switch_handshake(
                    &mut cli,
                    controller_id,
                    session_id,
                    1,
                    &bind_key,
                    Duration::from_millis(1000),
                )
                .await?;
                // Immediately send application frame right after COMMIT on the same ordered stream.
                cli.send_bytes(Bytes::from_static(b"post-swap-video-frame"))
                    .await?;
                Ok::<Stream, hbb_common::anyhow::Error>(cli)
            });

            let mut inbound = time::timeout(Duration::from_secs(2), swap_rx.recv())
                .await
                .unwrap()
                .expect("expected committed HotSwapInbound delivery");
            assert_eq!(inbound.epoch, 1);

            srv_handle.await.unwrap().unwrap();
            let _swapped_cli = cli_handle.await.unwrap().unwrap();

            // Verify live data flows cleanly on the swapped stream immediately after COMMIT.
            let got = inbound.stream.next_timeout(2000).await.unwrap().unwrap();
            assert_eq!(&got[..], b"post-swap-video-frame");
        }

        // 3. Monotonic epoch anti-replay: replaying epoch=1 MUST be rejected!
        {
            let (mut cli, srv) = loopback_stream_pair().await;
            let reg_c = registry.clone();
            let srv_handle = tokio::spawn(async move {
                handle_controlled_hot_swap_with_registry(&reg_c, srv, None, false).await
            });
            run_controller_quality_gate(&mut cli, 80).await.unwrap();
            let replay_res = run_controller_switch_handshake(
                &mut cli,
                controller_id,
                session_id,
                1,
                &bind_key,
                Duration::from_millis(300),
            )
            .await;
            assert!(replay_res.is_err());
            assert!(srv_handle.await.unwrap().is_err());
            assert!(swap_rx.try_recv().is_err());
        }

        // 4. Dual-ended rollback when ACK is dropped/delayed past controller timeout:
        //    Controlled runs REAL `handle_controlled_hot_swap_with_commit_timeout` (sends ACK,
        //    waits for COMMIT), while an in-the-middle forwarder drops ACK so controller times
        //    out and never sends COMMIT. Neither side may touch or close the live Relay stream!
        {
            let (mut old_relay_cli, mut old_relay_srv) = loopback_stream_pair().await;
            let (mut cli_end, mut mitm_cli) = loopback_stream_pair().await;
            let (mut mitm_srv, srv_end) = loopback_stream_pair().await;

            // Proxy forwards probes and VRP2_SWITCH_STREAM, then drops VRP2_SWITCH_ACK!
            let proxy_handle = tokio::spawn(async move {
                loop {
                    tokio::select! {
                        c2s = mitm_cli.next_timeout(1500) => {
                            let Some(Ok(bytes)) = c2s else { break; };
                            if mitm_srv.send_bytes(bytes.freeze()).await.is_err() {
                                break;
                            }
                        }
                        s2c = mitm_srv.next_timeout(1500) => {
                            let Some(Ok(bytes)) = s2c else { break; };
                            // Drop VRP2_SWITCH_ACK (type=4) to simulate cross-border ACK loss!
                            if bytes.len() >= 5 && bytes[0..4] == VRP2_MAGIC && bytes[4] == VRP2_SWITCH_ACK {
                                continue;
                            }
                            if mitm_cli.send_bytes(bytes.freeze()).await.is_err() {
                                break;
                            }
                        }
                    }
                }
            });

            let reg_c = registry.clone();
            let srv_handle = tokio::spawn(async move {
                handle_controlled_hot_swap_with_commit_timeout(
                    &reg_c,
                    srv_end,
                    None,
                    false,
                    Duration::from_millis(250),
                )
                .await
            });

            run_controller_quality_gate(&mut cli_end, 80).await.unwrap();
            let timeout_res = run_controller_switch_handshake(
                &mut cli_end,
                controller_id,
                session_id,
                2,
                &bind_key,
                Duration::from_millis(120),
            )
            .await;
            assert!(timeout_res.is_err(), "dropped ACK must trigger controller rollback");
            drop(cli_end);

            let srv_res = srv_handle.await.unwrap();
            assert!(srv_res.is_err(), "missing COMMIT must trigger controlled rollback");
            let _ = proxy_handle.await;

            // Critical invariant: Connection::start was NEVER handed a swap!
            assert!(
                swap_rx.try_recv().is_err(),
                "controlled side must never touch Connection::start without valid COMMIT"
            );

            // Live Relay stream remains 100% operational in BOTH directions!
            old_relay_cli
                .send_bytes(Bytes::from_static(b"relay-c2s-still-alive"))
                .await
                .unwrap();
            let got_srv = old_relay_srv.next_timeout(2000).await.unwrap().unwrap();
            assert_eq!(&got_srv[..], b"relay-c2s-still-alive");

            old_relay_srv
                .send_bytes(Bytes::from_static(b"relay-s2c-still-alive"))
                .await
                .unwrap();
            let got_cli = old_relay_cli.next_timeout(2000).await.unwrap().unwrap();
            assert_eq!(&got_cli[..], b"relay-s2c-still-alive");
        }

        // 5. Forged COMMIT (e.g. reflecting ACK frame or wrong MAC) must be rejected.
        {
            let nonce = [0x33u8; VRP2_SWITCH_NONCE_LEN];
            let ack = encode_switch_ack_frame(session_id, 3, &nonce, &bind_key);
            assert!(!verify_switch_commit_frame(
                &ack, session_id, 3, &nonce, &bind_key
            ));
            let mut commit = encode_switch_commit_frame(session_id, 3, &nonce, &bind_key);
            assert!(verify_switch_commit_frame(
                &commit, session_id, 3, &nonce, &bind_key
            ));
            commit[60] ^= 0x01;
            assert!(!verify_switch_commit_frame(
                &commit, session_id, 3, &nonce, &bind_key
            ));
        }

        // 6. Dropping HotSwapRegistrationGuard deterministically cleans up registry entry.
        drop(guard);
        assert!(!registry.contains(controller_id, session_id));
    }

    #[tokio::test]
    async fn network_change_debounce_coalesces_burst_into_single_wakeup() {
        let (tx, mut rx) = watch::channel(0u64);
        let mut backoff_idx = 2usize;

        let waiter = tokio::spawn(async move {
            let woke = wait_for_retry_or_network_change_with_debounce(
                &mut rx,
                &mut backoff_idx,
                true,
                Duration::from_millis(80),
            )
            .await;
            (woke, backoff_idx, rx.has_changed().unwrap())
        });

        // Simulate a burst of 10 SCDynamicStore callbacks spanning 50ms inside the 80ms debounce window.
        for i in 1..=10u64 {
            tx.send(i).unwrap();
            time::sleep(Duration::from_millis(5)).await;
        }

        let (woke, next_backoff, still_dirty) = waiter.await.unwrap();
        assert!(woke);
        assert_eq!(next_backoff, 0);
        assert!(
            !still_dirty,
            "watch receiver must be clean after debounce so one burst never causes double re-probe"
        );
    }

    #[tokio::test]
    async fn hot_swap_rejects_plaintext_downgrade_and_lan_overrides_unreachability() {
        // P2-1: LAN/Overlay availability prevents dual EdmRand or WAN UdpBlocked from being
        // marked permanently unreachable and activates Stage 2 L0-L3 racing.
        assert!(is_physically_unreachable(
            UdpNatType::EdmRand,
            UdpNatType::EdmRand,
            false,
            false,
            false
        ));
        assert!(!is_physically_unreachable(
            UdpNatType::EdmRand,
            UdpNatType::EdmRand,
            false,
            false,
            true
        ));
        assert!(should_try_stage2_l0_l3(
            UdpNatType::EdmRand,
            UdpNatType::EdmRand,
            false,
            false,
            true
        ));
        assert!(!is_physically_unreachable(
            UdpNatType::UdpBlocked,
            UdpNatType::EdmRand,
            false,
            false,
            true
        ));

        // P1-1: When `run_identity_handshake == true`, a peer that replies with an empty
        // `PublicKey` (attempting plaintext downgrade) must be rejected fail-closed.
        let registry = Arc::new(HotSwapRegistry::new());
        let (mut cli, srv) = loopback_stream_pair().await;
        let reg_c = registry.clone();
        let srv_handle = tokio::spawn(async move {
            handle_controlled_hot_swap_with_registry(&reg_c, srv, None, true).await
        });

        // Read SignedId (if server has a keypair) or ignore, then send an empty PublicKey.
        let _ = cli.next_timeout(500).await;
        let mut downgrade_msg = Message::new();
        downgrade_msg.set_public_key(PublicKey::new());
        let _ = cli.send(&downgrade_msg).await;

        let res = srv_handle.await.unwrap();
        assert!(
            res.is_err(),
            "controlled hot-swap must fail closed when identity_handshake leaves stream unsecured"
        );
    }

    #[tokio::test]
    async fn encrypted_kcp_vibe_p2p_hot_swap_preserves_nacl_encryption_and_bidirectional_nonces() {
        // P0-1 regression test: establish a REAL KcpStream (VibeP2p profile) pair, enable
        // split-key NaCl encryption (`KX_VERSION_LATEST = 1`) on both ends, run full Stage 2
        // 3-probe quality gate + 3-way Prepare->ACK->Commit hot-swap, and exchange protobuf
        // Messages bidirectionally post-swap to guarantee VRP2 frames go through Encrypt::enc
        // and bidirectional nonces remain 100% synchronized.
        let sock_cli = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let sock_srv = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        sock_cli.connect(sock_srv.local_addr().unwrap()).await.unwrap();
        sock_srv.connect(sock_cli.local_addr().unwrap()).await.unwrap();

        let (cli_res, srv_res) = tokio::join!(
            KcpStream::connect_with_profile(
                Arc::new(sock_cli),
                Duration::from_secs(5),
                KcpTuningProfile::VibeP2p,
            ),
            KcpStream::accept_with_profile(
                Arc::new(sock_srv),
                Duration::from_secs(5),
                None,
                KcpTuningProfile::VibeP2p,
            ),
        );
        let (_kcp_cli, mut cli_stream) = cli_res.expect("kcp connect");
        let (kcp_srv, mut srv_stream) = srv_res.expect("kcp accept");

        // Key both streams identically with split-key NaCl (KX_VERSION_LATEST = 1).
        let shared_key = secretbox::gen_key();
        let init_pk = [0x11u8; 32];
        let resp_pk = [0x22u8; 32];
        let transcript = tcp::KxTranscript {
            initiator_pk: &init_pk,
            responder_pk: &resp_pk,
            advertised: tcp::KX_VERSION_LATEST,
            picked: tcp::KX_VERSION_LATEST,
        };
        cli_stream
            .set_negotiated_key(shared_key.clone(), true, &transcript)
            .unwrap();
        srv_stream
            .set_negotiated_key(shared_key, false, &transcript)
            .unwrap();
        assert!(cli_stream.is_secured(), "controller KCP stream must be NaCl encrypted");
        assert!(srv_stream.is_secured(), "controlled KCP stream must be NaCl encrypted");

        let registry = Arc::new(HotSwapRegistry::new());
        let controller_id = "111222333";
        let controlled_id = "444555666";
        let session_id = 424_242_424u64;
        let bind_key = compute_hot_swap_bind_key(
            controller_id,
            controlled_id,
            session_id,
            "enc-salt",
            "enc-chal",
        );
        let (mut swap_rx, _guard) =
            registry.register(controller_id.to_owned(), session_id, bind_key);

        let reg_c = registry.clone();
        let srv_handle = tokio::spawn(async move {
            handle_controlled_hot_swap_with_registry(&reg_c, srv_stream, Some(kcp_srv), false).await
        });

        let cli_handle = tokio::spawn(async move {
            run_controller_quality_gate(&mut cli_stream, 80).await?;
            run_controller_switch_handshake(
                &mut cli_stream,
                controller_id,
                session_id,
                1,
                &bind_key,
                Duration::from_millis(1000),
            )
            .await?;
            Ok::<Stream, hbb_common::anyhow::Error>(cli_stream)
        });

        let mut inbound = time::timeout(Duration::from_secs(3), swap_rx.recv())
            .await
            .unwrap()
            .expect("expected encrypted KCP HotSwapInbound delivery");
        srv_handle.await.unwrap().unwrap();
        let mut swapped_cli = cli_handle.await.unwrap().unwrap();

        // Exchange standard RustDesk protobuf Messages in BOTH directions after swap!
        let mut msg_c2s = Message::new();
        msg_c2s.set_test_delay(TestDelay {
            time: 12345,
            from_client: true,
            ..Default::default()
        });
        swapped_cli.send(&msg_c2s).await.unwrap();
        let raw_srv = inbound.stream.next_timeout(2000).await.unwrap().unwrap();
        let parsed_srv = Message::parse_from_bytes(&raw_srv).unwrap();
        match parsed_srv.union {
            Some(message::Union::TestDelay(td)) => {
                assert_eq!(td.time, 12345);
                assert!(td.from_client);
            }
            other => panic!("unexpected c2s message: {other:?}"),
        }

        let mut msg_s2c = Message::new();
        msg_s2c.set_test_delay(TestDelay {
            time: 67890,
            from_client: false,
            ..Default::default()
        });
        inbound.stream.send(&msg_s2c).await.unwrap();
        let raw_cli = swapped_cli.next_timeout(2000).await.unwrap().unwrap();
        let parsed_cli = Message::parse_from_bytes(&raw_cli).unwrap();
        match parsed_cli.union {
            Some(message::Union::TestDelay(td)) => {
                assert_eq!(td.time, 67890);
                assert!(!td.from_client);
            }
            other => panic!("unexpected s2c message: {other:?}"),
        }
    }

    #[test]
    fn has_plausible_lan_or_overlay_path_distinguishes_wan_lan_and_overlay_topologies() {
        let mk_local = |lan: Vec<Ipv4Addr>, ext: Vec<Ipv4Addr>| LocalNatProfile {
            udp_nat: UdpNatType::EdmRand,
            external_ipv4: ext.first().copied(),
            external_ipv4s: ext,
            ipv6_addrs: Vec::new(),
            lan_ipv4s: lan,
            upnp_available: false,
            probed_at: Instant::now(),
            ..Default::default()
        };
        let mk_remote = |lan: Vec<&str>, ext: Vec<&str>| NatProfilePayload {
            udp_nat: "eim".to_owned(),
            port_stride: None,
            ipv6_ready: false,
            upnp_mapped: None,
            lan_candidates: lan.into_iter().map(str::to_owned).collect(),
            external_ipv4s: ext.into_iter().map(str::to_owned).collect(),
            capabilities: vec!["hot_swap_v1".to_owned()],
            ..Default::default()
        };

        // 1. Corp Mac (10.x, public A) <-> Home Mac (192.168.1.x, public B): NOT LAN!
        let corp = mk_local(
            vec![Ipv4Addr::new(10, 172, 5, 12)],
            vec![Ipv4Addr::new(1, 2, 3, 4)],
        );
        let home = mk_remote(vec!["192.168.1.20:0"], vec!["5.6.7.8"]);
        assert!(!has_plausible_lan_or_overlay_path(&corp, &home));

        // 2. Two distinct homes both using 192.168.1.x behind disjoint public WAN IPs: NOT LAN!
        let home_a = mk_local(
            vec![Ipv4Addr::new(192, 168, 1, 10)],
            vec![Ipv4Addr::new(8, 8, 4, 4)],
        );
        let home_b = mk_remote(vec!["192.168.1.25:0"], vec!["9.9.9.9"]);
        assert!(!has_plausible_lan_or_overlay_path(&home_a, &home_b));

        // 3. Two Macs on the same home Wi-Fi sharing public WAN IP: YES LAN!
        let home_same = mk_remote(vec!["192.168.1.25:0"], vec!["8.8.4.4"]);
        assert!(has_plausible_lan_or_overlay_path(&home_a, &home_same));

        // 4. Two Macs on an isolated corporate intranet (no public STUN egress, same /16): YES LAN!
        let intra_a = mk_local(vec![Ipv4Addr::new(10, 88, 1, 10)], vec![]);
        let intra_b = mk_remote(vec!["10.88.2.20:0"], vec![]);
        assert!(has_plausible_lan_or_overlay_path(&intra_a, &intra_b));

        // 5. Dual Tailscale/overlay VPN (100.64.0.0/10) across disjoint WAN IPs & dual EdmRand: YES!
        let ts_a = mk_local(
            vec![Ipv4Addr::new(10, 172, 5, 12), Ipv4Addr::new(100, 88, 1, 2)],
            vec![Ipv4Addr::new(1, 2, 3, 4)],
        );
        let ts_b = mk_remote(
            vec!["192.168.1.20:0", "100.88.9.10:0"],
            vec!["5.6.7.8"],
        );
        assert!(has_plausible_lan_or_overlay_path(&ts_a, &ts_b));

        // 6. Dual Thunderbolt Bridge (169.254/16) across disjoint WAN IPs: YES L0!
        let tb_a = mk_local(
            vec![Ipv4Addr::new(169, 254, 10, 20), Ipv4Addr::new(10, 172, 5, 12)],
            vec![Ipv4Addr::new(1, 2, 3, 4)],
        );
        let tb_b = mk_remote(
            vec!["169.254.10.21:51234", "192.168.1.20:51234"],
            vec!["5.6.7.8"],
        );
        assert!(has_plausible_lan_or_overlay_path(&tb_a, &tb_b));

        // 7. Single-sided Thunderbolt Bridge (only remote has 169.254/16): NOT L0!
        assert!(!has_plausible_lan_or_overlay_path(&corp, &tb_b));
    }

    #[test]
    fn has_plausible_lan_or_overlay_path_with_tailscale_gates_overlay_by_policy_and_status() {
        let local_ts = LocalNatProfile {
            udp_nat: UdpNatType::EdmRand,
            external_ipv4: Some(Ipv4Addr::new(198, 51, 100, 1)),
            external_ipv4s: vec![Ipv4Addr::new(198, 51, 100, 1)],
            ipv6_addrs: Vec::new(),
            lan_ipv4s: vec![
                Ipv4Addr::new(10, 172, 5, 12),
                Ipv4Addr::new(100, 64, 0, 10),
            ],
            upnp_available: false,
            probed_at: Instant::now(),
            ..Default::default()
        };
        let remote_ts = NatProfilePayload {
            udp_nat: "edm_rand".to_owned(),
            port_stride: None,
            ipv6_ready: false,
            upnp_mapped: None,
            lan_candidates: vec!["192.168.1.20:0".to_owned(), "100.64.0.20:0".to_owned()],
            external_ipv4s: vec!["203.0.113.5".to_owned()],
            capabilities: vec!["hot_swap_v1".to_owned()],
            ..Default::default()
        };

        let make_snap = |tier, cur_addr: &str, relay: &str, online: bool| {
            super::super::tailscale::TailscaleStatusSnapshot {
                installed: tier != super::super::tailscale::DetectionTier::NotInstalled,
                running: tier != super::super::tailscale::DetectionTier::NotInstalled,
                backend_state: "Running".to_owned(),
                detection_tier: tier,
                self_id: "nSelf".to_owned(),
                self_dns_name: "self.tailnet-example.ts.net.".to_owned(),
                self_ips: vec![IpAddr::V4(Ipv4Addr::new(100, 64, 0, 10))],
                tailnet_name: "tailnet-example.ts.net".to_owned(),
                magic_dns_suffix: "tailnet-example.ts.net".to_owned(),
                peers: vec![super::super::tailscale::TailscalePeerInfo {
                    id: "nPeer".to_owned(),
                    host_name: "work-mac".to_owned(),
                    dns_name: "work-mac.tailnet-example.ts.net.".to_owned(),
                    tailscale_ips: vec![IpAddr::V4(Ipv4Addr::new(100, 64, 0, 20))],
                    online,
                    active: true,
                    cur_addr: cur_addr.to_owned(),
                    peer_relay: String::new(),
                    relay: relay.to_owned(),
                    os: "macOS".to_owned(),
                }],
                probed_at: Instant::now(),
            }
        };

        let auto_cfg = super::super::tailscale::VibeTailscaleConfig::default();
        let off_cfg = super::super::tailscale::VibeTailscaleConfig {
            policy: "off".to_owned(),
            ..Default::default()
        };
        let direct_only_cfg = super::super::tailscale::VibeTailscaleConfig {
            policy: "direct_only".to_owned(),
            ..Default::default()
        };
        let strict_cfg = super::super::tailscale::VibeTailscaleConfig {
            policy: "strict_tailscale".to_owned(),
            ..Default::default()
        };

        let snap_direct = make_snap(
            super::super::tailscale::DetectionTier::LocalApiStandalone,
            "203.0.113.5:41641",
            "hkg",
            true,
        );
        let snap_derp = make_snap(
            super::super::tailscale::DetectionTier::LocalApiStandalone,
            "",
            "hkg",
            true,
        );
        let snap_not_installed = super::super::tailscale::TailscaleStatusSnapshot::not_installed();
        let snap_iface_only = super::super::tailscale::TailscaleStatusSnapshot::interface_only(
            vec![IpAddr::V4(Ipv4Addr::new(100, 64, 0, 10))],
        );

        // Policy Off -> overlay does NOT trigger has_lan.
        assert!(!has_plausible_lan_or_overlay_path_with_tailscale(
            &local_ts,
            &remote_ts,
            &off_cfg,
            Some(&snap_direct),
        ));
        // NotInstalled -> overlay does NOT trigger has_lan.
        assert!(!has_plausible_lan_or_overlay_path_with_tailscale(
            &local_ts,
            &remote_ts,
            &auto_cfg,
            Some(&snap_not_installed),
        ));
        // DirectOnly + confirmed DERP -> overlay does NOT trigger has_lan.
        assert!(!has_plausible_lan_or_overlay_path_with_tailscale(
            &local_ts,
            &remote_ts,
            &direct_only_cfg,
            Some(&snap_derp),
        ));
        // DirectOnly + Direct -> plausible!
        assert!(has_plausible_lan_or_overlay_path_with_tailscale(
            &local_ts,
            &remote_ts,
            &direct_only_cfg,
            Some(&snap_direct),
        ));
        // InterfaceOnly -> denied under Auto, allowed under StrictTailscale.
        assert!(!has_plausible_lan_or_overlay_path_with_tailscale(
            &local_ts,
            &remote_ts,
            &auto_cfg,
            Some(&snap_iface_only),
        ));
        assert!(has_plausible_lan_or_overlay_path_with_tailscale(
            &local_ts,
            &remote_ts,
            &strict_cfg,
            Some(&snap_iface_only),
        ));

        // Physical same-LAN stays true even when Tailscale policy == Off!
        let same_lan_remote = NatProfilePayload {
            udp_nat: "eim".to_owned(),
            port_stride: None,
            ipv6_ready: false,
            upnp_mapped: None,
            lan_candidates: vec!["10.172.5.99:0".to_owned()],
            external_ipv4s: vec!["198.51.100.1".to_owned()],
            capabilities: vec![],
            ..Default::default()
        };
        assert!(has_plausible_lan_or_overlay_path_with_tailscale(
            &local_ts,
            &same_lan_remote,
            &off_cfg,
            Some(&snap_not_installed),
        ));
    }

    #[test]
    fn accept_interface_only_stage2_host_path_enforces_policy_and_peer_relay_gate() {
        use super::super::tailscale::{TailscalePeerPath, VibeTailscaleConfig};

        let auto_allow_pr = VibeTailscaleConfig {
            policy: "auto".to_owned(),
            allow_peer_relay: true,
            ..Default::default()
        };
        assert_eq!(
            accept_interface_only_stage2_host_path(&auto_allow_pr, TailscalePeerPath::Direct),
            Some("P2P/TS")
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&auto_allow_pr, TailscalePeerPath::PeerRelay),
            Some("P2P/TS-Relay")
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&auto_allow_pr, TailscalePeerPath::Derp),
            None
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&auto_allow_pr, TailscalePeerPath::Unknown),
            None
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&auto_allow_pr, TailscalePeerPath::Offline),
            None
        );

        let auto_no_pr = VibeTailscaleConfig {
            policy: "auto".to_owned(),
            allow_peer_relay: false,
            ..Default::default()
        };
        assert_eq!(
            accept_interface_only_stage2_host_path(&auto_no_pr, TailscalePeerPath::Direct),
            Some("P2P/TS")
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&auto_no_pr, TailscalePeerPath::PeerRelay),
            None
        );

        let direct_only = VibeTailscaleConfig {
            policy: "direct_only".to_owned(),
            allow_peer_relay: true,
            ..Default::default()
        };
        assert_eq!(
            accept_interface_only_stage2_host_path(&direct_only, TailscalePeerPath::Direct),
            Some("P2P/TS")
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&direct_only, TailscalePeerPath::PeerRelay),
            None
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&direct_only, TailscalePeerPath::Derp),
            None
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&direct_only, TailscalePeerPath::Unknown),
            None
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&direct_only, TailscalePeerPath::Offline),
            None
        );

        let strict = VibeTailscaleConfig {
            policy: "strict_tailscale".to_owned(),
            allow_peer_relay: false,
            ..Default::default()
        };
        assert_eq!(
            accept_interface_only_stage2_host_path(&strict, TailscalePeerPath::Direct),
            Some("P2P/TS")
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&strict, TailscalePeerPath::PeerRelay),
            Some("P2P/TS-Relay")
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&strict, TailscalePeerPath::Derp),
            Some("TS/DERP")
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&strict, TailscalePeerPath::Unknown),
            Some("TS/DERP")
        );
        assert_eq!(
            accept_interface_only_stage2_host_path(&strict, TailscalePeerPath::Offline),
            Some("TS/DERP")
        );

        let off = VibeTailscaleConfig {
            policy: "off".to_owned(),
            ..Default::default()
        };
        assert_eq!(
            accept_interface_only_stage2_host_path(&off, TailscalePeerPath::Direct),
            None
        );
    }

    #[tokio::test]
    async fn stage2_trigger_wakes_on_matching_manual_retry_even_when_unreachable() {
        let (_net_tx, mut net_rx) = watch::channel(0u64);
        let (retry_tx, mut retry_rx) = watch::channel((String::new(), 0u64));
        let (_temp_tx, mut temp_rx) = watch::channel(0u64);
        let mut backoff_idx = 2usize;

        let waiter = tokio::spawn(async move {
            let woke = wait_for_stage2_trigger_with_debounce(
                "900200301",
                &mut net_rx,
                &mut retry_rx,
                &mut temp_rx,
                &mut backoff_idx,
                true,
                Duration::from_millis(20),
            )
            .await;
            (woke, backoff_idx)
        });

        // Retry for a DIFFERENT peer must NOT wake this waiter.
        retry_tx.send(("999999999".to_owned(), 1)).unwrap();
        time::sleep(Duration::from_millis(25)).await;
        assert!(!waiter.is_finished());

        // Retry for THIS peer wakes immediately and resets backoff_idx to 0.
        retry_tx.send(("900200301".to_owned(), 2)).unwrap();
        let (woke, next_backoff) = waiter.await.unwrap();
        assert!(woke);
        assert_eq!(next_backoff, 0);
    }

    #[tokio::test]
    async fn stage2_trigger_wakes_immediately_on_temp_force_relay_toggle() {
        let (_net_tx, mut net_rx) = watch::channel(0u64);
        let (_retry_tx, mut retry_rx) = watch::channel((String::new(), 0u64));
        let (temp_tx, mut temp_rx) = watch::channel(0u64);
        let mut backoff_idx = 2usize;

        let waiter = tokio::spawn(async move {
            let woke = wait_for_stage2_trigger_with_debounce(
                "900200302",
                &mut net_rx,
                &mut retry_rx,
                &mut temp_rx,
                &mut backoff_idx,
                true,
                Duration::from_millis(20),
            )
            .await;
            (woke, backoff_idx)
        });

        temp_tx.send(1).unwrap();
        let (woke, next_backoff) = waiter.await.unwrap();
        assert!(woke);
        assert_eq!(next_backoff, 0);
    }

    #[tokio::test]
    async fn temp_force_relay_cancels_in_flight_stage2_probe_immediately_and_blocks_commit() {
        let peer = "900200303";
        super::super::diag::clear_temp_force_relay(peer);
        let mut temp_rx = super::super::diag::subscribe_temp_force_relay();
        let _ = temp_rx.borrow_and_update();

        // 1. In-flight slow Stage 2 probe/gate future is cancelled immediately when
        // temp_force_relay turns on (never waits for the 5s timeout).
        let started = Instant::now();
        let task = tokio::spawn(async move {
            run_cancellable_by_temp_force_relay(peer, &mut temp_rx, async {
                time::sleep(Duration::from_secs(5)).await;
                42u32
            })
            .await
        });

        time::sleep(Duration::from_millis(30)).await;
        super::super::diag::set_temp_force_relay(peer, true);

        let res = task.await.unwrap();
        assert_eq!(res, None, "in-flight Stage 2 future must be aborted immediately");
        assert!(
            started.elapsed() < Duration::from_millis(500),
            "cancellation took too long: {:?}",
            started.elapsed()
        );

        // 2. Even if temp_force_relay flips during ACK wait, run_controller_switch_handshake_checked
        // aborts BEFORE sending VRP2_SWITCH_COMMIT so controlled side keeps Relay untouched.
        let (mut ctrl_stream, mut peer_stream) = loopback_stream_pair().await;
        let bind_key = compute_hot_swap_bind_key("111", peer, 777, "salt", "chal");
        let abort_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let abort_flag_ctrl = abort_flag.clone();
        let abort_flag_peer = abort_flag.clone();

        let peer_task = tokio::spawn(async move {
            let frame = run_controlled_probe_and_read_switch(
                &mut peer_stream,
                Duration::from_secs(2),
            )
            .await
            .unwrap();
            // Flip temp_force_relay right before sending ACK so controller sees it before COMMIT.
            abort_flag_peer.store(true, Ordering::SeqCst);
            send_switch_ack(
                &mut peer_stream,
                frame.session_id,
                frame.epoch,
                &frame.nonce,
                &bind_key,
            )
            .await
            .unwrap();
            // Controlled side must NOT receive VRP2_SWITCH_COMMIT.
            wait_for_switch_commit(
                &mut peer_stream,
                frame.session_id,
                frame.epoch,
                &frame.nonce,
                &bind_key,
                Duration::from_millis(250),
            )
            .await
        });

        let ctrl_res = run_controller_switch_handshake_checked(
            &mut ctrl_stream,
            "111",
            777,
            1,
            &bind_key,
            Duration::from_secs(1),
            move || abort_flag_ctrl.load(Ordering::SeqCst),
        )
        .await;
        assert!(ctrl_res.is_err(), "controller must abort before COMMIT");
        assert!(
            peer_task.await.unwrap().is_err(),
            "controlled peer must not receive COMMIT when aborted"
        );

        super::super::diag::clear_temp_force_relay(peer);
    }

    #[tokio::test]
    async fn wait_network_change_debounced_coalesces_burst_and_handles_closed_sender() {
        let (tx, mut rx) = watch::channel(0u64);
        let waiter = tokio::spawn(async move {
            let woke = wait_network_change_debounced(&mut rx, Duration::from_millis(60)).await;
            (woke, rx)
        });

        for i in 1..=8u64 {
            tx.send(i).unwrap();
            time::sleep(Duration::from_millis(4)).await;
        }

        let (woke, mut rx) = waiter.await.unwrap();
        assert!(woke);
        assert!(
            !rx.has_changed().unwrap(),
            "burst notifications inside debounce window must coalesce into one clean trigger"
        );

        drop(tx);
        assert!(
            !wait_network_change_debounced(&mut rx, Duration::from_millis(20)).await,
            "closed watch sender must return false"
        );
    }

    #[test]
    fn tailscale_monitor_transition_handles_degradation_recovery_and_policies() {
        use super::super::tailscale::{TailscalePeerPath, VibeTailscalePolicy};

        // 1. P2P/TS -> TS/DERP under `auto`: HUD updates to TS/DERP, region recorded, triggers native P2P probe.
        let t_auto = evaluate_tailscale_monitor_transition(
            "P2P/TS",
            None,
            TailscalePeerPath::Derp,
            Some("HKG"),
            VibeTailscalePolicy::Auto,
        );
        assert_eq!(t_auto.new_stream_type, "TS/DERP");
        assert_eq!(t_auto.peer_path, "derp");
        assert_eq!(t_auto.derp_region.as_deref(), Some("hkg"));
        assert!(t_auto.changed);
        assert!(t_auto.should_probe_native_p2p);

        // 2. P2P/TS -> TS/DERP under `strict_tailscale`: HUD updates, NEVER probes VibeRemote server!
        let t_strict = evaluate_tailscale_monitor_transition(
            "P2P/TS",
            None,
            TailscalePeerPath::Derp,
            Some("sin"),
            VibeTailscalePolicy::StrictTailscale,
        );
        assert_eq!(t_strict.new_stream_type, "TS/DERP");
        assert_eq!(t_strict.derp_region.as_deref(), Some("sin"));
        assert!(t_strict.changed);
        assert!(!t_strict.should_probe_native_p2p);

        // 3. Recovery TS/DERP -> P2P/TS: HUD updates back to P2P/TS, derp_region cleared, no native probe.
        let t_recover = evaluate_tailscale_monitor_transition(
            "TS/DERP",
            Some("hkg"),
            TailscalePeerPath::Direct,
            None,
            VibeTailscalePolicy::Auto,
        );
        assert_eq!(t_recover.new_stream_type, "P2P/TS");
        assert_eq!(t_recover.peer_path, "direct");
        assert_eq!(t_recover.derp_region, None);
        assert!(t_recover.changed);
        assert!(!t_recover.should_probe_native_p2p);

        // 4. Steady state P2P/TS -> P2P/TS: changed=false, no noise.
        let t_steady = evaluate_tailscale_monitor_transition(
            "P2P/TS",
            None,
            TailscalePeerPath::Direct,
            None,
            VibeTailscalePolicy::Auto,
        );
        assert!(!t_steady.changed);
        assert!(!t_steady.should_probe_native_p2p);

        // 5. PeerRelay transition updates to P2P/TS-Relay cleanly.
        let t_pr = evaluate_tailscale_monitor_transition(
            "TS/DERP",
            Some("hkg"),
            TailscalePeerPath::PeerRelay,
            None,
            VibeTailscalePolicy::Auto,
        );
        assert_eq!(t_pr.new_stream_type, "P2P/TS-Relay");
        assert_eq!(t_pr.peer_path, "peer_relay");
        assert_eq!(t_pr.derp_region, None);
        assert!(t_pr.changed);
        assert!(!t_pr.should_probe_native_p2p);
    }

    #[tokio::test]
    async fn stage2_wait_never_spins_on_expired_backoff_deadline() {
        // 1. Non-Tailscale user with expired `next_vibe_p2p_at` refreshes into the future and
        // advances `backoff_idx` instead of waking in 0ms.
        let now = time::Instant::now();
        let expired = now.checked_sub(Duration::from_secs(5)).unwrap_or(now);
        let mut backoff_idx = 1usize;
        let mut next_at = Some(expired);
        let dl = compute_stage2_wait_deadline(now, &mut backoff_idx, &mut next_at, false, false)
            .expect("future backoff deadline");
        assert_eq!(backoff_idx, 2);
        assert_eq!(dl, now + Duration::from_secs(STEADY_BACKOFF_SECS[1]));
        assert_eq!(next_at, Some(dl));

        // 2. Tailscale-enabled user with expired `next_vibe_p2p_at` refreshes `next_vibe_p2p_at`
        // to the future and caps the sleep deadline to the 15s Tailscale recheck interval.
        let mut backoff_ts = 0usize;
        let mut next_at_ts = Some(expired);
        let dl_ts =
            compute_stage2_wait_deadline(now, &mut backoff_ts, &mut next_at_ts, false, true)
                .expect("tailscale recheck deadline");
        assert_eq!(backoff_ts, 1);
        assert_eq!(
            next_at_ts,
            Some(now + Duration::from_secs(STEADY_BACKOFF_SECS[0]))
        );
        assert_eq!(dl_ts, now + STAGE2_TAILSCALE_RECHECK_INTERVAL);

        // 3. End-to-end async check: `wait_for_stage2_trigger_with_tailscale` with an expired
        // `next_vibe_p2p_at` must NOT return immediately (0ms spin).
        let (_net_tx, mut net_rx) = watch::channel(0u64);
        let (_retry_tx, mut retry_rx) = watch::channel((String::new(), 0u64));
        let (_temp_tx, mut temp_rx) = watch::channel(0u64);
        let mut live_backoff = 1usize;
        let mut live_next_at = Some(expired);
        let mut unreachable = false;
        let res = time::timeout(
            Duration::from_millis(80),
            wait_for_stage2_trigger_with_tailscale(
                "900200399",
                &mut net_rx,
                &mut retry_rx,
                &mut temp_rx,
                &mut live_backoff,
                &mut live_next_at,
                &mut unreachable,
                false,
                false,
            ),
        )
        .await;
        assert!(
            res.is_err(),
            "wait_for_stage2_trigger_with_tailscale must sleep on future backoff, not spin at 0ms"
        );
        assert_eq!(live_backoff, 2);
        assert!(live_next_at.is_some_and(|at| at > now));
    }

    #[test]
    fn derp_escape_blocks_manual_targets_and_stage2_skips_duplicate_tailscale_endpoints() {
        use super::super::tailscale::{
            TailscalePeerCache, TailscalePeerPath, TrustSource, VibeTailscalePolicy,
        };

        // P2-1: Manual Tailscale IP / MagicDNS sessions MUST NEVER send their raw target to vr/api.
        let degraded = evaluate_tailscale_monitor_transition(
            "P2P/TS",
            None,
            TailscalePeerPath::Derp,
            Some("hkg"),
            VibeTailscalePolicy::Auto,
        );
        assert!(degraded.should_probe_native_p2p);
        assert!(should_probe_native_derp_escape("900123456", &degraded));
        assert!(!should_probe_native_derp_escape("100.64.1.20", &degraded));
        assert!(!should_probe_native_derp_escape(
            "100.64.1.20:21120",
            &degraded
        ));
        assert!(!should_probe_native_derp_escape(
            "fd7a:115c:a1e0::20",
            &degraded
        ));
        assert!(!should_probe_native_derp_escape(
            "work-mac.tailnet-example.ts.net",
            &degraded
        ));

        // P2-2: Duplicate Tailscale IP + same port from signaling must NOT trigger a second
        // 1.2s disco wake in the same Stage 2 round, while a new IP or rotated port MUST.
        let cache = TailscalePeerCache::new_in_memory();
        let ip1 = IpAddr::V4(Ipv4Addr::new(100, 64, 9, 10));
        let ip2 = IpAddr::V4(Ipv4Addr::new(100, 64, 9, 20));
        cache
            .upsert_verified(
                true,
                "900123456",
                &[0x33u8; 32],
                &[ip1],
                21120,
                None,
                "WorkMac",
                TrustSource::RsPkVerified,
            )
            .unwrap();
        let cached = cache.get("900123456");

        assert!(!has_new_remote_tailscale_endpoints(
            cached.as_ref(),
            &[],
            None
        ));
        assert!(!has_new_remote_tailscale_endpoints(
            cached.as_ref(),
            &[ip1],
            Some(21120)
        ));
        assert!(!has_new_remote_tailscale_endpoints(
            cached.as_ref(),
            &[ip1],
            None
        ));
        assert!(has_new_remote_tailscale_endpoints(
            cached.as_ref(),
            &[ip1, ip2],
            Some(21120)
        ));
        assert!(has_new_remote_tailscale_endpoints(
            cached.as_ref(),
            &[ip1],
            Some(21125)
        ));
        assert!(has_new_remote_tailscale_endpoints(None, &[ip1], Some(21120)));
    }

    #[test]
    fn orthogonal_ipv6_reachability_matrix_never_killed_by_ipv4_udp_blocked() {
        let v6: std::net::Ipv6Addr = "2409:8a00:1234::1".parse().unwrap();

        // 1. iPhone cellular (IPv4 UdpBlocked, IPv6 STUN ok) <-> Corp Mac (EdmRand, IPv6 STUN ok)
        let local_cellular = LocalNatProfile {
            udp_nat: UdpNatType::UdpBlocked,
            ipv6_addrs: vec![v6],
            ipv6_udp_reachable: true,
            ipv6_stun_probed: true,
            ..Default::default()
        };
        let remote_corp = NatProfilePayload {
            udp_nat: "edm_rand".to_owned(),
            ipv6_ready: true,
            ipv6_udp_reachable: true,
            capabilities: vec![
                "hot_swap_v1".to_owned(),
                super::super::punch::CAP_BIDIR_IPV6_V1.to_owned(),
            ],
            ..Default::default()
        };
        let has_ipv6 = has_ipv6_udp_path(&local_cellular, &remote_corp);
        assert!(has_ipv6, "orthogonal IPv6 UDP path must be detected");
        assert!(!is_physically_unreachable(
            UdpNatType::UdpBlocked,
            UdpNatType::EdmRand,
            has_ipv6,
            false,
            false
        ));
        assert!(should_try_stage2_l0_l3(
            UdpNatType::UdpBlocked,
            UdpNatType::EdmRand,
            has_ipv6,
            false,
            false
        ));

        // 2. Legacy remote peer (no bidir_ipv6_v1, ipv6_ready = true, omits ipv6_udp_reachable) -> conservatively reachable!
        let remote_legacy = NatProfilePayload {
            udp_nat: "edm_rand".to_owned(),
            ipv6_ready: true,
            ipv6_udp_reachable: false,
            capabilities: vec!["hot_swap_v1".to_owned()],
            ..Default::default()
        };
        assert!(has_ipv6_udp_path(&local_cellular, &remote_legacy));

        // 3. New remote peer with IPv6 UDP confirmed blocked -> has_ipv6_udp_path == false!
        let remote_v6_blocked = NatProfilePayload {
            udp_nat: "edm_rand".to_owned(),
            ipv6_ready: true,
            ipv6_udp_reachable: false,
            capabilities: vec![
                "hot_swap_v1".to_owned(),
                super::super::punch::CAP_BIDIR_IPV6_V1.to_owned(),
            ],
            ..Default::default()
        };
        assert!(!has_ipv6_udp_path(&local_cellular, &remote_v6_blocked));
        assert!(is_physically_unreachable(
            UdpNatType::UdpBlocked,
            UdpNatType::EdmRand,
            false,
            false,
            false
        ));
        assert!(!should_try_stage2_l0_l3(
            UdpNatType::UdpBlocked,
            UdpNatType::EdmRand,
            false,
            false,
            false
        ));

        // 4. Local IPv6 UDP confirmed blocked (all-UDP-blocked enterprise firewall) -> has_ipv6_udp_path == false!
        let local_all_blocked = LocalNatProfile {
            udp_nat: UdpNatType::UdpBlocked,
            ipv6_addrs: vec![v6],
            ipv6_udp_reachable: false,
            ipv6_stun_probed: true,
            ..Default::default()
        };
        assert!(!has_ipv6_udp_path(&local_all_blocked, &remote_corp));
    }
}

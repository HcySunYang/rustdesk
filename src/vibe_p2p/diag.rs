#![allow(dead_code)]

use base::config::keys;
use hbb_common::{
    config::{Config, LocalConfig},
    tokio::sync::watch,
};
use lazy_static::lazy_static;
use serde::{Deserialize, Serialize};
use std::{
    collections::{HashMap, VecDeque},
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Mutex,
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

pub const MAX_TRACKED_PEERS: usize = 32;
pub const MAX_ATTEMPTS_PER_PEER: usize = 16;
pub const MAX_TEMP_FORCE_RELAY_PEERS: usize = 64;
pub const MANUAL_RETRY_COOLDOWN: Duration = Duration::from_secs(5);

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PunchAttemptRecord {
    pub stage: String,
    pub layer: String,
    pub status: String,
    pub duration_ms: u64,
    pub reason_code: String,
    pub ts_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct P2pDiagnosticSnapshot {
    pub peer_id_masked: String,
    pub local_nat: String,
    pub local_stride: Option<i32>,
    pub local_ipv6_ready: bool,
    pub local_upnp_ready: bool,
    pub local_lan_count: usize,
    pub local_egress_masked: Vec<String>,
    pub remote_nat: Option<String>,
    pub remote_stride: Option<i32>,
    pub remote_ipv6_ready: Option<bool>,
    pub remote_upnp_ready: Option<bool>,
    pub remote_capabilities: Vec<String>,
    pub stage: String,
    pub active_transport: String,
    pub active_relay_mode: String,
    pub physically_unreachable: bool,
    pub unreachable_reason: Option<String>,
    pub temp_force_relay: bool,
    pub policy_relay: bool,
    pub backup_relay_configured: bool,
    pub auto_relay_on_qos: bool,
    pub qos_degraded: bool,
    pub qos_degraded_reason: Option<String>,
    pub qos_window_rtt_p95_ms: Option<u32>,
    pub qos_window_loss_pct: Option<f32>,
    pub qos_window_bitrate_kbps: Option<u32>,
    pub fec_enabled: bool,
    pub fec_mode: String,
    pub raw_loss_pct: Option<f32>,
    pub effective_loss_pct: Option<f32>,
    pub fec_recovered_packets: u64,
    pub fast_input_active: bool,
    pub manual_retry_cooldown_ms: u64,
    pub attempts: Vec<PunchAttemptRecord>,
    pub updated_at_ms: u64,
}

#[derive(Debug, Clone)]
struct PeerDiagState {
    remote_nat: Option<String>,
    remote_stride: Option<i32>,
    remote_ipv6_ready: Option<bool>,
    remote_upnp_ready: Option<bool>,
    remote_capabilities: Vec<String>,
    stage: String,
    active_transport: String,
    active_relay_mode: String,
    physically_unreachable: bool,
    unreachable_reason: Option<String>,
    policy_relay: bool,
    qos_degraded: bool,
    qos_degraded_reason: Option<String>,
    qos_window_rtt_p95_ms: Option<u32>,
    qos_window_loss_pct: Option<f32>,
    qos_window_bitrate_kbps: Option<u32>,
    fec_enabled: bool,
    fec_mode: String,
    raw_loss_pct: Option<f32>,
    effective_loss_pct: Option<f32>,
    fec_recovered_packets: u64,
    fast_input_active: bool,
    attempts: VecDeque<PunchAttemptRecord>,
    updated_at_ms: u64,
}

impl Default for PeerDiagState {
    fn default() -> Self {
        Self {
            remote_nat: None,
            remote_stride: None,
            remote_ipv6_ready: None,
            remote_upnp_ready: None,
            remote_capabilities: Vec::new(),
            stage: "stage1".to_owned(),
            active_transport: String::new(),
            active_relay_mode: "none".to_owned(),
            physically_unreachable: false,
            unreachable_reason: None,
            policy_relay: false,
            qos_degraded: false,
            qos_degraded_reason: None,
            qos_window_rtt_p95_ms: None,
            qos_window_loss_pct: None,
            qos_window_bitrate_kbps: None,
            fec_enabled: false,
            fec_mode: "off".to_owned(),
            raw_loss_pct: None,
            effective_loss_pct: None,
            fec_recovered_packets: 0,
            fast_input_active: false,
            attempts: VecDeque::new(),
            updated_at_ms: now_ms(),
        }
    }
}

lazy_static! {
    static ref PEER_DIAGS: Mutex<HashMap<String, PeerDiagState>> = Mutex::new(HashMap::new());
    static ref TEMP_FORCE_RELAY_PEERS: Mutex<HashMap<String, Instant>> =
        Mutex::new(HashMap::new());
    static ref MANUAL_RETRY_LAST: Mutex<HashMap<String, Instant>> = Mutex::new(HashMap::new());
    static ref TEMP_FORCE_RELAY_CHANNEL: (watch::Sender<u64>, watch::Receiver<u64>) =
        watch::channel(0u64);
    static ref MANUAL_RETRY_CHANNEL: (
        watch::Sender<(String, u64)>,
        watch::Receiver<(String, u64)>,
    ) = watch::channel((String::new(), 0u64));
}

static LOCAL_UPNP_READY: AtomicBool = AtomicBool::new(false);
static MANUAL_RETRY_SEQ: AtomicU64 = AtomicU64::new(1);

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

pub fn set_local_upnp_ready(ready: bool) {
    LOCAL_UPNP_READY.store(ready, Ordering::Relaxed);
}

pub fn is_local_upnp_ready() -> bool {
    LOCAL_UPNP_READY.load(Ordering::Relaxed)
}

/// Masks an IPv4 address to `A.B.*.*` and IPv6 to `<g0>:<g1>::*`.
/// Never outputs 4 IPv4 octets or full IPv6 addresses. Unparseable inputs become `"[redacted]"`.
pub fn mask_ip_str(raw: &str) -> String {
    let trimmed = raw.trim();
    let parsed_ip = trimmed
        .parse::<IpAddr>()
        .ok()
        .or_else(|| trimmed.parse::<SocketAddr>().ok().map(|sa| sa.ip()))
        .or_else(|| {
            trimmed
                .strip_prefix('[')
                .and_then(|s| s.strip_suffix(']'))
                .and_then(|inner| inner.parse::<Ipv6Addr>().ok())
                .map(IpAddr::V6)
        });

    match parsed_ip {
        Some(IpAddr::V4(v4)) => {
            let o = v4.octets();
            format!("{}.{}.*.*", o[0], o[1])
        }
        Some(IpAddr::V6(v6)) => {
            let s = v6.segments();
            format!("{:x}:{:x}::*", s[0], s[1])
        }
        None => "[redacted]".to_owned(),
    }
}

/// Masks peer IDs: len >= 6 -> `<first3>***<last3>`; shorter non-empty -> `***`; empty -> `""`.
pub fn mask_peer_id(peer_id: &str) -> String {
    let chars: Vec<char> = peer_id.chars().collect();
    if chars.is_empty() {
        return String::new();
    }
    if chars.len() < 6 {
        return "***".to_owned();
    }
    let prefix: String = chars[..3].iter().collect();
    let suffix: String = chars[chars.len() - 3..].iter().collect();
    format!("{prefix}***{suffix}")
}

fn is_valid_hostname(host: &str) -> bool {
    if host.is_empty() || host.len() > 253 {
        return false;
    }
    if host.starts_with('.') || host.ends_with('.') {
        return false;
    }
    // Reject purely numeric dot-separated strings that are not valid IPv4 (e.g. `999.0.0.1`).
    if host.chars().all(|c| c.is_ascii_digit() || c == '.') {
        return host.parse::<Ipv4Addr>().is_ok();
    }
    for label in host.split('.') {
        if label.is_empty() || label.len() > 63 {
            return false;
        }
        if label.starts_with('-') || label.ends_with('-') {
            return false;
        }
        if !label
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        {
            return false;
        }
    }
    true
}

fn is_valid_port(port_str: &str) -> bool {
    if port_str.is_empty() || !port_str.bytes().all(|b| b.is_ascii_digit()) {
        return false;
    }
    port_str.parse::<u16>().is_ok_and(|p| p >= 1)
}

/// Validates a user-configured backup relay address (`host`, `host:port`, `[ipv6]`, `[ipv6]:port`,
/// or `ipv4[:port]`). Rejects empty strings, >253 chars, whitespace/control chars, schemes, paths,
/// queries, fragments, credentials, or invalid ports.
pub fn validate_backup_relay_addr(raw: &str) -> Option<String> {
    if raw.chars().any(|c| c.is_control()) {
        return None;
    }
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 253 {
        return None;
    }
    if trimmed.chars().any(|c| c.is_whitespace()) {
        return None;
    }
    if trimmed.contains("://")
        || trimmed.contains('/')
        || trimmed.contains('?')
        || trimmed.contains('#')
        || trimmed.contains('@')
    {
        return None;
    }

    if let Some(rest) = trimmed.strip_prefix('[') {
        let (ipv6_str, after) = rest.split_once(']')?;
        ipv6_str.parse::<Ipv6Addr>().ok()?;
        if after.is_empty() {
            return Some(trimmed.to_owned());
        }
        let port_str = after.strip_prefix(':')?;
        if !is_valid_port(port_str) {
            return None;
        }
        return Some(trimmed.to_owned());
    }

    if trimmed.contains('[') || trimmed.contains(']') {
        return None;
    }

    if let Some((host, port_str)) = trimmed.rsplit_once(':') {
        if host.contains(':') || !is_valid_port(port_str) {
            return None;
        }
        if host.parse::<Ipv4Addr>().is_ok() || is_valid_hostname(host) {
            return Some(trimmed.to_owned());
        }
        return None;
    }

    if trimmed.parse::<Ipv4Addr>().is_ok() || is_valid_hostname(trimmed) {
        Some(trimmed.to_owned())
    } else {
        None
    }
}

/// Validates and canonicalizes an optional backup relay endpoint into a lowercase `<host>:<port>`
/// string with an explicit port (defaulting to `config::RELAY_PORT` = 21117).
///
/// Canonicalizing `[IPv6]` -> `[ipv6]:21117` guarantees compatibility with `hbb_common`'s
/// `check_port()`, `connect_tcp()`, and `check_ws()` (which require an explicit port on bracketed
/// IPv6 addresses) and ensures case-insensitive matching across controller and controlled peers.
pub fn normalize_backup_relay_addr(raw: &str) -> Option<String> {
    let validated = validate_backup_relay_addr(raw)?;
    let default_port = hbb_common::config::RELAY_PORT as u16;

    if let Some(rest) = validated.strip_prefix('[') {
        let (ipv6_str, after) = rest.split_once(']')?;
        let ipv6: Ipv6Addr = ipv6_str.parse().ok()?;
        let port: u16 = if after.is_empty() {
            default_port
        } else {
            after.strip_prefix(':')?.parse::<u16>().ok()?
        };
        return Some(format!("[{ipv6}]:{port}"));
    }

    if let Some((host, port_str)) = validated.rsplit_once(':') {
        let port: u16 = port_str.parse().ok()?;
        return Some(format!("{}:{port}", host.to_ascii_lowercase()));
    }

    Some(format!(
        "{}:{default_port}",
        validated.to_ascii_lowercase()
    ))
}

/// Compares two relay endpoints canonically (explicit default port, lowercase host, RFC 5952 IPv6).
pub fn relay_endpoints_equal(a: &str, b: &str) -> bool {
    let norm = |s: &str| {
        normalize_backup_relay_addr(s).unwrap_or_else(|| {
            hbb_common::socket_client::check_port(s.trim(), hbb_common::config::RELAY_PORT)
                .to_ascii_lowercase()
        })
    };
    norm(a) == norm(b)
}

pub fn configured_backup_relay_server() -> Option<String> {
    let raw = Config::get_option(keys::OPTION_VIBE_BACKUP_RELAY_SERVER);
    normalize_backup_relay_addr(&raw)
}

pub fn is_auto_relay_on_qos_enabled() -> bool {
    LocalConfig::get_option(keys::OPTION_VIBE_AUTO_RELAY_ON_QOS) == "Y"
}

fn ensure_peer_entry<'a>(
    map: &'a mut HashMap<String, PeerDiagState>,
    peer_id: &str,
) -> &'a mut PeerDiagState {
    if !map.contains_key(peer_id) && map.len() >= MAX_TRACKED_PEERS {
        if let Some(oldest_key) = map
            .iter()
            .min_by_key(|(_, st)| st.updated_at_ms)
            .map(|(k, _)| k.clone())
        {
            map.remove(&oldest_key);
        }
    }
    let entry = map.entry(peer_id.to_owned()).or_default();
    entry.updated_at_ms = now_ms();
    entry
}

/// Sets or clears in-memory temporary force-relay for `peer_id` (zero disk persistence, never
/// modifies `force-always-relay`). Immediately notifies live `P2pUpgrader` tasks.
pub fn set_temp_force_relay(peer_id: &str, enabled: bool) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    {
        let mut map = TEMP_FORCE_RELAY_PEERS
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if enabled {
            if !map.contains_key(peer_id) && map.len() >= MAX_TEMP_FORCE_RELAY_PEERS {
                if let Some(oldest_key) = map
                    .iter()
                    .min_by_key(|(_, ts)| *ts)
                    .map(|(k, _)| k.clone())
                {
                    map.remove(&oldest_key);
                }
            }
            map.insert(peer_id.to_owned(), Instant::now());
        } else {
            map.remove(peer_id);
        }
    }
    {
        let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
        let entry = ensure_peer_entry(&mut diags, peer_id);
        if enabled {
            entry.stage = "force_relay".to_owned();
        } else if entry.stage == "force_relay" {
            entry.stage = "stage2".to_owned();
        }
    }
    TEMP_FORCE_RELAY_CHANNEL
        .0
        .send_modify(|gen| *gen = gen.wrapping_add(1));
}

pub fn is_temp_force_relay(peer_id: &str) -> bool {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return false;
    }
    TEMP_FORCE_RELAY_PEERS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .contains_key(peer_id)
}

pub fn clear_temp_force_relay(peer_id: &str) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let removed = TEMP_FORCE_RELAY_PEERS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .remove(peer_id)
        .is_some();
    if removed {
        let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(entry) = diags.get_mut(peer_id) {
            if entry.stage == "force_relay" {
                entry.stage = "stage1".to_owned();
            }
            entry.updated_at_ms = now_ms();
        }
        TEMP_FORCE_RELAY_CHANNEL
            .0
            .send_modify(|gen| *gen = gen.wrapping_add(1));
    }
}

pub fn subscribe_temp_force_relay() -> watch::Receiver<u64> {
    TEMP_FORCE_RELAY_CHANNEL.0.subscribe()
}

/// Triggers an immediate Stage 2 P2P retry for `peer_id` subject to `MANUAL_RETRY_COOLDOWN` (5s).
/// Refuses without consuming cooldown while temporary force-relay is active for `peer_id`.
pub fn request_manual_retry(peer_id: &str) -> bool {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() || is_temp_force_relay(peer_id) {
        return false;
    }
    let now = Instant::now();
    {
        let mut map = MANUAL_RETRY_LAST
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if let Some(last) = map.get(peer_id) {
            if now.saturating_duration_since(*last) < MANUAL_RETRY_COOLDOWN {
                return false;
            }
        }
        if !map.contains_key(peer_id) && map.len() >= MAX_TEMP_FORCE_RELAY_PEERS {
            if let Some(oldest_key) = map
                .iter()
                .min_by_key(|(_, ts)| *ts)
                .map(|(k, _)| k.clone())
            {
                map.remove(&oldest_key);
            }
        }
        map.insert(peer_id.to_owned(), now);
    }

    super::global_nat_cache().mark_stale();
    let seq = MANUAL_RETRY_SEQ.fetch_add(1, Ordering::Relaxed);
    let _ = MANUAL_RETRY_CHANNEL.0.send((peer_id.to_owned(), seq));
    true
}

pub fn subscribe_manual_retry() -> watch::Receiver<(String, u64)> {
    MANUAL_RETRY_CHANNEL.0.subscribe()
}

pub fn manual_retry_cooldown_remaining_ms(peer_id: &str) -> u64 {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return 0;
    }
    let map = MANUAL_RETRY_LAST
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let Some(last) = map.get(peer_id) else {
        return 0;
    };
    let elapsed = last.elapsed();
    if elapsed >= MANUAL_RETRY_COOLDOWN {
        0
    } else {
        (MANUAL_RETRY_COOLDOWN - elapsed).as_millis() as u64
    }
}

/// Resets per-session diagnostic records for `peer_id` while preserving live `temp_force_relay`.
pub fn reset_peer_diag(peer_id: &str) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let temp_relay = is_temp_force_relay(peer_id);
    let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
    let entry = ensure_peer_entry(&mut diags, peer_id);
    *entry = PeerDiagState {
        stage: if temp_relay {
            "force_relay".to_owned()
        } else {
            "stage1".to_owned()
        },
        ..Default::default()
    };
}

/// Appends a structured punch/transport attempt record (bounded to `MAX_ATTEMPTS_PER_PEER`).
/// Callers MUST pass static reason codes only — never raw IPs, SDPs, or arbitrary error strings.
pub fn record_attempt(
    peer_id: &str,
    stage: &str,
    layer: &str,
    status: &str,
    duration_ms: u64,
    reason_code: &str,
) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
    let entry = ensure_peer_entry(&mut diags, peer_id);
    if entry.attempts.len() >= MAX_ATTEMPTS_PER_PEER {
        entry.attempts.pop_front();
    }
    entry.attempts.push_back(PunchAttemptRecord {
        stage: stage.to_owned(),
        layer: layer.to_owned(),
        status: status.to_owned(),
        duration_ms,
        reason_code: reason_code.to_owned(),
        ts_ms: now_ms(),
    });
}

pub fn update_remote_profile(
    peer_id: &str,
    remote_nat: Option<&str>,
    remote_stride: Option<i32>,
    ipv6_ready: Option<bool>,
    upnp_ready: Option<bool>,
    capabilities: Vec<String>,
) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
    let entry = ensure_peer_entry(&mut diags, peer_id);
    entry.remote_nat = remote_nat.map(str::to_owned);
    entry.remote_stride = remote_stride;
    entry.remote_ipv6_ready = ipv6_ready;
    entry.remote_upnp_ready = upnp_ready;
    entry.remote_capabilities = capabilities;
}

pub fn update_reachability(peer_id: &str, unreachable: bool, reason: Option<&str>) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
    let entry = ensure_peer_entry(&mut diags, peer_id);
    entry.physically_unreachable = unreachable;
    entry.unreachable_reason = reason.map(str::to_owned);
}

pub fn update_transport(
    peer_id: &str,
    stage: &str,
    active_transport: &str,
    active_relay_mode: &str,
    policy_relay: bool,
) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
    let entry = ensure_peer_entry(&mut diags, peer_id);
    entry.stage = stage.to_owned();
    entry.active_transport = active_transport.to_owned();
    entry.active_relay_mode = active_relay_mode.to_owned();
    entry.policy_relay = policy_relay;
}

pub fn set_stage(peer_id: &str, stage: &str) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
    let entry = ensure_peer_entry(&mut diags, peer_id);
    entry.stage = stage.to_owned();
}

pub fn set_last_relay_mode(peer_id: &str, mode: &str) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
    let entry = ensure_peer_entry(&mut diags, peer_id);
    entry.active_relay_mode = mode.to_owned();
}

pub fn get_last_relay_mode(peer_id: &str) -> String {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return "none".to_owned();
    }
    PEER_DIAGS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get(peer_id)
        .map(|st| st.active_relay_mode.clone())
        .unwrap_or_else(|| "none".to_owned())
}

pub fn update_qos(
    peer_id: &str,
    degraded: bool,
    reason: Option<&str>,
    rtt_p95: Option<u32>,
    loss_pct: Option<f32>,
    bitrate_kbps: Option<u32>,
) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
    let entry = ensure_peer_entry(&mut diags, peer_id);
    entry.qos_degraded = degraded;
    entry.qos_degraded_reason = reason.map(str::to_owned);
    entry.qos_window_rtt_p95_ms = rtt_p95;
    entry.qos_window_loss_pct = loss_pct;
    entry.qos_window_bitrate_kbps = bitrate_kbps;
}

pub fn update_fec_stats(
    peer_id: &str,
    fec_enabled: bool,
    fec_mode: &str,
    raw_loss_pct: Option<f32>,
    effective_loss_pct: Option<f32>,
    fec_recovered_packets: u64,
    fast_input_active: bool,
) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
    let entry = ensure_peer_entry(&mut diags, peer_id);
    entry.fec_enabled = fec_enabled;
    entry.fec_mode = fec_mode.to_owned();
    entry.raw_loss_pct = raw_loss_pct;
    entry.effective_loss_pct = effective_loss_pct;
    entry.fec_recovered_packets = fec_recovered_packets;
    entry.fast_input_active = fast_input_active;
}

pub fn get_diagnostic_snapshot(peer_id: &str) -> P2pDiagnosticSnapshot {
    let peer_id = peer_id.trim();
    let stored = PEER_DIAGS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get(peer_id)
        .cloned()
        .unwrap_or_default();

    let local_profile = super::global_nat_cache().snapshot_stale_ok();
    let (
        local_nat,
        local_stride,
        local_ipv6_ready,
        local_profile_upnp,
        local_lan_count,
        local_egress_masked,
    ) = match local_profile {
        Some(p) => {
            let mut masked = Vec::new();
            for ip in &p.external_ipv4s {
                let m = mask_ip_str(&ip.to_string());
                if !masked.contains(&m) {
                    masked.push(m);
                }
            }
            if masked.is_empty() {
                if let Some(ip) = p.external_ipv4 {
                    masked.push(mask_ip_str(&ip.to_string()));
                }
            }
            (
                p.udp_nat.as_wire_str().to_owned(),
                p.udp_nat.port_stride(),
                !p.ipv6_addrs.is_empty(),
                p.upnp_available,
                p.lan_ipv4s.len(),
                masked,
            )
        }
        None => ("unknown".to_owned(), None, false, false, 0, Vec::new()),
    };

    let temp_force_relay = is_temp_force_relay(peer_id);
    let stage = if temp_force_relay {
        "force_relay".to_owned()
    } else {
        stored.stage
    };

    P2pDiagnosticSnapshot {
        peer_id_masked: mask_peer_id(peer_id),
        local_nat,
        local_stride,
        local_ipv6_ready,
        local_upnp_ready: is_local_upnp_ready() || local_profile_upnp,
        local_lan_count,
        local_egress_masked,
        remote_nat: stored.remote_nat,
        remote_stride: stored.remote_stride,
        remote_ipv6_ready: stored.remote_ipv6_ready,
        remote_upnp_ready: stored.remote_upnp_ready,
        remote_capabilities: stored.remote_capabilities,
        stage,
        active_transport: stored.active_transport,
        active_relay_mode: stored.active_relay_mode,
        physically_unreachable: stored.physically_unreachable,
        unreachable_reason: stored.unreachable_reason,
        temp_force_relay,
        policy_relay: stored.policy_relay,
        backup_relay_configured: configured_backup_relay_server().is_some(),
        auto_relay_on_qos: is_auto_relay_on_qos_enabled(),
        qos_degraded: stored.qos_degraded,
        qos_degraded_reason: stored.qos_degraded_reason,
        qos_window_rtt_p95_ms: stored.qos_window_rtt_p95_ms,
        qos_window_loss_pct: stored.qos_window_loss_pct,
        qos_window_bitrate_kbps: stored.qos_window_bitrate_kbps,
        fec_enabled: stored.fec_enabled,
        fec_mode: stored.fec_mode,
        raw_loss_pct: stored.raw_loss_pct,
        effective_loss_pct: stored.effective_loss_pct,
        fec_recovered_packets: stored.fec_recovered_packets,
        fast_input_active: stored.fast_input_active,
        manual_retry_cooldown_ms: manual_retry_cooldown_remaining_ms(peer_id),
        attempts: stored.attempts.into_iter().collect(),
        updated_at_ms: stored.updated_at_ms,
    }
}

pub fn get_diagnostic_snapshot_json(peer_id: &str) -> String {
    let snap = get_diagnostic_snapshot(peer_id);
    serde_json::to_string(&snap).unwrap_or_else(|_| "{}".to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mask_ip_str_masks_ipv4_ipv6_and_invalid() {
        assert_eq!(mask_ip_str("203.0.113.42"), "203.0.*.*");
        assert_eq!(mask_ip_str("198.51.100.7:51234"), "198.51.*.*");
        assert_eq!(mask_ip_str("2001:db8::1"), "2001:db8::*");
        assert_eq!(mask_ip_str("[2001:db8:abcd::42]:21117"), "2001:db8::*");
        assert_eq!(mask_ip_str("not-an-ip"), "[redacted]");
        assert_eq!(mask_ip_str(""), "[redacted]");

        // Never leaks last two IPv4 octets or full IPv6 host part.
        let masked_v4 = mask_ip_str("203.0.113.42");
        assert!(!masked_v4.contains("113"));
        assert!(!masked_v4.contains("42"));
        let masked_v6 = mask_ip_str("2001:db8:cafe:babe::9999");
        assert!(!masked_v6.contains("cafe"));
        assert!(!masked_v6.contains("9999"));
    }

    #[test]
    fn mask_peer_id_cases() {
        assert_eq!(mask_peer_id(""), "");
        assert_eq!(mask_peer_id("1"), "***");
        assert_eq!(mask_peer_id("12345"), "***");
        assert_eq!(mask_peer_id("123456"), "123***456");
        assert_eq!(mask_peer_id("123456789"), "123***789");
    }

    #[test]
    fn validate_backup_relay_addr_accepts_and_rejects() {
        // Valid forms
        assert_eq!(
            validate_backup_relay_addr("relay.example.com"),
            Some("relay.example.com".to_owned())
        );
        assert_eq!(
            validate_backup_relay_addr("  relay.example.com:21117  "),
            Some("relay.example.com:21117".to_owned())
        );
        assert_eq!(
            validate_backup_relay_addr("203.0.113.42"),
            Some("203.0.113.42".to_owned())
        );
        assert_eq!(
            validate_backup_relay_addr("198.51.100.7:21117"),
            Some("198.51.100.7:21117".to_owned())
        );
        assert_eq!(
            validate_backup_relay_addr("[2001:db8::1]"),
            Some("[2001:db8::1]".to_owned())
        );
        assert_eq!(
            validate_backup_relay_addr("[2001:db8::1]:21117"),
            Some("[2001:db8::1]:21117".to_owned())
        );

        // Invalid forms
        assert_eq!(validate_backup_relay_addr(""), None);
        assert_eq!(validate_backup_relay_addr("   "), None);
        assert_eq!(validate_backup_relay_addr("https://relay.example.com"), None);
        assert_eq!(validate_backup_relay_addr("relay.example.com/path"), None);
        assert_eq!(validate_backup_relay_addr("relay.example.com?a=1"), None);
        assert_eq!(validate_backup_relay_addr("relay.example.com#frag"), None);
        assert_eq!(validate_backup_relay_addr("user@relay.example.com"), None);
        assert_eq!(validate_backup_relay_addr("relay.example.com:0"), None);
        assert_eq!(validate_backup_relay_addr("relay.example.com:70000"), None);
        assert_eq!(validate_backup_relay_addr("relay.example.com:abc"), None);
        assert_eq!(validate_backup_relay_addr("relay example.com"), None);
        assert_eq!(validate_backup_relay_addr("relay.example.com\r\n"), None);
        assert_eq!(validate_backup_relay_addr("999.999.999.999"), None);
        assert_eq!(validate_backup_relay_addr("[2001:db8::1]:0"), None);
        assert_eq!(validate_backup_relay_addr("2001:db8::1"), None);
        let too_long = format!("{}.example.com", "a".repeat(250));
        assert_eq!(validate_backup_relay_addr(&too_long), None);
    }

    #[test]
    fn normalize_backup_relay_addr_canonicalizes_ipv6_port_and_case() {
        assert_eq!(
            normalize_backup_relay_addr("[2001:DB8::1]"),
            Some("[2001:db8::1]:21117".to_owned())
        );
        assert_eq!(
            normalize_backup_relay_addr("[2001:DB8:0:0::1]:21119"),
            Some("[2001:db8::1]:21119".to_owned())
        );
        assert_eq!(
            normalize_backup_relay_addr("Relay-Tokyo.Example.COM"),
            Some("relay-tokyo.example.com:21117".to_owned())
        );
        assert_eq!(
            normalize_backup_relay_addr("203.0.113.42"),
            Some("203.0.113.42:21117".to_owned())
        );
        // Normalized bracketed IPv6 must satisfy hbb_common::socket_client::check_port without losing port.
        let norm_v6 = normalize_backup_relay_addr("[2001:db8::1]").unwrap();
        assert_eq!(
            hbb_common::socket_client::check_port(&norm_v6, hbb_common::config::RELAY_PORT),
            "[2001:db8::1]:21117"
        );
        assert!(relay_endpoints_equal("[2001:db8::1]", "[2001:DB8::1]:21117"));
        assert!(relay_endpoints_equal(
            "Relay-Tokyo.Example.com",
            "relay-tokyo.example.com:21117"
        ));
        assert!(!relay_endpoints_equal(
            "[2001:db8::1]:21117",
            "[2001:db8::2]:21117"
        ));
    }

    #[test]
    fn temp_force_relay_is_in_memory_and_notifies_watch() {
        let peer = "900100201";
        let mut rx = subscribe_temp_force_relay();
        let _ = rx.borrow_and_update();

        assert!(!is_temp_force_relay(peer));
        set_temp_force_relay(peer, true);
        assert!(is_temp_force_relay(peer));
        assert!(rx.has_changed().unwrap_or(false));
        let _ = rx.borrow_and_update();

        let snap = get_diagnostic_snapshot(peer);
        assert!(snap.temp_force_relay);
        assert_eq!(snap.stage, "force_relay");

        clear_temp_force_relay(peer);
        assert!(!is_temp_force_relay(peer));
        assert!(rx.has_changed().unwrap_or(false));
    }

    #[test]
    fn manual_retry_enforces_cooldown_and_notifies() {
        let peer = "900100202";
        let mut rx = subscribe_manual_retry();
        let _ = rx.borrow_and_update();

        assert!(request_manual_retry(peer));
        assert!(manual_retry_cooldown_remaining_ms(peer) > 0);
        assert!(!request_manual_retry(peer));

        let (notified_peer, seq) = rx.borrow_and_update().clone();
        assert_eq!(notified_peer, peer);
        assert!(seq > 0);
    }

    #[test]
    fn manual_retry_rejected_without_cooldown_while_temp_force_relay_active() {
        let peer = "900100209";
        clear_temp_force_relay(peer);
        set_temp_force_relay(peer, true);
        assert!(!request_manual_retry(peer));
        assert_eq!(manual_retry_cooldown_remaining_ms(peer), 0);

        clear_temp_force_relay(peer);
        assert!(request_manual_retry(peer));
    }

    #[test]
    fn diagnostic_snapshot_caps_attempts_and_serializes_sanitized_json() {
        let peer = "900100203";
        reset_peer_diag(peer);
        for i in 0..24u64 {
            record_attempt(peer, "stage2", "L3", "timeout", 100 + i, "ice_timeout");
        }
        update_remote_profile(
            peer,
            Some("edm_rand"),
            None,
            Some(false),
            Some(false),
            vec!["hot_swap_v1".to_owned()],
        );
        update_reachability(peer, true, Some("dual_edm_rand_no_ipv6_upnp"));
        update_transport(peer, "steady", "Relay", "default", false);
        update_qos(peer, true, Some("high_loss"), Some(280), Some(12.5), Some(900));

        let json_str = get_diagnostic_snapshot_json(peer);
        let parsed: serde_json::Value = serde_json::from_str(&json_str).unwrap();
        assert_eq!(parsed["peer_id_masked"], "900***203");
        assert!(!json_str.contains(peer));
        assert_eq!(parsed["attempts"].as_array().unwrap().len(), MAX_ATTEMPTS_PER_PEER);
        assert_eq!(parsed["attempts"][0]["duration_ms"], 108);
        assert_eq!(parsed["remote_nat"], "edm_rand");
        assert_eq!(parsed["physically_unreachable"], true);
        assert_eq!(parsed["unreachable_reason"], "dual_edm_rand_no_ipv6_upnp");
        assert_eq!(parsed["active_transport"], "Relay");
        assert_eq!(parsed["active_relay_mode"], "default");
        assert_eq!(parsed["qos_degraded"], true);
        assert_eq!(parsed["qos_degraded_reason"], "high_loss");
        assert_eq!(parsed["qos_window_rtt_p95_ms"], 280);
        assert_eq!(parsed["qos_window_bitrate_kbps"], 900);
    }
}

#![allow(dead_code)]

use base::config::keys;
use hbb_common::{
    config::{Config, LocalConfig},
    tokio::{
        net::TcpStream,
        runtime::{Builder as TokioRuntimeBuilder, Handle},
        sync::watch,
        time,
    },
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
pub const BACKUP_RELAY_PROBE_TIMEOUT: Duration = Duration::from_millis(1_500);
pub const BACKUP_RELAY_PROBE_CACHE_TTL: Duration = Duration::from_secs(30);
pub const BACKUP_RELAY_PROBE_FORCE_MIN_INTERVAL: Duration = Duration::from_secs(5);
pub const PATH_SWITCH_COOLDOWN: Duration = Duration::from_secs(60);
const BACKUP_RELAY_RTT_REUSE_TTL: Duration = Duration::from_secs(120);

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
    #[serde(default)]
    pub local_nat64_active: bool,
    #[serde(default)]
    pub local_ipv6_udp_reachable: bool,
    #[serde(default)]
    pub local_ipv6_npt_detected: bool,
    pub local_upnp_ready: bool,
    pub local_lan_count: usize,
    pub local_egress_masked: Vec<String>,
    pub local_egress_iface: Option<String>,
    pub local_physical_ifaces: Vec<String>,
    pub remote_nat: Option<String>,
    pub remote_stride: Option<i32>,
    pub remote_ipv6_ready: Option<bool>,
    #[serde(default)]
    pub remote_ipv6_udp_reachable: Option<bool>,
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
    pub qos_path_score: Option<f32>,
    pub qos_switch_cooldown_ms: u64,
    pub backup_relay_probe_status: String,
    pub backup_relay_rtt_ms: Option<u32>,
    pub backup_relay_score: Option<f32>,
    pub backup_relay_probed_at_ms: Option<u64>,
    pub fec_enabled: bool,
    pub fec_mode: String,
    pub raw_loss_pct: Option<f32>,
    pub effective_loss_pct: Option<f32>,
    pub fec_recovered_packets: u64,
    pub fast_input_active: bool,
    pub manual_retry_cooldown_ms: u64,
    #[serde(default)]
    pub tailscale_detected: bool,
    #[serde(default)]
    pub tailscale_peer_path: Option<String>,
    #[serde(default)]
    pub tailscale_derp_region: Option<String>,
    #[serde(default)]
    pub tailscale_zero_server: bool,
    #[serde(default)]
    pub tailscale_policy: String,
    pub attempts: Vec<PunchAttemptRecord>,
    pub updated_at_ms: u64,
}

#[derive(Debug, Clone)]
struct PeerDiagState {
    remote_nat: Option<String>,
    remote_stride: Option<i32>,
    remote_ipv6_ready: Option<bool>,
    remote_ipv6_udp_reachable: Option<bool>,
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
    qos_path_score: Option<f32>,
    qos_switch_cooldown_secs: u32,
    fec_enabled: bool,
    fec_mode: String,
    raw_loss_pct: Option<f32>,
    effective_loss_pct: Option<f32>,
    fec_recovered_packets: u64,
    fast_input_active: bool,
    tailscale_peer_path: Option<String>,
    tailscale_derp_region: Option<String>,
    tailscale_zero_server: bool,
    attempts: VecDeque<PunchAttemptRecord>,
    updated_at_ms: u64,
}

impl Default for PeerDiagState {
    fn default() -> Self {
        Self {
            remote_nat: None,
            remote_stride: None,
            remote_ipv6_ready: None,
            remote_ipv6_udp_reachable: None,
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
            qos_path_score: None,
            qos_switch_cooldown_secs: 0,
            fec_enabled: false,
            fec_mode: "off".to_owned(),
            raw_loss_pct: None,
            effective_loss_pct: None,
            fec_recovered_packets: 0,
            fast_input_active: false,
            tailscale_peer_path: None,
            tailscale_derp_region: None,
            tailscale_zero_server: false,
            attempts: VecDeque::new(),
            updated_at_ms: now_ms(),
        }
    }
}

#[derive(Debug, Clone)]
struct BackupRelayProbeState {
    target: String,
    status: String,
    rtt_ms: Option<u32>,
    probed_at: Option<Instant>,
    probed_at_ms: Option<u64>,
    last_attempt_at: Option<Instant>,
}

struct ResetAtomicBoolOnDrop(&'static AtomicBool);

impl Drop for ResetAtomicBoolOnDrop {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
    }
}

lazy_static! {
    static ref PEER_DIAGS: Mutex<HashMap<String, PeerDiagState>> = Mutex::new(HashMap::new());
    static ref TEMP_FORCE_RELAY_PEERS: Mutex<HashMap<String, Instant>> =
        Mutex::new(HashMap::new());
    static ref MANUAL_RETRY_LAST: Mutex<HashMap<String, Instant>> = Mutex::new(HashMap::new());
    static ref PATH_SWITCH_LAST: Mutex<HashMap<String, Instant>> = Mutex::new(HashMap::new());
    static ref BACKUP_RELAY_PROBE_CACHE: Mutex<Option<BackupRelayProbeState>> = Mutex::new(None);
    static ref TEMP_FORCE_RELAY_CHANNEL: (watch::Sender<u64>, watch::Receiver<u64>) =
        watch::channel(0u64);
    static ref MANUAL_RETRY_CHANNEL: (
        watch::Sender<(String, u64)>,
        watch::Receiver<(String, u64)>,
    ) = watch::channel((String::new(), 0u64));
}

static LOCAL_UPNP_READY: AtomicBool = AtomicBool::new(false);
static BACKUP_PROBE_IN_FLIGHT: AtomicBool = AtomicBool::new(false);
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

/// Pure SSRF whitelist guard for on-demand backup relay probing.
/// Only allows probing the locally configured canonical backup relay endpoint; rejects any
/// mismatched `requested` target or unconfigured/invalid backup relay.
pub fn resolve_allowed_backup_relay_probe_target(
    requested: Option<&str>,
    configured: Option<&str>,
) -> Option<String> {
    let cfg = normalize_backup_relay_addr(configured?)?;
    if let Some(req) = requested.map(str::trim).filter(|s| !s.is_empty()) {
        if !relay_endpoints_equal(req, &cfg) {
            return None;
        }
    }
    Some(cfg)
}

/// Lightweight zero-byte TCP handshake probe measuring backup relay reachability and RTT.
/// Immediately drops the socket upon connect without sending any application payload.
pub async fn probe_backup_relay_tcp_once(
    target: &str,
    timeout: Duration,
) -> (&'static str, Option<u32>) {
    let started = Instant::now();
    match time::timeout(timeout, TcpStream::connect(target)).await {
        Ok(Ok(stream)) => {
            drop(stream);
            let elapsed_ms = (started.elapsed().as_millis() as u32).max(1);
            ("ok", Some(elapsed_ms))
        }
        Ok(Err(_)) => ("unreachable", None),
        Err(_) => ("timeout", None),
    }
}

fn reset_probing_status_on_spawn_failure(target: &str) {
    let mut cache = BACKUP_RELAY_PROBE_CACHE
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    if let Some(entry) = cache.as_mut() {
        if entry.target == target && entry.status == "probing" {
            entry.status = "idle".to_owned();
        }
    }
}

fn trigger_backup_relay_probe_for_target(
    target: String,
    force: bool,
    require_configured_match: bool,
) -> bool {
    let min_interval = if force {
        BACKUP_RELAY_PROBE_FORCE_MIN_INTERVAL
    } else {
        BACKUP_RELAY_PROBE_CACHE_TTL
    };

    {
        let cache = BACKUP_RELAY_PROBE_CACHE
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if let Some(entry) = cache.as_ref().filter(|e| e.target == target) {
            if entry.status == "probing" {
                return false;
            }
            if let Some(last) = entry.probed_at.or(entry.last_attempt_at) {
                if last.elapsed() < min_interval {
                    return false;
                }
            }
        }
    }

    if BACKUP_PROBE_IN_FLIGHT.swap(true, Ordering::AcqRel) {
        return false;
    }

    {
        let mut cache = BACKUP_RELAY_PROBE_CACHE
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let (prev_rtt, prev_probed_at, prev_probed_at_ms) = match cache.as_ref() {
            Some(entry) if entry.target == target => {
                (entry.rtt_ms, entry.probed_at, entry.probed_at_ms)
            }
            _ => (None, None, None),
        };
        *cache = Some(BackupRelayProbeState {
            target: target.clone(),
            status: "probing".to_owned(),
            rtt_ms: prev_rtt,
            probed_at: prev_probed_at,
            probed_at_ms: prev_probed_at_ms,
            last_attempt_at: Some(Instant::now()),
        });
    }

    let target_for_fallback = target.clone();
    let run_probe = async move {
        let (status, rtt_ms) =
            probe_backup_relay_tcp_once(&target, BACKUP_RELAY_PROBE_TIMEOUT).await;
        if require_configured_match
            && configured_backup_relay_server().as_deref() != Some(target.as_str())
        {
            return;
        }
        let mut cache = BACKUP_RELAY_PROBE_CACHE
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let now_inst = Instant::now();
        *cache = Some(BackupRelayProbeState {
            target,
            status: status.to_owned(),
            rtt_ms,
            probed_at: Some(now_inst),
            probed_at_ms: Some(now_ms()),
            last_attempt_at: Some(now_inst),
        });
    };

    if let Ok(handle) = Handle::try_current() {
        handle.spawn(async move {
            let _reset = ResetAtomicBoolOnDrop(&BACKUP_PROBE_IN_FLIGHT);
            run_probe.await;
        });
        return true;
    }

    // FRB worker threads (e.g. `main_set_common`) have no ambient Tokio runtime; spawn a single
    // bounded thread (at most 1 globally via `BACKUP_PROBE_IN_FLIGHT`) with a current-thread runtime.
    let target_in_thread = target_for_fallback.clone();
    match std::thread::Builder::new()
        .name("vr-backup-probe".to_owned())
        .spawn(move || {
            let _reset = ResetAtomicBoolOnDrop(&BACKUP_PROBE_IN_FLIGHT);
            match TokioRuntimeBuilder::new_current_thread()
                .enable_all()
                .build()
            {
                Ok(rt) => rt.block_on(run_probe),
                Err(_) => reset_probing_status_on_spawn_failure(&target_in_thread),
            }
        }) {
        Ok(_) => true,
        Err(_) => {
            reset_probing_status_on_spawn_failure(&target_for_fallback);
            BACKUP_PROBE_IN_FLIGHT.store(false, Ordering::Release);
            false
        }
    }
}

/// Triggers an asynchronous single-flight TCP probe against the locally configured backup relay
/// (`vibe-backup-relay-server`). Never accepts an arbitrary caller-supplied host (SSRF-safe).
pub fn trigger_backup_relay_probe(force: bool) -> bool {
    let Some(target) = configured_backup_relay_server() else {
        *BACKUP_RELAY_PROBE_CACHE
            .lock()
            .unwrap_or_else(|e| e.into_inner()) = None;
        return false;
    };
    trigger_backup_relay_probe_for_target(target, force, true)
}

/// Returns the cached backup relay RTT (ms) if freshly probed (`<= 120s`) and `"ok"` for the
/// currently configured `vibe-backup-relay-server`.
pub fn cached_backup_relay_rtt_ms() -> Option<u32> {
    let target = configured_backup_relay_server()?;
    let cache = BACKUP_RELAY_PROBE_CACHE
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let entry = cache.as_ref()?;
    if entry.target == target
        && entry.status == "ok"
        && entry
            .probed_at
            .is_some_and(|t| t.elapsed() <= BACKUP_RELAY_RTT_REUSE_TTL)
    {
        entry.rtt_ms
    } else {
        None
    }
}

/// Records a path switch event for `peer_id` to enforce cross-reconnect anti-ping-pong cooldown.
pub fn record_path_switch(peer_id: &str) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let mut map = PATH_SWITCH_LAST
        .lock()
        .unwrap_or_else(|e| e.into_inner());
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
}

/// Returns the remaining anti-ping-pong path switch cooldown (ms) for `peer_id`.
pub fn path_switch_cooldown_remaining_ms(peer_id: &str) -> u64 {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return 0;
    }
    let map = PATH_SWITCH_LAST
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let Some(last) = map.get(peer_id) else {
        return 0;
    };
    let elapsed = last.elapsed();
    if elapsed >= PATH_SWITCH_COOLDOWN {
        0
    } else {
        (PATH_SWITCH_COOLDOWN - elapsed).as_millis() as u64
    }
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
    let state_changed = {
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
            map.insert(peer_id.to_owned(), Instant::now()).is_none()
        } else {
            map.remove(peer_id).is_some()
        }
    };
    if state_changed {
        record_path_switch(peer_id);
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
    ipv6_udp_reachable: Option<bool>,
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
    entry.remote_ipv6_udp_reachable = ipv6_udp_reachable;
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
    path_score: Option<f32>,
    switch_cooldown_secs: u32,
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
    entry.qos_path_score = path_score;
    entry.qos_switch_cooldown_secs = switch_cooldown_secs;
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

fn sanitize_ts_peer_path(path: Option<&str>) -> Option<String> {
    match path?.trim() {
        "direct" => Some("direct".to_owned()),
        "peer_relay" => Some("peer_relay".to_owned()),
        "derp" => Some("derp".to_owned()),
        "offline" => Some("offline".to_owned()),
        _ => None,
    }
}

fn sanitize_ts_derp_region(region: Option<&str>) -> Option<String> {
    let clean: String = region?
        .trim()
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '-')
        .take(16)
        .collect::<String>()
        .to_ascii_lowercase();
    (!clean.is_empty()).then_some(clean)
}

pub fn update_tailscale_state(
    peer_id: &str,
    peer_path: Option<&str>,
    derp_region: Option<&str>,
    zero_server: bool,
) {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return;
    }
    let mut diags = PEER_DIAGS.lock().unwrap_or_else(|e| e.into_inner());
    let entry = ensure_peer_entry(&mut diags, peer_id);
    entry.tailscale_peer_path = sanitize_ts_peer_path(peer_path);
    entry.tailscale_derp_region = sanitize_ts_derp_region(derp_region);
    entry.tailscale_zero_server = zero_server;
}

pub fn is_tailscale_zero_server(peer_id: &str) -> bool {
    let peer_id = peer_id.trim();
    if peer_id.is_empty() {
        return false;
    }
    PEER_DIAGS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get(peer_id)
        .is_some_and(|st| st.tailscale_zero_server)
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
        local_nat64_active,
        local_ipv6_udp_reachable,
        local_ipv6_npt_detected,
        local_profile_upnp,
        local_lan_count,
        local_egress_masked,
        local_egress_iface,
        local_physical_ifaces,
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
                p.has_any_ipv6(),
                p.nat64_prefix.is_some(),
                p.ipv6_udp_reachable,
                p.ipv6_npt_detected,
                p.upnp_available,
                p.lan_ipv4s.len(),
                masked,
                p.egress_iface,
                p.physical_ifaces,
            )
        }
        None => (
            "unknown".to_owned(),
            None,
            false,
            false,
            false,
            false,
            false,
            0,
            Vec::new(),
            None,
            Vec::new(),
        ),
    };

    let configured_backup = configured_backup_relay_server();
    let backup_relay_configured = configured_backup.is_some();
    let (
        backup_relay_probe_status,
        backup_relay_rtt_ms,
        backup_relay_score,
        backup_relay_probed_at_ms,
    ) = match configured_backup {
        None => ("unconfigured".to_owned(), None, None, None),
        Some(target) => {
            let cache = BACKUP_RELAY_PROBE_CACHE
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            match cache.as_ref() {
                Some(st) if st.target == target => (
                    st.status.clone(),
                    st.rtt_ms,
                    st.rtt_ms.map(|r| super::qos::compute_path_score(r, 0.0)),
                    st.probed_at_ms,
                ),
                _ => ("idle".to_owned(), None, None, None),
            }
        }
    };

    let temp_force_relay = is_temp_force_relay(peer_id);
    let stage = if temp_force_relay {
        "force_relay".to_owned()
    } else {
        stored.stage
    };
    let qos_switch_cooldown_ms = path_switch_cooldown_remaining_ms(peer_id)
        .max((stored.qos_switch_cooldown_secs as u64).saturating_mul(1000));

    let ts_cfg = super::tailscale::load_config();
    let ts_snap = super::tailscale::global_tailscale_cache().snapshot_stale_ok();
    let tailscale_detected = ts_snap.as_ref().is_some_and(|s| s.installed && s.running);
    let (tailscale_peer_path, tailscale_derp_region) = if stored.tailscale_peer_path.is_some() {
        (stored.tailscale_peer_path, stored.tailscale_derp_region)
    } else if let Some(snap) = ts_snap.as_ref().filter(|s| s.running) {
        let matched = super::tailscale::global_peer_cache()
            .get(peer_id)
            .and_then(|entry| {
                entry
                    .parsed_tailscale_ips()
                    .into_iter()
                    .find_map(|ip| super::tailscale::lookup_peer_by_ip(snap, ip))
                    .or_else(|| {
                        entry
                            .ts_node_id
                            .as_deref()
                            .and_then(|nid| super::tailscale::lookup_peer_by_id(snap, nid))
                    })
            });
        match matched {
            Some(peer) => {
                let path = super::tailscale::classify_peer_info(peer);
                let path_str = sanitize_ts_peer_path(Some(path.as_str()));
                let region = if path == super::tailscale::TailscalePeerPath::Derp {
                    sanitize_ts_derp_region(Some(&peer.relay))
                } else {
                    None
                };
                (path_str, region)
            }
            None => (None, stored.tailscale_derp_region),
        }
    } else {
        (None, stored.tailscale_derp_region)
    };

    P2pDiagnosticSnapshot {
        peer_id_masked: mask_peer_id(peer_id),
        local_nat,
        local_stride,
        local_ipv6_ready,
        local_nat64_active,
        local_ipv6_udp_reachable,
        local_ipv6_npt_detected,
        local_upnp_ready: is_local_upnp_ready() || local_profile_upnp,
        local_lan_count,
        local_egress_masked,
        local_egress_iface,
        local_physical_ifaces,
        remote_nat: stored.remote_nat,
        remote_stride: stored.remote_stride,
        remote_ipv6_ready: stored.remote_ipv6_ready,
        remote_ipv6_udp_reachable: stored.remote_ipv6_udp_reachable,
        remote_upnp_ready: stored.remote_upnp_ready,
        remote_capabilities: stored.remote_capabilities,
        stage,
        active_transport: stored.active_transport,
        active_relay_mode: stored.active_relay_mode,
        physically_unreachable: stored.physically_unreachable,
        unreachable_reason: stored.unreachable_reason,
        temp_force_relay,
        policy_relay: stored.policy_relay,
        backup_relay_configured,
        auto_relay_on_qos: is_auto_relay_on_qos_enabled(),
        qos_degraded: stored.qos_degraded,
        qos_degraded_reason: stored.qos_degraded_reason,
        qos_window_rtt_p95_ms: stored.qos_window_rtt_p95_ms,
        qos_window_loss_pct: stored.qos_window_loss_pct,
        qos_window_bitrate_kbps: stored.qos_window_bitrate_kbps,
        qos_path_score: stored.qos_path_score,
        qos_switch_cooldown_ms,
        backup_relay_probe_status,
        backup_relay_rtt_ms,
        backup_relay_score,
        backup_relay_probed_at_ms,
        fec_enabled: stored.fec_enabled,
        fec_mode: stored.fec_mode,
        raw_loss_pct: stored.raw_loss_pct,
        effective_loss_pct: stored.effective_loss_pct,
        fec_recovered_packets: stored.fec_recovered_packets,
        fast_input_active: stored.fast_input_active,
        manual_retry_cooldown_ms: manual_retry_cooldown_remaining_ms(peer_id),
        tailscale_detected,
        tailscale_peer_path,
        tailscale_derp_region,
        tailscale_zero_server: stored.tailscale_zero_server,
        tailscale_policy: ts_cfg.policy,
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
    use hbb_common::tokio;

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
            Some(false),
            vec!["hot_swap_v1".to_owned()],
        );
        update_reachability(peer, true, Some("dual_edm_rand_no_ipv6_upnp"));
        update_transport(peer, "steady", "Relay", "default", false);
        update_qos(
            peer,
            true,
            Some("high_loss"),
            Some(280),
            Some(12.5),
            Some(900),
            Some(505.0),
            42,
        );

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
        assert_eq!(parsed["qos_path_score"], 505.0);
        assert_eq!(parsed["qos_switch_cooldown_ms"], 42_000);
        assert!(parsed.get("backup_relay_probe_status").is_some());
        assert!(parsed.get("local_physical_ifaces").is_some());
        assert_eq!(parsed["local_nat64_active"], false);
        assert_eq!(parsed["local_ipv6_udp_reachable"], false);
        assert_eq!(parsed["local_ipv6_npt_detected"], false);
        assert_eq!(parsed["remote_ipv6_udp_reachable"], false);
    }

    #[test]
    fn resolve_allowed_backup_relay_probe_target_enforces_ssrf_whitelist() {
        // Unconfigured or invalid configured backup relay -> rejected
        assert_eq!(
            resolve_allowed_backup_relay_probe_target(None, None),
            None
        );
        assert_eq!(
            resolve_allowed_backup_relay_probe_target(Some("203.0.113.10:21117"), Some("")),
            None
        );

        // Configured valid backup relay with matching or empty request -> canonical target
        assert_eq!(
            resolve_allowed_backup_relay_probe_target(None, Some("Relay-Tokyo.Example.com")),
            Some("relay-tokyo.example.com:21117".to_owned())
        );
        assert_eq!(
            resolve_allowed_backup_relay_probe_target(
                Some("relay-tokyo.example.com:21117"),
                Some("Relay-Tokyo.Example.com")
            ),
            Some("relay-tokyo.example.com:21117".to_owned())
        );

        // Mismatched requested target -> SSRF rejected!
        assert_eq!(
            resolve_allowed_backup_relay_probe_target(
                Some("169.254.169.254:80"),
                Some("relay-tokyo.example.com")
            ),
            None
        );
        assert_eq!(
            resolve_allowed_backup_relay_probe_target(
                Some("198.51.100.99:21117"),
                Some("203.0.113.10:21117")
            ),
            None
        );
    }

    #[tokio::test]
    async fn probe_backup_relay_tcp_once_measures_loopback_and_handles_unreachable_and_timeout() {
        // 1. Live local TCP listener -> ("ok", Some(rtt >= 1))
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .unwrap();
        let addr = listener.local_addr().unwrap();
        let accept_task = tokio::spawn(async move {
            let _ = listener.accept().await;
        });
        let (status, rtt) =
            probe_backup_relay_tcp_once(&addr.to_string(), BACKUP_RELAY_PROBE_TIMEOUT).await;
        assert_eq!(status, "ok");
        assert!(rtt.is_some_and(|ms| ms >= 1));
        let _ = accept_task.await;

        // 2. Closed local port -> ("unreachable", None)
        let closed_listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .unwrap();
        let closed_addr = closed_listener.local_addr().unwrap();
        drop(closed_listener);
        let (status, rtt) =
            probe_backup_relay_tcp_once(&closed_addr.to_string(), BACKUP_RELAY_PROBE_TIMEOUT).await;
        assert_eq!(status, "unreachable");
        assert_eq!(rtt, None);

        // 3. Zero timeout against RFC 5737 blackhole TEST-NET-1 -> ("timeout", None)
        let (status, rtt) =
            probe_backup_relay_tcp_once("192.0.2.1:21117", Duration::from_millis(1)).await;
        assert!(matches!(status, "timeout" | "unreachable"));
        assert_eq!(rtt, None);
    }

    #[test]
    fn backup_relay_probe_runs_on_non_tokio_worker_thread_fallback() {
        assert!(
            Handle::try_current().is_err(),
            "test must run outside any Tokio runtime to exercise FRB worker-thread fallback"
        );
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let target = addr.to_string();
        let accept_thread = std::thread::spawn(move || {
            let _ = listener.accept();
        });

        // Clear any prior cached entry for this ephemeral target and wait if another test had an in-flight probe.
        let wait_idle_deadline = Instant::now() + Duration::from_secs(2);
        while BACKUP_PROBE_IN_FLIGHT.load(Ordering::Acquire) && Instant::now() < wait_idle_deadline
        {
            std::thread::sleep(Duration::from_millis(5));
        }

        assert!(trigger_backup_relay_probe_for_target(target.clone(), true, false));

        let deadline = Instant::now() + Duration::from_secs(2);
        let mut observed_ok = None;
        while Instant::now() < deadline {
            let entry = BACKUP_RELAY_PROBE_CACHE
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clone();
            if let Some(st) = entry {
                if st.target == target && st.status != "probing" {
                    observed_ok = Some((st.status, st.rtt_ms));
                    break;
                }
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        let _ = accept_thread.join();

        let (status, rtt_ms) = observed_ok.expect("non-Tokio fallback probe must complete");
        assert_eq!(status, "ok");
        assert!(rtt_ms.is_some_and(|ms| ms >= 1));

        // Wait briefly for RAII drop guard on the worker thread to release single-flight lock.
        let release_deadline = Instant::now() + Duration::from_secs(1);
        while BACKUP_PROBE_IN_FLIGHT.load(Ordering::Acquire) && Instant::now() < release_deadline {
            std::thread::sleep(Duration::from_millis(5));
        }
        assert!(!BACKUP_PROBE_IN_FLIGHT.load(Ordering::Acquire));
    }

    #[test]
    fn path_switch_cooldown_records_and_reports_remaining_ms() {
        let peer = "900100299";
        assert_eq!(path_switch_cooldown_remaining_ms(peer), 0);
        record_path_switch(peer);
        let rem = path_switch_cooldown_remaining_ms(peer);
        assert!(rem > 0 && rem <= PATH_SWITCH_COOLDOWN.as_millis() as u64);
    }

    #[test]
    fn diagnostic_snapshot_deserializes_legacy_json_without_nat64_and_ipv6_stun_fields() {
        let mut val = serde_json::to_value(get_diagnostic_snapshot("900100333")).unwrap();
        let obj = val.as_object_mut().unwrap();
        obj.remove("local_nat64_active");
        obj.remove("local_ipv6_udp_reachable");
        obj.remove("local_ipv6_npt_detected");
        obj.remove("remote_ipv6_udp_reachable");

        let parsed: P2pDiagnosticSnapshot = serde_json::from_value(val).unwrap();
        assert!(!parsed.local_nat64_active);
        assert!(!parsed.local_ipv6_udp_reachable);
        assert!(!parsed.local_ipv6_npt_detected);
        assert_eq!(parsed.remote_ipv6_udp_reachable, None);
    }
}

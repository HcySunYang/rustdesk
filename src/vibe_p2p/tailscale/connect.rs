use hbb_common::{
    anyhow::{anyhow, bail, Error},
    config::Config,
    log,
    tokio::{
        self,
        runtime::{Builder as TokioRuntimeBuilder, Handle},
    },
    ResultType, Stream,
};
use lazy_static::lazy_static;
use serde::Deserialize;
use std::{
    collections::HashMap,
    future::Future,
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex as StdMutex,
    },
    time::{Duration, Instant},
};

use super::{
    cache::{
        global_peer_cache, KeyRotationPolicy, TailscalePeerCache, TailscalePeerCacheEntry,
        TrustSource,
    },
    config::{
        decide_l0_overlay_action, decide_post_wake_l0_overlay, load_config, parse_config_json,
        save_config, L0OverlayDecision, VibeTailscaleConfig, VibeTailscalePolicy,
        DEFAULT_TAILSCALE_LISTEN_PORT,
    },
    direct::{
        dial_vrts1_and_secure, global_tofu_registry, TailscaleAuthMode, TailscaleDirectConnection,
        TailscaleDirectError, TofuRequest, TofuRequestCallback,
    },
    discover::{global_discovery_state, run_controlled_tailnet_scan},
    probe::{
        classify_peer_info, collect_local_tailscale_utun_ips, global_tailscale_cache,
        has_tailscale_installation_markers, is_tailscale_ip, is_tailscale_ipv4, is_tailscale_ipv6,
        lookup_peer_by_dns_name, lookup_peer_by_id, lookup_peer_by_ip, DetectionTier,
        DiscoWakeResult, TailscalePeerInfo, TailscalePeerPath, TailscaleStatusSnapshot,
        DISCO_WAKE_BUDGET,
    },
};
use crate::{
    kcp_stream::KcpStream,
    vibe_p2p::{diag, nat_probe},
};

pub const HOT_HOLE_FAST_PATH_TIMEOUT: Duration = Duration::from_millis(600);
pub const STRICT_TAILSCALE_DIAL_TIMEOUT: Duration = Duration::from_millis(3_500);
pub const MANUAL_TAILSCALE_DIAL_TIMEOUT: Duration = Duration::from_millis(3_500);
pub const COLD_HOLE_DIAL_TIMEOUT: Duration = Duration::from_millis(1_500);
pub const TOFU_CONFIRM_TIMEOUT: Duration = Duration::from_secs(60);
const RECENT_PHYSICAL_LAN_MAX_PEERS: usize = 64;
const RECENT_PHYSICAL_LAN_TTL: Duration = Duration::from_secs(600);

lazy_static! {
    static ref RECENT_PHYSICAL_LAN_PEERS: StdMutex<HashMap<String, Instant>> =
        StdMutex::new(HashMap::new());
}

static BG_PROBE_IN_FLIGHT: AtomicBool = AtomicBool::new(false);
static BG_SCAN_IN_FLIGHT: AtomicBool = AtomicBool::new(false);

struct ResetAtomicBoolOnDrop(&'static AtomicBool);

impl Drop for ResetAtomicBoolOnDrop {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
    }
}

pub fn is_tailscale_stream_type(stream_type: &str) -> bool {
    matches!(stream_type, "P2P/TS" | "P2P/TS-Relay" | "TS/DERP")
}

pub fn classify_ts_stream_type(
    local_path: TailscalePeerPath,
    host_observed: TailscalePeerPath,
) -> &'static str {
    match local_path {
        TailscalePeerPath::Direct => "P2P/TS",
        TailscalePeerPath::PeerRelay => "P2P/TS-Relay",
        TailscalePeerPath::Derp => "TS/DERP",
        TailscalePeerPath::Offline | TailscalePeerPath::Unknown => match host_observed {
            TailscalePeerPath::Direct => "P2P/TS",
            TailscalePeerPath::PeerRelay => "P2P/TS-Relay",
            TailscalePeerPath::Derp
            | TailscalePeerPath::Offline
            | TailscalePeerPath::Unknown => "TS/DERP",
        },
    }
}

pub fn stream_type_to_peer_path_str(stream_type: &str) -> &'static str {
    match stream_type {
        "P2P/TS" => "direct",
        "P2P/TS-Relay" => "peer_relay",
        "TS/DERP" => "derp",
        _ => "unknown",
    }
}

/// Records recent transport hits so Branch 1 (`spec.md §3.3`) knows when a peer shares a
/// physical Thunderbolt Bridge or LAN subnet and should not wait on the 600ms Tailscale window.
pub fn record_transport_hit(peer_id: &str, stream_type: &str) {
    let key = peer_id.trim();
    if key.is_empty() {
        return;
    }
    let mut map = RECENT_PHYSICAL_LAN_PEERS
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    if matches!(stream_type, "P2P/TB" | "P2P/LAN") {
        if !map.contains_key(key) && map.len() >= RECENT_PHYSICAL_LAN_MAX_PEERS {
            let now = Instant::now();
            map.retain(|_, ts| now.saturating_duration_since(*ts) < RECENT_PHYSICAL_LAN_TTL);
        }
        if !map.contains_key(key) && map.len() >= RECENT_PHYSICAL_LAN_MAX_PEERS {
            if let Some(oldest) = map
                .iter()
                .min_by_key(|(_, ts)| *ts)
                .map(|(k, _)| k.clone())
            {
                map.remove(&oldest);
            }
        }
        map.insert(key.to_owned(), Instant::now());
    } else if !stream_type.is_empty() {
        map.remove(key);
    }
}

pub(crate) fn should_defer_to_physical_lan_with_tb(peer_id: &str, local_tb_active: bool) -> bool {
    if local_tb_active {
        return true;
    }
    let key = peer_id.trim();
    if key.is_empty() {
        return false;
    }
    let map = RECENT_PHYSICAL_LAN_PEERS
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    map.get(key)
        .is_some_and(|ts| ts.elapsed() < RECENT_PHYSICAL_LAN_TTL)
}

pub fn should_defer_to_physical_lan(peer_id: &str) -> bool {
    let local_tb = nat_probe::prefer_tb_bridge_enabled()
        && nat_probe::has_local_active_thunderbolt_bridge();
    should_defer_to_physical_lan_with_tb(peer_id, local_tb)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ManualTailscaleTarget {
    Ip { ip: IpAddr, port: Option<u16> },
    MagicDns { host: String, port: Option<u16> },
}

fn parse_optional_port(raw: &str) -> Option<u16> {
    if raw.is_empty() || raw.len() > 5 || !raw.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let port = raw.parse::<u16>().ok()?;
    (port >= 1024).then_some(port)
}

fn is_valid_magic_dns_host(raw: &str) -> bool {
    let trimmed = raw.trim().trim_end_matches('.');
    if trimmed.is_empty() || trimmed.len() > 253 {
        return false;
    }
    let lower = trimmed.to_ascii_lowercase();
    let Some(prefix) = lower.strip_suffix(".ts.net") else {
        return false;
    };
    if prefix.is_empty() || prefix.starts_with('.') || prefix.ends_with('.') {
        return false;
    }
    for label in lower.split('.') {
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

/// Detects manual Tailscale IPv4 (`100.64.0.0/10[:port]`), Tailscale IPv6
/// (`fd7a:115c:a1e0::/48` or `[fd7a:115c:a1e0::...][:port]`), or MagicDNS `*.ts.net[:port]`
/// targets before `Client::_start` enters legacy `is_ip_str` / `is_domain_port_str`.
pub fn parse_manual_tailscale_target(peer: &str) -> Option<ManualTailscaleTarget> {
    let trimmed = peer.trim();
    if trimmed.is_empty()
        || trimmed.len() > 260
        || trimmed.chars().any(|c| c.is_whitespace() || c.is_control())
        || trimmed.contains("://")
        || trimmed.contains('/')
        || trimmed.contains('@')
    {
        return None;
    }

    // Bracketed IPv6: `[fd7a:115c:a1e0::1]` or `[fd7a:115c:a1e0::1]:21120`.
    if let Some(rest) = trimmed.strip_prefix('[') {
        let (ip_str, after) = rest.split_once(']')?;
        let v6 = ip_str.parse::<Ipv6Addr>().ok()?;
        if !is_tailscale_ipv6(v6) {
            return None;
        }
        let port = if after.is_empty() {
            None
        } else {
            Some(parse_optional_port(after.strip_prefix(':')?)?)
        };
        return Some(ManualTailscaleTarget::Ip {
            ip: IpAddr::V6(v6),
            port,
        });
    }

    // Bare IPv4 or IPv6.
    if let Ok(ip) = trimmed.parse::<IpAddr>() {
        return is_tailscale_ip(ip).then_some(ManualTailscaleTarget::Ip { ip, port: None });
    }

    // IPv4 with port (`100.64.x.y:21120`) or MagicDNS with port (`mac.tailnet.ts.net:21120`).
    if let Some((host_part, port_part)) = trimmed.rsplit_once(':') {
        if !host_part.contains(':') {
            let port = parse_optional_port(port_part)?;
            if let Ok(v4) = host_part.parse::<Ipv4Addr>() {
                return is_tailscale_ipv4(v4).then_some(ManualTailscaleTarget::Ip {
                    ip: IpAddr::V4(v4),
                    port: Some(port),
                });
            }
            if is_valid_magic_dns_host(host_part) {
                return Some(ManualTailscaleTarget::MagicDns {
                    host: host_part.trim_end_matches('.').to_ascii_lowercase(),
                    port: Some(port),
                });
            }
        }
        return None;
    }

    // Bare MagicDNS hostname (`mac.tailnet.ts.net` or `mac.tailnet.ts.net.`).
    if is_valid_magic_dns_host(trimmed) {
        return Some(ManualTailscaleTarget::MagicDns {
            host: trimmed.trim_end_matches('.').to_ascii_lowercase(),
            port: None,
        });
    }

    None
}

pub struct TailscaleFastPathSuccess {
    pub stream: Stream,
    pub kcp: KcpStream,
    pub peer_sign_pk: [u8; 32],
    pub stream_type: &'static str,
    #[allow(dead_code)]
    pub derp_region: Option<String>,
}

pub struct ColdHoleWakePlan {
    pub peer_id: String,
    pub pinned_pk: [u8; 32],
    pub candidate_ips: Vec<IpAddr>,
    pub listen_port: u16,
    pub cfg: VibeTailscaleConfig,
}

pub enum RegularFastPathOutcome {
    Connected(TailscaleFastPathSuccess),
    HardError(Error),
    ContinueWithColdWake(ColdHoleWakePlan),
    ContinueNormal,
}

fn order_candidate_ips(raw_ips: Vec<IpAddr>, prefer_ipv6_fallback: bool) -> Vec<IpAddr> {
    let mut v4s = Vec::new();
    let mut v6s = Vec::new();
    for ip in raw_ips {
        if !is_tailscale_ip(ip) {
            continue;
        }
        match ip {
            IpAddr::V4(_) if !v4s.contains(&ip) => v4s.push(ip),
            IpAddr::V6(_) if prefer_ipv6_fallback && !v6s.contains(&ip) => v6s.push(ip),
            _ => {}
        }
    }
    v4s.extend(v6s);
    v4s
}

/// Resolves candidate Tailscale IPs for a cached peer against the latest `TailscaleStatusSnapshot`,
/// supporting `ts_node_id` IP refresh (`spec.md §6`) when a peer's cached Tailscale IP rotated.
pub fn resolve_peer_candidate_ips(
    entry: &TailscalePeerCacheEntry,
    snap: Option<&TailscaleStatusSnapshot>,
    prefer_ipv6_fallback: bool,
) -> (Vec<IpAddr>, Option<TailscalePeerInfo>) {
    let cached_ips = entry.parsed_tailscale_ips();
    let Some(snapshot) = snap else {
        return (order_candidate_ips(cached_ips, prefer_ipv6_fallback), None);
    };

    if let Some(peer) = cached_ips
        .iter()
        .find_map(|ip| lookup_peer_by_ip(snapshot, *ip))
    {
        let mut combined = peer.tailscale_ips.clone();
        for ip in cached_ips {
            if !combined.contains(&ip) {
                combined.push(ip);
            }
        }
        return (
            order_candidate_ips(combined, prefer_ipv6_fallback),
            Some(peer.clone()),
        );
    }

    if let Some(node_id) = entry.ts_node_id.as_deref() {
        if let Some(peer) = lookup_peer_by_id(snapshot, node_id) {
            let mut combined = peer.tailscale_ips.clone();
            for ip in cached_ips {
                if !combined.contains(&ip) {
                    combined.push(ip);
                }
            }
            return (
                order_candidate_ips(combined, prefer_ipv6_fallback),
                Some(peer.clone()),
            );
        }
    }

    (order_candidate_ips(cached_ips, prefer_ipv6_fallback), None)
}

pub fn make_tofu_event_callback() -> TofuRequestCallback {
    Arc::new(|req: TofuRequest| {
        push_tailscale_tofu_confirm_event(&req);
    })
}

/// Handles manual Tailscale IP (`100.64.x.y` / `fd7a:115c:a1e0::...`) or MagicDNS (`*.ts.net`)
/// direct access by upgrading straight to encrypted `VRTS1` (zero server requests, fail-closed on
/// `PublicKeyChanged` — never downgrades to plaintext TCP `21118`).
pub async fn try_connect_manual_tailscale(
    peer: &str,
    allow_fast_input: bool,
    record_diag: bool,
) -> Option<ResultType<TailscaleFastPathSuccess>> {
    let target = parse_manual_tailscale_target(peer)?;
    let cfg = load_config();
    if cfg.policy_enum() == VibeTailscalePolicy::Off {
        return None;
    }

    if record_diag {
        diag::reset_peer_diag(peer);
    }
    let started = Instant::now();
    let snap = global_tailscale_cache().get_or_probe().await;

    let (candidate_ips, explicit_port, matched_peer) = match target {
        ManualTailscaleTarget::Ip { ip, port } => {
            let matched = lookup_peer_by_ip(&snap, ip).cloned();
            (vec![ip], port, matched)
        }
        ManualTailscaleTarget::MagicDns { host, port } => {
            if let Some(ts_peer) = lookup_peer_by_dns_name(&snap, &host) {
                let ordered =
                    order_candidate_ips(ts_peer.tailscale_ips.clone(), cfg.prefer_ipv6_fallback);
                (ordered, port, Some(ts_peer.clone()))
            } else {
                let lookup_port = port.unwrap_or(cfg.listen_port);
                let resolved: Vec<IpAddr> =
                    match tokio::net::lookup_host((host.as_str(), lookup_port)).await {
                        Ok(addrs) => addrs
                            .map(|sa| sa.ip())
                            .filter(|ip| is_tailscale_ip(*ip))
                            .collect(),
                        Err(_) => Vec::new(),
                    };
                let ordered = order_candidate_ips(resolved, cfg.prefer_ipv6_fallback);
                let matched = ordered
                    .iter()
                    .find_map(|ip| lookup_peer_by_ip(&snap, *ip))
                    .cloned();
                (ordered, port, matched)
            }
        }
    };

    let Some(&primary_ip) = candidate_ips.first() else {
        if record_diag {
            diag::record_attempt(
                peer,
                "stage1",
                "L0-TS",
                "failed",
                started.elapsed().as_millis() as u64,
                "ts_dns_resolve_failed",
            );
        }
        return Some(Err(anyhow!(
            "Failed to resolve Tailscale address for MagicDNS host"
        )));
    };

    let cached_entry = candidate_ips
        .iter()
        .find_map(|ip| global_peer_cache().find_by_tailscale_ip(*ip));
    let dial_port = explicit_port
        .or_else(|| cached_entry.as_ref().map(|e| e.listen_port).filter(|&p| p >= 1024))
        .unwrap_or(cfg.listen_port);

    let auth = match cached_entry
        .as_ref()
        .and_then(|e| e.decode_sign_pk().map(|pk| (e.peer_id.clone(), pk)))
    {
        Some((expected_peer_id, pinned_pk)) => TailscaleAuthMode::Pinned {
            expected_peer_id,
            pinned_pk,
        },
        None => TailscaleAuthMode::Tofu {
            expected_peer_id: None,
            timeout: TOFU_CONFIRM_TIMEOUT,
            on_request: make_tofu_event_callback(),
        },
    };

    let mut last_err: Option<TailscaleDirectError> = None;
    for ip in candidate_ips {
        let addr = SocketAddr::new(ip, dial_port);
        match dial_vrts1_and_secure(addr, auth.clone(), allow_fast_input, MANUAL_TAILSCALE_DIAL_TIMEOUT)
            .await
        {
            Ok(conn) => {
                let local_peer = matched_peer
                    .as_ref()
                    .or_else(|| lookup_peer_by_ip(&snap, ip));
                let local_path = local_peer
                    .map(classify_peer_info)
                    .unwrap_or(TailscalePeerPath::Unknown);
                let stream_type = classify_ts_stream_type(local_path, conn.host_observed_ts_path);
                let derp_region = if stream_type == "TS/DERP" {
                    local_peer
                        .map(|p| p.relay.trim().to_owned())
                        .filter(|s| !s.is_empty())
                        .or(conn.derp_region)
                } else {
                    None
                };

                if record_diag {
                    diag::record_attempt(
                        peer,
                        "stage1",
                        "L0-TS",
                        "succeeded",
                        started.elapsed().as_millis() as u64,
                        "ok",
                    );
                    diag::update_tailscale_state(
                        peer,
                        Some(stream_type_to_peer_path_str(stream_type)),
                        derp_region.as_deref(),
                        true,
                    );
                }

                return Some(Ok(TailscaleFastPathSuccess {
                    stream: conn.stream,
                    kcp: conn.kcp,
                    peer_sign_pk: conn.peer_sign_pk,
                    stream_type,
                    derp_region,
                }));
            }
            Err(TailscaleDirectError::PublicKeyChanged {
                peer_id,
                expected_fp,
                observed_fp,
            }) => {
                push_tailscale_pk_changed_event(&peer_id, &expected_fp, &observed_fp);
                if record_diag {
                    diag::record_attempt(
                        peer,
                        "stage1",
                        "L0-TS",
                        "failed",
                        started.elapsed().as_millis() as u64,
                        "pk_changed_blocked",
                    );
                }
                return Some(Err(anyhow!(
                    "Tailscale pinned public key changed for peer {peer_id} (expected={expected_fp}, observed={observed_fp})"
                )));
            }
            Err(err @ TailscaleDirectError::TofuRejected { .. })
            | Err(err @ TailscaleDirectError::TofuTimeout { .. })
            | Err(err @ TailscaleDirectError::IdentityVerificationFailed(_)) => {
                if record_diag {
                    diag::record_attempt(
                        peer,
                        "stage1",
                        "L0-TS",
                        "failed",
                        started.elapsed().as_millis() as u64,
                        "ts_auth_rejected",
                    );
                }
                return Some(Err(anyhow!("{err}")));
            }
            Err(err) => {
                last_err = Some(err);
            }
        }
    }

    let reason = if matches!(last_err, Some(TailscaleDirectError::Timeout(_))) {
        "ts_manual_timeout"
    } else {
        "ts_manual_failed"
    };
    if record_diag {
        diag::record_attempt(
            peer,
            "stage1",
            "L0-TS",
            "failed",
            started.elapsed().as_millis() as u64,
            reason,
        );
    }
    let _ = primary_ip;
    Some(Err(anyhow!(
        "{}",
        last_err
            .map(|e| e.to_string())
            .unwrap_or_else(|| "Tailscale VRTS1 direct dial failed".to_owned())
    )))
}

pub(crate) fn should_skip_regular_fast_path_for_relay(
    policy: VibeTailscalePolicy,
    effective_policy_relay: bool,
) -> bool {
    policy != VibeTailscalePolicy::StrictTailscale && effective_policy_relay
}

/// Evaluates and executes the Stage 1 zero-server Tailscale fast path for regular Peer IDs
/// BEFORE `get_rendezvous_server` / `hbbs` / `vr/api` in `Client::_start`.
///
/// Gates only on `effective_policy_relay` (matching `vibe_p2p` Stage 1 & Stage 2), NOT
/// `effective_force_relay`: under WSS (`use_ws() == true`), `force_relay` is set solely for
/// legacy TCP/UDP rendezvous legs while policy relay remains false, so Tailscale zero-server
/// fast path and concurrent cold-hole wake must stay active.
pub async fn try_regular_peer_fast_path(
    peer: &str,
    other_server: &str,
    effective_policy_relay: bool,
    allow_fast_input: bool,
    record_diag: bool,
) -> RegularFastPathOutcome {
    if !other_server.is_empty() || Config::is_proxy() {
        return RegularFastPathOutcome::ContinueNormal;
    }
    let cfg = load_config();
    let policy = cfg.policy_enum();
    if policy == VibeTailscalePolicy::Off {
        return RegularFastPathOutcome::ContinueNormal;
    }

    if should_skip_regular_fast_path_for_relay(policy, effective_policy_relay) {
        return RegularFastPathOutcome::ContinueNormal;
    }

    if policy != VibeTailscalePolicy::StrictTailscale {
        // Fast zero-overhead check: skip without touching Tailscale if peer has no cache entry
        // or Tailscale is not installed.
        let Some(entry) = global_peer_cache().get(peer) else {
            return RegularFastPathOutcome::ContinueNormal;
        };
        if entry.decode_sign_pk().is_none() || entry.parsed_tailscale_ips().is_empty() {
            return RegularFastPathOutcome::ContinueNormal;
        }
        if global_tailscale_cache().cached().is_none() && !has_tailscale_installation_markers() {
            return RegularFastPathOutcome::ContinueNormal;
        }
    }

    let snap = global_tailscale_cache().get_or_probe().await;
    let local_tb_active = should_defer_to_physical_lan(peer);

    try_regular_peer_fast_path_with(
        peer,
        &cfg,
        global_peer_cache(),
        &snap,
        local_tb_active,
        record_diag,
        |ip| async move {
            global_tailscale_cache()
                .wake_peer_disco(ip, DISCO_WAKE_BUDGET)
                .await
        },
        |target, expected_peer_id, pinned_pk, timeout_dur| async move {
            dial_vrts1_and_secure(
                target,
                TailscaleAuthMode::Pinned {
                    expected_peer_id,
                    pinned_pk,
                },
                allow_fast_input,
                timeout_dur,
            )
            .await
        },
    )
    .await
}

#[allow(clippy::too_many_arguments)]
pub(crate) async fn try_regular_peer_fast_path_with<FW, FutW, FD, FutD>(
    peer: &str,
    cfg: &VibeTailscaleConfig,
    peer_cache: &TailscalePeerCache,
    snap: &TailscaleStatusSnapshot,
    defer_to_physical_lan: bool,
    record_diag: bool,
    wake_fn: FW,
    mut dial_fn: FD,
) -> RegularFastPathOutcome
where
    FW: FnOnce(IpAddr) -> FutW,
    FutW: Future<Output = DiscoWakeResult>,
    FD: FnMut(SocketAddr, String, [u8; 32], Duration) -> FutD,
    FutD: Future<Output = Result<TailscaleDirectConnection, TailscaleDirectError>>,
{
    let policy = cfg.policy_enum();
    if policy == VibeTailscalePolicy::Off {
        return RegularFastPathOutcome::ContinueNormal;
    }

    let entry = peer_cache.get(peer);
    let pinned_pk = entry.as_ref().and_then(TailscalePeerCacheEntry::decode_sign_pk);

    if policy == VibeTailscalePolicy::StrictTailscale {
        let started = Instant::now();
        if !snap.installed || !snap.running {
            return RegularFastPathOutcome::HardError(anyhow!(
                "Strict Tailscale mode: Tailscale is not running on this device"
            ));
        }
        let (Some(entry), Some(pinned_pk)) = (entry, pinned_pk) else {
            return RegularFastPathOutcome::HardError(anyhow!(
                "Strict Tailscale mode: peer is not yet cached with a verified Tailscale key"
            ));
        };
        let (candidate_ips, matched_peer) =
            resolve_peer_candidate_ips(&entry, Some(snap), cfg.prefer_ipv6_fallback);
        if candidate_ips.is_empty() {
            return RegularFastPathOutcome::HardError(anyhow!(
                "Strict Tailscale mode: peer has no known Tailscale IP address"
            ));
        }
        if snap.detection_tier != DetectionTier::InterfaceOnly {
            match matched_peer.as_ref() {
                Some(ts_peer) if ts_peer.online => {}
                _ => {
                    if record_diag {
                        diag::update_tailscale_state(peer, Some("offline"), None, true);
                    }
                    return RegularFastPathOutcome::HardError(anyhow!(
                        "Strict Tailscale mode: peer is offline in Tailnet"
                    ));
                }
            }
        }

        let initial_path = matched_peer
            .as_ref()
            .map(classify_peer_info)
            .unwrap_or(TailscalePeerPath::Unknown);
        let mut effective_path = initial_path;
        let mut effective_derp_region = matched_peer
            .as_ref()
            .map(|p| p.relay.trim().to_owned())
            .filter(|s| !s.is_empty());

        if initial_path != TailscalePeerPath::Direct {
            let wake = wake_fn(candidate_ips[0]).await;
            if wake.path != TailscalePeerPath::Unknown && wake.path != TailscalePeerPath::Offline {
                effective_path = wake.path;
                if wake.derp_region.is_some() {
                    effective_derp_region = wake.derp_region;
                }
            }
        }

        let listen_port = if entry.listen_port >= 1024 {
            entry.listen_port
        } else {
            cfg.listen_port
        };

        let mut last_err: Option<TailscaleDirectError> = None;
        for ip in candidate_ips {
            let target = SocketAddr::new(ip, listen_port);
            match dial_fn(target, peer.to_owned(), pinned_pk, STRICT_TAILSCALE_DIAL_TIMEOUT).await {
                Ok(conn) => {
                    let stream_type =
                        classify_ts_stream_type(effective_path, conn.host_observed_ts_path);
                    let derp_region = if stream_type == "TS/DERP" {
                        effective_derp_region.or(conn.derp_region)
                    } else {
                        None
                    };
                    if record_diag {
                        diag::record_attempt(
                            peer,
                            "stage1",
                            "L0-TS",
                            "succeeded",
                            started.elapsed().as_millis() as u64,
                            "ok",
                        );
                        diag::update_tailscale_state(
                            peer,
                            Some(stream_type_to_peer_path_str(stream_type)),
                            derp_region.as_deref(),
                            true,
                        );
                    }
                    return RegularFastPathOutcome::Connected(TailscaleFastPathSuccess {
                        stream: conn.stream,
                        kcp: conn.kcp,
                        peer_sign_pk: conn.peer_sign_pk,
                        stream_type,
                        derp_region,
                    });
                }
                Err(TailscaleDirectError::PublicKeyChanged {
                    peer_id,
                    expected_fp,
                    observed_fp,
                }) => {
                    push_tailscale_pk_changed_event(&peer_id, &expected_fp, &observed_fp);
                    if record_diag {
                        diag::record_attempt(
                            peer,
                            "stage1",
                            "L0-TS",
                            "failed",
                            started.elapsed().as_millis() as u64,
                            "pk_changed_blocked",
                        );
                    }
                    return RegularFastPathOutcome::HardError(anyhow!(
                        "Tailscale pinned public key changed for peer {peer_id} (expected={expected_fp}, observed={observed_fp})"
                    ));
                }
                Err(err) => {
                    last_err = Some(err);
                }
            }
        }

        if record_diag {
            diag::record_attempt(
                peer,
                "stage1",
                "L0-TS",
                "failed",
                started.elapsed().as_millis() as u64,
                "strict_ts_failed",
            );
        }
        return RegularFastPathOutcome::HardError(anyhow!(
            "Strict Tailscale mode: direct connection failed ({})",
            last_err
                .map(|e| e.to_string())
                .unwrap_or_else(|| "unreachable".to_owned())
        ));
    }

    // Auto / DirectOnly path.
    if !snap.installed || !snap.running {
        return RegularFastPathOutcome::ContinueNormal;
    }
    let (Some(entry), Some(pinned_pk)) = (entry, pinned_pk) else {
        return RegularFastPathOutcome::ContinueNormal;
    };
    let (candidate_ips, matched_peer) =
        resolve_peer_candidate_ips(&entry, Some(snap), cfg.prefer_ipv6_fallback);
    if candidate_ips.is_empty() {
        return RegularFastPathOutcome::ContinueNormal;
    }
    let Some(ts_peer) = matched_peer else {
        return RegularFastPathOutcome::ContinueNormal;
    };
    let peer_path = classify_peer_info(&ts_peer);
    let decision = decide_l0_overlay_action(cfg, snap.detection_tier, peer_path, ts_peer.online, None);
    let listen_port = if entry.listen_port >= 1024 {
        entry.listen_port
    } else {
        cfg.listen_port
    };

    match decision {
        L0OverlayDecision::Allow { stream_type: _ } => {
            if defer_to_physical_lan {
                return RegularFastPathOutcome::ContinueNormal;
            }
            let started = Instant::now();
            let target = SocketAddr::new(candidate_ips[0], listen_port);
            match dial_fn(target, peer.to_owned(), pinned_pk, HOT_HOLE_FAST_PATH_TIMEOUT).await {
                Ok(conn) => {
                    let stream_type =
                        classify_ts_stream_type(peer_path, conn.host_observed_ts_path);
                    let derp_region = if stream_type == "TS/DERP" {
                        let r = ts_peer.relay.trim();
                        if !r.is_empty() {
                            Some(r.to_owned())
                        } else {
                            conn.derp_region
                        }
                    } else {
                        None
                    };
                    if record_diag {
                        diag::record_attempt(
                            peer,
                            "stage1",
                            "L0-TS",
                            "succeeded",
                            started.elapsed().as_millis() as u64,
                            "ok",
                        );
                        diag::update_tailscale_state(
                            peer,
                            Some(stream_type_to_peer_path_str(stream_type)),
                            derp_region.as_deref(),
                            true,
                        );
                    }
                    RegularFastPathOutcome::Connected(TailscaleFastPathSuccess {
                        stream: conn.stream,
                        kcp: conn.kcp,
                        peer_sign_pk: conn.peer_sign_pk,
                        stream_type,
                        derp_region,
                    })
                }
                Err(TailscaleDirectError::PublicKeyChanged { .. }) => {
                    if record_diag {
                        diag::record_attempt(
                            peer,
                            "stage1",
                            "L0-TS",
                            "failed",
                            started.elapsed().as_millis() as u64,
                            "pk_mismatch_fallback_rs",
                        );
                    }
                    RegularFastPathOutcome::ContinueNormal
                }
                Err(TailscaleDirectError::Timeout(_)) => {
                    if record_diag {
                        diag::record_attempt(
                            peer,
                            "stage1",
                            "L0-TS",
                            "timeout",
                            started.elapsed().as_millis() as u64,
                            "fast_path_timeout",
                        );
                    }
                    RegularFastPathOutcome::ContinueNormal
                }
                Err(_) => {
                    if record_diag {
                        diag::record_attempt(
                            peer,
                            "stage1",
                            "L0-TS",
                            "failed",
                            started.elapsed().as_millis() as u64,
                            "fast_path_failed",
                        );
                    }
                    RegularFastPathOutcome::ContinueNormal
                }
            }
        }
        L0OverlayDecision::WakeDiscoThenDecide => {
            RegularFastPathOutcome::ContinueWithColdWake(ColdHoleWakePlan {
                peer_id: peer.to_owned(),
                pinned_pk,
                candidate_ips,
                listen_port,
                cfg: cfg.clone(),
            })
        }
        L0OverlayDecision::Deny => RegularFastPathOutcome::ContinueNormal,
    }
}

/// Runs concurrent bounded `disco` wake (`<= 1.2s`) and dials `VRTS1` ONLY when
/// `decide_post_wake_l0_overlay` approves (`Direct` or fast `PeerRelay`), so remaining `DERP`
/// NEVER hijacks native `L1-L5` paths under `auto` or `direct_only`.
pub async fn dial_cold_hole_after_disco_wake(
    plan: ColdHoleWakePlan,
    allow_fast_input: bool,
    record_diag: bool,
) -> ResultType<TailscaleFastPathSuccess> {
    let Some(&primary_ip) = plan.candidate_ips.first() else {
        bail!("no candidate Tailscale IP for cold-hole wake");
    };
    let started = Instant::now();
    let wake = global_tailscale_cache()
        .wake_peer_disco(primary_ip, DISCO_WAKE_BUDGET)
        .await;
    let Some(stream_type) = decide_post_wake_l0_overlay(&plan.cfg, &wake) else {
        if record_diag {
            diag::record_attempt(
                &plan.peer_id,
                "stage1",
                "L0-TS",
                "skipped",
                started.elapsed().as_millis() as u64,
                "cold_wake_stayed_derp",
            );
        }
        bail!("Tailscale cold-hole wake stayed on DERP; deferring to native L1-L5");
    };

    let target = SocketAddr::new(primary_ip, plan.listen_port);
    match dial_vrts1_and_secure(
        target,
        TailscaleAuthMode::Pinned {
            expected_peer_id: plan.peer_id.clone(),
            pinned_pk: plan.pinned_pk,
        },
        allow_fast_input,
        COLD_HOLE_DIAL_TIMEOUT,
    )
    .await
    {
        Ok(conn) => {
            if record_diag {
                diag::record_attempt(
                    &plan.peer_id,
                    "stage1",
                    "L0-TS",
                    "succeeded",
                    started.elapsed().as_millis() as u64,
                    "ok",
                );
                diag::update_tailscale_state(
                    &plan.peer_id,
                    Some(stream_type_to_peer_path_str(stream_type)),
                    None,
                    false,
                );
            }
            Ok(TailscaleFastPathSuccess {
                stream: conn.stream,
                kcp: conn.kcp,
                peer_sign_pk: conn.peer_sign_pk,
                stream_type,
                derp_region: None,
            })
        }
        Err(TailscaleDirectError::PublicKeyChanged { .. }) => {
            if record_diag {
                diag::record_attempt(
                    &plan.peer_id,
                    "stage1",
                    "L0-TS",
                    "failed",
                    started.elapsed().as_millis() as u64,
                    "pk_mismatch_fallback_rs",
                );
            }
            bail!("Tailscale cold-hole PK mismatch; falling back to rs_pk");
        }
        Err(err) => {
            if record_diag {
                diag::record_attempt(
                    &plan.peer_id,
                    "stage1",
                    "L0-TS",
                    "failed",
                    started.elapsed().as_millis() as u64,
                    "cold_wake_dial_failed",
                );
            }
            bail!("Tailscale cold-hole dial failed: {err}");
        }
    }
}

/// Channel 1 automatic learning (`spec.md §4.4`): learns remote Tailscale IPs & listening port
/// from `NatProfilePayload` ONLY after `stream.is_secured() == true` and `rs_pk`-verified `pk`.
pub fn learn_peer_from_nat_profile(
    peer_id: &str,
    is_secured: bool,
    pk: Option<&[u8]>,
    remote_ts_ips: &[IpAddr],
    remote_ts_port: Option<u16>,
) {
    if !is_secured || remote_ts_ips.is_empty() {
        return;
    }
    let Some(pk32) = pk.and_then(|bytes| <[u8; 32]>::try_from(bytes).ok()) else {
        return;
    };
    let node_id = global_tailscale_cache()
        .snapshot_stale_ok()
        .and_then(|snap| {
            remote_ts_ips
                .iter()
                .find_map(|ip| lookup_peer_by_ip(&snap, *ip))
                .map(|p| p.id.clone())
        });
    let port = remote_ts_port
        .filter(|&p| p >= 1024)
        .unwrap_or(DEFAULT_TAILSCALE_LISTEN_PORT);
    let _ = global_peer_cache().upsert_verified_with_policy(
        true,
        peer_id,
        &pk32,
        remote_ts_ips,
        port,
        node_id.as_deref(),
        "",
        TrustSource::RsPkVerified,
        KeyRotationPolicy::AuthoritativeRsPk,
    );
}

/// Channel 2 automatic learning (`spec.md §4.4`, controlled host side): inserts local Tailscale
/// `utun` IPs and active `VRTS1` listening port into E2EE `PeerInfo.platform_additions`.
#[cfg(not(target_os = "ios"))]
pub fn insert_server_tailscale_platform_additions(
    platform_additions: &mut serde_json::Map<String, serde_json::Value>,
) {
    let Some(port) = super::listener::active_listening_port() else {
        return;
    };
    if super::listener::latest_server_config()
        .is_some_and(|cfg| cfg.policy_enum() == VibeTailscalePolicy::Off)
    {
        return;
    }
    let ips: Vec<String> = collect_local_tailscale_utun_ips()
        .into_iter()
        .map(|ip| ip.to_string())
        .collect();
    if ips.is_empty() {
        return;
    }
    platform_additions.insert("tailscale_ips".into(), serde_json::json!(ips));
    platform_additions.insert("tailscale_port".into(), serde_json::json!(port));
}

/// Channel 2 automatic learning (`spec.md §4.4`, controller side): parses optional
/// `tailscale_ips` / `tailscale_port` from E2EE `PeerInfo.platform_additions` after login.
pub fn learn_peer_from_platform_additions(
    peer_id: &str,
    is_secured: bool,
    expected_peer_pk: Option<[u8; 32]>,
    is_rs_pk_session: bool,
    platform_additions_json: &str,
    device_name: &str,
) {
    learn_peer_from_platform_additions_into(
        global_peer_cache(),
        global_tailscale_cache().snapshot_stale_ok().as_ref(),
        peer_id,
        is_secured,
        expected_peer_pk,
        is_rs_pk_session,
        platform_additions_json,
        device_name,
    );
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn learn_peer_from_platform_additions_into(
    cache: &TailscalePeerCache,
    snapshot: Option<&TailscaleStatusSnapshot>,
    peer_id: &str,
    is_secured: bool,
    expected_peer_pk: Option<[u8; 32]>,
    is_rs_pk_session: bool,
    platform_additions_json: &str,
    device_name: &str,
) {
    if !is_secured || platform_additions_json.trim().is_empty() {
        return;
    }
    let Some(pk32) = expected_peer_pk else {
        return;
    };
    let Ok(map) =
        serde_json::from_str::<HashMap<String, serde_json::Value>>(platform_additions_json)
    else {
        return;
    };
    let ips: Vec<IpAddr> = map
        .get("tailscale_ips")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|v| v.as_str())
                .filter_map(|s| s.trim().parse::<IpAddr>().ok())
                .filter(|ip| is_tailscale_ip(*ip))
                .collect()
        })
        .unwrap_or_default();
    if ips.is_empty() {
        return;
    }
    let effective_peer_id = if parse_manual_tailscale_target(peer_id).is_some() {
        let Some(existing) = ips
            .iter()
            .find_map(|ip| cache.find_by_tailscale_ip(*ip))
        else {
            return;
        };
        existing.peer_id
    } else {
        peer_id.to_owned()
    };
    let port = map
        .get("tailscale_port")
        .and_then(|v| v.as_u64())
        .and_then(|p| u16::try_from(p).ok())
        .filter(|&p| p >= 1024)
        .unwrap_or(DEFAULT_TAILSCALE_LISTEN_PORT);
    let node_id = snapshot.and_then(|snap| {
        ips.iter()
            .find_map(|ip| lookup_peer_by_ip(snap, *ip))
            .map(|p| p.id.clone())
    });
    let (trust_source, rotation) = if is_rs_pk_session {
        (
            TrustSource::RsPkVerified,
            KeyRotationPolicy::AuthoritativeRsPk,
        )
    } else {
        (
            TrustSource::TofuUserApproved,
            KeyRotationPolicy::DenySilentOverwrite,
        )
    };
    let _ = cache.upsert_verified_with_policy(
        true,
        &effective_peer_id,
        &pk32,
        &ips,
        port,
        node_id.as_deref(),
        device_name,
        trust_source,
        rotation,
    );
}

/// Returns `true` when Stage 2 `spawn_p2p_upgrader` should run for a secured Relay session even
/// if `vr/api` signaling is disabled/unavailable, so `hbbr -> P2P/TS` hot-swap still triggers.
pub fn can_attempt_stage2_tailscale_upgrade(_peer_id: &str) -> bool {
    if load_config().policy_enum() == VibeTailscalePolicy::Off {
        return false;
    }
    global_tailscale_cache()
        .snapshot_stale_ok()
        .is_some_and(|s| s.installed)
        || has_tailscale_installation_markers()
}

// ---------------------------------------------------------------------------
// Zero-FRB cross-layer interface (`main_get_common` / `main_set_common` / global events)
// ---------------------------------------------------------------------------

fn current_listening_port() -> Option<u16> {
    #[cfg(not(target_os = "ios"))]
    {
        super::listener::active_listening_port()
    }
    #[cfg(target_os = "ios")]
    {
        None
    }
}

pub fn build_sanitized_status_json() -> serde_json::Value {
    let cfg = load_config();
    let snap = global_tailscale_cache()
        .snapshot_stale_ok()
        .unwrap_or_else(TailscaleStatusSnapshot::not_installed);
    snap.to_sanitized_json(current_listening_port(), &cfg.policy)
}

pub fn build_tailscale_state_event_json() -> serde_json::Value {
    let cfg = load_config();
    let status = build_sanitized_status_json();
    let trusted_peers = global_peer_cache().to_sanitized_json();
    let discovery_enabled =
        cfg.policy_enum() != VibeTailscalePolicy::Off && cfg.enable_tailnet_discovery;
    let discovered_peers =
        global_discovery_state().to_json_array(global_peer_cache(), discovery_enabled);
    serde_json::json!({
        "name": "vibe_tailscale_state",
        "status": status,
        "config": cfg,
        "trusted_peers": trusted_peers,
        "discovered_peers": discovered_peers,
    })
}

pub fn push_tailscale_state_event() {
    #[cfg(feature = "flutter")]
    {
        let payload = build_tailscale_state_event_json();
        let _ = crate::flutter::push_global_event(
            crate::flutter::APP_TYPE_MAIN,
            payload.to_string(),
        );
    }
}

pub fn push_tailscale_tofu_confirm_event(req: &TofuRequest) {
    #[cfg(feature = "flutter")]
    {
        let device_name = global_discovery_state()
            .lookup_device_name_by_fingerprint(&req.pk_fingerprint)
            .unwrap_or_default();
        let payload = serde_json::json!({
            "name": "tailscale_tofu_confirm",
            "trace_id": req.trace_id,
            "peer_id": req.peer_id,
            "device_name": device_name,
            "ts_ip_masked": req.ts_ip_masked,
            "pk_fingerprint": req.pk_fingerprint,
            "host_observed_ts_path": req.host_observed_ts_path.as_str(),
        });
        let _ = crate::flutter::push_global_event(
            crate::flutter::APP_TYPE_MAIN,
            payload.to_string(),
        );
    }
    #[cfg(not(feature = "flutter"))]
    {
        let _ = req;
    }
}

pub fn push_tailscale_pk_changed_event(peer_id: &str, expected_fp: &str, observed_fp: &str) {
    #[cfg(feature = "flutter")]
    {
        let payload = serde_json::json!({
            "name": "vibe_tailscale_pk_changed",
            "peer_id": peer_id,
            "expected_fp": expected_fp,
            "observed_fp": observed_fp,
        });
        let _ = crate::flutter::push_global_event(
            crate::flutter::APP_TYPE_MAIN,
            payload.to_string(),
        );
    }
    #[cfg(not(feature = "flutter"))]
    {
        let _ = (peer_id, expected_fp, observed_fp);
    }
}

pub fn trigger_background_tailscale_probe(force: bool) -> bool {
    if !force
        && global_tailscale_cache().cached().is_some()
        && global_discovery_state().has_completed_initial_scan()
    {
        return false;
    }
    if BG_PROBE_IN_FLIGHT.swap(true, Ordering::AcqRel) {
        return false;
    }

    let run_probe = async move {
        let snap = if force {
            global_tailscale_cache().force_refresh().await
        } else {
            global_tailscale_cache().get_or_probe().await
        };
        let cfg = load_config();
        if !force
            && snap.running
            && cfg.policy_enum() != VibeTailscalePolicy::Off
            && cfg.enable_tailnet_discovery
            && !global_discovery_state().has_completed_initial_scan()
            && global_discovery_state().try_acquire_scan_debounce()
        {
            let local_id = Config::get_id();
            let _ = run_controlled_tailnet_scan(
                &snap,
                &cfg,
                global_peer_cache(),
                global_discovery_state(),
                &local_id,
            )
            .await;
        }
        push_tailscale_state_event();
    };

    if let Ok(handle) = Handle::try_current() {
        handle.spawn(async move {
            let _reset = ResetAtomicBoolOnDrop(&BG_PROBE_IN_FLIGHT);
            run_probe.await;
        });
        return true;
    }

    match std::thread::Builder::new()
        .name("vr-ts-probe".to_owned())
        .spawn(move || {
            let _reset = ResetAtomicBoolOnDrop(&BG_PROBE_IN_FLIGHT);
            if let Ok(rt) = TokioRuntimeBuilder::new_current_thread()
                .enable_all()
                .build()
            {
                rt.block_on(run_probe);
            }
        }) {
        Ok(_) => true,
        Err(_) => {
            BG_PROBE_IN_FLIGHT.store(false, Ordering::Release);
            false
        }
    }
}

pub fn trigger_background_tailscale_scan() -> bool {
    let cfg = load_config();
    if cfg.policy_enum() == VibeTailscalePolicy::Off || !cfg.enable_tailnet_discovery {
        global_discovery_state().clear();
        push_tailscale_state_event();
        return false;
    }
    if !global_discovery_state().try_acquire_scan_debounce() {
        // Push cached discovered_peers immediately so Flutter exits the scanning spinner
        // cleanly without sending UDP packets inside the 10s debounce window.
        push_tailscale_state_event();
        return false;
    }
    if BG_SCAN_IN_FLIGHT.swap(true, Ordering::AcqRel) {
        return false;
    }

    let run_scan = async move {
        let snap = global_tailscale_cache().force_refresh().await;
        let latest_cfg = load_config();
        let local_id = Config::get_id();
        let _ = run_controlled_tailnet_scan(
            &snap,
            &latest_cfg,
            global_peer_cache(),
            global_discovery_state(),
            &local_id,
        )
        .await;
        push_tailscale_state_event();
    };

    if let Ok(handle) = Handle::try_current() {
        handle.spawn(async move {
            let _reset = ResetAtomicBoolOnDrop(&BG_SCAN_IN_FLIGHT);
            run_scan.await;
        });
        return true;
    }

    match std::thread::Builder::new()
        .name("vr-ts-scan".to_owned())
        .spawn(move || {
            let _reset = ResetAtomicBoolOnDrop(&BG_SCAN_IN_FLIGHT);
            if let Ok(rt) = TokioRuntimeBuilder::new_current_thread()
                .enable_all()
                .build()
            {
                rt.block_on(run_scan);
            }
        }) {
        Ok(_) => true,
        Err(_) => {
            BG_SCAN_IN_FLIGHT.store(false, Ordering::Release);
            false
        }
    }
}

#[derive(Deserialize)]
struct TofuDecisionPayload {
    trace_id: String,
    accept: bool,
}

pub fn handle_get_common(key: &str) -> Option<String> {
    match key {
        "vibe_tailscale_status" => {
            let _ = trigger_background_tailscale_probe(false);
            Some(build_sanitized_status_json().to_string())
        }
        "vibe_tailscale_config" => Some(
            serde_json::to_string(&load_config()).unwrap_or_else(|_| "{}".to_owned()),
        ),
        "vibe_tailscale_peers" => Some(global_peer_cache().to_sanitized_json().to_string()),
        _ => None,
    }
}

pub fn handle_set_common(key: &str, value: &str) -> bool {
    match key {
        "vibe_tailscale_config" => {
            let cfg = parse_config_json(value);
            if let Err(err) = save_config(&cfg) {
                log::warn!("failed to save tailscale config: {err}");
            }
            if cfg.policy_enum() == VibeTailscalePolicy::Off || !cfg.enable_tailnet_discovery {
                global_discovery_state().clear();
            }
            #[cfg(not(target_os = "ios"))]
            super::listener::notify_listener_state_changed();
            push_tailscale_state_event();
            true
        }
        "vibe_tailscale_scan" => {
            let _ = trigger_background_tailscale_scan();
            true
        }
        "vibe_tailscale_tofu_decision" => {
            if let Ok(parsed) = serde_json::from_str::<TofuDecisionPayload>(value) {
                let _ = global_tofu_registry()
                    .resolve_decision(parsed.trace_id.trim(), parsed.accept);
            }
            true
        }
        "vibe_tailscale_forget_peer" => {
            let trimmed = value.trim();
            if trimmed == "*" {
                let _ = global_peer_cache().clear_all();
            } else if !trimmed.is_empty() {
                let _ = global_peer_cache().forget_peer(trimmed);
            }
            push_tailscale_state_event();
            true
        }
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vibe_p2p::tailscale::{
        cache::pk_fingerprint_short,
        direct::{
            dial_vrts1_and_secure_for_test, tests::run_test_host_identity_handshake,
            complete_controlled_vrts1_session, decode_hello, device_id_hash, encode_accept,
            local_vrts_caps, negotiate_tailscale_kcp_options, ts_path_to_wire, VrtsAccept,
        },
    };
    use hbb_common::sodiumoxide::crypto::sign;
    use std::sync::atomic::AtomicUsize;

    fn make_snapshot_with_peer(
        peer_id_node: &str,
        ip: IpAddr,
        online: bool,
        cur_addr: &str,
        relay: &str,
    ) -> TailscaleStatusSnapshot {
        TailscaleStatusSnapshot {
            installed: true,
            running: true,
            backend_state: "Running".to_owned(),
            detection_tier: DetectionTier::LocalApiStandalone,
            self_id: "self-node".to_owned(),
            self_dns_name: "local.example.ts.net.".to_owned(),
            self_ips: vec![IpAddr::V4(Ipv4Addr::new(100, 64, 0, 1))],
            tailnet_name: "example-tailnet".to_owned(),
            magic_dns_suffix: "example.ts.net".to_owned(),
            peers: vec![TailscalePeerInfo {
                id: peer_id_node.to_owned(),
                host_name: "remote-mac".to_owned(),
                dns_name: "remote-mac.example.ts.net.".to_owned(),
                tailscale_ips: vec![ip],
                online,
                active: !cur_addr.is_empty(),
                cur_addr: cur_addr.to_owned(),
                peer_relay: String::new(),
                relay: relay.to_owned(),
                os: "macOS".to_owned(),
            }],
            probed_at: Instant::now(),
        }
    }

    async fn spawn_one_shot_vrts_host(
        host_peer_id: &str,
        host_pk: [u8; 32],
        host_sk: sign::SecretKey,
        obs_path: TailscalePeerPath,
    ) -> (SocketAddr, tokio::task::JoinHandle<()>) {
        let listen = tokio::net::UdpSocket::bind(SocketAddr::new(
            IpAddr::V4(Ipv4Addr::LOCALHOST),
            0,
        ))
        .await
        .unwrap();
        let addr = listen.local_addr().unwrap();
        let expected_hash = device_id_hash(host_peer_id);
        let peer_id_owned = host_peer_id.to_owned();
        let handle = tokio::spawn(async move {
            let mut buf = [0u8; 512];
            let Ok((n, from)) = listen.recv_from(&mut buf).await else {
                return;
            };
            let Some(hello) = decode_hello(&buf[..n]) else {
                return;
            };
            if hello.target_device_id_hash != expected_hash && hello.target_device_id_hash != [0u8; 16] {
                return;
            }
            let sess_sock = Arc::new(
                tokio::net::UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
                    .await
                    .unwrap(),
            );
            let sess_port = sess_sock.local_addr().unwrap().port();
            let server_nonce = [0x42u8; 16];
            let server_caps = local_vrts_caps(true, false);
            let accept = encode_accept(&VrtsAccept {
                echo_client_nonce: hello.client_nonce,
                server_nonce,
                session_port: sess_port,
                host_observed_ts_path: ts_path_to_wire(obs_path),
                derp_region_code: [0u8; 4],
                server_caps,
                host_sign_pk: host_pk,
            });
            let kcp_opts = negotiate_tailscale_kcp_options(hello.client_caps, server_caps);
            if let Ok((kcp, mut stream)) = complete_controlled_vrts1_session(
                sess_sock,
                from,
                server_nonce,
                accept,
                kcp_opts,
                Duration::from_secs(2),
                Duration::from_secs(2),
            )
            .await
            {
                let _ = run_test_host_identity_handshake(&mut stream, &kcp, &peer_id_owned, &host_sk)
                    .await;
                tokio::time::sleep(Duration::from_millis(150)).await;
            }
        });
        (addr, handle)
    }

    #[test]
    fn parse_manual_tailscale_target_handles_v4_v6_magic_dns_and_rejects_others() {
        assert_eq!(
            parse_manual_tailscale_target("100.64.0.20"),
            Some(ManualTailscaleTarget::Ip {
                ip: IpAddr::V4(Ipv4Addr::new(100, 64, 0, 20)),
                port: None
            })
        );
        assert_eq!(
            parse_manual_tailscale_target("100.127.1.2:21125"),
            Some(ManualTailscaleTarget::Ip {
                ip: IpAddr::V4(Ipv4Addr::new(100, 127, 1, 2)),
                port: Some(21125)
            })
        );
        assert_eq!(
            parse_manual_tailscale_target("fd7a:115c:a1e0::10"),
            Some(ManualTailscaleTarget::Ip {
                ip: IpAddr::V6(Ipv6Addr::new(0xfd7a, 0x115c, 0xa1e0, 0, 0, 0, 0, 0x10)),
                port: None
            })
        );
        assert_eq!(
            parse_manual_tailscale_target("[fd7a:115c:a1e0::10]:21120"),
            Some(ManualTailscaleTarget::Ip {
                ip: IpAddr::V6(Ipv6Addr::new(0xfd7a, 0x115c, 0xa1e0, 0, 0, 0, 0, 0x10)),
                port: Some(21120)
            })
        );
        assert_eq!(
            parse_manual_tailscale_target("Mac-Studio.Example.TS.NET."),
            Some(ManualTailscaleTarget::MagicDns {
                host: "mac-studio.example.ts.net".to_owned(),
                port: None
            })
        );
        assert_eq!(
            parse_manual_tailscale_target("mac-studio.example.ts.net:21121"),
            Some(ManualTailscaleTarget::MagicDns {
                host: "mac-studio.example.ts.net".to_owned(),
                port: Some(21121)
            })
        );

        // Non-Tailscale IPs, regular domains, numeric IDs, and privileged ports must return None.
        assert_eq!(parse_manual_tailscale_target("192.168.1.10"), None);
        assert_eq!(parse_manual_tailscale_target("192.168.1.10:21118"), None);
        assert_eq!(parse_manual_tailscale_target("100.64.0.20:80"), None);
        assert_eq!(parse_manual_tailscale_target("123456789"), None);
        assert_eq!(parse_manual_tailscale_target("example.com:21118"), None);
        assert_eq!(parse_manual_tailscale_target("ts.net"), None);
        assert_eq!(parse_manual_tailscale_target(".ts.net"), None);
        assert_eq!(
            parse_manual_tailscale_target("https://mac.example.ts.net"),
            None
        );
    }

    #[tokio::test]
    async fn hot_hole_zero_server_fast_path_wins_and_records_zero_server() {
        let (host_pk, host_sk) = sign::gen_keypair();
        let peer_id = "800100201";
        let ts_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 1, 20));
        let (loopback_addr, host_handle) =
            spawn_one_shot_vrts_host(peer_id, host_pk.0, host_sk, TailscalePeerPath::Direct).await;

        let cache = TailscalePeerCache::new_in_memory();
        cache
            .upsert_verified(
                true,
                peer_id,
                &host_pk.0,
                &[ts_ip],
                21120,
                Some("node-hot-1"),
                "Studio",
                TrustSource::RsPkVerified,
            )
            .unwrap();
        let snap = make_snapshot_with_peer(
            "node-hot-1",
            ts_ip,
            true,
            "198.51.100.5:41641",
            "hkg",
        );
        let cfg = VibeTailscaleConfig::default();
        let tofu = super::super::direct::TofuPendingRegistry::new();
        let dial_calls = Arc::new(AtomicUsize::new(0));
        let dial_calls_c = dial_calls.clone();

        let outcome = try_regular_peer_fast_path_with(
            peer_id,
            &cfg,
            &cache,
            &snap,
            false,
            true,
            |_| async { DiscoWakeResult::unknown() },
            |_ts_target, expected_id, pinned, timeout_dur| {
                dial_calls_c.fetch_add(1, Ordering::SeqCst);
                assert_eq!(timeout_dur, HOT_HOLE_FAST_PATH_TIMEOUT);
                let cache_ref = &cache;
                let tofu_ref = &tofu;
                async move {
                    dial_vrts1_and_secure_for_test(
                        loopback_addr,
                        TailscaleAuthMode::Pinned {
                            expected_peer_id: expected_id,
                            pinned_pk: pinned,
                        },
                        true,
                        Duration::from_secs(2),
                        cache_ref,
                        tofu_ref,
                    )
                    .await
                }
            },
        )
        .await;

        assert_eq!(dial_calls.load(Ordering::SeqCst), 1);
        match outcome {
            RegularFastPathOutcome::Connected(ok) => {
                assert_eq!(ok.stream_type, "P2P/TS");
                assert!(ok.stream.is_secured());
                assert_eq!(ok.peer_sign_pk, host_pk.0);
            }
            _ => panic!("expected hot-hole Connected outcome"),
        }
        let diag_snap = diag::get_diagnostic_snapshot(peer_id);
        assert!(diag_snap.tailscale_zero_server);
        assert_eq!(diag_snap.tailscale_peer_path.as_deref(), Some("direct"));
        let _ = host_handle.await;
    }

    #[tokio::test]
    async fn hot_hole_600ms_timeout_and_physical_lan_guard_fall_back_seamlessly() {
        let (host_pk, _host_sk) = sign::gen_keypair();
        let peer_id = "800100202";
        let ts_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 1, 21));
        let cache = TailscalePeerCache::new_in_memory();
        cache
            .upsert_verified(
                true,
                peer_id,
                &host_pk.0,
                &[ts_ip],
                21120,
                Some("node-hot-2"),
                "Mac",
                TrustSource::RsPkVerified,
            )
            .unwrap();
        let snap = make_snapshot_with_peer(
            "node-hot-2",
            ts_ip,
            true,
            "198.51.100.6:41641",
            "hkg",
        );
        let cfg = VibeTailscaleConfig::default();

        // 1. Physical LAN/TB guard defers immediately with 0 dial attempts.
        let dial_calls = Arc::new(AtomicUsize::new(0));
        let dc = dial_calls.clone();
        let deferred = try_regular_peer_fast_path_with(
            peer_id,
            &cfg,
            &cache,
            &snap,
            true,
            true,
            |_| async { DiscoWakeResult::unknown() },
            |_target, _id, _pk, _dur| {
                dc.fetch_add(1, Ordering::SeqCst);
                async { Err(TailscaleDirectError::Timeout("should not run".to_owned())) }
            },
        )
        .await;
        assert!(matches!(deferred, RegularFastPathOutcome::ContinueNormal));
        assert_eq!(dial_calls.load(Ordering::SeqCst), 0);

        // 2. 600ms timeout falls back cleanly to ContinueNormal (Stage 1).
        let timed_out = try_regular_peer_fast_path_with(
            peer_id,
            &cfg,
            &cache,
            &snap,
            false,
            true,
            |_| async { DiscoWakeResult::unknown() },
            |_target, _id, _pk, dur| {
                assert_eq!(dur, HOT_HOLE_FAST_PATH_TIMEOUT);
                async { Err(TailscaleDirectError::Timeout("600ms elapsed".to_owned())) }
            },
        )
        .await;
        assert!(matches!(timed_out, RegularFastPathOutcome::ContinueNormal));
        let diag_snap = diag::get_diagnostic_snapshot(peer_id);
        assert!(diag_snap
            .attempts
            .iter()
            .any(|a| a.layer == "L0-TS" && a.status == "timeout"));

        // 3. PublicKeyChanged under `auto` records `pk_mismatch_fallback_rs` and falls through.
        let pk_changed = try_regular_peer_fast_path_with(
            peer_id,
            &cfg,
            &cache,
            &snap,
            false,
            true,
            |_| async { DiscoWakeResult::unknown() },
            |_target, id, pk, _dur| async move {
                Err(TailscaleDirectError::PublicKeyChanged {
                    peer_id: id,
                    expected_fp: pk_fingerprint_short(&pk),
                    observed_fp: "AAAA-BBBB-CCCC-DDDD".to_owned(),
                })
            },
        )
        .await;
        assert!(matches!(pk_changed, RegularFastPathOutcome::ContinueNormal));
        let diag_snap2 = diag::get_diagnostic_snapshot(peer_id);
        assert!(diag_snap2
            .attempts
            .iter()
            .any(|a| a.layer == "L0-TS" && a.reason_code == "pk_mismatch_fallback_rs"));
    }

    #[tokio::test]
    async fn strict_tailscale_fails_closed_and_refreshes_rotated_ip_by_node_id() {
        let (host_pk, _host_sk) = sign::gen_keypair();
        let peer_id = "800100203";
        let old_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 2, 10));
        let new_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 2, 99));
        let strict_cfg = VibeTailscaleConfig {
            policy: "strict_tailscale".to_owned(),
            ..Default::default()
        };

        // 1. Not running -> HardError (never falls back to VibeRemote server).
        let cache = TailscalePeerCache::new_in_memory();
        let not_running = TailscaleStatusSnapshot::not_installed();
        let out1 = try_regular_peer_fast_path_with(
            peer_id,
            &strict_cfg,
            &cache,
            &not_running,
            false,
            true,
            |_| async { DiscoWakeResult::unknown() },
            |_, _, _, _| async { Err(TailscaleDirectError::Timeout("unused".to_owned())) },
        )
        .await;
        assert!(matches!(out1, RegularFastPathOutcome::HardError(_)));

        // 2. Peer not cached -> HardError.
        let running_snap = make_snapshot_with_peer("node-s1", new_ip, true, "", "hkg");
        let out2 = try_regular_peer_fast_path_with(
            peer_id,
            &strict_cfg,
            &cache,
            &running_snap,
            false,
            true,
            |_| async { DiscoWakeResult::unknown() },
            |_, _, _, _| async { Err(TailscaleDirectError::Timeout("unused".to_owned())) },
        )
        .await;
        assert!(matches!(out2, RegularFastPathOutcome::HardError(_)));

        // 3. Peer offline -> HardError.
        cache
            .upsert_verified(
                true,
                peer_id,
                &host_pk.0,
                &[old_ip],
                21120,
                Some("node-s1"),
                "StrictMac",
                TrustSource::RsPkVerified,
            )
            .unwrap();
        let offline_snap = make_snapshot_with_peer("node-s1", new_ip, false, "", "hkg");
        let out3 = try_regular_peer_fast_path_with(
            peer_id,
            &strict_cfg,
            &cache,
            &offline_snap,
            false,
            true,
            |_| async { DiscoWakeResult::unknown() },
            |_, _, _, _| async { Err(TailscaleDirectError::Timeout("unused".to_owned())) },
        )
        .await;
        assert!(matches!(out3, RegularFastPathOutcome::HardError(_)));

        // 4. Online with rotated IP matched by ts_node_id -> dials refreshed `new_ip` first,
        // and still fails closed with HardError if dial fails!
        let dialed_ips = Arc::new(StdMutex::new(Vec::<IpAddr>::new()));
        let dialed_ips_c = dialed_ips.clone();
        let out4 = try_regular_peer_fast_path_with(
            peer_id,
            &strict_cfg,
            &cache,
            &running_snap,
            false,
            true,
            |ip| async move {
                assert_eq!(ip, new_ip);
                DiscoWakeResult {
                    path: TailscalePeerPath::Derp,
                    rtt_ms: Some(120.0),
                    derp_region: Some("hkg".to_owned()),
                    attempts: 1,
                }
            },
            |target, _, _, _| {
                dialed_ips_c.lock().unwrap().push(target.ip());
                async { Err(TailscaleDirectError::Timeout("blocked".to_owned())) }
            },
        )
        .await;
        assert!(matches!(out4, RegularFastPathOutcome::HardError(_)));
        assert_eq!(dialed_ips.lock().unwrap().first().copied(), Some(new_ip));
    }

    #[test]
    fn zero_frb_handlers_and_diag_snapshot_never_leak_raw_ips_or_secrets() {
        let peer_id = "800999111";
        diag::reset_peer_diag(peer_id);
        diag::update_tailscale_state(peer_id, Some("derp"), Some("HKG!@#"), true);
        let snap = diag::get_diagnostic_snapshot(peer_id);
        assert_eq!(snap.tailscale_peer_path.as_deref(), Some("derp"));
        assert_eq!(snap.tailscale_derp_region.as_deref(), Some("hkg"));
        assert!(snap.tailscale_zero_server);
        assert!(!snap.tailscale_policy.is_empty());

        let json_str = serde_json::to_string(&snap).unwrap();
        assert!(!json_str.contains("sameuserproof"));
        assert!(!json_str.contains("100.64.1."));

        // `handle_get_common` returns valid JSON for all 3 Tailscale keys.
        let cfg_str = handle_get_common("vibe_tailscale_config").unwrap();
        assert!(serde_json::from_str::<VibeTailscaleConfig>(&cfg_str).is_ok());
        let peers_str = handle_get_common("vibe_tailscale_peers").unwrap();
        let peers_val: serde_json::Value = serde_json::from_str(&peers_str).unwrap();
        assert!(peers_val.get("peers").is_some());

        // `vibe_tailscale_tofu_decision` resolves pending registry decision cleanly.
        let (rx, _guard) = global_tofu_registry()
            .register_pending("vrts-test-trace-t3".to_owned())
            .unwrap();
        assert!(handle_set_common(
            "vibe_tailscale_tofu_decision",
            r#"{"trace_id":"vrts-test-trace-t3","accept":true}"#,
        ));
        assert_eq!(rx.blocking_recv(), Ok(true));

        // Unknown keys return None / false cleanly.
        assert_eq!(handle_get_common("unrelated-key"), None);
        assert!(!handle_set_common("unrelated-key", "val"));
    }

    #[test]
    fn recent_physical_lan_guard_records_and_clears_hits() {
        let peer_id = "800777123";
        record_transport_hit(peer_id, "P2P/LAN");
        assert!(should_defer_to_physical_lan_with_tb(peer_id, false));
        record_transport_hit(peer_id, "P2P/TS");
        assert!(!should_defer_to_physical_lan_with_tb(peer_id, false));
        assert!(should_defer_to_physical_lan_with_tb(peer_id, true));
    }

    #[test]
    fn channel2_platform_additions_learning_enforces_security_and_rotation_rules() {
        let cache = TailscalePeerCache::new_in_memory();
        let ts_ip = IpAddr::V4(Ipv4Addr::new(100, 64, 5, 10));
        let snap = make_snapshot_with_peer("node-ch2", ts_ip, true, "198.51.100.8:41641", "hkg");
        let additions = r#"{"tailscale_ips":["100.64.5.10","192.168.1.99"],"tailscale_port":21124}"#;
        let pk1 = [0x11u8; 32];
        let pk2 = [0x22u8; 32];

        // Unsecured session MUST NOT learn.
        learn_peer_from_platform_additions_into(
            &cache,
            Some(&snap),
            "800555001",
            false,
            Some(pk1),
            true,
            additions,
            "HostMac",
        );
        assert!(cache.get("800555001").is_none());

        // Secured rs_pk session learns filtered Tailscale IP, port, ts_node_id, device_name.
        learn_peer_from_platform_additions_into(
            &cache,
            Some(&snap),
            "800555001",
            true,
            Some(pk1),
            true,
            additions,
            "HostMac",
        );
        let entry = cache.get("800555001").expect("learned entry");
        assert_eq!(entry.parsed_tailscale_ips(), vec![ts_ip]);
        assert_eq!(entry.listen_port, 21124);
        assert_eq!(entry.ts_node_id.as_deref(), Some("node-ch2"));
        assert_eq!(entry.trust_source, TrustSource::RsPkVerified);

        // Non-rs_pk session with changed key MUST NOT silently overwrite pinned pk1!
        learn_peer_from_platform_additions_into(
            &cache,
            Some(&snap),
            "800555001",
            true,
            Some(pk2),
            false,
            additions,
            "SpoofMac",
        );
        assert_eq!(cache.get_pinned_pk("800555001"), Some(pk1));

        // Authoritative rs_pk session rotates key cleanly.
        learn_peer_from_platform_additions_into(
            &cache,
            Some(&snap),
            "800555001",
            true,
            Some(pk2),
            true,
            additions,
            "ReinstalledMac",
        );
        assert_eq!(cache.get_pinned_pk("800555001"), Some(pk2));

        // Manual Tailscale IP peer_id refreshes the existing real peer_id entry instead of
        // creating a bogus IP-keyed entry in TailscalePeerCache.
        learn_peer_from_platform_additions_into(
            &cache,
            Some(&snap),
            "100.64.5.10",
            true,
            Some(pk2),
            false,
            additions,
            "RenamedMac",
        );
        assert!(cache.get("100.64.5.10").is_none());
        assert_eq!(
            cache.get("800555001").unwrap().device_name,
            "RenamedMac"
        );
        assert_eq!(cache.clear_all(), 1);
        assert!(cache.get("800555001").is_none());
    }

    #[tokio::test]
    async fn manual_tailscale_vrts1_pinned_pk_changed_fails_closed_and_status_sanitized() {
        let (host_pk, host_sk) = sign::gen_keypair();
        let wrong_pinned_pk = [0x77u8; 32];
        let peer_id = "800555999";
        let (loopback_addr, host_handle) =
            spawn_one_shot_vrts_host(peer_id, host_pk.0, host_sk, TailscalePeerPath::Direct).await;

        let cache = TailscalePeerCache::new_in_memory();
        let tofu = super::super::direct::TofuPendingRegistry::new();
        let err = dial_vrts1_and_secure_for_test(
            loopback_addr,
            TailscaleAuthMode::Pinned {
                expected_peer_id: peer_id.to_owned(),
                pinned_pk: wrong_pinned_pk,
            },
            true,
            Duration::from_secs(2),
            &cache,
            &tofu,
        )
        .await
        .err()
        .expect("changed pinned PK must fail closed");
        assert!(matches!(err, TailscaleDirectError::PublicKeyChanged { .. }));
        host_handle.abort();

        // Status JSON exposes required spec §4.5 fields with zero sensitive leaks.
        let status_str = handle_get_common("vibe_tailscale_status").unwrap();
        let status_val: serde_json::Value = serde_json::from_str(&status_str).unwrap();
        for field in [
            "installed",
            "running",
            "backend_state",
            "detection_tier",
            "self_tailscale_ip_masked",
            "tailnet_name_masked",
            "online_peers_count",
            "direct_peers_count",
            "listening_port",
            "policy",
        ] {
            assert!(
                status_val.get(field).is_some(),
                "missing field {field} in vibe_tailscale_status"
            );
        }
        assert!(!status_str.contains("sameuserproof"));
    }

    #[test]
    fn wss_force_relay_does_not_block_stage1_tailscale_fast_path_when_policy_relay_false() {
        // Under WSS (`use_ws() == true`), `interface.is_force_relay()` is true while
        // `interface.is_policy_relay()` is false: Stage 1 zero-server fast path & cold-hole
        // wake MUST remain active under `auto` / `direct_only`.
        assert!(!should_skip_regular_fast_path_for_relay(
            VibeTailscalePolicy::Auto,
            false
        ));
        assert!(!should_skip_regular_fast_path_for_relay(
            VibeTailscalePolicy::DirectOnly,
            false
        ));
        // Explicit policy relay (`force-always-relay`, `--relay`, proxy, `temp_force_relay`)
        // skips `auto` / `direct_only`, while `strict_tailscale` stays strictly on Tailscale.
        assert!(should_skip_regular_fast_path_for_relay(
            VibeTailscalePolicy::Auto,
            true
        ));
        assert!(should_skip_regular_fast_path_for_relay(
            VibeTailscalePolicy::DirectOnly,
            true
        ));
        assert!(!should_skip_regular_fast_path_for_relay(
            VibeTailscalePolicy::StrictTailscale,
            true
        ));
    }
}

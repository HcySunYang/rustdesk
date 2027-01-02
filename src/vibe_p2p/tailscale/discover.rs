use hbb_common::{
    log,
    rand::{self, RngCore},
    tokio::{net::UdpSocket, time},
};
use lazy_static::lazy_static;
use sha2::{Digest, Sha256};
use std::{
    collections::{HashMap, HashSet},
    net::{IpAddr, SocketAddr},
    sync::Mutex as StdMutex,
    time::{Duration, Instant},
};

use super::{
    cache::TailscalePeerCache,
    config::{VibeTailscaleConfig, VibeTailscalePolicy, DEFAULT_TAILSCALE_LISTEN_PORT},
    direct::{
        device_id_hash, VRTS_KIND_DISCOVER_REQ, VRTS_KIND_DISCOVER_RSP, VRTS_MAGIC, VRTS_VERSION,
    },
    probe::{
        classify_peer_info, collect_local_tailscale_utun_ips, is_tailscale_ip, is_tailscale_ipv4,
        is_tailscale_ipv6, mask_tailscale_ip, TailscalePeerInfo, TailscalePeerPath,
        TailscaleStatusSnapshot,
    },
};
use crate::vibe_p2p::punch::ct_eq;

/// Hard upper bound on online Tailnet peers probed in a single scan (`spec.md §4.3(4)`).
pub const MAX_DISCOVER_TARGETS: usize = 64;
/// Global scan debounce interval (`spec.md §4.5`, `outline.md T5`).
pub const SCAN_DEBOUNCE_INTERVAL: Duration = Duration::from_secs(10);
/// Per-peer probe cooldown (`spec.md §4.3(4)`, `outline.md T5`): at most 1 packet per peer / 30s.
pub const PEER_DISCOVER_COOLDOWN: Duration = Duration::from_secs(30);
/// Receive window for concurrent single-packet discovery replies.
pub const DISCOVER_RECV_WINDOW: Duration = Duration::from_millis(900);
/// Maximum lifetime for cached discovered entries when preserved across cooldown windows.
pub const DISCOVER_CACHE_TTL: Duration = Duration::from_secs(300);
pub const MAX_COOLDOWN_TRACKED_IPS: usize = 256;

/// Fixed request size (`256 B`) is strictly larger than the maximum possible response (`171 B`),
/// mathematically guaranteeing amplification factor < 1.0.
pub const VRTS_DISCOVER_REQ_LEN: usize = 256;
pub const VRTS_DISCOVER_REQ_MAX_LEN: usize = 512;
pub const VRTS_DISCOVER_RSP_HEADER_LEN: usize = 51;
pub const MAX_DISCOVER_MASKED_ID_LEN: usize = 24;
pub const MAX_DISCOVER_DEVICE_NAME_LEN: usize = 64;
pub const MAX_DISCOVER_VERSION_LEN: usize = 32;
pub const VRTS_DISCOVER_RSP_MAX_LEN: usize = VRTS_DISCOVER_RSP_HEADER_LEN
    + MAX_DISCOVER_MASKED_ID_LEN
    + MAX_DISCOVER_DEVICE_NAME_LEN
    + MAX_DISCOVER_VERSION_LEN;

const DISCOVER_FLAG_ACCEPTING_INCOMING: u8 = 1 << 0;
#[allow(dead_code)]
pub const OS_CODE_UNKNOWN: u8 = 0;
pub const OS_CODE_MACOS: u8 = 1;
pub const OS_CODE_IOS: u8 = 2;
pub const OS_CODE_ANDROID: u8 = 3;

lazy_static! {
    static ref GLOBAL_DISCOVERY_STATE: TailscaleDiscoveryState = TailscaleDiscoveryState::new();
}

pub fn global_discovery_state() -> &'static TailscaleDiscoveryState {
    &GLOBAL_DISCOVERY_STATE
}

pub fn local_os_code() -> u8 {
    #[cfg(target_os = "macos")]
    {
        OS_CODE_MACOS
    }
    #[cfg(target_os = "ios")]
    {
        OS_CODE_IOS
    }
    #[cfg(target_os = "android")]
    {
        OS_CODE_ANDROID
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios", target_os = "android")))]
    {
        OS_CODE_UNKNOWN
    }
}

pub fn os_code_to_str(code: u8) -> &'static str {
    match code {
        OS_CODE_MACOS => "macos",
        OS_CODE_IOS => "ios",
        OS_CODE_ANDROID => "android",
        _ => "unknown",
    }
}

pub fn mask_device_id(peer_id: &str) -> String {
    let chars: Vec<char> = peer_id
        .trim()
        .chars()
        .filter(|c| !c.is_control())
        .collect();
    if chars.len() >= 6 {
        let head: String = chars[..3].iter().collect();
        let tail: String = chars[chars.len() - 3..].iter().collect();
        format!("{head}***{tail}")
    } else if chars.len() >= 3 {
        let head = chars[0];
        let tail = chars[chars.len() - 1];
        format!("{head}***{tail}")
    } else {
        "***".to_owned()
    }
}

pub fn pk_fingerprint_8b(pk: &[u8; 32]) -> [u8; 8] {
    let digest = Sha256::digest(pk);
    let mut out = [0u8; 8];
    out.copy_from_slice(&digest[..8]);
    out
}

pub fn format_pk_fingerprint_8b(fp: &[u8; 8]) -> String {
    format!(
        "{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}",
        fp[0], fp[1], fp[2], fp[3], fp[4], fp[5], fp[6], fp[7]
    )
}

fn truncate_utf8_sanitized(raw: &str, max_bytes: usize) -> String {
    let mut out = String::new();
    for ch in raw.trim().chars() {
        if ch.is_control() {
            continue;
        }
        if out.len() + ch.len_utf8() > max_bytes {
            break;
        }
        out.push(ch);
    }
    out
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VrtsDiscoverReq {
    pub nonce: [u8; 16],
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VrtsDiscoverRsp {
    pub echo_nonce: [u8; 16],
    pub device_id_hash: [u8; 16],
    pub pk_fingerprint_8b: [u8; 8],
    pub accepting_incoming: bool,
    pub os_code: u8,
    pub device_id_masked: String,
    pub device_name: String,
    pub vibe_version: String,
}

pub fn encode_discover_req(req: &VrtsDiscoverReq) -> [u8; VRTS_DISCOVER_REQ_LEN] {
    let mut out = [0u8; VRTS_DISCOVER_REQ_LEN];
    out[0..4].copy_from_slice(&VRTS_MAGIC);
    out[4] = VRTS_VERSION;
    out[5] = VRTS_KIND_DISCOVER_REQ;
    out[6..22].copy_from_slice(&req.nonce);
    out
}

pub fn decode_discover_req(buf: &[u8]) -> Option<VrtsDiscoverReq> {
    if buf.len() < VRTS_DISCOVER_REQ_LEN || buf.len() > VRTS_DISCOVER_REQ_MAX_LEN {
        return None;
    }
    if buf[0..4] != VRTS_MAGIC || buf[4] != VRTS_VERSION || buf[5] != VRTS_KIND_DISCOVER_REQ {
        return None;
    }
    let mut nonce = [0u8; 16];
    nonce.copy_from_slice(&buf[6..22]);
    Some(VrtsDiscoverReq { nonce })
}

pub fn encode_discover_rsp(rsp: &VrtsDiscoverRsp) -> Vec<u8> {
    let masked = truncate_utf8_sanitized(&rsp.device_id_masked, MAX_DISCOVER_MASKED_ID_LEN);
    let name = truncate_utf8_sanitized(&rsp.device_name, MAX_DISCOVER_DEVICE_NAME_LEN);
    let ver = truncate_utf8_sanitized(&rsp.vibe_version, MAX_DISCOVER_VERSION_LEN);

    let total = VRTS_DISCOVER_RSP_HEADER_LEN + masked.len() + name.len() + ver.len();
    let mut out = Vec::with_capacity(total);
    out.extend_from_slice(&VRTS_MAGIC);
    out.push(VRTS_VERSION);
    out.push(VRTS_KIND_DISCOVER_RSP);
    out.extend_from_slice(&rsp.echo_nonce);
    out.extend_from_slice(&rsp.device_id_hash);
    out.extend_from_slice(&rsp.pk_fingerprint_8b);
    let flags = if rsp.accepting_incoming {
        DISCOVER_FLAG_ACCEPTING_INCOMING
    } else {
        0
    };
    out.push(flags);
    out.push(rsp.os_code);
    out.push(masked.len() as u8);
    out.push(name.len() as u8);
    out.push(ver.len() as u8);
    out.extend_from_slice(masked.as_bytes());
    out.extend_from_slice(name.as_bytes());
    out.extend_from_slice(ver.as_bytes());
    debug_assert!(out.len() <= VRTS_DISCOVER_RSP_MAX_LEN);
    debug_assert!(out.len() < VRTS_DISCOVER_REQ_LEN);
    out
}

pub fn decode_discover_rsp(buf: &[u8]) -> Option<VrtsDiscoverRsp> {
    if buf.len() < VRTS_DISCOVER_RSP_HEADER_LEN || buf.len() > VRTS_DISCOVER_RSP_MAX_LEN {
        return None;
    }
    if buf[0..4] != VRTS_MAGIC || buf[4] != VRTS_VERSION || buf[5] != VRTS_KIND_DISCOVER_RSP {
        return None;
    }
    let mut echo_nonce = [0u8; 16];
    let mut id_hash = [0u8; 16];
    let mut fp_8b = [0u8; 8];
    echo_nonce.copy_from_slice(&buf[6..22]);
    id_hash.copy_from_slice(&buf[22..38]);
    fp_8b.copy_from_slice(&buf[38..46]);
    let flags = buf[46];
    let os_code = buf[47];
    let masked_len = buf[48] as usize;
    let name_len = buf[49] as usize;
    let ver_len = buf[50] as usize;

    if masked_len > MAX_DISCOVER_MASKED_ID_LEN
        || name_len > MAX_DISCOVER_DEVICE_NAME_LEN
        || ver_len > MAX_DISCOVER_VERSION_LEN
    {
        return None;
    }
    let expected_len = VRTS_DISCOVER_RSP_HEADER_LEN
        .checked_add(masked_len)?
        .checked_add(name_len)?
        .checked_add(ver_len)?;
    if buf.len() != expected_len {
        return None;
    }

    let mut pos = VRTS_DISCOVER_RSP_HEADER_LEN;
    let masked_raw = std::str::from_utf8(&buf[pos..pos + masked_len]).ok()?;
    pos += masked_len;
    let name_raw = std::str::from_utf8(&buf[pos..pos + name_len]).ok()?;
    pos += name_len;
    let ver_raw = std::str::from_utf8(&buf[pos..pos + ver_len]).ok()?;

    Some(VrtsDiscoverRsp {
        echo_nonce,
        device_id_hash: id_hash,
        pk_fingerprint_8b: fp_8b,
        accepting_incoming: (flags & DISCOVER_FLAG_ACCEPTING_INCOMING) != 0,
        os_code,
        device_id_masked: truncate_utf8_sanitized(masked_raw, MAX_DISCOVER_MASKED_ID_LEN),
        device_name: truncate_utf8_sanitized(name_raw, MAX_DISCOVER_DEVICE_NAME_LEN),
        vibe_version: truncate_utf8_sanitized(ver_raw, MAX_DISCOVER_VERSION_LEN),
    })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiscoverTarget {
    pub ip: IpAddr,
    pub port: u16,
    pub peer_info: TailscalePeerInfo,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiscoveredTailnetPeer {
    pub device_id_hash: [u8; 16],
    pub device_id_masked: String,
    pub device_name: String,
    pub vibe_version: String,
    pub tailscale_ip: IpAddr,
    pub listen_port: u16,
    pub pk_fingerprint: String,
    pub os: String,
    pub accepting_incoming: bool,
    pub path: TailscalePeerPath,
}

fn path_sort_rank(path: TailscalePeerPath) -> u8 {
    match path {
        TailscalePeerPath::Direct => 0,
        TailscalePeerPath::PeerRelay => 1,
        TailscalePeerPath::Derp => 2,
        TailscalePeerPath::Unknown => 3,
        TailscalePeerPath::Offline => 4,
    }
}

/// Selects at most `max_targets` (`<= 64`) online non-self Tailnet peers to probe, prioritizing
/// macOS nodes and already-Direct paths so large Tailnets never starve user Macs.
pub fn select_discover_targets(
    snap: &TailscaleStatusSnapshot,
    cfg: &VibeTailscaleConfig,
    peer_cache: &TailscalePeerCache,
    max_targets: usize,
) -> Vec<DiscoverTarget> {
    if !snap.installed
        || !snap.running
        || cfg.policy_enum() == VibeTailscalePolicy::Off
        || !cfg.enable_tailnet_discovery
        || max_targets == 0
    {
        return Vec::new();
    }

    let cap = max_targets.min(MAX_DISCOVER_TARGETS);
    let self_ips: HashSet<IpAddr> = snap.self_ips.iter().copied().collect();
    let mut seen_ips: HashSet<IpAddr> = HashSet::new();
    let mut targets = Vec::new();

    for peer in &snap.peers {
        if !peer.online {
            continue;
        }
        if !snap.self_id.is_empty() && peer.id == snap.self_id {
            continue;
        }
        if peer.tailscale_ips.iter().any(|ip| self_ips.contains(ip)) {
            continue;
        }

        let chosen_ip = peer
            .tailscale_ips
            .iter()
            .copied()
            .find(|ip| matches!(ip, IpAddr::V4(v4) if is_tailscale_ipv4(*v4)))
            .or_else(|| {
                if cfg.prefer_ipv6_fallback {
                    peer.tailscale_ips
                        .iter()
                        .copied()
                        .find(|ip| matches!(ip, IpAddr::V6(v6) if is_tailscale_ipv6(*v6)))
                } else {
                    None
                }
            });

        let Some(ip) = chosen_ip else {
            continue;
        };
        if !seen_ips.insert(ip) {
            continue;
        }

        let port = peer_cache
            .find_by_tailscale_ip(ip)
            .map(|e| e.listen_port)
            .filter(|&p| p >= 1024)
            .unwrap_or_else(|| {
                if cfg.listen_port >= 1024 {
                    cfg.listen_port
                } else {
                    DEFAULT_TAILSCALE_LISTEN_PORT
                }
            });

        targets.push(DiscoverTarget {
            ip,
            port,
            peer_info: peer.clone(),
        });
    }

    targets.sort_by(|a, b| {
        let a_mac = u8::from(!a.peer_info.os.eq_ignore_ascii_case("macos"));
        let b_mac = u8::from(!b.peer_info.os.eq_ignore_ascii_case("macos"));
        let a_path = path_sort_rank(classify_peer_info(&a.peer_info));
        let b_path = path_sort_rank(classify_peer_info(&b.peer_info));
        (a_mac, a_path, a.ip).cmp(&(b_mac, b_path, b.ip))
    });
    targets.truncate(cap);
    targets
}

#[derive(Debug, Clone)]
struct CachedDiscoveredEntry {
    peer: DiscoveredTailnetPeer,
    discovered_at: Instant,
}

#[derive(Default)]
struct DiscoveryInner {
    last_scan_at: Option<Instant>,
    has_completed_initial_scan: bool,
    peer_cooldowns: HashMap<IpAddr, Instant>,
    discovered: HashMap<IpAddr, CachedDiscoveredEntry>,
}

pub struct TailscaleDiscoveryState {
    inner: StdMutex<DiscoveryInner>,
}

impl Default for TailscaleDiscoveryState {
    fn default() -> Self {
        Self::new()
    }
}

impl TailscaleDiscoveryState {
    pub fn new() -> Self {
        Self {
            inner: StdMutex::new(DiscoveryInner::default()),
        }
    }

    pub fn has_completed_initial_scan(&self) -> bool {
        self.inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .has_completed_initial_scan
    }

    pub fn mark_initial_scan_completed(&self) {
        self.inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .has_completed_initial_scan = true;
    }

    /// Global 10s scan debounce gate. Returns `true` if a new scan may run now.
    pub fn try_acquire_scan_debounce_at(&self, now: Instant) -> bool {
        let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(prev) = inner.last_scan_at {
            if now.saturating_duration_since(prev) < SCAN_DEBOUNCE_INTERVAL {
                return false;
            }
        }
        inner.last_scan_at = Some(now);
        true
    }

    pub fn try_acquire_scan_debounce(&self) -> bool {
        self.try_acquire_scan_debounce_at(Instant::now())
    }

    /// Filters targets against the 30s per-peer cooldown, stamping eligible targets so each
    /// Tailnet peer receives at most 1 discovery UDP packet per 30 seconds.
    pub fn reserve_due_targets_at(
        &self,
        targets: Vec<DiscoverTarget>,
        now: Instant,
    ) -> Vec<DiscoverTarget> {
        let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let mut due = Vec::new();
        for target in targets {
            if let Some(&last_probed) = inner.peer_cooldowns.get(&target.ip) {
                if now.saturating_duration_since(last_probed) < PEER_DISCOVER_COOLDOWN {
                    continue;
                }
            }
            if !inner.peer_cooldowns.contains_key(&target.ip)
                && inner.peer_cooldowns.len() >= MAX_COOLDOWN_TRACKED_IPS
            {
                inner.peer_cooldowns.retain(|_, ts| {
                    now.saturating_duration_since(*ts) < PEER_DISCOVER_COOLDOWN
                });
            }
            if !inner.peer_cooldowns.contains_key(&target.ip)
                && inner.peer_cooldowns.len() >= MAX_COOLDOWN_TRACKED_IPS
            {
                if let Some(oldest_ip) = inner
                    .peer_cooldowns
                    .iter()
                    .min_by_key(|(_, ts)| *ts)
                    .map(|(ip, _)| *ip)
                {
                    inner.peer_cooldowns.remove(&oldest_ip);
                }
            }
            inner.peer_cooldowns.insert(target.ip, now);
            due.push(target);
        }
        due
    }

    pub fn apply_scan_results_at(
        &self,
        snap: &TailscaleStatusSnapshot,
        probed_ips: &HashSet<IpAddr>,
        fresh_results: Vec<DiscoveredTailnetPeer>,
        now: Instant,
    ) {
        let online_paths: HashMap<IpAddr, TailscalePeerPath> = snap
            .peers
            .iter()
            .filter(|p| p.online)
            .flat_map(|p| {
                let path = classify_peer_info(p);
                p.tailscale_ips.iter().copied().map(move |ip| (ip, path))
            })
            .collect();

        let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        inner.has_completed_initial_scan = true;

        // Drop offline, expired, or freshly probed non-responding entries; refresh path on kept.
        inner.discovered.retain(|ip, entry| {
            if probed_ips.contains(ip) {
                return false;
            }
            if now.saturating_duration_since(entry.discovered_at) > DISCOVER_CACHE_TTL {
                return false;
            }
            if let Some(&latest_path) = online_paths.get(ip) {
                entry.peer.path = latest_path;
                true
            } else {
                false
            }
        });

        for peer in fresh_results {
            if inner.discovered.len() >= MAX_DISCOVER_TARGETS
                && !inner.discovered.contains_key(&peer.tailscale_ip)
            {
                break;
            }
            inner.discovered.insert(
                peer.tailscale_ip,
                CachedDiscoveredEntry {
                    peer,
                    discovered_at: now,
                },
            );
        }
    }

    pub fn snapshot_peers_at(&self, now: Instant) -> Vec<DiscoveredTailnetPeer> {
        let inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let mut peers: Vec<DiscoveredTailnetPeer> = inner
            .discovered
            .values()
            .filter(|e| now.saturating_duration_since(e.discovered_at) <= DISCOVER_CACHE_TTL)
            .map(|e| e.peer.clone())
            .collect();
        peers.sort_by(|a, b| {
            (
                path_sort_rank(a.path),
                a.device_name.to_ascii_lowercase(),
                a.tailscale_ip,
            )
                .cmp(&(
                    path_sort_rank(b.path),
                    b.device_name.to_ascii_lowercase(),
                    b.tailscale_ip,
                ))
        });
        peers
    }

    pub fn snapshot_peers(&self) -> Vec<DiscoveredTailnetPeer> {
        self.snapshot_peers_at(Instant::now())
    }

    #[allow(dead_code)]
    pub fn lookup_device_name_by_fingerprint(&self, pk_fingerprint: &str) -> Option<String> {
        let trimmed = pk_fingerprint.trim();
        if trimmed.is_empty() {
            return None;
        }
        let inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        inner
            .discovered
            .values()
            .find(|e| e.peer.pk_fingerprint.eq_ignore_ascii_case(trimmed))
            .map(|e| e.peer.device_name.clone())
            .filter(|s| !s.is_empty())
    }

    pub fn clear(&self) {
        let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        inner.discovered.clear();
    }

    /// Serializes discovered peers for the in-process `vibe_tailscale_state` UI event.
    /// Matches against local `TailscalePeerCache` (by `device_id_hash` or `tailscale_ip`) so
    /// already-known peers include their local `peer_id` for clean workbench deduplication, while
    /// never exposing any passwords, tokens, emails, or raw key material.
    pub fn to_json_array(
        &self,
        peer_cache: &TailscalePeerCache,
        discovery_enabled: bool,
    ) -> Vec<serde_json::Value> {
        if !discovery_enabled {
            return Vec::new();
        }
        let cached_entries = peer_cache.list_entries();
        self.snapshot_peers()
            .into_iter()
            .map(|peer| {
                let matched_peer_id = cached_entries
                    .iter()
                    .find(|entry| {
                        ct_eq(&device_id_hash(&entry.peer_id), &peer.device_id_hash)
                            || entry.parsed_tailscale_ips().contains(&peer.tailscale_ip)
                    })
                    .map(|entry| entry.peer_id.clone())
                    .unwrap_or_default();

                serde_json::json!({
                    "peer_id": matched_peer_id,
                    "device_id_masked": peer.device_id_masked,
                    "device_name": peer.device_name,
                    "vibe_version": peer.vibe_version,
                    "tailscale_ip": peer.tailscale_ip.to_string(),
                    "tailscale_ip_masked": mask_tailscale_ip(peer.tailscale_ip),
                    "listen_port": peer.listen_port,
                    "pk_fingerprint": peer.pk_fingerprint,
                    "os": peer.os,
                    "accepting_incoming": peer.accepting_incoming,
                    "path": peer.path.as_str(),
                })
            })
            .collect()
    }
}

/// Sends at most 1 `VRTS1_DISCOVER_REQ` packet per target over `socket`, waits up to
/// `recv_window`, validates per-target nonce echo & non-self `device_id_hash`, and returns all
/// valid `DiscoveredTailnetPeer` replies.
pub async fn probe_targets_on_socket(
    socket: &UdpSocket,
    targets: &[DiscoverTarget],
    local_id_hash: Option<[u8; 16]>,
    recv_window: Duration,
) -> Vec<DiscoveredTailnetPeer> {
    if targets.is_empty() {
        return Vec::new();
    }

    let mut pending: HashMap<IpAddr, ([u8; 16], &DiscoverTarget)> =
        HashMap::with_capacity(targets.len());

    for target in targets {
        let mut nonce = [0u8; 16];
        rand::thread_rng().fill_bytes(&mut nonce);
        let req_bytes = encode_discover_req(&VrtsDiscoverReq { nonce });
        let dest = SocketAddr::new(target.ip, target.port);
        if socket.send_to(&req_bytes, dest).await.is_ok() {
            pending.insert(target.ip, (nonce, target));
        } else {
            log::trace!(
                "VRTS1_DISCOVER send_to {} skipped",
                mask_tailscale_ip(target.ip)
            );
        }
    }

    if pending.is_empty() {
        return Vec::new();
    }

    let mut found = Vec::with_capacity(pending.len());
    let mut buf = [0u8; 512];
    let deadline = time::Instant::now() + recv_window;

    while !pending.is_empty() {
        let remaining = deadline.saturating_duration_since(time::Instant::now());
        if remaining.is_zero() {
            break;
        }
        let recv_res = time::timeout(remaining, socket.recv_from(&mut buf)).await;
        let Ok(Ok((n, from))) = recv_res else {
            break;
        };

        let Some(&(expected_nonce, target)) = pending.get(&from.ip()) else {
            continue;
        };
        let Some(rsp) = decode_discover_rsp(&buf[..n]) else {
            continue;
        };
        if !ct_eq(&rsp.echo_nonce, &expected_nonce) {
            continue;
        }
        if let Some(self_hash) = local_id_hash {
            if ct_eq(&rsp.device_id_hash, &self_hash) {
                pending.remove(&from.ip());
                continue;
            }
        }

        pending.remove(&from.ip());
        let fallback_name = truncate_utf8_sanitized(
            &target.peer_info.host_name,
            MAX_DISCOVER_DEVICE_NAME_LEN,
        );
        let device_name = if rsp.device_name.is_empty() {
            fallback_name
        } else {
            rsp.device_name
        };

        found.push(DiscoveredTailnetPeer {
            device_id_hash: rsp.device_id_hash,
            device_id_masked: rsp.device_id_masked,
            device_name,
            vibe_version: rsp.vibe_version,
            tailscale_ip: target.ip,
            listen_port: target.port,
            pk_fingerprint: format_pk_fingerprint_8b(&rsp.pk_fingerprint_8b),
            os: os_code_to_str(rsp.os_code).to_owned(),
            accepting_incoming: rsp.accepting_incoming,
            path: classify_peer_info(&target.peer_info),
        });
    }

    found
}

/// Runs a controlled single-packet-per-node `VRTS1_DISCOVER` scan strictly bound to local
/// Tailscale `utun` IPs (`<= 64` online targets, `30s` per-peer cooldown, zero non-Tailscale
/// traffic).
pub async fn run_controlled_tailnet_scan(
    snap: &TailscaleStatusSnapshot,
    cfg: &VibeTailscaleConfig,
    peer_cache: &TailscalePeerCache,
    state: &TailscaleDiscoveryState,
    local_peer_id: &str,
) -> Vec<DiscoveredTailnetPeer> {
    if !snap.installed
        || !snap.running
        || cfg.policy_enum() == VibeTailscalePolicy::Off
        || !cfg.enable_tailnet_discovery
    {
        state.clear();
        state.mark_initial_scan_completed();
        return Vec::new();
    }

    let now = Instant::now();
    let targets = select_discover_targets(snap, cfg, peer_cache, MAX_DISCOVER_TARGETS);
    let due = state.reserve_due_targets_at(targets, now);
    if due.is_empty() {
        let empty = HashSet::new();
        state.apply_scan_results_at(snap, &empty, Vec::new(), now);
        return state.snapshot_peers();
    }

    let local_ips = hbb_common::tokio::task::spawn_blocking(collect_local_tailscale_utun_ips)
        .await
        .unwrap_or_default();
    let local_v4 = local_ips
        .iter()
        .copied()
        .find(|ip| ip.is_ipv4() && is_tailscale_ip(*ip));
    let local_v6 = local_ips
        .iter()
        .copied()
        .find(|ip| ip.is_ipv6() && is_tailscale_ip(*ip));

    let v4_targets: Vec<DiscoverTarget> = due.iter().filter(|t| t.ip.is_ipv4()).cloned().collect();
    let v6_targets: Vec<DiscoverTarget> = due.iter().filter(|t| t.ip.is_ipv6()).cloned().collect();

    let local_id_hash = (!local_peer_id.trim().is_empty()).then(|| device_id_hash(local_peer_id));

    let mut probed_ips: HashSet<IpAddr> = HashSet::new();
    let mut fresh_results = Vec::new();

    let v4_fut = async {
        if v4_targets.is_empty() {
            return (Vec::new(), Vec::new());
        }
        let Some(bind_ip) = local_v4 else {
            return (Vec::new(), Vec::new());
        };
        match UdpSocket::bind(SocketAddr::new(bind_ip, 0)).await {
            Ok(sock) => {
                let probed: Vec<IpAddr> = v4_targets.iter().map(|t| t.ip).collect();
                let res =
                    probe_targets_on_socket(&sock, &v4_targets, local_id_hash, DISCOVER_RECV_WINDOW)
                        .await;
                (probed, res)
            }
            Err(err) => {
                log::trace!("VRTS1_DISCOVER IPv4 utun bind skipped: {err}");
                (Vec::new(), Vec::new())
            }
        }
    };

    let v6_fut = async {
        if v6_targets.is_empty() {
            return (Vec::new(), Vec::new());
        }
        let Some(bind_ip) = local_v6 else {
            return (Vec::new(), Vec::new());
        };
        match UdpSocket::bind(SocketAddr::new(bind_ip, 0)).await {
            Ok(sock) => {
                let probed: Vec<IpAddr> = v6_targets.iter().map(|t| t.ip).collect();
                let res =
                    probe_targets_on_socket(&sock, &v6_targets, local_id_hash, DISCOVER_RECV_WINDOW)
                        .await;
                (probed, res)
            }
            Err(err) => {
                log::trace!("VRTS1_DISCOVER IPv6 utun bind skipped: {err}");
                (Vec::new(), Vec::new())
            }
        }
    };

    let ((v4_probed, v4_found), (v6_probed, v6_found)) =
        hbb_common::tokio::join!(v4_fut, v6_fut);
    probed_ips.extend(v4_probed);
    probed_ips.extend(v6_probed);
    fresh_results.extend(v4_found);
    fresh_results.extend(v6_found);

    state.apply_scan_results_at(snap, &probed_ips, fresh_results, Instant::now());
    state.snapshot_peers()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vibe_p2p::tailscale::{
        cache::{pk_fingerprint_short, TrustSource},
        probe::DetectionTier,
    };
    use std::net::{Ipv4Addr, Ipv6Addr};

    fn make_peer(
        id: &str,
        ip: IpAddr,
        online: bool,
        cur_addr: &str,
        relay: &str,
        os: &str,
    ) -> TailscalePeerInfo {
        TailscalePeerInfo {
            id: id.to_owned(),
            host_name: format!("host-{id}"),
            dns_name: format!("host-{id}.example.ts.net."),
            tailscale_ips: vec![ip],
            online,
            active: !cur_addr.is_empty(),
            cur_addr: cur_addr.to_owned(),
            peer_relay: String::new(),
            relay: relay.to_owned(),
            os: os.to_owned(),
        }
    }

    fn make_snapshot(peers: Vec<TailscalePeerInfo>) -> TailscaleStatusSnapshot {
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
            peers,
            probed_at: Instant::now(),
        }
    }

    #[test]
    fn discover_req_and_rsp_roundtrip_and_strict_anti_amplification() {
        let req = VrtsDiscoverReq { nonce: [0x5Au8; 16] };
        let req_bytes = encode_discover_req(&req);
        assert_eq!(req_bytes.len(), VRTS_DISCOVER_REQ_LEN);
        assert_eq!(decode_discover_req(&req_bytes), Some(req));
        // Short datagram rejected
        assert_eq!(decode_discover_req(&req_bytes[..VRTS_DISCOVER_REQ_LEN - 1]), None);

        let pk = [0x33u8; 32];
        let fp8 = pk_fingerprint_8b(&pk);
        assert_eq!(format_pk_fingerprint_8b(&fp8), pk_fingerprint_short(&pk));

        let rsp = VrtsDiscoverRsp {
            echo_nonce: req.nonce,
            device_id_hash: device_id_hash("987654321"),
            pk_fingerprint_8b: fp8,
            accepting_incoming: true,
            os_code: OS_CODE_MACOS,
            device_id_masked: mask_device_id("987654321"),
            device_name: "Studio-Mac-开发机".to_owned(),
            vibe_version: "1.5.36".to_owned(),
        };
        let rsp_bytes = encode_discover_rsp(&rsp);
        assert!(
            rsp_bytes.len() < req_bytes.len(),
            "response ({}) must stay strictly smaller than request ({})",
            rsp_bytes.len(),
            req_bytes.len()
        );
        assert_eq!(decode_discover_rsp(&rsp_bytes), Some(rsp));

        // Trailing garbage or truncated packet rejected fail-closed
        let mut with_extra = rsp_bytes.clone();
        with_extra.push(0);
        assert_eq!(decode_discover_rsp(&with_extra), None);
        assert_eq!(decode_discover_rsp(&rsp_bytes[..rsp_bytes.len() - 1]), None);
    }

    #[test]
    fn mask_device_id_never_exposes_full_id() {
        assert_eq!(mask_device_id("123456789"), "123***789");
        assert_eq!(mask_device_id("12345"), "1***5");
        assert_eq!(mask_device_id("12"), "***");
        assert!(!mask_device_id("987654321").contains("987654321"));
    }

    #[test]
    fn select_discover_targets_caps_at_64_excludes_self_offline_and_prioritizes_direct_macs() {
        let mut peers = Vec::new();
        // Self node must be excluded
        peers.push(make_peer(
            "self-node",
            IpAddr::V4(Ipv4Addr::new(100, 64, 0, 1)),
            true,
            "1.2.3.4:41641",
            "hkg",
            "macOS",
        ));
        // Offline node must be excluded
        peers.push(make_peer(
            "offline-mac",
            IpAddr::V4(Ipv4Addr::new(100, 64, 0, 2)),
            false,
            "",
            "hkg",
            "macOS",
        ));
        // 70 Linux DERP nodes + 2 Direct macOS nodes
        for i in 10..80u8 {
            peers.push(make_peer(
                &format!("linux-{i}"),
                IpAddr::V4(Ipv4Addr::new(100, 64, 1, i)),
                true,
                "",
                "tok",
                "linux",
            ));
        }
        peers.push(make_peer(
            "mac-derp",
            IpAddr::V4(Ipv4Addr::new(100, 64, 2, 1)),
            true,
            "",
            "hkg",
            "macOS",
        ));
        peers.push(make_peer(
            "mac-direct",
            IpAddr::V4(Ipv4Addr::new(100, 64, 2, 2)),
            true,
            "198.51.100.10:41641",
            "hkg",
            "macOS",
        ));

        let snap = make_snapshot(peers);
        let cfg = VibeTailscaleConfig::default();
        let cache = TailscalePeerCache::new_in_memory();

        let targets = select_discover_targets(&snap, &cfg, &cache, MAX_DISCOVER_TARGETS);
        assert_eq!(targets.len(), MAX_DISCOVER_TARGETS);
        assert_eq!(targets[0].peer_info.id, "mac-direct");
        assert_eq!(targets[1].peer_info.id, "mac-derp");
        assert!(targets.iter().all(|t| t.peer_info.id != "self-node"));
        assert!(targets.iter().all(|t| t.peer_info.id != "offline-mac"));

        // Disabled discovery or Off policy selects 0 targets
        let mut disabled = cfg.clone();
        disabled.enable_tailnet_discovery = false;
        assert!(select_discover_targets(&snap, &disabled, &cache, MAX_DISCOVER_TARGETS).is_empty());

        let mut off_cfg = cfg;
        off_cfg.policy = "off".to_owned();
        assert!(select_discover_targets(&snap, &off_cfg, &cache, MAX_DISCOVER_TARGETS).is_empty());
    }

    #[test]
    fn debounce_10s_and_per_peer_30s_cooldown_enforce_rate_caps_and_preserve_cached_entries() {
        let state = TailscaleDiscoveryState::new();
        let t0 = Instant::now();

        assert!(state.try_acquire_scan_debounce_at(t0));
        assert!(!state.try_acquire_scan_debounce_at(t0 + Duration::from_secs(9)));
        assert!(state.try_acquire_scan_debounce_at(t0 + Duration::from_secs(10)));

        let ip = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 20));
        let peer_info = make_peer("n1", ip, true, "198.51.100.20:41641", "hkg", "macOS");
        let snap = make_snapshot(vec![peer_info.clone()]);
        let target = DiscoverTarget {
            ip,
            port: DEFAULT_TAILSCALE_LISTEN_PORT,
            peer_info,
        };

        let due_1 = state.reserve_due_targets_at(vec![target.clone()], t0);
        assert_eq!(due_1.len(), 1);

        let probed: HashSet<IpAddr> = due_1.iter().map(|t| t.ip).collect();
        let discovered = DiscoveredTailnetPeer {
            device_id_hash: device_id_hash("777888999"),
            device_id_masked: "777***999".to_owned(),
            device_name: "Lab-MacMini".to_owned(),
            vibe_version: "1.5.36".to_owned(),
            tailscale_ip: ip,
            listen_port: DEFAULT_TAILSCALE_LISTEN_PORT,
            pk_fingerprint: "ABCD-1234-EF56-7890".to_owned(),
            os: "macos".to_owned(),
            accepting_incoming: true,
            path: TailscalePeerPath::Direct,
        };
        state.apply_scan_results_at(&snap, &probed, vec![discovered], t0);
        assert_eq!(state.snapshot_peers_at(t0).len(), 1);

        // At t0 + 15s (past 10s global debounce, inside 30s peer cooldown):
        // Peer is NOT re-probed, yet stays preserved in discovered list!
        let due_2 = state.reserve_due_targets_at(vec![target.clone()], t0 + Duration::from_secs(15));
        assert!(due_2.is_empty());
        state.apply_scan_results_at(&snap, &HashSet::new(), Vec::new(), t0 + Duration::from_secs(15));
        assert_eq!(state.snapshot_peers_at(t0 + Duration::from_secs(15)).len(), 1);

        // At t0 + 31s (past 30s peer cooldown): peer becomes eligible again.
        let due_3 = state.reserve_due_targets_at(vec![target], t0 + Duration::from_secs(31));
        assert_eq!(due_3.len(), 1);
    }

    #[test]
    fn to_json_array_matches_cached_peer_id_and_contains_no_sensitive_fields() {
        let state = TailscaleDiscoveryState::new();
        let cache = TailscalePeerCache::new_in_memory();
        let ip_known = IpAddr::V4(Ipv4Addr::new(100, 64, 0, 11));
        let ip_new = IpAddr::V6(Ipv6Addr::new(0xfd7a, 0x115c, 0xa1e0, 0, 0, 0, 0, 0x42));

        cache
            .upsert_verified(
                true,
                "111222333",
                &[0x11u8; 32],
                &[ip_known],
                21120,
                None,
                "Office-Mac",
                TrustSource::RsPkVerified,
            )
            .unwrap();

        let snap = make_snapshot(vec![
            make_peer("n1", ip_known, true, "198.51.100.11:41641", "hkg", "macOS"),
            make_peer("n2", ip_new, true, "", "hkg", "macOS"),
        ]);

        let now = Instant::now();
        let probed = HashSet::from([ip_known, ip_new]);
        state.apply_scan_results_at(
            &snap,
            &probed,
            vec![
                DiscoveredTailnetPeer {
                    device_id_hash: device_id_hash("111222333"),
                    device_id_masked: "111***333".to_owned(),
                    device_name: "Office-Mac".to_owned(),
                    vibe_version: "1.5.36".to_owned(),
                    tailscale_ip: ip_known,
                    listen_port: 21120,
                    pk_fingerprint: "1111-2222-3333-4444".to_owned(),
                    os: "macos".to_owned(),
                    accepting_incoming: true,
                    path: TailscalePeerPath::Direct,
                },
                DiscoveredTailnetPeer {
                    device_id_hash: device_id_hash("999000111"),
                    device_id_masked: "999***111".to_owned(),
                    device_name: "New-MacBook".to_owned(),
                    vibe_version: "1.5.36".to_owned(),
                    tailscale_ip: ip_new,
                    listen_port: 21125,
                    pk_fingerprint: "AAAA-BBBB-CCCC-DDDD".to_owned(),
                    os: "macos".to_owned(),
                    accepting_incoming: true,
                    path: TailscalePeerPath::Derp,
                },
            ],
            now,
        );

        let arr = state.to_json_array(&cache, true);
        assert_eq!(arr.len(), 2);
        // Direct peer sorted first and matched to cached peer_id
        assert_eq!(arr[0]["peer_id"], "111222333");
        assert_eq!(arr[0]["device_id_masked"], "111***333");
        assert_eq!(arr[0]["tailscale_ip_masked"], "100.64.*.*");
        assert_eq!(arr[0]["path"], "direct");
        // Unknown peer keeps empty peer_id (Flutter falls back to device_id_masked)
        assert_eq!(arr[1]["peer_id"], "");
        assert_eq!(arr[1]["device_id_masked"], "999***111");
        assert_eq!(arr[1]["listen_port"], 21125);
        assert_eq!(arr[1]["path"], "derp");
        assert_eq!(
            state.lookup_device_name_by_fingerprint("aaaa-bbbb-cccc-dddd"),
            Some("New-MacBook".to_owned())
        );
        // Sensitive keys strictly absent
        let serialized = serde_json::to_string(&arr).unwrap();
        assert!(!serialized.contains("password"));
        assert!(!serialized.contains("token"));
        assert!(!serialized.contains("sameuserproof"));
        assert!(!serialized.contains("email"));
        assert!(!serialized.contains("peer_sign_pk_b64"));

        // Discovery disabled yields empty list
        assert!(state.to_json_array(&cache, false).is_empty());
    }

    #[hbb_common::tokio::test]
    async fn probe_targets_on_socket_validates_nonce_and_ignores_self_and_spoofed_replies() {
        let host_sock = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let host_addr = host_sock.local_addr().unwrap();
        let host_pk = [0x77u8; 32];

        let host_task = hbb_common::tokio::spawn(async move {
            let mut buf = [0u8; 512];
            let (n, from) = host_sock.recv_from(&mut buf).await.unwrap();
            let req = decode_discover_req(&buf[..n]).unwrap();
            // First send a spoofed reply with wrong nonce (must be ignored!)
            let bad_rsp = encode_discover_rsp(&VrtsDiscoverRsp {
                echo_nonce: [0xFFu8; 16],
                device_id_hash: device_id_hash("000000000"),
                pk_fingerprint_8b: pk_fingerprint_8b(&[0x99u8; 32]),
                accepting_incoming: true,
                os_code: OS_CODE_MACOS,
                device_id_masked: "000***000".to_owned(),
                device_name: "Spoofed-Mac".to_owned(),
                vibe_version: "1.0.0".to_owned(),
            });
            host_sock.send_to(&bad_rsp, from).await.unwrap();

            // Then send the genuine reply with matching echo_nonce
            let good_rsp = encode_discover_rsp(&VrtsDiscoverRsp {
                echo_nonce: req.nonce,
                device_id_hash: device_id_hash("555666777"),
                pk_fingerprint_8b: pk_fingerprint_8b(&host_pk),
                accepting_incoming: true,
                os_code: OS_CODE_MACOS,
                device_id_masked: mask_device_id("555666777"),
                device_name: "Genuine-Mac".to_owned(),
                vibe_version: "1.5.36".to_owned(),
            });
            host_sock.send_to(&good_rsp, from).await.unwrap();
        });

        let scanner_sock = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let target = DiscoverTarget {
            ip: host_addr.ip(),
            port: host_addr.port(),
            peer_info: make_peer("n1", host_addr.ip(), true, "198.51.100.1:41641", "hkg", "macOS"),
        };

        let found = probe_targets_on_socket(
            &scanner_sock,
            &[target],
            Some(device_id_hash("111111111")),
            Duration::from_millis(500),
        )
        .await;
        host_task.await.unwrap();

        assert_eq!(found.len(), 1);
        assert_eq!(found[0].device_name, "Genuine-Mac");
        assert_eq!(found[0].device_id_masked, "555***777");
        assert_eq!(found[0].pk_fingerprint, pk_fingerprint_short(&host_pk));
        assert_eq!(found[0].os, "macos");
        assert!(found[0].accepting_incoming);
        assert_eq!(found[0].path, TailscalePeerPath::Direct);
    }

    #[test]
    fn os_code_maps_android_correctly() {
        assert_eq!(OS_CODE_ANDROID, 3);
        assert_eq!(os_code_to_str(OS_CODE_ANDROID), "android");
        assert_eq!(os_code_to_str(OS_CODE_MACOS), "macos");
        assert_eq!(os_code_to_str(OS_CODE_IOS), "ios");
        assert_eq!(os_code_to_str(OS_CODE_UNKNOWN), "unknown");
    }
}

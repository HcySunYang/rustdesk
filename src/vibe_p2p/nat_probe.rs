use base::config::keys;
use hbb_common::{
    config::{Config, LocalConfig},
    log,
    rand::{self, RngCore},
    tokio::{
        self,
        net::UdpSocket,
        sync::{mpsc, Mutex as TokioMutex},
        time,
    },
};
use std::{
    cmp::Reverse,
    collections::{HashMap, HashSet},
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, SocketAddrV4, SocketAddrV6},
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        RwLock,
    },
    time::{Duration, Instant},
};

pub const DEFAULT_NUMERIC_STUN_ADDRS: &[&str] = &[
    "162.159.207.0:3478",  // Cloudflare Anycast STUN
    "74.125.250.129:19302", // Google Public STUN
    "111.206.174.3:3478",  // MiWifi CN STUN
    "180.76.162.88:3478",  // Bilibili CN STUN
    "46.225.95.169:443",   // Nextcloud UDP-443 STUN
];

pub const DEFAULT_NUMERIC_IPV6_STUN_ADDRS: &[&str] = &[
    "[2606:4700:49::]:3478",            // Cloudflare Anycast IPv6 STUN
    "[2001:4860:4864:5:8000::1]:19302", // Google Anycast IPv6 STUN
    "[2a01:4f8:1c1e:d769::1]:443",      // Nextcloud UDP/443 IPv6 STUN
    "[2001:41d0:8:8a6d::1]:3478",       // Antisip IPv6 STUN
];

pub const DEFAULT_STUN_HOSTS: &[&str] = &[
    "stun.miwifi.com:3478",
    "stun.cloudflare.com:3478",
    "stun.qq.com:3478",
    "stun.nextcloud.com:443",
    "stun.antisip.com:3478",
];

pub const RFC7050_IPV4ONLY_WKA_1: Ipv4Addr = Ipv4Addr::new(192, 0, 0, 170);
pub const RFC7050_IPV4ONLY_WKA_2: Ipv4Addr = Ipv4Addr::new(192, 0, 0, 171);

const STUN_HEADER_LEN: usize = 20;
const STUN_BINDING_REQUEST: u16 = 0x0001;
const STUN_BINDING_SUCCESS: u16 = 0x0101;
const STUN_MAGIC_COOKIE: u32 = 0x2112_A442;
const ATTR_MAPPED_ADDRESS: u16 = 0x0001;
const ATTR_XOR_MAPPED_ADDRESS: u16 = 0x0020;

const STUN_RESOLVE_TIMEOUT: Duration = Duration::from_millis(800);
const STUN_RESOLVE_BUDGET: Duration = Duration::from_millis(500);
const STUN_DOH_TIMEOUT: Duration = Duration::from_millis(800);
const STUN_PROBE_TOTAL_TIMEOUT: Duration = Duration::from_millis(2000);
const STUN_RETRY_AFTER: Duration = Duration::from_millis(350);
const STUN_MULTI_EGRESS_SETTLE: Duration = Duration::from_millis(550);
const STUN_EARLY_SETTLE_AFTER: Duration = Duration::from_millis(900);
const SOCKET_EXTERNAL_PROBE_TIMEOUT: Duration = Duration::from_millis(1200);
const IPV6_STUN_PROBE_TIMEOUT: Duration = Duration::from_millis(1200);
const IPV6_STUN_RETRY_AFTER: Duration = Duration::from_millis(300);
const IPV6_STUN_SETTLE_AFTER: Duration = Duration::from_millis(500);
const SOCKET_IPV6_STUN_EARLY_SETTLE: Duration = Duration::from_millis(250);
const SOCKET_IPV6_STUN_RETRY_AFTER: Duration = Duration::from_millis(180);
const SOCKET_IPV6_STUN_MAX_TIMEOUT: Duration = Duration::from_millis(450);
const NAT64_DISCOVERY_TIMEOUT: Duration = Duration::from_millis(600);
const NAT_CACHE_TTL: Duration = Duration::from_secs(300);
const NAT_NEGATIVE_CACHE_TTL: Duration = Duration::from_secs(15);
const NAT_PARTIAL_NEGATIVE_CACHE_TTL: Duration = Duration::from_secs(30);
const MAX_LAN_CANDIDATES: usize = 8;
const MAX_EXTERNAL_IPV4S: usize = 6;
const MAX_IPV6_REFLEXIVE_ADDRS: usize = 4;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UdpNatType {
    Eim,
    EdmSeq { stride: i32 },
    EdmRand,
    UdpBlocked,
    Unknown,
}

impl UdpNatType {
    pub fn as_wire_str(&self) -> &'static str {
        match self {
            Self::Eim => "eim",
            Self::EdmSeq { .. } => "edm_seq",
            Self::EdmRand => "edm_rand",
            Self::UdpBlocked => "udp_blocked",
            Self::Unknown => "unknown",
        }
    }

    pub fn port_stride(&self) -> Option<i32> {
        match self {
            Self::EdmSeq { stride } => Some(*stride),
            _ => None,
        }
    }

    #[allow(dead_code)]
    pub fn from_wire(kind: &str, stride: Option<i32>) -> Self {
        match kind {
            "eim" => Self::Eim,
            "edm_seq" => Self::EdmSeq {
                stride: stride.unwrap_or(1),
            },
            "edm_rand" => Self::EdmRand,
            "udp_blocked" => Self::UdpBlocked,
            _ => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone)]
pub struct LocalNatProfile {
    pub udp_nat: UdpNatType,
    pub external_ipv4: Option<Ipv4Addr>,
    pub external_ipv4s: Vec<Ipv4Addr>,
    pub nat64_prefix: Option<[u8; 12]>,
    pub ipv6_addrs: Vec<Ipv6Addr>,
    pub ipv6_reflexive_addrs: Vec<Ipv6Addr>,
    pub ipv6_udp_reachable: bool,
    pub ipv6_port_preserved: bool,
    pub ipv6_npt_detected: bool,
    pub ipv6_stun_probed: bool,
    pub lan_ipv4s: Vec<Ipv4Addr>,
    pub upnp_available: bool,
    pub egress_iface: Option<String>,
    pub physical_ifaces: Vec<String>,
    pub probed_at: Instant,
}

impl Default for LocalNatProfile {
    fn default() -> Self {
        Self {
            udp_nat: UdpNatType::Unknown,
            external_ipv4: None,
            external_ipv4s: Vec::new(),
            nat64_prefix: None,
            ipv6_addrs: Vec::new(),
            ipv6_reflexive_addrs: Vec::new(),
            ipv6_udp_reachable: false,
            ipv6_port_preserved: false,
            ipv6_npt_detected: false,
            ipv6_stun_probed: false,
            lan_ipv4s: Vec::new(),
            upnp_available: false,
            egress_iface: None,
            physical_ifaces: Vec::new(),
            probed_at: Instant::now(),
        }
    }
}

impl LocalNatProfile {
    /// Returns true if the local host has any global unicast IPv6 address (interface or reflexive).
    pub fn has_any_ipv6(&self) -> bool {
        !self.ipv6_addrs.is_empty() || !self.ipv6_reflexive_addrs.is_empty()
    }

    /// Returns true when local IPv6 candidates exist and IPv6 UDP has not been confirmed
    /// unreachable by an IPv6 STUN probe.
    pub fn has_ipv6_udp_candidate(&self) -> bool {
        self.has_any_ipv6() && (!self.ipv6_stun_probed || self.ipv6_udp_reachable)
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Ipv6StunProbeResult {
    pub reflexive_addrs: Vec<Ipv6Addr>,
    pub udp_reachable: bool,
    pub port_preserved: bool,
    pub npt_detected: bool,
}

/// Rejects special non-NAT64 IPv6 prefixes (`::/96`, `::ffff:0:0/96`, link-local, multicast),
/// while permitting RFC 6052 Well-Known Prefix `64:ff9b::/96`, ULA, and carrier GUA `/96`.
fn is_valid_nat64_prefix_96(prefix: &[u8; 12]) -> bool {
    if *prefix == [0u8; 12] {
        return false;
    }
    if prefix[0..10] == [0u8; 10] && prefix[10] == 0xff && prefix[11] == 0xff {
        return false;
    }
    if prefix[0] == 0xff {
        return false;
    }
    if prefix[0] == 0xfe && (prefix[1] & 0xc0) == 0x80 {
        return false;
    }
    true
}

/// Extracts an RFC 6052 / RFC 7050 `/96` NAT64 prefix from resolved `SocketAddr`s by requiring
/// at least two distinct expected IPv4 addresses (e.g. `192.0.0.170` & `192.0.0.171`) to match
/// the trailing 4 octets (`[12..16]`) under the exact same 12-byte IPv6 prefix.
///
/// Non-`/96` prefixes (`/32`, `/40`, `/48`, `/56`, `/64`), single-sample coincidences,
/// IPv4-only answers, and invalid prefixes fail closed to `None`.
pub fn extract_nat64_prefix_96(
    resolved: &[SocketAddr],
    expected_v4s: &[Ipv4Addr],
) -> Option<[u8; 12]> {
    let mut distinct_expected: Vec<Ipv4Addr> = Vec::new();
    for &ip in expected_v4s {
        if !distinct_expected.contains(&ip) {
            distinct_expected.push(ip);
        }
    }
    if distinct_expected.len() < 2 {
        return None;
    }

    let mut prefix_order: Vec<[u8; 12]> = Vec::new();
    let mut prefix_matches: HashMap<[u8; 12], HashSet<Ipv4Addr>> = HashMap::new();

    for &addr in resolved {
        let SocketAddr::V6(sa6) = addr else {
            continue;
        };
        let ip6 = *sa6.ip();
        if ip6.is_loopback() || ip6.is_unspecified() || ip6.is_multicast() {
            continue;
        }
        let octets = ip6.octets();
        let mut prefix = [0u8; 12];
        prefix.copy_from_slice(&octets[0..12]);
        if !is_valid_nat64_prefix_96(&prefix) {
            continue;
        }
        let tail_v4 = Ipv4Addr::new(octets[12], octets[13], octets[14], octets[15]);
        if !distinct_expected.contains(&tail_v4) {
            continue;
        }
        let set = prefix_matches.entry(prefix).or_insert_with(|| {
            prefix_order.push(prefix);
            HashSet::new()
        });
        set.insert(tail_v4);
    }

    for prefix in prefix_order {
        if prefix_matches
            .get(&prefix)
            .is_some_and(|matched| matched.len() >= 2)
        {
            return Some(prefix);
        }
    }
    None
}

/// Zero-allocation O(1) RFC 6052 `/96` NAT64 synthesis: embeds the 4 IPv4 octets into the
/// trailing 32 bits of `prefix` while preserving `target.port()`.
pub fn synthesize_nat64_addr(prefix: [u8; 12], target: SocketAddrV4) -> SocketAddrV6 {
    let mut octets = [0u8; 16];
    octets[0..12].copy_from_slice(&prefix);
    octets[12..16].copy_from_slice(&target.ip().octets());
    SocketAddrV6::new(Ipv6Addr::from(octets), target.port(), 0, 0)
}

/// Synthesizes an IPv4 `SocketAddr` into a NAT64 `SocketAddr::V6` when `nat64_prefix` is active.
pub fn maybe_synthesize_nat64_target(
    nat64_prefix: Option<[u8; 12]>,
    target: SocketAddr,
) -> SocketAddr {
    match (nat64_prefix, target) {
        (Some(prefix), SocketAddr::V4(v4)) => SocketAddr::V6(synthesize_nat64_addr(prefix, v4)),
        _ => target,
    }
}

/// Parses verified pure-numeric public IPv6 STUN servers (0ms DNS, immune to Fake-IP DNS).
pub fn numeric_ipv6_stun_targets() -> Vec<SocketAddr> {
    let mut out = Vec::new();
    let mut seen: HashSet<Ipv6Addr> = HashSet::new();
    for raw in DEFAULT_NUMERIC_IPV6_STUN_ADDRS {
        if let Ok(SocketAddr::V6(sa6)) = raw.parse::<SocketAddr>() {
            if sa6.port() > 0 && is_public_unicast_ipv6(*sa6.ip()) && seen.insert(*sa6.ip()) {
                out.push(SocketAddr::V6(sa6));
            }
        }
    }
    out
}

/// Ranks observed public unicast IPv6 reflexive addresses by descending frequency, tie-broken
/// by first-seen order, deduplicated and capped at `cap`.
pub fn rank_reflexive_ipv6s(samples: &[SocketAddr], cap: usize) -> Vec<Ipv6Addr> {
    let mut stats: HashMap<Ipv6Addr, (usize, usize)> = HashMap::new();
    for (order_idx, addr) in samples.iter().enumerate() {
        if let SocketAddr::V6(sa6) = addr {
            if sa6.port() == 0 || !is_public_unicast_ipv6(*sa6.ip()) {
                continue;
            }
            stats
                .entry(*sa6.ip())
                .and_modify(|(count, _first)| *count += 1)
                .or_insert((1, order_idx));
        }
    }
    let mut ranked: Vec<(Ipv6Addr, usize, usize)> = stats
        .into_iter()
        .map(|(ip, (count, first))| (ip, count, first))
        .collect();
    ranked.sort_by_key(|&(_, count, first)| (Reverse(count), first));
    ranked
        .into_iter()
        .take(cap)
        .map(|(ip, _, _)| ip)
        .collect()
}

/// Ranks observed public unicast IPv6 reflexive endpoints (`[ip]:port`) by descending frequency,
/// tie-broken by first-seen order, deduplicated and capped at `cap`.
pub fn rank_reflexive_ipv6_endpoints(samples: &[SocketAddr], cap: usize) -> Vec<SocketAddr> {
    let mut stats: HashMap<SocketAddr, (usize, usize)> = HashMap::new();
    for (order_idx, &addr) in samples.iter().enumerate() {
        if let SocketAddr::V6(sa6) = addr {
            if sa6.port() == 0 || !is_public_unicast_ipv6(*sa6.ip()) {
                continue;
            }
            stats
                .entry(addr)
                .and_modify(|(count, _first)| *count += 1)
                .or_insert((1, order_idx));
        }
    }
    let mut ranked: Vec<(SocketAddr, usize, usize)> = stats
        .into_iter()
        .map(|(ep, (count, first))| (ep, count, first))
        .collect();
    ranked.sort_by_key(|&(_, count, first)| (Reverse(count), first));
    ranked
        .into_iter()
        .take(cap)
        .map(|(ep, _, _)| ep)
        .collect()
}

/// Summarizes IPv6 STUN samples into reflexive addresses, reachability, port-preservation, and
/// NPTv6 prefix-rewrite detection (`reflexive` absent from local interface `ipv6_addrs`).
pub fn summarize_ipv6_stun_samples(
    local_port: u16,
    local_v6_addrs: &[Ipv6Addr],
    samples: &[SocketAddr],
) -> Ipv6StunProbeResult {
    let valid: Vec<SocketAddr> = samples
        .iter()
        .copied()
        .filter(|addr| match addr {
            SocketAddr::V6(sa6) => sa6.port() > 0 && is_public_unicast_ipv6(*sa6.ip()),
            SocketAddr::V4(_) => false,
        })
        .collect();
    if valid.is_empty() {
        return Ipv6StunProbeResult::default();
    }
    let reflexive_addrs = rank_reflexive_ipv6s(&valid, MAX_IPV6_REFLEXIVE_ADDRS);
    let port_preserved = local_port > 0 && valid.iter().all(|a| a.port() == local_port);
    let npt_detected = reflexive_addrs
        .iter()
        .any(|ip| !local_v6_addrs.contains(ip));
    Ipv6StunProbeResult {
        reflexive_addrs,
        udp_reachable: true,
        port_preserved,
        npt_detected,
    }
}

/// Builds deduplicated, priority-ordered L1 IPv6 candidates for signaling:
/// `[reflexive_v6]:port` (highest priority, NPTv6 multi-egress aware) -> `[local_gua_v6]:port`
/// (same-subnet / non-NPTv6 fallback), capped at `cap`.
pub fn build_l1_ipv6_candidates(
    reflexive: &[SocketAddr],
    local_v6_addrs: &[Ipv6Addr],
    local_port: u16,
    cap: usize,
) -> Vec<String> {
    let mut out = Vec::new();
    let mut seen: HashSet<SocketAddr> = HashSet::new();

    for &addr in reflexive {
        if out.len() >= cap {
            break;
        }
        if let SocketAddr::V6(sa6) = addr {
            if sa6.port() > 0 && is_public_unicast_ipv6(*sa6.ip()) && seen.insert(addr) {
                out.push(addr.to_string());
            }
        }
    }

    if local_port > 0 {
        for &ip in local_v6_addrs {
            if out.len() >= cap {
                break;
            }
            if is_public_unicast_ipv6(ip) {
                let ep = SocketAddr::new(IpAddr::V6(ip), local_port);
                if seen.insert(ep) {
                    out.push(ep.to_string());
                }
            }
        }
    }

    out
}

/// Returns true if `ip` falls in known Enterprise ZTNA / Proxy Fake-IP ranges
/// (`6.6.0.0/16` or RFC 2544 benchmarking `198.18.0.0/15`).
pub fn is_fake_ip_v4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    (o[0] == 6 && o[1] == 6) || (o[0] == 198 && (o[1] == 18 || o[1] == 19))
}

/// Returns true if `ip` is a known virtual proxy / ZTNA / link-local TUN pseudo-address:
/// `6.6.0.0/16`, `198.18.0.0/15`, `169.254.0.0/16`, or `10.10.10.10/32`.
pub fn is_proxy_tun_pseudo_ipv4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    is_fake_ip_v4(ip) || (o[0] == 169 && o[1] == 254) || o == [10, 10, 10, 10]
}

/// Returns true if `name` matches a virtual, tunnel, loopback, bridge, or container interface
/// that should be excluded from physical LAN candidate & egress discovery.
pub fn is_virtual_proxy_or_tun_iface_name(name: &str) -> bool {
    let lower = name.trim().to_ascii_lowercase();
    if lower.is_empty() {
        return true;
    }
    const VIRTUAL_PREFIXES: &[&str] = &[
        "utun", "tun", "tap", "ppp", "ipsec", "awdl", "llw", "anpi", "gif", "stf", "lo",
        "bridge", "vboxnet", "vmnet", "docker", "veth", "virbr", "br-", "feth", "vmenet",
    ];
    VIRTUAL_PREFIXES
        .iter()
        .any(|prefix| lower.starts_with(prefix))
}

/// Returns true only when `ip` is a genuine routable public IPv4 address (never Fake-IP/RFC1918/CGNAT).
pub fn is_usable_public_stun_ipv4(ip: Ipv4Addr) -> bool {
    !is_proxy_tun_pseudo_ipv4(ip) && super::upnp::is_public_ipv4(ip)
}

/// Filters STUN candidate targets, returning `(deduplicated_public_v4_targets, filtered_fake_ip_count)`.
pub fn filter_stun_targets(addrs: impl IntoIterator<Item = SocketAddr>) -> (Vec<SocketAddr>, usize) {
    let mut valid = Vec::new();
    let mut seen_ips: HashSet<Ipv4Addr> = HashSet::new();
    let mut fake_count = 0usize;
    for addr in addrs {
        if let IpAddr::V4(v4) = addr.ip() {
            if is_fake_ip_v4(v4) {
                fake_count += 1;
                continue;
            }
            if is_usable_public_stun_ipv4(v4) && seen_ips.insert(v4) {
                valid.push(addr);
            }
        }
    }
    (valid, fake_count)
}

/// Parses RFC 8484 / Google / Cloudflare JSON DoH responses (`Answer` type-1 A records),
/// filtering out Fake-IP and non-public IPv4 addresses.
pub fn parse_doh_a_records(json_body: &str, port: u16) -> Vec<SocketAddr> {
    if port == 0 {
        return Vec::new();
    }
    let Ok(root) = serde_json::from_str::<serde_json::Value>(json_body) else {
        return Vec::new();
    };
    let Some(answers) = root.get("Answer").and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    let mut seen: HashSet<Ipv4Addr> = HashSet::new();
    for entry in answers {
        if entry.get("type").and_then(|v| v.as_u64()) != Some(1) {
            continue;
        }
        let Some(data) = entry.get("data").and_then(|v| v.as_str()) else {
            continue;
        };
        if let Ok(ip) = data.trim().parse::<Ipv4Addr>() {
            if is_usable_public_stun_ipv4(ip) && seen.insert(ip) {
                out.push(SocketAddr::new(IpAddr::V4(ip), port));
            }
        }
    }
    out
}

/// Ranks observed public IPv4 egress addresses by descending frequency, tie-broken by first-seen
/// order, deduplicated and capped at `MAX_EXTERNAL_IPV4S`.
pub fn rank_external_ipv4s(samples: &[(usize, SocketAddr)]) -> Vec<Ipv4Addr> {
    let mut stats: HashMap<Ipv4Addr, (usize, usize)> = HashMap::new();
    for (order_idx, (_, addr)) in samples.iter().enumerate() {
        if let IpAddr::V4(v4) = addr.ip() {
            if !is_usable_public_stun_ipv4(v4) {
                continue;
            }
            stats
                .entry(v4)
                .and_modify(|(count, _first)| *count += 1)
                .or_insert((1, order_idx));
        }
    }
    let mut ranked: Vec<(Ipv4Addr, usize, usize)> = stats
        .into_iter()
        .map(|(ip, (count, first))| (ip, count, first))
        .collect();
    ranked.sort_by_key(|&(_, count, first)| (Reverse(count), first));
    ranked
        .into_iter()
        .take(MAX_EXTERNAL_IPV4S)
        .map(|(ip, _, _)| ip)
        .collect()
}

pub fn build_stun_binding_request(tx_id: &[u8; 12]) -> [u8; STUN_HEADER_LEN] {
    let mut buf = [0u8; STUN_HEADER_LEN];
    buf[0..2].copy_from_slice(&STUN_BINDING_REQUEST.to_be_bytes());
    buf[2..4].copy_from_slice(&0u16.to_be_bytes());
    buf[4..8].copy_from_slice(&STUN_MAGIC_COOKIE.to_be_bytes());
    buf[8..20].copy_from_slice(tx_id);
    buf
}

pub fn parse_stun_binding_response(packet: &[u8], expected_tx_id: &[u8; 12]) -> Option<SocketAddr> {
    if packet.len() < STUN_HEADER_LEN {
        return None;
    }
    let msg_type = u16::from_be_bytes([packet[0], packet[1]]);
    if msg_type != STUN_BINDING_SUCCESS {
        return None;
    }
    let msg_len = u16::from_be_bytes([packet[2], packet[3]]) as usize;
    let cookie = u32::from_be_bytes([packet[4], packet[5], packet[6], packet[7]]);
    if cookie != STUN_MAGIC_COOKIE {
        return None;
    }
    if &packet[8..20] != expected_tx_id {
        return None;
    }
    let body_end = STUN_HEADER_LEN.checked_add(msg_len)?;
    if body_end > packet.len() {
        return None;
    }

    let mut offset = STUN_HEADER_LEN;
    let mut mapped_fallback = None;
    while offset + 4 <= body_end {
        let attr_type = u16::from_be_bytes([packet[offset], packet[offset + 1]]);
        let attr_len = u16::from_be_bytes([packet[offset + 2], packet[offset + 3]]) as usize;
        let val_start = offset + 4;
        let val_end = val_start.checked_add(attr_len)?;
        if val_end > body_end {
            break;
        }
        let value = &packet[val_start..val_end];
        match attr_type {
            ATTR_XOR_MAPPED_ADDRESS => {
                if let Some(addr) = parse_stun_address_attr(value, true, expected_tx_id) {
                    return Some(addr);
                }
            }
            ATTR_MAPPED_ADDRESS => {
                if mapped_fallback.is_none() {
                    mapped_fallback = parse_stun_address_attr(value, false, expected_tx_id);
                }
            }
            _ => {}
        }
        // RFC 5389 §15: attributes are padded to a 4-byte boundary.
        let padded = (attr_len + 3) & !3;
        offset = val_start.checked_add(padded)?;
    }
    mapped_fallback
}

fn parse_stun_address_attr(
    value: &[u8],
    xored: bool,
    tx_id: &[u8; 12],
) -> Option<SocketAddr> {
    if value.len() < 4 {
        return None;
    }
    let family = value[1];
    let raw_port = u16::from_be_bytes([value[2], value[3]]);
    let port = if xored {
        raw_port ^ ((STUN_MAGIC_COOKIE >> 16) as u16)
    } else {
        raw_port
    };
    match family {
        0x01 => {
            if value.len() < 8 {
                return None;
            }
            let cookie_bytes = STUN_MAGIC_COOKIE.to_be_bytes();
            let mut octets = [value[4], value[5], value[6], value[7]];
            if xored {
                for i in 0..4 {
                    octets[i] ^= cookie_bytes[i];
                }
            }
            Some(SocketAddr::new(IpAddr::V4(Ipv4Addr::from(octets)), port))
        }
        0x02 => {
            if value.len() < 20 {
                return None;
            }
            let mut mask = [0u8; 16];
            mask[0..4].copy_from_slice(&STUN_MAGIC_COOKIE.to_be_bytes());
            mask[4..16].copy_from_slice(tx_id);
            let mut octets = [0u8; 16];
            octets.copy_from_slice(&value[4..20]);
            if xored {
                for i in 0..16 {
                    octets[i] ^= mask[i];
                }
            }
            Some(SocketAddr::new(IpAddr::V6(Ipv6Addr::from(octets)), port))
        }
        _ => None,
    }
}

/// Classifies UDP NAT mapping behavior from samples tagged with their monotonic `send_idx`.
/// Sorting by `send_idx` and normalizing adjacent port deltas by `idx_gap` ensures interleaved
/// multi-region STUN RTT variance (e.g. CN 30ms vs Global 170ms) and middle-probe packet loss
/// never scramble stride sign or misclassify `EdmSeq` as `EdmRand`.
pub fn classify_udp_nat_ordered(samples: &[(usize, SocketAddr)]) -> UdpNatType {
    match samples.len() {
        0 => UdpNatType::UdpBlocked,
        1 => UdpNatType::Unknown,
        _ => {
            let mut ordered: Vec<(usize, SocketAddr)> = samples.to_vec();
            ordered.sort_by_key(|(idx, _)| *idx);

            let first_addr = ordered[0].1;
            // RFC 5780 §4.3: EIM requires both external IP and external port to stay invariant
            // across distinct destinations. Multi-egress NAT pools (different external IPs even
            // with port preservation) are Endpoint-Dependent and route to multi-egress L5.
            if !ordered.iter().all(|(_, s)| s.ip() == first_addr.ip()) {
                return UdpNatType::EdmRand;
            }
            if ordered.iter().all(|(_, s)| *s == first_addr) {
                return UdpNatType::Eim;
            }

            let mut step_deltas: Vec<i32> = Vec::with_capacity(ordered.len().saturating_sub(1));
            for pair in ordered.windows(2) {
                let (idx_a, addr_a) = pair[0];
                let (idx_b, addr_b) = pair[1];
                let idx_gap = idx_b.saturating_sub(idx_a) as i32;
                if idx_gap <= 0 {
                    return UdpNatType::EdmRand;
                }
                let raw_diff = addr_b.port() as i32 - addr_a.port() as i32;
                if raw_diff % idx_gap != 0 {
                    return UdpNatType::EdmRand;
                }
                step_deltas.push(raw_diff / idx_gap);
            }

            let Some(&d1) = step_deltas.first() else {
                return UdpNatType::EdmRand;
            };
            if d1 == 0 || d1.abs() > 4 {
                return UdpNatType::EdmRand;
            }
            for &dk in &step_deltas[1..] {
                if dk == 0 || dk.signum() != d1.signum() || (dk - d1).abs() > 2 {
                    return UdpNatType::EdmRand;
                }
            }
            UdpNatType::EdmSeq { stride: d1 }
        }
    }
}

#[cfg(test)]
pub fn classify_udp_nat(samples: &[SocketAddr]) -> UdpNatType {
    let ordered: Vec<(usize, SocketAddr)> = samples.iter().copied().enumerate().collect();
    classify_udp_nat_ordered(&ordered)
}

pub fn is_public_unicast_ipv6(ip: Ipv6Addr) -> bool {
    if ip.is_loopback() || ip.is_unspecified() || ip.is_multicast() {
        return false;
    }
    let segs = ip.segments();
    // IPv4-mapped (::ffff:0:0/96) or IPv4-compatible (::/96)
    if segs[0..5] == [0, 0, 0, 0, 0] && (segs[5] == 0 || segs[5] == 0xffff) {
        return false;
    }
    // Link-local fe80::/10
    if (segs[0] & 0xffc0) == 0xfe80 {
        return false;
    }
    // ULA fc00::/7
    if (segs[0] & 0xfe00) == 0xfc00 {
        return false;
    }
    // Documentation 2001:db8::/32
    if segs[0] == 0x2001 && segs[1] == 0x0db8 {
        return false;
    }
    // Global unicast 2000::/3
    (segs[0] & 0xe000) == 0x2000
}

/// Returns candidate priority rank (`1` = RFC1918 LAN, `2` = Overlay VPN `100.64.0.0/10`),
/// or `None` if unusable (loopback, link-local, proxy/ZTNA TUN pseudo-IP, multicast, etc.).
pub fn is_usable_lan_or_vpn_ipv4(ip: Ipv4Addr) -> Option<u8> {
    let o = ip.octets();
    // Unspecified 0.0.0.0/8, loopback 127.0.0.0/8
    if o[0] == 0 || o[0] == 127 {
        return None;
    }
    // Multicast / reserved / broadcast 224.0.0.0/4+
    if o[0] >= 224 {
        return None;
    }
    // Enterprise ZTNA Fake-IP, link-local 169.254/16, and proxy TUN pseudo-address 10.10.10.10
    if is_proxy_tun_pseudo_ipv4(ip) {
        return None;
    }
    // RFC 1918 LAN: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
    if o[0] == 10 || (o[0] == 172 && (16..=31).contains(&o[1])) || (o[0] == 192 && o[1] == 168) {
        return Some(1);
    }
    // Overlay VPN / CGNAT (Tailscale / Headscale): 100.64.0.0/10
    if o[0] == 100 && (o[1] & 0xc0) == 64 {
        return Some(2);
    }
    None
}

/// Evaluates an interface-bound IPv4 candidate for L0 LAN / Overlay VPN discovery.
/// - Preserves `100.64.0.0/10` (Tailscale / Headscale overlay VPN) on `utun*` as rank `2`.
/// - Rejects RFC 1918 pseudo-addresses on virtual/TUN, point-to-point, or `/32` host-only interfaces.
pub fn is_usable_lan_candidate_on_iface(
    iface_name: &str,
    is_point_to_point: bool,
    ip: Ipv4Addr,
    prefix_len: u8,
) -> Option<u8> {
    let rank = is_usable_lan_or_vpn_ipv4(ip)?;
    if rank == 2 {
        let lower = iface_name.trim().to_ascii_lowercase();
        if lower.is_empty()
            || lower.starts_with("lo")
            || lower.starts_with("awdl")
            || lower.starts_with("llw")
        {
            return None;
        }
        return Some(2);
    }
    if is_virtual_proxy_or_tun_iface_name(iface_name) || is_point_to_point || prefix_len >= 32 {
        return None;
    }
    Some(1)
}

/// Returns true when the raw option string enables Thunderbolt Bridge preference
/// (enabled by default unless trimmed value is `"N"`, `"n"`, `"false"`, or `"0"`).
pub fn is_tb_bridge_option_enabled(raw: &str) -> bool {
    !matches!(raw.trim().to_ascii_lowercase().as_str(), "n" | "false" | "0")
}

/// Reads `OPTION_VIBE_KVM_PREFER_TB_BRIDGE`, checking `LocalConfig` first then `Config`.
pub fn prefer_tb_bridge_enabled() -> bool {
    let local = LocalConfig::get_option(keys::OPTION_VIBE_KVM_PREFER_TB_BRIDGE);
    let val = if !local.trim().is_empty() {
        local
    } else {
        Config::get_option(keys::OPTION_VIBE_KVM_PREFER_TB_BRIDGE)
    };
    is_tb_bridge_option_enabled(&val)
}

/// Returns true for usable RFC 3927 link-local IPv4 addresses (`169.254.0.0/16`, excluding
/// `.0.0` network and `.255.255` broadcast) assigned to an active Thunderbolt Bridge.
pub fn is_thunderbolt_link_local_ipv4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    o[0] == 169 && o[1] == 254 && !(o[2] == 0 && o[3] == 0) && !(o[2] == 255 && o[3] == 255)
}

/// Returns true for IPv4 addresses usable on an active Thunderbolt Bridge:
/// `169.254.0.0/16` link-local (excluding `.0.0`/`.255.255`) or RFC 1918 LAN (`rank 1`).
pub fn is_usable_tb_bridge_ipv4(ip: Ipv4Addr) -> bool {
    is_thunderbolt_link_local_ipv4(ip) || is_usable_lan_or_vpn_ipv4(ip) == Some(1)
}

/// Evaluates an interface-bound IPv4 candidate with optional active Thunderbolt Bridge whitelist.
/// Active Thunderbolt Bridge candidates receive rank `0`, strictly outranking RFC 1918 LAN (`1`)
/// and overlay VPN (`2`).
pub fn is_usable_lan_candidate_on_iface_with_tb(
    iface_name: &str,
    is_point_to_point: bool,
    ip: Ipv4Addr,
    prefix_len: u8,
    is_active_tb_bridge: bool,
) -> Option<u8> {
    if is_active_tb_bridge && !is_point_to_point && prefix_len < 32 && is_usable_tb_bridge_ipv4(ip)
    {
        return Some(0);
    }
    is_usable_lan_candidate_on_iface(iface_name, is_point_to_point, ip, prefix_len)
}

/// Pure input descriptor for deterministic ranking of interface-bound LAN / TB / VPN candidates.
#[derive(Debug, Clone, Copy)]
pub struct LanIfaceCandidateInput<'a> {
    pub iface_name: &'a str,
    pub is_up: bool,
    pub is_loopback: bool,
    pub is_point_to_point: bool,
    pub is_active_tb_bridge: bool,
    pub ip: Ipv4Addr,
    pub prefix_len: u8,
}

/// Ranks active physical NICs, active Thunderbolt Bridge, and optionally overlay VPN (`100.64/10`)
/// IPv4 candidates by `(rank, ip)`, keeping `bridge0` (rank `0`) strictly first, RFC 1918 NICs
/// (rank `1`) next, and overlay VPN (rank `2`, when `include_overlay_vpn` is true) last.
pub fn rank_lan_ipv4_candidates_with_overlay(
    inputs: &[LanIfaceCandidateInput<'_>],
    include_overlay_vpn: bool,
) -> Vec<Ipv4Addr> {
    let mut ranked: Vec<(u8, Ipv4Addr)> = Vec::new();
    for item in inputs {
        if !item.is_up || item.is_loopback {
            continue;
        }
        if let Some(rank) = is_usable_lan_candidate_on_iface_with_tb(
            item.iface_name,
            item.is_point_to_point,
            item.ip,
            item.prefix_len,
            item.is_active_tb_bridge,
        ) {
            if rank == 2 && !include_overlay_vpn {
                continue;
            }
            ranked.push((rank, item.ip));
        }
    }
    ranked.sort_unstable();
    ranked.dedup();
    ranked
        .into_iter()
        .take(MAX_LAN_CANDIDATES)
        .map(|(_, ip)| ip)
        .collect()
}

/// Ranks active physical NICs, active Thunderbolt Bridge, and overlay VPN IPv4 candidates by
/// `(rank, ip)`, keeping `bridge0` (rank `0`) strictly first, RFC 1918 NICs (rank `1`) next,
/// and overlay VPN (rank `2`) last.
pub fn rank_lan_ipv4_candidates(inputs: &[LanIfaceCandidateInput<'_>]) -> Vec<Ipv4Addr> {
    rank_lan_ipv4_candidates_with_overlay(inputs, true)
}

/// Returns true if `addrs` contains an active Thunderbolt Bridge link-local IPv4 candidate.
pub fn has_active_thunderbolt_bridge_ipv4(addrs: &[Ipv4Addr]) -> bool {
    addrs.iter().copied().any(is_thunderbolt_link_local_ipv4)
}

/// Checks whether the local host currently has an active macOS Thunderbolt Bridge interface
/// with at least one usable IPv4 address (and `OPTION_VIBE_KVM_PREFER_TB_BRIDGE` enabled).
pub fn has_local_active_thunderbolt_bridge() -> bool {
    #[cfg(target_os = "macos")]
    {
        if !prefer_tb_bridge_enabled() {
            return false;
        }
        for iface in default_net::get_interfaces() {
            if !iface.is_up() || iface.is_loopback() || iface.is_point_to_point() || iface.is_tun()
            {
                continue;
            }
            if iface.name.starts_with("bridge")
                && crate::platform::macos::is_active_thunderbolt_bridge(&iface.name)
                && iface
                    .ipv4
                    .iter()
                    .any(|net| net.prefix_len < 32 && is_usable_tb_bridge_ipv4(net.addr))
            {
                return true;
            }
        }
        false
    }
    #[cfg(not(target_os = "macos"))]
    {
        false
    }
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct IfAddrEntry {
    pub name: String,
    pub is_up: bool,
    pub is_loopback: bool,
    pub is_point_to_point: bool,
    pub ipv4: Vec<(Ipv4Addr, u8)>,
    pub ipv6: Vec<Ipv6Addr>,
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
pub(crate) fn ipv4_prefix_len_from_mask_bytes(mask: [u8; 4]) -> u8 {
    u32::from_be_bytes(mask).leading_ones() as u8
}

#[cfg(target_os = "android")]
extern "C" {
    fn vibe_android_getifaddrs(ifap: *mut *mut hbb_common::libc::ifaddrs) -> hbb_common::libc::c_int;
    fn vibe_android_freeifaddrs(ifa: *mut hbb_common::libc::ifaddrs);
}

#[cfg(all(unix, any(target_os = "ios", target_os = "android", test)))]
pub(crate) fn enumerate_unix_ifaddrs() -> Vec<IfAddrEntry> {
    use hbb_common::libc;

    struct IfAddrsGuard(*mut libc::ifaddrs);
    impl Drop for IfAddrsGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                #[cfg(target_os = "android")]
                unsafe {
                    vibe_android_freeifaddrs(self.0);
                }
                #[cfg(not(target_os = "android"))]
                unsafe {
                    libc::freeifaddrs(self.0);
                }
            }
        }
    }

    let mut head: *mut libc::ifaddrs = std::ptr::null_mut();
    #[cfg(target_os = "android")]
    let rc = unsafe { vibe_android_getifaddrs(&mut head) };
    #[cfg(not(target_os = "android"))]
    let rc = unsafe { libc::getifaddrs(&mut head) };
    if rc != 0 || head.is_null() {
        return Vec::new();
    }
    let _guard = IfAddrsGuard(head);

    let mut entries: Vec<IfAddrEntry> = Vec::new();
    let mut name_to_idx: HashMap<String, usize> = HashMap::new();
    let mut cur = head;

    while !cur.is_null() {
        let ifa = unsafe { &*cur };
        cur = ifa.ifa_next;
        if ifa.ifa_name.is_null() {
            continue;
        }
        let name = unsafe { std::ffi::CStr::from_ptr(ifa.ifa_name) }
            .to_string_lossy()
            .into_owned();
        if name.is_empty() {
            continue;
        }
        let is_up = (ifa.ifa_flags & (libc::IFF_UP as u32)) != 0;
        let is_loopback = (ifa.ifa_flags & (libc::IFF_LOOPBACK as u32)) != 0;
        let is_point_to_point = (ifa.ifa_flags & (libc::IFF_POINTOPOINT as u32)) != 0;

        let idx = match name_to_idx.get(&name) {
            Some(&idx) => {
                let entry = &mut entries[idx];
                entry.is_up |= is_up;
                entry.is_loopback |= is_loopback;
                entry.is_point_to_point |= is_point_to_point;
                idx
            }
            None => {
                let idx = entries.len();
                name_to_idx.insert(name.clone(), idx);
                entries.push(IfAddrEntry {
                    name,
                    is_up,
                    is_loopback,
                    is_point_to_point,
                    ipv4: Vec::new(),
                    ipv6: Vec::new(),
                });
                idx
            }
        };

        if ifa.ifa_addr.is_null() {
            continue;
        }
        let family = unsafe { (*ifa.ifa_addr).sa_family as i32 };
        if family == libc::AF_INET {
            let sin = unsafe { std::ptr::read_unaligned(ifa.ifa_addr as *const libc::sockaddr_in) };
            let ip = Ipv4Addr::from(sin.sin_addr.s_addr.to_ne_bytes());
            let prefix_len = if ifa.ifa_netmask.is_null() {
                32
            } else {
                #[cfg(any(target_os = "macos", target_os = "ios", target_os = "freebsd"))]
                {
                    let sa_len = unsafe { (*ifa.ifa_netmask).sa_len as usize };
                    if sa_len <= 4 {
                        0
                    } else {
                        let copy_len = (sa_len - 4).min(4);
                        let mut mask_bytes = [0u8; 4];
                        let src = unsafe { (ifa.ifa_netmask as *const u8).add(4) };
                        unsafe {
                            std::ptr::copy_nonoverlapping(src, mask_bytes.as_mut_ptr(), copy_len);
                        }
                        ipv4_prefix_len_from_mask_bytes(mask_bytes)
                    }
                }
                #[cfg(not(any(target_os = "macos", target_os = "ios", target_os = "freebsd")))]
                {
                    let nm_family = unsafe { (*ifa.ifa_netmask).sa_family as i32 };
                    if nm_family == libc::AF_INET {
                        let nm = unsafe {
                            std::ptr::read_unaligned(ifa.ifa_netmask as *const libc::sockaddr_in)
                        };
                        ipv4_prefix_len_from_mask_bytes(nm.sin_addr.s_addr.to_ne_bytes())
                    } else {
                        32
                    }
                }
            };
            let pair = (ip, prefix_len);
            if !entries[idx].ipv4.contains(&pair) {
                entries[idx].ipv4.push(pair);
            }
        } else if family == libc::AF_INET6 {
            let sin6 =
                unsafe { std::ptr::read_unaligned(ifa.ifa_addr as *const libc::sockaddr_in6) };
            let mut octets = sin6.sin6_addr.s6_addr;
            // Clear BSD/Darwin kernel-embedded scope ID in link-local fe80::/10 addresses.
            if octets[0] == 0xfe && (octets[1] & 0xc0) == 0x80 {
                octets[2] = 0;
                octets[3] = 0;
            }
            let ip6 = Ipv6Addr::from(octets);
            if !entries[idx].ipv6.contains(&ip6) {
                entries[idx].ipv6.push(ip6);
            }
        }
    }

    entries
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
pub(crate) fn collect_lan_ipv4s_from_ifaddrs(
    entries: &[IfAddrEntry],
    include_overlay_vpn: bool,
) -> Vec<Ipv4Addr> {
    let mut inputs: Vec<LanIfaceCandidateInput<'_>> = Vec::new();
    for entry in entries {
        if !entry.is_up || entry.is_loopback {
            continue;
        }
        for &(ip, prefix_len) in &entry.ipv4 {
            inputs.push(LanIfaceCandidateInput {
                iface_name: &entry.name,
                is_up: true,
                is_loopback: false,
                is_point_to_point: entry.is_point_to_point,
                is_active_tb_bridge: false,
                ip,
                prefix_len,
            });
        }
    }
    rank_lan_ipv4_candidates_with_overlay(&inputs, include_overlay_vpn)
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
fn is_mobile_cellular_iface_name(lower: &str) -> bool {
    lower.starts_with("pdp_ip")
        || lower.starts_with("rmnet")
        || lower.starts_with("v4-rmnet")
        || lower.starts_with("ccmni")
        || lower.starts_with("wwan")
        || lower.starts_with("seth_lte")
        || lower.starts_with("clat")
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
fn is_mobile_wifi_iface_name(lower: &str) -> bool {
    lower.starts_with("en")
        || lower.starts_with("wlan")
        || lower.starts_with("swlan")
        || lower.starts_with("ap")
        || lower.starts_with("p2p-wlan")
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
fn is_mobile_ethernet_iface_name(lower: &str) -> bool {
    lower.starts_with("eth") || lower.starts_with("usb") || lower.starts_with("rndis")
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
pub(crate) fn classify_ios_iface_kind(iface_name: &str, is_point_to_point: bool) -> &'static str {
    let lower = iface_name.trim().to_ascii_lowercase();
    if is_mobile_wifi_iface_name(&lower) {
        "wifi"
    } else if is_mobile_cellular_iface_name(&lower) {
        "cellular"
    } else if is_mobile_ethernet_iface_name(&lower) {
        "ethernet"
    } else if lower.starts_with("utun")
        || lower.starts_with("tun")
        || lower.starts_with("ipsec")
        || lower.starts_with("wg")
        || lower.starts_with("tailscale")
        || is_virtual_proxy_or_tun_iface_name(&lower)
        || is_point_to_point
    {
        "tun"
    } else {
        "other"
    }
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
pub(crate) fn format_ios_egress_iface_summary(
    iface_name: &str,
    is_point_to_point: bool,
) -> Option<String> {
    let trimmed = iface_name.trim();
    if trimmed.is_empty()
        || trimmed
            .chars()
            .any(|c| c.is_whitespace() || c.is_control() || c == ':' || c == '.')
    {
        return None;
    }
    let kind = classify_ios_iface_kind(trimmed, is_point_to_point);
    Some(format!("{trimmed} ({kind})"))
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
pub(crate) fn build_ios_network_interface_overview(
    entries: &[IfAddrEntry],
    preferred_egress_ipv4: Option<Ipv4Addr>,
) -> (Option<String>, Vec<String>) {
    let mut physical_entries: Vec<(&IfAddrEntry, String)> = Vec::new();
    for entry in entries {
        if !entry.is_up || entry.is_loopback || is_virtual_proxy_or_tun_iface_name(&entry.name) {
            continue;
        }
        let lower = entry.name.trim().to_ascii_lowercase();
        let is_cellular = is_mobile_cellular_iface_name(&lower);
        if entry.is_point_to_point && !is_cellular {
            continue;
        }
        let has_usable_v4 = entry.ipv4.iter().any(|&(ip, prefix_len)| {
            is_usable_lan_candidate_on_iface(&entry.name, false, ip, prefix_len).is_some()
                || is_usable_public_stun_ipv4(ip)
                || (is_cellular && is_usable_lan_or_vpn_ipv4(ip).is_some())
        });
        let has_usable_v6 = entry.ipv6.iter().copied().any(is_public_unicast_ipv6);
        if has_usable_v4 || has_usable_v6 {
            let trimmed = entry.name.trim().to_owned();
            if !trimmed.is_empty() && !physical_entries.iter().any(|(_, n)| n == &trimmed) {
                physical_entries.push((entry, trimmed));
            }
        }
    }

    let mut physical_ifaces: Vec<String> = physical_entries
        .iter()
        .map(|(_, name)| name.clone())
        .collect();
    physical_ifaces.sort();
    physical_ifaces.truncate(4);

    let matched_physical = preferred_egress_ipv4.and_then(|egress_ip| {
        physical_entries
            .iter()
            .find(|(e, _)| e.ipv4.iter().any(|(ip, _)| *ip == egress_ip))
            .and_then(|(e, name)| format_ios_egress_iface_summary(name, e.is_point_to_point))
    });

    let egress_iface = matched_physical
        .or_else(|| {
            physical_entries
                .iter()
                .find(|(_, name)| is_mobile_wifi_iface_name(&name.to_ascii_lowercase()))
                .or_else(|| {
                    physical_entries
                        .iter()
                        .find(|(_, name)| is_mobile_ethernet_iface_name(&name.to_ascii_lowercase()))
                })
                .or_else(|| physical_entries.first())
                .and_then(|(e, name)| format_ios_egress_iface_summary(name, e.is_point_to_point))
        })
        .or_else(|| {
            preferred_egress_ipv4.and_then(|egress_ip| {
                entries
                    .iter()
                    .find(|e| {
                        e.is_up
                            && !e.is_loopback
                            && e.ipv4.iter().any(|(ip, _)| *ip == egress_ip)
                    })
                    .and_then(|e| format_ios_egress_iface_summary(&e.name, e.is_point_to_point))
            })
        });

    (egress_iface, physical_ifaces)
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
pub(crate) fn collect_public_ipv6_from_ifaddrs(entries: &[IfAddrEntry]) -> Vec<Ipv6Addr> {
    let mut found = Vec::new();
    for entry in entries {
        if !entry.is_up || entry.is_loopback || is_virtual_proxy_or_tun_iface_name(&entry.name) {
            continue;
        }
        for &ip in &entry.ipv6 {
            if is_public_unicast_ipv6(ip) && !found.contains(&ip) {
                found.push(ip);
            }
        }
    }
    found
}

/// Formats a sanitized outbound interface overview label (e.g. `"en0 (ethernet)"`, `"en1 (wifi)"`)
/// containing zero full IP or MAC address data.
#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub fn format_egress_iface_summary(
    iface_name: &str,
    if_type: default_net::interface::InterfaceType,
    is_tun: bool,
) -> Option<String> {
    let trimmed = iface_name.trim();
    if trimmed.is_empty()
        || trimmed
            .chars()
            .any(|c| c.is_whitespace() || c.is_control() || c == ':' || c == '.')
    {
        return None;
    }
    let kind = match if_type {
        default_net::interface::InterfaceType::Wireless80211 => "wifi",
        default_net::interface::InterfaceType::Ethernet
        | default_net::interface::InterfaceType::GigabitEthernet
        | default_net::interface::InterfaceType::FastEthernetT
        | default_net::interface::InterfaceType::FastEthernetFx
        | default_net::interface::InterfaceType::Ethernet3Megabit => "ethernet",
        default_net::interface::InterfaceType::Tunnel
        | default_net::interface::InterfaceType::Ppp => "tun",
        _ if is_tun || is_virtual_proxy_or_tun_iface_name(trimmed) => "tun",
        _ => "other",
    };
    Some(format!("{trimmed} ({kind})"))
}

pub fn collect_lan_ipv4s() -> Vec<Ipv4Addr> {
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let tb_enabled = prefer_tb_bridge_enabled();
        let interfaces = default_net::get_interfaces();
        let mut inputs: Vec<LanIfaceCandidateInput<'_>> = Vec::new();
        for iface in &interfaces {
            if !iface.is_up() || iface.is_loopback() {
                continue;
            }
            let p2p = iface.is_point_to_point() || iface.is_tun();
            #[cfg(target_os = "macos")]
            let is_active_tb_bridge = tb_enabled
                && !p2p
                && iface.name.starts_with("bridge")
                && crate::platform::macos::is_active_thunderbolt_bridge(&iface.name);
            #[cfg(not(target_os = "macos"))]
            let is_active_tb_bridge = {
                let _ = tb_enabled;
                false
            };
            for net in &iface.ipv4 {
                inputs.push(LanIfaceCandidateInput {
                    iface_name: &iface.name,
                    is_up: true,
                    is_loopback: false,
                    is_point_to_point: p2p,
                    is_active_tb_bridge,
                    ip: net.addr,
                    prefix_len: net.prefix_len,
                });
            }
        }
        let include_overlay_vpn = super::tailscale::config::load_config().policy_enum()
            != super::tailscale::config::VibeTailscalePolicy::Off;
        rank_lan_ipv4_candidates_with_overlay(&inputs, include_overlay_vpn)
    }
    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        let entries = enumerate_unix_ifaddrs();
        let include_overlay_vpn = super::tailscale::config::load_config().policy_enum()
            != super::tailscale::config::VibeTailscalePolicy::Off;
        collect_lan_ipv4s_from_ifaddrs(&entries, include_overlay_vpn)
    }
}

/// Collects a sanitized summary of the primary physical outbound interface and up to 4 active
/// physical interfaces with usable IPv4/IPv6 addresses (zero full IP / zero MAC).
pub fn collect_network_interface_overview() -> (Option<String>, Vec<String>) {
    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        let entries = enumerate_unix_ifaddrs();
        // Kernel route lookup (UDP connect sends zero packets) identifies preferred egress IPv4.
        let preferred_egress_ipv4 = std::net::UdpSocket::bind("0.0.0.0:0")
            .ok()
            .and_then(|sock| {
                sock.connect("1.1.1.1:443").ok()?;
                match sock.local_addr().ok()?.ip() {
                    IpAddr::V4(v4) => Some(v4),
                    IpAddr::V6(_) => None,
                }
            });
        build_ios_network_interface_overview(&entries, preferred_egress_ipv4)
    }
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let interfaces = default_net::get_interfaces();
        let mut physical_entries: Vec<(bool, String, default_net::interface::InterfaceType)> =
            Vec::new();
        for iface in &interfaces {
            if !iface.is_up()
                || iface.is_loopback()
                || iface.is_point_to_point()
                || iface.is_tun()
                || is_virtual_proxy_or_tun_iface_name(&iface.name)
            {
                continue;
            }
            let has_usable_v4 = iface.ipv4.iter().any(|net| {
                is_usable_lan_candidate_on_iface(&iface.name, false, net.addr, net.prefix_len)
                    .is_some()
                    || is_usable_public_stun_ipv4(net.addr)
            });
            let has_usable_v6 = iface
                .ipv6
                .iter()
                .any(|net| is_public_unicast_ipv6(net.addr));
            if has_usable_v4 || has_usable_v6 {
                let name = iface.name.trim().to_owned();
                if !name.is_empty() && !physical_entries.iter().any(|(_, n, _)| n == &name) {
                    physical_entries.push((iface.gateway.is_some(), name, iface.if_type));
                }
            }
        }

        let mut physical_ifaces: Vec<String> = physical_entries
            .iter()
            .map(|(_, name, _)| name.clone())
            .collect();
        physical_ifaces.sort();
        physical_ifaces.truncate(4);

        let default_iface = default_net::get_default_interface().ok();
        let egress_iface = default_iface
            .as_ref()
            .filter(|def| !def.is_tun() && !is_virtual_proxy_or_tun_iface_name(&def.name))
            .and_then(|def| format_egress_iface_summary(&def.name, def.if_type, false))
            .or_else(|| {
                physical_entries
                    .iter()
                    .find(|(has_gw, _, _)| *has_gw)
                    .or_else(|| physical_entries.first())
                    .and_then(|(_, name, if_type)| {
                        format_egress_iface_summary(name, *if_type, false)
                    })
            })
            .or_else(|| {
                default_iface
                    .as_ref()
                    .and_then(|def| format_egress_iface_summary(&def.name, def.if_type, def.is_tun()))
            });

        (egress_iface, physical_ifaces)
    }
}

pub fn collect_lan_candidates(port: u16) -> Vec<SocketAddr> {
    if port == 0 {
        return Vec::new();
    }
    collect_lan_ipv4s()
        .into_iter()
        .map(|ip| SocketAddr::new(IpAddr::V4(ip), port))
        .collect()
}

pub async fn discover_public_ipv6() -> Vec<Ipv6Addr> {
    let mut addrs = Vec::new();
    // Kernel route lookup (UDP connect sends zero packets) identifies the preferred egress v6 IP.
    if let Ok(sock) = UdpSocket::bind("[::]:0").await {
        if sock.connect("[2606:4700:4700::1111]:443").await.is_ok() {
            if let Ok(SocketAddr::V6(local)) = sock.local_addr() {
                if is_public_unicast_ipv6(*local.ip()) {
                    addrs.push(*local.ip());
                }
            }
        }
    }

    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        if let Ok(iface_v6) = tokio::task::spawn_blocking(|| {
            let mut found = Vec::new();
            for iface in default_net::get_interfaces() {
                if !iface.is_up()
                    || iface.is_loopback()
                    || is_virtual_proxy_or_tun_iface_name(&iface.name)
                {
                    continue;
                }
                for net in &iface.ipv6 {
                    if is_public_unicast_ipv6(net.addr) {
                        found.push(net.addr);
                    }
                }
            }
            found
        })
        .await
        {
            for ip in iface_v6 {
                if !addrs.contains(&ip) {
                    addrs.push(ip);
                }
            }
        }
    }

    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        if let Ok(iface_v6) =
            tokio::task::spawn_blocking(|| collect_public_ipv6_from_ifaddrs(&enumerate_unix_ifaddrs()))
                .await
        {
            for ip in iface_v6 {
                if !addrs.contains(&ip) {
                    addrs.push(ip);
                }
            }
        }
    }

    addrs.truncate(4);
    addrs
}

fn numeric_stun_targets() -> Vec<SocketAddr> {
    let parsed = DEFAULT_NUMERIC_STUN_ADDRS
        .iter()
        .filter_map(|s| s.parse::<SocketAddr>().ok());
    filter_stun_targets(parsed).0
}

async fn resolve_stun_hosts_doh_fallback(hosts: &[&str], budget: Duration) -> Vec<SocketAddr> {
    let Ok(client) = reqwest::Client::builder()
        .timeout(budget)
        .no_proxy()
        .build()
    else {
        return Vec::new();
    };
    let (tx, mut rx) = mpsc::channel::<Vec<SocketAddr>>(hosts.len().saturating_mul(2).max(1));
    for &host_port in hosts.iter().take(3) {
        let Some((host, port_str)) = host_port.rsplit_once(':') else {
            continue;
        };
        let Ok(port) = port_str.parse::<u16>() else {
            continue;
        };
        for url in [
            format!("https://223.5.5.5/resolve?name={host}&type=A"),
            format!("https://1.1.1.1/dns-query?name={host}&type=A"),
        ] {
            let cli = client.clone();
            let tx_c = tx.clone();
            tokio::spawn(async move {
                let res = time::timeout(
                    budget,
                    cli.get(&url).header("Accept", "application/dns-json").send(),
                )
                .await;
                if let Ok(Ok(resp)) = res {
                    if resp.status().is_success() {
                        if let Ok(body) = time::timeout(budget, resp.text()).await {
                            if let Ok(text) = body {
                                let addrs = parse_doh_a_records(&text, port);
                                if !addrs.is_empty() {
                                    let _ = tx_c.send(addrs).await;
                                }
                            }
                        }
                    }
                }
            });
        }
    }
    drop(tx);

    let mut all = Vec::new();
    let deadline = time::Instant::now() + budget;
    while all.len() < 4 {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            break;
        }
        match time::timeout(rem, rx.recv()).await {
            Ok(Some(batch)) => all.extend(batch),
            Ok(None) | Err(_) => break,
        }
    }
    filter_stun_targets(all).0
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
fn resolve_literal_via_getaddrinfo(ip_literal: &str, port: u16) -> Vec<SocketAddr> {
    use hbb_common::libc;
    use std::ffi::CString;

    let Ok(node) = CString::new(ip_literal) else {
        return Vec::new();
    };
    let Ok(service) = CString::new(port.to_string()) else {
        return Vec::new();
    };

    // SAFETY: `addrinfo` is a C POD struct; leaving `ai_flags = 0` (without `AI_NUMERICHOST`)
    // allows Apple Darwin's `libinfo` to synthesize NAT64 IPv6 addresses from IPv4 literals.
    let mut hints: libc::addrinfo = unsafe { std::mem::zeroed() };
    hints.ai_family = libc::AF_UNSPEC;
    hints.ai_socktype = libc::SOCK_DGRAM;
    hints.ai_flags = 0;

    let mut res: *mut libc::addrinfo = std::ptr::null_mut();
    let rc = unsafe { libc::getaddrinfo(node.as_ptr(), service.as_ptr(), &hints, &mut res) };
    if rc != 0 || res.is_null() {
        return Vec::new();
    }

    struct AddrInfoGuard(*mut libc::addrinfo);
    impl Drop for AddrInfoGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { libc::freeaddrinfo(self.0) };
            }
        }
    }
    let _guard = AddrInfoGuard(res);

    let mut out = Vec::new();
    let mut cur = res;
    while !cur.is_null() {
        let ai = unsafe { &*cur };
        cur = ai.ai_next;
        if ai.ai_addr.is_null() {
            continue;
        }
        if ai.ai_family == libc::AF_INET6 {
            let sin6 =
                unsafe { std::ptr::read_unaligned(ai.ai_addr as *const libc::sockaddr_in6) };
            let ip6 = Ipv6Addr::from(sin6.sin6_addr.s6_addr);
            let p = u16::from_be(sin6.sin6_port);
            out.push(SocketAddr::V6(SocketAddrV6::new(ip6, p, 0, 0)));
        } else if ai.ai_family == libc::AF_INET {
            let sin = unsafe { std::ptr::read_unaligned(ai.ai_addr as *const libc::sockaddr_in) };
            let ip4 = Ipv4Addr::from(sin.sin_addr.s_addr.to_ne_bytes());
            let p = u16::from_be(sin.sin_port);
            out.push(SocketAddr::V4(SocketAddrV4::new(ip4, p)));
        }
    }
    out
}

/// Discovers an active RFC 7050 / RFC 6052 `/96` NAT64 prefix on IPv6-only networks.
/// On Apple platforms, first probes Darwin's local `getaddrinfo` literal synthesis (0ms DNS),
/// then falls back to RFC 7050 `ipv4only.arpa` resolution.
pub async fn discover_nat64_prefix() -> Option<[u8; 12]> {
    let expected = [RFC7050_IPV4ONLY_WKA_1, RFC7050_IPV4ONLY_WKA_2];

    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        let literal_res = time::timeout(
            NAT64_DISCOVERY_TIMEOUT,
            tokio::task::spawn_blocking(|| {
                let mut addrs = resolve_literal_via_getaddrinfo("192.0.0.170", 3478);
                addrs.extend(resolve_literal_via_getaddrinfo("192.0.0.171", 3478));
                addrs
            }),
        )
        .await;
        if let Ok(Ok(addrs)) = literal_res {
            if let Some(prefix) = extract_nat64_prefix_96(&addrs, &expected) {
                return Some(prefix);
            }
        }
    }

    if let Ok(Ok(iter)) =
        time::timeout(NAT64_DISCOVERY_TIMEOUT, tokio::net::lookup_host("ipv4only.arpa:80")).await
    {
        let addrs: Vec<SocketAddr> = iter.collect();
        if let Some(prefix) = extract_nat64_prefix_96(&addrs, &expected) {
            return Some(prefix);
        }
    }

    None
}

fn is_route_unreachable_err(err: &std::io::Error) -> bool {
    if err.kind() == std::io::ErrorKind::AddrNotAvailable {
        return true;
    }
    #[cfg(unix)]
    {
        use hbb_common::libc;
        matches!(
            err.raw_os_error(),
            Some(
                libc::ENETUNREACH
                    | libc::EHOSTUNREACH
                    | libc::EADDRNOTAVAIL
                    | libc::EAFNOSUPPORT
            )
        )
    }
    #[cfg(not(unix))]
    {
        false
    }
}

async fn resolve_fallback_stun_targets(
    extra_tx: mpsc::Sender<SocketAddr>,
    nat64_prefix: Option<[u8; 12]>,
) {
    let (dns_tx, mut dns_rx) = mpsc::channel::<Vec<SocketAddr>>(DEFAULT_STUN_HOSTS.len());
    for &host in DEFAULT_STUN_HOSTS {
        let tx = dns_tx.clone();
        tokio::spawn(async move {
            let resolved = match time::timeout(STUN_RESOLVE_TIMEOUT, tokio::net::lookup_host(host))
                .await
            {
                Ok(Ok(iter)) => iter.collect::<Vec<_>>(),
                _ => Vec::new(),
            };
            let _ = tx.send(resolved).await;
        });
    }
    drop(dns_tx);

    let mut raw_addrs = Vec::new();
    let fast_deadline = time::Instant::now() + STUN_RESOLVE_BUDGET;
    let hard_deadline = time::Instant::now() + STUN_RESOLVE_TIMEOUT;
    loop {
        let active_deadline = if raw_addrs.is_empty() {
            hard_deadline
        } else {
            fast_deadline
        };
        let rem = active_deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            break;
        }
        match time::timeout(rem, dns_rx.recv()).await {
            Ok(Some(batch)) => raw_addrs.extend(batch),
            Ok(None) | Err(_) => break,
        }
    }

    // When operating over NAT64, recover embedded IPv4 addresses from DNS64-synthesized AAAA records
    // matching our verified `/96` prefix so Fake-IP filtering & deduplication still apply uniformly.
    let mut normalized_v4: Vec<SocketAddr> = Vec::with_capacity(raw_addrs.len());
    for addr in raw_addrs {
        match addr {
            SocketAddr::V4(_) => normalized_v4.push(addr),
            SocketAddr::V6(sa6) => {
                if let Some(prefix) = nat64_prefix {
                    let octets = sa6.ip().octets();
                    if octets[0..12] == prefix {
                        let embedded_v4 =
                            Ipv4Addr::new(octets[12], octets[13], octets[14], octets[15]);
                        normalized_v4
                            .push(SocketAddr::V4(SocketAddrV4::new(embedded_v4, sa6.port())));
                    }
                }
            }
        }
    }

    let (valid_dns, fake_count) = filter_stun_targets(normalized_v4);
    for addr in &valid_dns {
        let target = maybe_synthesize_nat64_target(nat64_prefix, *addr);
        if extra_tx.send(target).await.is_err() {
            return;
        }
    }

    // Only invoke DoH fallback when DNS returned Fake-IPs and yielded fewer than 2 valid targets.
    if fake_count > 0 && valid_dns.len() < 2 {
        log::debug!(
            "vibe_p2p nat_probe: filtered fake_ip_count={}, valid_dns={}, running DoH fallback",
            fake_count,
            valid_dns.len()
        );
        let doh_targets =
            resolve_stun_hosts_doh_fallback(DEFAULT_STUN_HOSTS, STUN_DOH_TIMEOUT).await;
        for addr in doh_targets {
            let target = maybe_synthesize_nat64_target(nat64_prefix, addr);
            if extra_tx.send(target).await.is_err() {
                return;
            }
        }
    }
}

/// Fast single-socket STUN external address probe against verified numeric public STUN nodes,
/// with optional RFC 6052 `/96` NAT64 target synthesis when `socket` is bound to `[::]:0`.
/// Probes sequentially (one target at a time, 300ms per step, 1200ms total cap) so sequential
/// symmetric NATs (`EdmSeq`) consume only 1 port mapping instead of N, keeping L4 port
/// prediction centered with zero stride drift.
pub async fn probe_socket_external_addr_with_nat64(
    socket: &UdpSocket,
    nat64_prefix: Option<[u8; 12]>,
) -> Option<SocketAddr> {
    const PER_TARGET_WAIT: Duration = Duration::from_millis(300);
    let targets = numeric_stun_targets();
    if targets.is_empty() {
        return None;
    }

    let deadline = time::Instant::now() + SOCKET_EXTERNAL_PROBE_TIMEOUT;
    let mut pending: HashMap<[u8; 12], SocketAddr> = HashMap::with_capacity(targets.len());
    let mut buf = [0u8; 512];

    for raw_target in targets {
        let now = time::Instant::now();
        if now >= deadline {
            return None;
        }
        let target = maybe_synthesize_nat64_target(nat64_prefix, raw_target);
        let mut tx_id = [0u8; 12];
        rand::thread_rng().fill_bytes(&mut tx_id);
        let req = build_stun_binding_request(&tx_id);
        if socket.send_to(&req, target).await.is_err() {
            continue;
        }
        pending.insert(tx_id, target);

        let step_deadline = (now + PER_TARGET_WAIT).min(deadline);
        loop {
            let rem = step_deadline.saturating_duration_since(time::Instant::now());
            if rem.is_zero() {
                break;
            }
            match time::timeout(rem, socket.recv_from(&mut buf)).await {
                Ok(Ok((n, _from))) if n >= STUN_HEADER_LEN => {
                    let mut resp_tx = [0u8; 12];
                    resp_tx.copy_from_slice(&buf[8..20]);
                    if pending.contains_key(&resp_tx) {
                        if let Some(mapped) = parse_stun_binding_response(&buf[..n], &resp_tx) {
                            if mapped.port() > 0 {
                                if let IpAddr::V4(v4) = mapped.ip() {
                                    if is_usable_public_stun_ipv4(v4) {
                                        return Some(mapped);
                                    }
                                }
                            }
                        }
                    }
                }
                Ok(Ok(_)) => {}
                Ok(Err(_)) => return None,
                Err(_) => break,
            }
        }
    }
    None
}

/// Fast single-socket STUN external IPv4 address probe (native IPv4 socket).
#[allow(dead_code)]
pub async fn probe_socket_external_addr(socket: &UdpSocket) -> Option<SocketAddr> {
    probe_socket_external_addr_with_nat64(socket, None).await
}

async fn probe_socket_ipv6_stun_samples(
    socket: &UdpSocket,
    early_settle: Duration,
    retry_after: Duration,
    total_timeout: Duration,
) -> Vec<SocketAddr> {
    let targets = numeric_ipv6_stun_targets();
    if targets.is_empty() {
        return Vec::new();
    }

    let mut pending: HashMap<[u8; 12], SocketAddr> = HashMap::with_capacity(targets.len());
    for target in targets {
        let mut tx_id = [0u8; 12];
        rand::thread_rng().fill_bytes(&mut tx_id);
        let req = build_stun_binding_request(&tx_id);
        if socket.send_to(&req, target).await.is_ok() {
            pending.insert(tx_id, target);
        }
    }
    if pending.is_empty() {
        return Vec::new();
    }

    let started = Instant::now();
    let deadline = time::Instant::now() + total_timeout;
    let mut retried = false;
    let mut responded_servers: HashSet<SocketAddr> = HashSet::with_capacity(pending.len());
    let mut samples: Vec<SocketAddr> = Vec::with_capacity(pending.len());
    let mut buf = [0u8; 512];

    while !pending.is_empty() {
        let now = time::Instant::now();
        if now >= deadline {
            break;
        }
        if responded_servers.len() >= 2 && started.elapsed() >= early_settle {
            break;
        }

        let next_wait = if !retried {
            let retry_at = time::Instant::from_std(started) + retry_after;
            if now >= retry_at {
                retried = true;
                if responded_servers.len() < 2 {
                    for (tx_id, target) in &pending {
                        let req = build_stun_binding_request(tx_id);
                        let _ = socket.send_to(&req, target).await;
                    }
                }
                deadline.saturating_duration_since(now)
            } else {
                retry_at.saturating_duration_since(now)
            }
        } else {
            deadline.saturating_duration_since(now)
        };

        // Also cap sleep at `early_settle` once >=2 servers responded so we exit right at 250ms.
        let wait_cap = if responded_servers.len() >= 2 {
            let settle_at = time::Instant::from_std(started) + early_settle;
            next_wait.min(settle_at.saturating_duration_since(now))
        } else {
            next_wait
        };

        match time::timeout(wait_cap, socket.recv_from(&mut buf)).await {
            Ok(Ok((n, _from))) if n >= STUN_HEADER_LEN => {
                let mut tx_id = [0u8; 12];
                tx_id.copy_from_slice(&buf[8..20]);
                if let Some(target) = pending.get(&tx_id).copied() {
                    if let Some(mapped) = parse_stun_binding_response(&buf[..n], &tx_id) {
                        pending.remove(&tx_id);
                        if let SocketAddr::V6(sa6) = mapped {
                            if sa6.port() > 0 && is_public_unicast_ipv6(*sa6.ip()) {
                                responded_servers.insert(target);
                                samples.push(mapped);
                            }
                        }
                    }
                }
            }
            Ok(Ok(_)) => {}
            Ok(Err(_)) => break,
            Err(_) => {
                if responded_servers.len() >= 2 && started.elapsed() >= early_settle {
                    break;
                }
                if !retried && started.elapsed() >= retry_after {
                    retried = true;
                    if responded_servers.len() < 2 {
                        for (tx_id, target) in &pending {
                            let req = build_stun_binding_request(tx_id);
                            let _ = socket.send_to(&req, target).await;
                        }
                    }
                }
            }
        }
    }

    samples
}

/// Fast single-socket IPv6 STUN reflexive endpoint probe against pure-numeric IPv6 STUN servers.
/// Early-stops after >=2 distinct server responses once `250ms` have elapsed (hard cap `450ms`)
/// so dual-egress NPTv6 prefixes are captured without delaying Stage 1 TTFF.
pub async fn probe_socket_external_ipv6_addrs(socket: &UdpSocket) -> Vec<SocketAddr> {
    let samples = probe_socket_ipv6_stun_samples(
        socket,
        SOCKET_IPV6_STUN_EARLY_SETTLE,
        SOCKET_IPV6_STUN_RETRY_AFTER,
        SOCKET_IPV6_STUN_MAX_TIMEOUT,
    )
    .await;
    rank_reflexive_ipv6_endpoints(&samples, MAX_IPV6_REFLEXIVE_ADDRS)
}

/// Orthogonal IPv6 UDP STUN probe run concurrently inside `NatProfileCache::probe_and_store()`.
/// Detects IPv6 UDP reachability, NPTv6 prefix rewriting, and port preservation on `[::]:0`.
pub async fn probe_ipv6_udp_stun(local_v6_addrs: &[Ipv6Addr]) -> Ipv6StunProbeResult {
    if local_v6_addrs.is_empty() {
        return Ipv6StunProbeResult::default();
    }
    let Ok(socket) = UdpSocket::bind("[::]:0").await else {
        return Ipv6StunProbeResult::default();
    };
    let local_port = socket.local_addr().map(|a| a.port()).unwrap_or(0);
    let started = Instant::now();
    let samples = probe_socket_ipv6_stun_samples(
        &socket,
        IPV6_STUN_SETTLE_AFTER,
        IPV6_STUN_RETRY_AFTER,
        IPV6_STUN_PROBE_TIMEOUT,
    )
    .await;
    let res = summarize_ipv6_stun_samples(local_port, local_v6_addrs, &samples);
    log::info!(
        "vibe_p2p nat_probe_v6: reachable={} reflexive={} npt={} port_preserved={} samples={} elapsed_ms={}",
        res.udp_reachable,
        res.reflexive_addrs.len(),
        res.npt_detected,
        res.port_preserved,
        samples.len(),
        started.elapsed().as_millis()
    );
    res
}

async fn run_ipv4_stun_loop(
    socket: &UdpSocket,
    nat64_prefix: Option<[u8; 12]>,
) -> (UdpNatType, Vec<Ipv4Addr>, usize, bool) {
    // Probe verified numeric public STUN nodes immediately (0ms DNS wait, immune to ZTNA Fake-IP).
    let numeric_targets = numeric_stun_targets();
    let mut seen_ips: HashSet<IpAddr> = HashSet::new();
    let mut pending: HashMap<[u8; 12], (usize, SocketAddr)> =
        HashMap::with_capacity(numeric_targets.len() + DEFAULT_STUN_HOSTS.len());
    let mut send_idx: usize = 0;
    let mut route_err_count: usize = 0;

    for raw_target in numeric_targets {
        let target = maybe_synthesize_nat64_target(nat64_prefix, raw_target);
        if !seen_ips.insert(target.ip()) {
            continue;
        }
        let mut tx_id = [0u8; 12];
        rand::thread_rng().fill_bytes(&mut tx_id);
        let req = build_stun_binding_request(&tx_id);
        match socket.send_to(&req, target).await {
            Ok(_) => {
                pending.insert(tx_id, (send_idx, target));
                send_idx += 1;
            }
            Err(err) => {
                if is_route_unreachable_err(&err) {
                    route_err_count += 1;
                }
            }
        }
    }
    if pending.is_empty() {
        return (UdpNatType::UdpBlocked, Vec::new(), 0, route_err_count > 0);
    }

    let sent_ok_count = send_idx;
    let started = Instant::now();
    let deadline = time::Instant::now() + STUN_PROBE_TOTAL_TIMEOUT;
    let mut retried = false;
    let mut extra_rx: Option<mpsc::Receiver<SocketAddr>> = None;
    let mut samples: Vec<(usize, SocketAddr)> = Vec::new();
    let mut buf = [0u8; 512];

    while !pending.is_empty() || extra_rx.is_some() {
        let now = time::Instant::now();
        if now >= deadline {
            break;
        }
        if samples.len() >= DEFAULT_NUMERIC_STUN_ADDRS.len() {
            break;
        }
        // Hold briefly (550ms) after 3 fast replies so slower distinct-region STUN targets
        // (~280ms) can reveal secondary egress IPs on destination-hashed ECMP NAT pools.
        if samples.len() >= 3 && started.elapsed() >= STUN_MULTI_EGRESS_SETTLE {
            break;
        }
        if samples.len() >= 2 && started.elapsed() >= STUN_EARLY_SETTLE_AFTER {
            break;
        }

        let next_wait = if !retried {
            let retry_at = time::Instant::from_std(started) + STUN_RETRY_AFTER;
            if now >= retry_at {
                retried = true;
                for (tx_id, (_idx, target)) in &pending {
                    let req = build_stun_binding_request(tx_id);
                    let _ = socket.send_to(&req, target).await;
                }
                if samples.len() < 2 {
                    let (etx, erx) = mpsc::channel::<SocketAddr>(16);
                    tokio::spawn(resolve_fallback_stun_targets(etx, nat64_prefix));
                    extra_rx = Some(erx);
                }
                deadline.saturating_duration_since(now)
            } else {
                retry_at.saturating_duration_since(now)
            }
        } else {
            deadline.saturating_duration_since(now)
        };

        let recv_extra = async {
            if let Some(rx) = extra_rx.as_mut() {
                rx.recv().await
            } else {
                std::future::pending::<Option<SocketAddr>>().await
            }
        };

        tokio::select! {
            maybe_extra = recv_extra => {
                match maybe_extra {
                    Some(target) => {
                        if seen_ips.insert(target.ip()) {
                            let mut tx_id = [0u8; 12];
                            rand::thread_rng().fill_bytes(&mut tx_id);
                            let req = build_stun_binding_request(&tx_id);
                            if socket.send_to(&req, target).await.is_ok() {
                                pending.insert(tx_id, (send_idx, target));
                                send_idx += 1;
                            }
                        }
                    }
                    None => {
                        extra_rx = None;
                    }
                }
            }
            res = time::timeout(next_wait, socket.recv_from(&mut buf)) => {
                match res {
                    Ok(Ok((n, _from))) if n >= STUN_HEADER_LEN => {
                        let mut tx_id = [0u8; 12];
                        tx_id.copy_from_slice(&buf[8..20]);
                        if let Some(&(idx, _)) = pending.get(&tx_id) {
                            if let Some(mapped) = parse_stun_binding_response(&buf[..n], &tx_id) {
                                let valid_mapped = match mapped.ip() {
                                    IpAddr::V4(v4) => is_usable_public_stun_ipv4(v4),
                                    IpAddr::V6(_) => false,
                                };
                                pending.remove(&tx_id);
                                if valid_mapped {
                                    samples.push((idx, mapped));
                                } else {
                                    log::trace!("vibe_p2p nat_probe discarded non-public/fake mapped STUN addr");
                                }
                            }
                        }
                    }
                    Ok(Ok(_)) => {}
                    Ok(Err(_)) => break,
                    Err(_) => {
                        if !retried {
                            retried = true;
                            for (tx_id, (_idx, target)) in &pending {
                                let req = build_stun_binding_request(tx_id);
                                let _ = socket.send_to(&req, target).await;
                            }
                            if samples.len() < 2 {
                                let (etx, erx) = mpsc::channel::<SocketAddr>(16);
                                tokio::spawn(resolve_fallback_stun_targets(etx, nat64_prefix));
                                extra_rx = Some(erx);
                            }
                        } else {
                            break;
                        }
                    }
                }
            }
        }
    }

    let nat = classify_udp_nat_ordered(&samples);
    let external_ipv4s = rank_external_ipv4s(&samples);
    log::info!(
        "vibe_p2p nat_probe: udp_nat={} nat64={} sent={} samples={} egress_ips={} elapsed_ms={}",
        nat.as_wire_str(),
        nat64_prefix.is_some(),
        sent_ok_count,
        samples.len(),
        external_ipv4s.len(),
        started.elapsed().as_millis()
    );
    (nat, external_ipv4s, sent_ok_count, false)
}

pub async fn probe_udp_nat_single_socket() -> (UdpNatType, Vec<Ipv4Addr>, Option<[u8; 12]>) {
    let mut try_nat64 = false;

    match UdpSocket::bind("0.0.0.0:0").await {
        Ok(socket) => {
            let (nat, external_ipv4s, sent_ok, route_err) = run_ipv4_stun_loop(&socket, None).await;
            if sent_ok > 0 {
                return (nat, external_ipv4s, None);
            }
            if route_err || sent_ok == 0 {
                try_nat64 = true;
            }
        }
        Err(_) => {
            try_nat64 = true;
        }
    }

    if try_nat64 {
        if let Some(prefix) = discover_nat64_prefix().await {
            if let Ok(sock6) = UdpSocket::bind("[::]:0").await {
                let (nat, external_ipv4s, sent_ok, _) =
                    run_ipv4_stun_loop(&sock6, Some(prefix)).await;
                if sent_ok > 0 {
                    return (nat, external_ipv4s, Some(prefix));
                }
                log::info!(
                    "vibe_p2p nat_probe: nat64=true send_ok=0 udp_nat=udp_blocked (no route)"
                );
                return (UdpNatType::UdpBlocked, Vec::new(), Some(prefix));
            }
        }
        log::info!(
            "vibe_p2p nat_probe: ipv4_send_ok=0 nat64=false udp_nat=udp_blocked (no route)"
        );
    }

    (UdpNatType::UdpBlocked, Vec::new(), None)
}

struct ResetAtomicBoolOnDrop<'a>(&'a AtomicBool);

impl Drop for ResetAtomicBoolOnDrop<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
    }
}

pub struct NatProfileCache {
    entry: RwLock<Option<LocalNatProfile>>,
    ttl: Duration,
    negative_ttl: Duration,
    stale: AtomicBool,
    generation: AtomicU64,
    refreshing: AtomicBool,
    probe_lock: TokioMutex<()>,
}

impl NatProfileCache {
    pub fn new() -> Self {
        Self::with_ttls(NAT_CACHE_TTL, NAT_NEGATIVE_CACHE_TTL)
    }

    pub fn with_ttls(ttl: Duration, negative_ttl: Duration) -> Self {
        Self {
            entry: RwLock::new(None),
            ttl,
            negative_ttl,
            stale: AtomicBool::new(false),
            generation: AtomicU64::new(0),
            refreshing: AtomicBool::new(false),
            probe_lock: TokioMutex::new(()),
        }
    }

    fn effective_ttl(&self, profile: &LocalNatProfile) -> Duration {
        if matches!(profile.udp_nat, UdpNatType::Unknown | UdpNatType::UdpBlocked) {
            if !profile.ipv6_udp_reachable && profile.ipv6_addrs.is_empty() {
                self.negative_ttl
            } else {
                NAT_PARTIAL_NEGATIVE_CACHE_TTL
                    .min(self.ttl)
                    .max(self.negative_ttl)
            }
        } else {
            self.ttl
        }
    }

    fn is_fresh(&self, profile: &LocalNatProfile) -> bool {
        !self.stale.load(Ordering::Acquire) && profile.probed_at.elapsed() < self.effective_ttl(profile)
    }

    pub fn cached(&self) -> Option<LocalNatProfile> {
        let guard = self.entry.read().unwrap_or_else(|e| e.into_inner());
        guard.as_ref().filter(|p| self.is_fresh(p)).cloned()
    }

    /// Returns the last probed profile even if its TTL has expired or it was marked stale.
    pub fn snapshot_stale_ok(&self) -> Option<LocalNatProfile> {
        let guard = self.entry.read().unwrap_or_else(|e| e.into_inner());
        guard.clone()
    }

    /// Non-blocking stale-while-revalidate snapshot with single-flight background refresh.
    /// Never blocks the signaling or `offer -> answer` critical path on DNS/STUN I/O.
    pub fn snapshot_and_refresh_bg(&'static self) -> LocalNatProfile {
        let (snapshot, needs_refresh) = {
            let guard = self.entry.read().unwrap_or_else(|e| e.into_inner());
            match guard.as_ref() {
                Some(p) if self.is_fresh(p) => (p.clone(), false),
                Some(p) => (p.clone(), true),
                None => (LocalNatProfile::default(), true),
            }
        };
        if needs_refresh && !self.refreshing.swap(true, Ordering::AcqRel) {
            if let Ok(handle) = tokio::runtime::Handle::try_current() {
                handle.spawn(async move {
                    let _reset = ResetAtomicBoolOnDrop(&self.refreshing);
                    let _ = self.probe_and_store().await;
                });
            } else if std::thread::Builder::new()
                .name("vr-nat-probe".to_owned())
                .spawn(move || {
                    let _reset = ResetAtomicBoolOnDrop(&self.refreshing);
                    if let Ok(rt) = tokio::runtime::Builder::new_current_thread()
                        .enable_all()
                        .build()
                    {
                        let _ = rt.block_on(self.probe_and_store());
                    }
                })
                .is_err()
            {
                self.refreshing.store(false, Ordering::Release);
            }
        }
        snapshot
    }

    /// Softly marks the cache stale and bumps the monotonic generation counter while keeping
    /// the last known snapshot readable for non-blocking stale-while-revalidate callers.
    pub fn mark_stale(&self) {
        self.generation.fetch_add(1, Ordering::AcqRel);
        self.stale.store(true, Ordering::Release);
    }

    #[cfg(test)]
    pub fn generation(&self) -> u64 {
        self.generation.load(Ordering::Acquire)
    }

    async fn probe_and_store(&self) -> LocalNatProfile {
        // Single-flight across all callers (explicit `get_or_probe` and background SWR alike):
        // concurrent callers coalesce onto the in-flight probe instead of firing duplicate STUN bursts.
        let _probe_guard = self.probe_lock.lock().await;
        if let Some(fresh) = self.cached() {
            return fresh;
        }
        let started_gen = self.generation.load(Ordering::Acquire);

        let (
            (udp_nat, external_ipv4s, nat64_prefix),
            (ipv6_addrs, ipv6_stun, ipv6_stun_probed),
            (lan_ipv4s, egress_iface, physical_ifaces),
            gateway_ext_ipv4,
        ) = tokio::join!(
            probe_udp_nat_single_socket(),
            async {
                let addrs = discover_public_ipv6().await;
                if addrs.is_empty() {
                    (addrs, Ipv6StunProbeResult::default(), false)
                } else {
                    let res = probe_ipv6_udp_stun(&addrs).await;
                    (addrs, res, true)
                }
            },
            async {
                tokio::task::spawn_blocking(|| {
                    let lan = collect_lan_ipv4s();
                    let (egress, phys) = collect_network_interface_overview();
                    (lan, egress, phys)
                })
                .await
                .unwrap_or_else(|_| (Vec::new(), None, Vec::new()))
            },
            super::upnp::probe_gateway_external_ipv4(),
        );
        let external_ipv4 = external_ipv4s.first().copied();
        let upnp_available = gateway_ext_ipv4
            .is_some_and(|ext_ip| super::upnp::verify_mapping_not_cgnat(ext_ip, external_ipv4));
        let profile = LocalNatProfile {
            udp_nat,
            external_ipv4,
            external_ipv4s,
            nat64_prefix,
            ipv6_addrs,
            ipv6_reflexive_addrs: ipv6_stun.reflexive_addrs,
            ipv6_udp_reachable: ipv6_stun.udp_reachable,
            ipv6_port_preserved: ipv6_stun.port_preserved,
            ipv6_npt_detected: ipv6_stun.npt_detected,
            ipv6_stun_probed,
            lan_ipv4s,
            upnp_available,
            egress_iface,
            physical_ifaces,
            probed_at: Instant::now(),
        };
        self.store_if_current(started_gen, profile)
    }

    /// Stores `profile` only if no newer `mark_stale()` generation superseded `started_gen`,
    /// preventing an earlier transitional-route probe from clobbering a fresher profile.
    fn store_if_current(&self, started_gen: u64, profile: LocalNatProfile) -> LocalNatProfile {
        let mut guard = self.entry.write().unwrap_or_else(|e| e.into_inner());
        if self.generation.load(Ordering::Acquire) == started_gen {
            *guard = Some(profile.clone());
            self.stale.store(false, Ordering::Release);
            profile
        } else if guard.is_none() {
            *guard = Some(profile.clone());
            profile
        } else {
            guard.clone().unwrap_or(profile)
        }
    }

    pub async fn get_or_probe(&self) -> LocalNatProfile {
        if let Some(cached) = self.cached() {
            return cached;
        }
        self.probe_and_store().await
    }
}

impl Default for NatProfileCache {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn build_mock_stun_response(
        tx_id: &[u8; 12],
        attr_type: u16,
        addr: SocketAddr,
        xored: bool,
    ) -> Vec<u8> {
        let mut attr_val = Vec::new();
        attr_val.push(0);
        let port = if xored {
            addr.port() ^ ((STUN_MAGIC_COOKIE >> 16) as u16)
        } else {
            addr.port()
        };
        match addr.ip() {
            IpAddr::V4(v4) => {
                attr_val.push(0x01);
                attr_val.extend_from_slice(&port.to_be_bytes());
                let mut octets = v4.octets();
                if xored {
                    let cookie = STUN_MAGIC_COOKIE.to_be_bytes();
                    for i in 0..4 {
                        octets[i] ^= cookie[i];
                    }
                }
                attr_val.extend_from_slice(&octets);
            }
            IpAddr::V6(v6) => {
                attr_val.push(0x02);
                attr_val.extend_from_slice(&port.to_be_bytes());
                let mut octets = v6.octets();
                if xored {
                    let mut mask = [0u8; 16];
                    mask[0..4].copy_from_slice(&STUN_MAGIC_COOKIE.to_be_bytes());
                    mask[4..16].copy_from_slice(tx_id);
                    for i in 0..16 {
                        octets[i] ^= mask[i];
                    }
                }
                attr_val.extend_from_slice(&octets);
            }
        }
        let body_len = 4 + attr_val.len();
        let mut pkt = Vec::with_capacity(STUN_HEADER_LEN + body_len);
        pkt.extend_from_slice(&STUN_BINDING_SUCCESS.to_be_bytes());
        pkt.extend_from_slice(&(body_len as u16).to_be_bytes());
        pkt.extend_from_slice(&STUN_MAGIC_COOKIE.to_be_bytes());
        pkt.extend_from_slice(tx_id);
        pkt.extend_from_slice(&attr_type.to_be_bytes());
        pkt.extend_from_slice(&(attr_val.len() as u16).to_be_bytes());
        pkt.extend_from_slice(&attr_val);
        pkt
    }

    #[test]
    fn stun_binding_request_and_response_ipv4_ipv6_and_tx_validation() {
        let tx_id = [1u8, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
        let req = build_stun_binding_request(&tx_id);
        assert_eq!(req.len(), 20);
        assert_eq!(&req[0..2], &STUN_BINDING_REQUEST.to_be_bytes());
        assert_eq!(&req[4..8], &STUN_MAGIC_COOKIE.to_be_bytes());
        assert_eq!(&req[8..20], &tx_id);

        let v4: SocketAddr = "203.0.113.42:54321".parse().unwrap();
        let xor_v4 = build_mock_stun_response(&tx_id, ATTR_XOR_MAPPED_ADDRESS, v4, true);
        assert_eq!(parse_stun_binding_response(&xor_v4, &tx_id), Some(v4));

        let mapped_v4 = build_mock_stun_response(&tx_id, ATTR_MAPPED_ADDRESS, v4, false);
        assert_eq!(parse_stun_binding_response(&mapped_v4, &tx_id), Some(v4));

        let v6: SocketAddr = "[2001:4860:4860::8888]:41234".parse().unwrap();
        let xor_v6 = build_mock_stun_response(&tx_id, ATTR_XOR_MAPPED_ADDRESS, v6, true);
        assert_eq!(parse_stun_binding_response(&xor_v6, &tx_id), Some(v6));

        let mapped_v6 = build_mock_stun_response(&tx_id, ATTR_MAPPED_ADDRESS, v6, false);
        assert_eq!(parse_stun_binding_response(&mapped_v6, &tx_id), Some(v6));

        // Transaction ID mismatch must be rejected.
        let wrong_tx = [9u8; 12];
        assert_eq!(parse_stun_binding_response(&xor_v4, &wrong_tx), None);
    }

    #[test]
    fn classify_udp_nat_variants() {
        let s = |port: u16| SocketAddr::new(IpAddr::V4(Ipv4Addr::new(198, 51, 100, 1)), port);

        assert_eq!(classify_udp_nat(&[]), UdpNatType::UdpBlocked);
        assert_eq!(classify_udp_nat(&[s(50000)]), UdpNatType::Unknown);
        assert_eq!(classify_udp_nat(&[s(50000), s(50000)]), UdpNatType::Eim);
        assert_eq!(
            classify_udp_nat(&[s(50000), s(50001), s(50002)]),
            UdpNatType::EdmSeq { stride: 1 }
        );
        assert_eq!(
            classify_udp_nat(&[s(50010), s(50008), s(50006)]),
            UdpNatType::EdmSeq { stride: -2 }
        );
        assert_eq!(
            classify_udp_nat(&[s(50000), s(50001), s(61234)]),
            UdpNatType::EdmRand
        );
        // RFC 5780 §4.3: multi-egress NAT pool preserving port across different external IPs
        // is Endpoint-Dependent (`EdmRand`), never `Eim` or `EdmSeq`.
        let s_other_ip =
            |port: u16| SocketAddr::new(IpAddr::V4(Ipv4Addr::new(198, 51, 100, 2)), port);
        assert_eq!(
            classify_udp_nat(&[s(50000), s_other_ip(50000)]),
            UdpNatType::EdmRand
        );
        assert_eq!(
            classify_udp_nat(&[s(50000), s_other_ip(50001)]),
            UdpNatType::EdmRand
        );
        assert_eq!(
            classify_udp_nat(&[s(40000), s(55123)]),
            UdpNatType::EdmRand
        );

        // P1-1: Cross-region STUN arrival reordering (CN 30ms -> CN 35ms -> Global 170ms)
        assert_eq!(
            classify_udp_nat_ordered(&[(0, s(50000)), (2, s(50002)), (1, s(50001))]),
            UdpNatType::EdmSeq { stride: 1 }
        );
        // Fully reversed arrival order still yields +1 (never flipped to -1!)
        assert_eq!(
            classify_udp_nat_ordered(&[(2, s(50002)), (1, s(50001)), (0, s(50000))]),
            UdpNatType::EdmSeq { stride: 1 }
        );
        // Middle target packet loss reduces (50002 - 50000) / (2 - 0) == +1
        assert_eq!(
            classify_udp_nat_ordered(&[(0, s(50000)), (2, s(50002))]),
            UdpNatType::EdmSeq { stride: 1 }
        );
        // Indivisible gap diff -> EdmRand
        assert_eq!(
            classify_udp_nat_ordered(&[(0, s(50000)), (2, s(50003))]),
            UdpNatType::EdmRand
        );
    }

    #[test]
    fn lan_and_overlay_ipv4_filter_rejects_fake_ips() {
        // RFC 1918 LAN -> rank 1
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(10, 0, 1, 5)), Some(1));
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(172, 16, 0, 10)), Some(1));
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(192, 168, 1, 100)), Some(1));

        // Tailscale / CGNAT overlay -> rank 2
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(100, 64, 0, 1)), Some(2));
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(100, 127, 255, 254)), Some(2));

        // ZTNA Fake-IP & non-usable ranges -> None
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(6, 6, 1, 2)), None);
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(198, 18, 0, 1)), None);
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(198, 19, 255, 1)), None);
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(169, 254, 10, 20)), None);
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(127, 0, 0, 1)), None);
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(0, 0, 0, 0)), None);
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(224, 0, 0, 251)), None);
        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(1, 1, 1, 1)), None);
    }

    #[test]
    fn public_unicast_ipv6_filtering() {
        assert!(is_public_unicast_ipv6("2409:8a00:1234::1".parse().unwrap()));
        assert!(!is_public_unicast_ipv6("::1".parse().unwrap()));
        assert!(!is_public_unicast_ipv6("fe80::1".parse().unwrap()));
        assert!(!is_public_unicast_ipv6("fc00::1".parse().unwrap()));
        assert!(!is_public_unicast_ipv6("fd12:3456::1".parse().unwrap()));
        assert!(!is_public_unicast_ipv6("::ffff:192.0.2.1".parse().unwrap()));
        assert!(!is_public_unicast_ipv6("2001:db8::1".parse().unwrap()));
    }

    #[test]
    fn nat_profile_cache_negative_ttl_and_stale_while_revalidate() {
        let cache = NatProfileCache::with_ttls(Duration::from_secs(300), Duration::from_secs(15));

        // Offline/empty Unknown result uses short negative TTL (15s), not 300s.
        let offline = LocalNatProfile {
            udp_nat: UdpNatType::Unknown,
            external_ipv4: None,
            external_ipv4s: Vec::new(),
            ipv6_addrs: Vec::new(),
            lan_ipv4s: Vec::new(),
            upnp_available: false,
            probed_at: Instant::now() - Duration::from_secs(20),
            ..Default::default()
        };
        assert_eq!(cache.effective_ttl(&offline), Duration::from_secs(15));
        *cache.entry.write().unwrap() = Some(offline);
        assert!(cache.cached().is_none());

        // Valid probed result stays fresh within 300s and remains available stale-ok after 300s.
        let valid_stale = LocalNatProfile {
            udp_nat: UdpNatType::Eim,
            external_ipv4: Some(Ipv4Addr::new(198, 51, 100, 9)),
            external_ipv4s: vec![Ipv4Addr::new(198, 51, 100, 9)],
            ipv6_addrs: vec!["2409:8a00:1234::1".parse().unwrap()],
            lan_ipv4s: Vec::new(),
            upnp_available: true,
            probed_at: Instant::now() - Duration::from_secs(310),
            ..Default::default()
        };
        assert_eq!(cache.effective_ttl(&valid_stale), Duration::from_secs(300));
        *cache.entry.write().unwrap() = Some(valid_stale.clone());
        assert!(cache.cached().is_none());
        let stale = cache
            .snapshot_stale_ok()
            .expect("stale profile must remain readable for zero-block offer handling");
        assert_eq!(stale.udp_nat, UdpNatType::Eim);
        assert_eq!(stale.ipv6_addrs, valid_stale.ipv6_addrs);
        assert!(stale.upnp_available);
    }

    #[test]
    fn nat_profile_cache_mark_stale_preserves_snapshot_and_blocks_outdated_overwrite() {
        let cache = NatProfileCache::with_ttls(Duration::from_secs(300), Duration::from_secs(15));
        let fresh_eim = LocalNatProfile {
            udp_nat: UdpNatType::Eim,
            external_ipv4: Some(Ipv4Addr::new(198, 51, 100, 9)),
            external_ipv4s: vec![Ipv4Addr::new(198, 51, 100, 9)],
            ipv6_addrs: Vec::new(),
            lan_ipv4s: vec![Ipv4Addr::new(192, 168, 1, 10)],
            upnp_available: false,
            probed_at: Instant::now(),
            ..Default::default()
        };
        let gen0 = cache.generation();
        cache.store_if_current(gen0, fresh_eim.clone());
        assert!(cache.cached().is_some());

        // `mark_stale` preserves the existing snapshot for SWR readers while invalidating freshness.
        cache.mark_stale();
        assert!(cache.cached().is_none());
        let preserved = cache
            .snapshot_stale_ok()
            .expect("mark_stale must preserve last known snapshot");
        assert_eq!(preserved.udp_nat, UdpNatType::Eim);

        // An outdated in-flight probe from `gen0` must NOT overwrite the snapshot or clear `stale`.
        let transitional_unknown = LocalNatProfile {
            udp_nat: UdpNatType::Unknown,
            external_ipv4: None,
            external_ipv4s: Vec::new(),
            ipv6_addrs: Vec::new(),
            lan_ipv4s: Vec::new(),
            upnp_available: false,
            probed_at: Instant::now(),
            ..Default::default()
        };
        let _ = cache.store_if_current(gen0, transitional_unknown);
        assert!(cache.cached().is_none(), "stale probe must not clear stale flag");
        assert_eq!(
            cache.snapshot_stale_ok().unwrap().udp_nat,
            UdpNatType::Eim,
            "stale probe must not clobber existing valid snapshot"
        );

        // A probe started at the current generation updates and marks the cache fresh again.
        let gen1 = cache.generation();
        let settled_rand = LocalNatProfile {
            udp_nat: UdpNatType::EdmRand,
            external_ipv4: Some(Ipv4Addr::new(198, 51, 100, 44)),
            external_ipv4s: vec![Ipv4Addr::new(198, 51, 100, 44)],
            ipv6_addrs: Vec::new(),
            lan_ipv4s: vec![Ipv4Addr::new(10, 0, 0, 5)],
            upnp_available: false,
            probed_at: Instant::now(),
            ..Default::default()
        };
        cache.store_if_current(gen1, settled_rand);
        assert_eq!(cache.cached().unwrap().udp_nat, UdpNatType::EdmRand);
    }

    #[test]
    fn fake_ip_filtering_and_numeric_stun_defaults() {
        assert!(is_fake_ip_v4(Ipv4Addr::new(6, 6, 0, 1)));
        assert!(is_fake_ip_v4(Ipv4Addr::new(6, 6, 255, 254)));
        assert!(is_fake_ip_v4(Ipv4Addr::new(198, 18, 0, 1)));
        assert!(is_fake_ip_v4(Ipv4Addr::new(198, 19, 255, 254)));
        assert!(!is_fake_ip_v4(Ipv4Addr::new(162, 159, 207, 0)));
        assert!(!is_fake_ip_v4(Ipv4Addr::new(198, 51, 100, 1)));

        assert!(!is_usable_public_stun_ipv4(Ipv4Addr::new(6, 6, 1, 10)));
        assert!(!is_usable_public_stun_ipv4(Ipv4Addr::new(198, 18, 1, 1)));
        assert!(!is_usable_public_stun_ipv4(Ipv4Addr::new(10, 0, 0, 1)));
        assert!(!is_usable_public_stun_ipv4(Ipv4Addr::new(100, 64, 0, 1)));
        assert!(is_usable_public_stun_ipv4(Ipv4Addr::new(162, 159, 207, 0)));

        // Every configured numeric STUN node must parse and pass public STUN filtering.
        let numeric = numeric_stun_targets();
        assert_eq!(numeric.len(), DEFAULT_NUMERIC_STUN_ADDRS.len());
        assert_eq!(numeric[0], "162.159.207.0:3478".parse::<SocketAddr>().unwrap());

        let mixed: Vec<SocketAddr> = vec![
            "6.6.1.1:3478".parse().unwrap(),
            "198.18.0.2:3478".parse().unwrap(),
            "192.168.1.1:3478".parse().unwrap(),
            "162.159.207.0:3478".parse().unwrap(),
            "162.159.207.0:19302".parse().unwrap(), // duplicate IP deduplicated
            "74.125.250.129:19302".parse().unwrap(),
        ];
        let (valid, fake_cnt) = filter_stun_targets(mixed);
        assert_eq!(fake_cnt, 2);
        assert_eq!(
            valid,
            vec![
                "162.159.207.0:3478".parse::<SocketAddr>().unwrap(),
                "74.125.250.129:19302".parse::<SocketAddr>().unwrap(),
            ]
        );
    }

    #[test]
    fn doh_a_record_parsing_filters_fake_ips_and_non_a_records() {
        let json = r#"{
            "Status": 0,
            "Answer": [
                {"name": "stun.example.com.", "type": 5, "TTL": 60, "data": "alias.example.com."},
                {"name": "alias.example.com.", "type": 1, "TTL": 60, "data": "6.6.12.34"},
                {"name": "alias.example.com.", "type": 1, "TTL": 60, "data": "198.18.2.3"},
                {"name": "alias.example.com.", "type": 1, "TTL": 60, "data": "10.0.0.5"},
                {"name": "alias.example.com.", "type": 1, "TTL": 60, "data": "203.0.113.10"},
                {"name": "alias.example.com.", "type": 1, "TTL": 60, "data": "203.0.113.10"},
                {"name": "alias.example.com.", "type": 1, "TTL": 60, "data": "198.51.100.20"},
                {"name": "alias.example.com.", "type": 28, "TTL": 60, "data": "2001:db8::1"}
            ]
        }"#;
        let parsed = parse_doh_a_records(json, 3478);
        assert_eq!(
            parsed,
            vec![
                "203.0.113.10:3478".parse::<SocketAddr>().unwrap(),
                "198.51.100.20:3478".parse::<SocketAddr>().unwrap(),
            ]
        );
        assert!(parse_doh_a_records("not-json", 3478).is_empty());
        assert!(parse_doh_a_records(json, 0).is_empty());
    }

    #[test]
    fn rank_external_ipv4s_orders_by_frequency_and_first_seen_and_caps_at_six() {
        let ip = |a, b, c, d, p| SocketAddr::new(IpAddr::V4(Ipv4Addr::new(a, b, c, d)), p);
        let samples = vec![
            (0, ip(198, 51, 100, 1, 1000)),
            (1, ip(203, 0, 113, 2, 1001)),
            (2, ip(203, 0, 113, 2, 1002)),
            (3, ip(6, 6, 1, 1, 1003)),       // Fake-IP ignored
            (4, ip(198, 51, 100, 3, 1004)),
            (5, ip(198, 51, 100, 1, 1005)),  // ties count=2 with 203.0.113.2, seen first -> wins!
            (6, ip(198, 51, 100, 4, 1006)),
            (7, ip(198, 51, 100, 5, 1007)),
            (8, ip(198, 51, 100, 6, 1008)),
            (9, ip(198, 51, 100, 7, 1009)),
        ];
        let ranked = rank_external_ipv4s(&samples);
        assert_eq!(ranked.len(), 6);
        assert_eq!(ranked[0], Ipv4Addr::new(198, 51, 100, 1));
        assert_eq!(ranked[1], Ipv4Addr::new(203, 0, 113, 2));
        assert_eq!(ranked[2], Ipv4Addr::new(198, 51, 100, 3));
        assert_eq!(ranked[3], Ipv4Addr::new(198, 51, 100, 4));
        assert_eq!(ranked[4], Ipv4Addr::new(198, 51, 100, 5));
        assert_eq!(ranked[5], Ipv4Addr::new(198, 51, 100, 6));
    }

    #[test]
    fn virtual_tun_and_proxy_pseudo_ip_hygiene_preserves_tailscale_and_physical_lan() {
        // Proxy / ZTNA / link-local pseudo-IPs rejected everywhere
        assert!(is_proxy_tun_pseudo_ipv4(Ipv4Addr::new(6, 6, 0, 1)));
        assert!(is_proxy_tun_pseudo_ipv4(Ipv4Addr::new(198, 18, 0, 1)));
        assert!(is_proxy_tun_pseudo_ipv4(Ipv4Addr::new(198, 19, 255, 1)));
        assert!(is_proxy_tun_pseudo_ipv4(Ipv4Addr::new(169, 254, 1, 1)));
        assert!(is_proxy_tun_pseudo_ipv4(Ipv4Addr::new(10, 10, 10, 10)));
        assert!(!is_proxy_tun_pseudo_ipv4(Ipv4Addr::new(192, 168, 1, 20)));
        assert!(!is_proxy_tun_pseudo_ipv4(Ipv4Addr::new(100, 64, 1, 5)));

        assert_eq!(is_usable_lan_or_vpn_ipv4(Ipv4Addr::new(10, 10, 10, 10)), None);

        // Virtual interface name classification
        for v in [
            "utun3", "tun0", "tap0", "ppp0", "ipsec0", "awdl0", "llw0", "anpi0", "gif0", "stf0",
            "lo0", "bridge0", "vboxnet0", "vmnet8", "docker0", "veth123", "virbr0", "br-abc",
            "feth0", "vmenet0",
        ] {
            assert!(
                is_virtual_proxy_or_tun_iface_name(v),
                "expected {v} to be classified as virtual/TUN"
            );
        }
        assert!(!is_virtual_proxy_or_tun_iface_name("en0"));
        assert!(!is_virtual_proxy_or_tun_iface_name("en1"));
        assert!(!is_virtual_proxy_or_tun_iface_name("eth0"));

        // Interface-aware LAN / VPN candidate filtering
        assert_eq!(
            is_usable_lan_candidate_on_iface("en0", false, Ipv4Addr::new(192, 168, 1, 20), 24),
            Some(1)
        );
        // Tailscale / Headscale 100.64/10 on utun* MUST be preserved as rank 2
        assert_eq!(
            is_usable_lan_candidate_on_iface("utun3", true, Ipv4Addr::new(100, 64, 1, 5), 32),
            Some(2)
        );
        // Proxy/ZTNA RFC1918 pseudo-address on utun* or /32 MUST be rejected
        assert_eq!(
            is_usable_lan_candidate_on_iface("utun3", true, Ipv4Addr::new(10, 0, 0, 2), 32),
            None
        );
        assert_eq!(
            is_usable_lan_candidate_on_iface("en0", false, Ipv4Addr::new(10, 10, 10, 10), 24),
            None
        );
        assert_eq!(
            is_usable_lan_candidate_on_iface("en0", false, Ipv4Addr::new(10, 0, 0, 2), 32),
            None
        );
        assert_eq!(
            is_usable_lan_candidate_on_iface("awdl0", false, Ipv4Addr::new(192, 168, 2, 1), 24),
            None
        );
        assert_eq!(
            is_usable_lan_candidate_on_iface("llw0", false, Ipv4Addr::new(192, 168, 2, 2), 24),
            None
        );
        assert_eq!(
            is_usable_lan_candidate_on_iface("bridge0", false, Ipv4Addr::new(192, 168, 2, 3), 24),
            None
        );
        assert_eq!(
            is_usable_lan_candidate_on_iface("en0", false, Ipv4Addr::new(6, 6, 0, 1), 16),
            None
        );
        assert_eq!(
            is_usable_lan_candidate_on_iface("en0", false, Ipv4Addr::new(198, 18, 0, 1), 15),
            None
        );
        assert_eq!(
            is_usable_lan_candidate_on_iface("en0", false, Ipv4Addr::new(169, 254, 1, 1), 16),
            None
        );
    }

    #[test]
    fn format_egress_iface_summary_formats_cleanly_without_ip_or_mac() {
        use default_net::interface::InterfaceType;

        assert_eq!(
            format_egress_iface_summary("en0", InterfaceType::Ethernet, false),
            Some("en0 (ethernet)".to_owned())
        );
        assert_eq!(
            format_egress_iface_summary("en1", InterfaceType::Wireless80211, false),
            Some("en1 (wifi)".to_owned())
        );
        assert_eq!(
            format_egress_iface_summary("utun4", InterfaceType::Unknown, true),
            Some("utun4 (tun)".to_owned())
        );
        // Reject anything that looks like an IP/MAC/injection
        assert_eq!(
            format_egress_iface_summary("203.0.113.1", InterfaceType::Ethernet, false),
            None
        );
        assert_eq!(
            format_egress_iface_summary("aa:bb:cc:dd:ee:ff", InterfaceType::Ethernet, false),
            None
        );
        assert_eq!(
            format_egress_iface_summary("", InterfaceType::Ethernet, false),
            None
        );
    }

    #[test]
    fn thunderbolt_bridge_whitelist_priority_and_empty_bridge_rejection() {
        // Option parser defaults to enabled unless explicitly N / n / false / 0
        assert!(is_tb_bridge_option_enabled(""));
        assert!(is_tb_bridge_option_enabled("Y"));
        assert!(is_tb_bridge_option_enabled("true"));
        assert!(!is_tb_bridge_option_enabled("N"));
        assert!(!is_tb_bridge_option_enabled("n"));
        assert!(!is_tb_bridge_option_enabled("false"));
        assert!(!is_tb_bridge_option_enabled("0"));
        assert!(!is_tb_bridge_option_enabled("  N  "));

        // Link-local 169.254.0.0/16 excludes .0.0 and .255.255
        assert!(is_thunderbolt_link_local_ipv4(Ipv4Addr::new(169, 254, 12, 34)));
        assert!(!is_thunderbolt_link_local_ipv4(Ipv4Addr::new(169, 254, 0, 0)));
        assert!(!is_thunderbolt_link_local_ipv4(Ipv4Addr::new(169, 254, 255, 255)));
        assert!(!is_thunderbolt_link_local_ipv4(Ipv4Addr::new(192, 168, 1, 10)));

        // Active TB bridge gets rank 0 for both 169.254/16 and RFC 1918
        assert_eq!(
            is_usable_lan_candidate_on_iface_with_tb(
                "bridge0",
                false,
                Ipv4Addr::new(169, 254, 10, 20),
                16,
                true
            ),
            Some(0)
        );
        assert_eq!(
            is_usable_lan_candidate_on_iface_with_tb(
                "bridge0",
                false,
                Ipv4Addr::new(10, 99, 0, 2),
                24,
                true
            ),
            Some(0)
        );
        // Empty/unplugged bridge0 (is_active_tb_bridge = false) MUST still be rejected!
        assert_eq!(
            is_usable_lan_candidate_on_iface_with_tb(
                "bridge0",
                false,
                Ipv4Addr::new(169, 254, 10, 20),
                16,
                false
            ),
            None
        );
        assert_eq!(
            is_usable_lan_candidate_on_iface_with_tb(
                "bridge0",
                false,
                Ipv4Addr::new(192, 168, 2, 3),
                24,
                false
            ),
            None
        );
        // Non-bridge interface with 169.254/16 MUST still be rejected
        assert_eq!(
            is_usable_lan_candidate_on_iface_with_tb(
                "en0",
                false,
                Ipv4Addr::new(169, 254, 10, 20),
                16,
                false
            ),
            None
        );

        // Full physical NIC ranking: active bridge0 (rank 0) strictly before en0 & en1 (rank 1)
        // and Tailscale utun (rank 2), while empty bridge1 is dropped.
        let inputs = [
            LanIfaceCandidateInput {
                iface_name: "utun3",
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                is_active_tb_bridge: false,
                ip: Ipv4Addr::new(100, 64, 1, 5),
                prefix_len: 32,
            },
            LanIfaceCandidateInput {
                iface_name: "en1",
                is_up: true,
                is_loopback: false,
                is_point_to_point: false,
                is_active_tb_bridge: false,
                ip: Ipv4Addr::new(192, 168, 1, 55),
                prefix_len: 24,
            },
            LanIfaceCandidateInput {
                iface_name: "en0",
                is_up: true,
                is_loopback: false,
                is_point_to_point: false,
                is_active_tb_bridge: false,
                ip: Ipv4Addr::new(10, 0, 1, 20),
                prefix_len: 24,
            },
            LanIfaceCandidateInput {
                iface_name: "bridge1",
                is_up: true,
                is_loopback: false,
                is_point_to_point: false,
                is_active_tb_bridge: false,
                ip: Ipv4Addr::new(169, 254, 99, 99),
                prefix_len: 16,
            },
            LanIfaceCandidateInput {
                iface_name: "bridge0",
                is_up: true,
                is_loopback: false,
                is_point_to_point: false,
                is_active_tb_bridge: true,
                ip: Ipv4Addr::new(169, 254, 10, 20),
                prefix_len: 16,
            },
        ];
        let ranked = rank_lan_ipv4_candidates(&inputs);
        assert_eq!(
            ranked,
            vec![
                Ipv4Addr::new(169, 254, 10, 20), // rank 0: active Thunderbolt bridge0 FIRST
                Ipv4Addr::new(10, 0, 1, 20),     // rank 1: physical en0
                Ipv4Addr::new(192, 168, 1, 55),  // rank 1: physical en1 (non-default Wi-Fi preserved!)
                Ipv4Addr::new(100, 64, 1, 5),    // rank 2: overlay VPN
            ]
        );
        assert!(has_active_thunderbolt_bridge_ipv4(&ranked));
        assert!(!has_active_thunderbolt_bridge_ipv4(&ranked[1..]));

        let without_overlay = rank_lan_ipv4_candidates_with_overlay(&inputs, false);
        assert_eq!(
            without_overlay,
            vec![
                Ipv4Addr::new(169, 254, 10, 20),
                Ipv4Addr::new(10, 0, 1, 20),
                Ipv4Addr::new(192, 168, 1, 55),
            ]
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_is_active_thunderbolt_bridge_rejects_invalid_and_non_bridge_names() {
        assert!(!crate::platform::macos::is_active_thunderbolt_bridge(""));
        assert!(!crate::platform::macos::is_active_thunderbolt_bridge("en0"));
        assert!(!crate::platform::macos::is_active_thunderbolt_bridge("bridge"));
        assert!(!crate::platform::macos::is_active_thunderbolt_bridge("bridge0a"));
        assert!(!crate::platform::macos::is_active_thunderbolt_bridge("bridge999"));
    }

    #[test]
    fn ios_ifaddrs_lan_overview_ipv6_and_prefix_helpers() {
        assert_eq!(ipv4_prefix_len_from_mask_bytes([0, 0, 0, 0]), 0);
        assert_eq!(ipv4_prefix_len_from_mask_bytes([255, 0, 0, 0]), 8);
        assert_eq!(ipv4_prefix_len_from_mask_bytes([255, 255, 0, 0]), 16);
        assert_eq!(ipv4_prefix_len_from_mask_bytes([255, 255, 255, 0]), 24);
        assert_eq!(ipv4_prefix_len_from_mask_bytes([255, 255, 255, 255]), 32);

        let entries = vec![
            IfAddrEntry {
                name: "lo0".to_owned(),
                is_up: true,
                is_loopback: true,
                is_point_to_point: false,
                ipv4: vec![(Ipv4Addr::LOCALHOST, 8)],
                ipv6: vec![Ipv6Addr::LOCALHOST],
            },
            IfAddrEntry {
                name: "en0".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: false,
                ipv4: vec![
                    (Ipv4Addr::new(192, 168, 1, 42), 24),
                    (Ipv4Addr::new(6, 6, 0, 1), 16), // Fake-IP rejected
                ],
                ipv6: vec![
                    "fe80::1".parse().unwrap(),
                    "2001:4860:4860::8888".parse().unwrap(),
                ],
            },
            IfAddrEntry {
                name: "pdp_ip0".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![(Ipv4Addr::new(10, 20, 30, 40), 32)],
                ipv6: vec!["2409:8a00::1".parse().unwrap()],
            },
            IfAddrEntry {
                name: "utun3".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![
                    (Ipv4Addr::new(100, 64, 1, 9), 32),
                    (Ipv4Addr::new(10, 10, 10, 10), 32), // proxy TUN pseudo-IP rejected
                ],
                ipv6: vec![
                    "fd7a:115c:a1e0::9".parse().unwrap(),
                    "2001:db8::1".parse().unwrap(),
                ],
            },
            IfAddrEntry {
                name: "en2".to_owned(),
                is_up: false,
                is_loopback: false,
                is_point_to_point: false,
                ipv4: vec![(Ipv4Addr::new(192, 168, 99, 1), 24)],
                ipv6: vec!["2606:4700::1".parse().unwrap()],
            },
        ];

        // LAN ranking preserves physical en0 (rank 1) before overlay utun3 (rank 2).
        assert_eq!(
            collect_lan_ipv4s_from_ifaddrs(&entries, true),
            vec![
                Ipv4Addr::new(192, 168, 1, 42),
                Ipv4Addr::new(100, 64, 1, 9),
            ]
        );
        assert_eq!(
            collect_lan_ipv4s_from_ifaddrs(&entries, false),
            vec![Ipv4Addr::new(192, 168, 1, 42)]
        );

        // Overview: Wi-Fi egress match
        let (egress, phys) = build_ios_network_interface_overview(
            &entries,
            Some(Ipv4Addr::new(192, 168, 1, 42)),
        );
        assert_eq!(egress.as_deref(), Some("en0 (wifi)"));
        assert_eq!(phys, vec!["en0".to_owned(), "pdp_ip0".to_owned()]);

        // Overview: Cellular egress match
        let (egress_cell, _) = build_ios_network_interface_overview(
            &entries,
            Some(Ipv4Addr::new(10, 20, 30, 40)),
        );
        assert_eq!(egress_cell.as_deref(), Some("pdp_ip0 (cellular)"));

        // Overview: fallback to physical when preferred_egress_ipv4 is None
        let (egress_fb, _) = build_ios_network_interface_overview(&entries, None);
        assert_eq!(egress_fb.as_deref(), Some("en0 (wifi)"));

        // Overview: TUN fallback when only utun is active
        let tun_only = vec![entries[3].clone()];
        let (egress_tun, phys_tun) = build_ios_network_interface_overview(
            &tun_only,
            Some(Ipv4Addr::new(100, 64, 1, 9)),
        );
        assert_eq!(egress_tun.as_deref(), Some("utun3 (tun)"));
        assert!(phys_tun.is_empty());

        // Sanitization rejects IP/MAC-like names
        assert_eq!(format_ios_egress_iface_summary("203.0.113.1", false), None);
        assert_eq!(
            format_ios_egress_iface_summary("aa:bb:cc:dd:ee:ff", false),
            None
        );
        assert_eq!(format_ios_egress_iface_summary("ipsec0", true).as_deref(), Some("ipsec0 (tun)"));

        // Public IPv6 skips loopback, down, link-local, ULA, and utun*
        assert_eq!(
            collect_public_ipv6_from_ifaddrs(&entries),
            vec![
                "2001:4860:4860::8888".parse::<Ipv6Addr>().unwrap(),
                "2409:8a00::1".parse::<Ipv6Addr>().unwrap(),
            ]
        );
    }

    #[test]
    fn android_ifaddrs_lan_ranking_overview_and_iface_classification() {
        let entries = vec![
            IfAddrEntry {
                name: "lo".to_owned(),
                is_up: true,
                is_loopback: true,
                is_point_to_point: false,
                ipv4: vec![(Ipv4Addr::LOCALHOST, 8)],
                ipv6: vec![Ipv6Addr::LOCALHOST],
            },
            IfAddrEntry {
                name: "wlan0".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: false,
                ipv4: vec![(Ipv4Addr::new(192, 168, 31, 88), 24)],
                ipv6: vec![
                    "fe80::1".parse().unwrap(),
                    "2408:8207::42".parse().unwrap(),
                ],
            },
            IfAddrEntry {
                name: "rmnet_data0".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![(Ipv4Addr::new(10, 68, 12, 34), 32)],
                ipv6: vec!["2409:8900::9".parse().unwrap()],
            },
            IfAddrEntry {
                name: "ccmni0".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![(Ipv4Addr::new(10, 99, 1, 2), 32)],
                ipv6: vec![],
            },
            IfAddrEntry {
                name: "tun0".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![(Ipv4Addr::new(100, 64, 9, 7), 32)],
                ipv6: vec!["fd7a:115c:a1e0::7".parse().unwrap()],
            },
        ];

        assert_eq!(classify_ios_iface_kind("wlan0", false), "wifi");
        assert_eq!(classify_ios_iface_kind("swlan0", false), "wifi");
        assert_eq!(classify_ios_iface_kind("rmnet_data0", true), "cellular");
        assert_eq!(classify_ios_iface_kind("ccmni0", true), "cellular");
        assert_eq!(classify_ios_iface_kind("eth0", false), "ethernet");
        assert_eq!(classify_ios_iface_kind("tun0", true), "tun");

        assert_eq!(
            collect_lan_ipv4s_from_ifaddrs(&entries, true),
            vec![
                Ipv4Addr::new(192, 168, 31, 88),
                Ipv4Addr::new(100, 64, 9, 7),
            ]
        );
        assert_eq!(
            collect_lan_ipv4s_from_ifaddrs(&entries, false),
            vec![Ipv4Addr::new(192, 168, 31, 88)]
        );

        let (egress_wifi, phys) = build_ios_network_interface_overview(
            &entries,
            Some(Ipv4Addr::new(192, 168, 31, 88)),
        );
        assert_eq!(egress_wifi.as_deref(), Some("wlan0 (wifi)"));
        assert_eq!(
            phys,
            vec![
                "ccmni0".to_owned(),
                "rmnet_data0".to_owned(),
                "wlan0".to_owned()
            ]
        );

        let (egress_cell, _) = build_ios_network_interface_overview(
            &entries,
            Some(Ipv4Addr::new(10, 68, 12, 34)),
        );
        assert_eq!(egress_cell.as_deref(), Some("rmnet_data0 (cellular)"));

        let (egress_default, _) = build_ios_network_interface_overview(&entries, None);
        assert_eq!(egress_default.as_deref(), Some("wlan0 (wifi)"));

        assert_eq!(
            collect_public_ipv6_from_ifaddrs(&entries),
            vec![
                "2408:8207::42".parse::<Ipv6Addr>().unwrap(),
                "2409:8900::9".parse::<Ipv6Addr>().unwrap(),
            ]
        );
    }

    #[cfg(unix)]
    #[test]
    fn enumerate_unix_ifaddrs_returns_loopback_without_crashing() {
        let entries = enumerate_unix_ifaddrs();
        assert!(!entries.is_empty());
        let has_lo_v4 = entries.iter().any(|e| {
            e.is_up
                && e.is_loopback
                && e.ipv4.iter().any(|&(ip, prefix)| ip == Ipv4Addr::LOCALHOST && prefix == 8)
        });
        assert!(has_lo_v4, "expected UP loopback interface with 127.0.0.1/8");
    }

    #[test]
    fn nat64_rfc7050_prefix_extraction_synthesis_and_non_96_safe_fallback() {
        let expected = [RFC7050_IPV4ONLY_WKA_1, RFC7050_IPV4ONLY_WKA_2];

        // 1. Standard RFC 6052 Well-Known Prefix `64:ff9b::/96`
        let wkp_addrs = vec![
            "[64:ff9b::192.0.0.170]:80".parse::<SocketAddr>().unwrap(),
            "[64:ff9b::192.0.0.171]:80".parse::<SocketAddr>().unwrap(),
        ];
        let wkp_prefix = extract_nat64_prefix_96(&wkp_addrs, &expected)
            .expect("WKP 64:ff9b::/96 must extract cleanly");
        assert_eq!(wkp_prefix, [0x00, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0]);

        let synth = synthesize_nat64_addr(
            wkp_prefix,
            SocketAddrV4::new(Ipv4Addr::new(162, 159, 207, 0), 3478),
        );
        assert_eq!(synth.to_string(), "[64:ff9b::a29f:cf00]:3478");
        assert_eq!(
            maybe_synthesize_nat64_target(
                Some(wkp_prefix),
                "74.125.250.129:19302".parse().unwrap()
            ),
            "[64:ff9b::4a7d:fa81]:19302".parse::<SocketAddr>().unwrap()
        );
        assert_eq!(
            maybe_synthesize_nat64_target(None, "74.125.250.129:19302".parse().unwrap()),
            "74.125.250.129:19302".parse::<SocketAddr>().unwrap()
        );

        // 2. Carrier-specific GUA `/96` prefix (e.g. `2409:8c00:64::/96`)
        let carrier_addrs = vec![
            "[2409:8c00:64::c000:aa]:3478".parse::<SocketAddr>().unwrap(),
            "[2409:8c00:64::c000:ab]:3478".parse::<SocketAddr>().unwrap(),
        ];
        let carrier_prefix = extract_nat64_prefix_96(&carrier_addrs, &expected)
            .expect("carrier GUA /96 must extract cleanly");
        let synth_carrier = synthesize_nat64_addr(
            carrier_prefix,
            SocketAddrV4::new(Ipv4Addr::new(203, 0, 113, 42), 51234),
        );
        assert_eq!(
            synth_carrier,
            "[2409:8c00:64::cb00:712a]:51234"
                .parse::<SocketAddrV6>()
                .unwrap()
        );

        // 3. Non-`/96` prefixes (RFC 6052 `/64`, `/48`, `/32`) MUST fail safely to `None`!
        //    In `/64`, IPv4 bytes live at [9..13] (with byte 8 = u=0, bytes 13..16 = suffix 0).
        let prefix_64_addrs = vec![
            "[2001:db8:1234:5678:00c0:0000:aa00:0000]:80"
                .parse::<SocketAddr>()
                .unwrap(),
            "[2001:db8:1234:5678:00c0:0000:ab00:0000]:80"
                .parse::<SocketAddr>()
                .unwrap(),
        ];
        assert_eq!(extract_nat64_prefix_96(&prefix_64_addrs, &expected), None);

        // 4. Single-sample match, disjoint prefixes, IPv4-only, and IPv4-mapped `::ffff:0:0/96` -> `None`.
        assert_eq!(extract_nat64_prefix_96(&wkp_addrs[..1], &expected), None);
        let disjoint = vec![
            "[64:ff9b::192.0.0.170]:80".parse::<SocketAddr>().unwrap(),
            "[2409:8c00:64::192.0.0.171]:80"
                .parse::<SocketAddr>()
                .unwrap(),
        ];
        assert_eq!(extract_nat64_prefix_96(&disjoint, &expected), None);
        let v4_only = vec![
            "192.0.0.170:80".parse::<SocketAddr>().unwrap(),
            "192.0.0.171:80".parse::<SocketAddr>().unwrap(),
        ];
        assert_eq!(extract_nat64_prefix_96(&v4_only, &expected), None);
        let v4_mapped = vec![
            "[::ffff:192.0.0.170]:80".parse::<SocketAddr>().unwrap(),
            "[::ffff:192.0.0.171]:80".parse::<SocketAddr>().unwrap(),
        ];
        assert_eq!(extract_nat64_prefix_96(&v4_mapped, &expected), None);
        let link_local = vec![
            "[fe80::192.0.0.170]:80".parse::<SocketAddr>().unwrap(),
            "[fe80::192.0.0.171]:80".parse::<SocketAddr>().unwrap(),
        ];
        assert_eq!(extract_nat64_prefix_96(&link_local, &expected), None);
    }

    #[test]
    fn ipv6_stun_summary_nptv6_detection_port_preservation_and_candidate_ordering() {
        // All numeric IPv6 STUN defaults parse as valid global unicast IPv6 targets.
        let targets = numeric_ipv6_stun_targets();
        assert_eq!(targets.len(), DEFAULT_NUMERIC_IPV6_STUN_ADDRS.len());

        let local_gua: Ipv6Addr = "2404:f801:10:132::abcd".parse().unwrap();
        let npt_egress_1: Ipv6Addr = "2404:f801:8050:1::abcd".parse().unwrap();
        let npt_egress_3: Ipv6Addr = "2404:f801:8050:3::abcd".parse().unwrap();

        // Multi-egress NPTv6 preserving port 51234 across 2 external prefixes.
        let samples = vec![
            SocketAddr::new(IpAddr::V6(npt_egress_3), 51234),
            SocketAddr::new(IpAddr::V6(npt_egress_1), 51234),
            SocketAddr::new(IpAddr::V6(npt_egress_1), 51234),
            SocketAddr::new(IpAddr::V6("fe80::1".parse().unwrap()), 51234), // link-local ignored
        ];
        let summary = summarize_ipv6_stun_samples(51234, &[local_gua], &samples);
        assert!(summary.udp_reachable);
        assert!(summary.port_preserved);
        assert!(summary.npt_detected);
        // Frequency ranking puts npt_egress_1 (count=2) before npt_egress_3 (count=1).
        assert_eq!(summary.reflexive_addrs, vec![npt_egress_1, npt_egress_3]);

        // Direct non-NPTv6 GUA (reflexive matches local interface) with translated port -> npt=false, port_preserved=false.
        let translated = vec![SocketAddr::new(IpAddr::V6(local_gua), 60001)];
        let direct_summary = summarize_ipv6_stun_samples(51234, &[local_gua], &translated);
        assert!(direct_summary.udp_reachable);
        assert!(!direct_summary.port_preserved);
        assert!(!direct_summary.npt_detected);

        // Candidate ordering: reflexive first (preserving rank), local GUA fallback after, deduplicated.
        let reflexive_eps = rank_reflexive_ipv6_endpoints(&samples, MAX_IPV6_REFLEXIVE_ADDRS);
        let cands = build_l1_ipv6_candidates(&reflexive_eps, &[local_gua], 51234, 6);
        assert_eq!(
            cands,
            vec![
                format!("[{npt_egress_1}]:51234"),
                format!("[{npt_egress_3}]:51234"),
                format!("[{local_gua}]:51234"),
            ]
        );
    }

    #[test]
    fn nat_profile_cache_anti_poisoning_negative_ttls_for_udp_blocked_and_unknown() {
        let cache = NatProfileCache::with_ttls(Duration::from_secs(300), Duration::from_secs(15));
        let v6: Ipv6Addr = "2409:8a00:1234::1".parse().unwrap();

        // 1. Both stacks unreachable (UdpBlocked + no IPv6) -> 15s (NEVER 300s!)
        let blocked_no_v6 = LocalNatProfile {
            udp_nat: UdpNatType::UdpBlocked,
            ..Default::default()
        };
        assert_eq!(cache.effective_ttl(&blocked_no_v6), Duration::from_secs(15));

        // 2. IPv4 UdpBlocked WITH IPv6 interface/reachable -> 30s (NEVER 300s!)
        let blocked_with_v6 = LocalNatProfile {
            udp_nat: UdpNatType::UdpBlocked,
            ipv6_addrs: vec![v6],
            ipv6_udp_reachable: true,
            ..Default::default()
        };
        assert_eq!(cache.effective_ttl(&blocked_with_v6), Duration::from_secs(30));

        // 3. IPv4 Unknown WITH IPv6 -> 30s (NEVER 300s!)
        let unknown_with_v6 = LocalNatProfile {
            udp_nat: UdpNatType::Unknown,
            ipv6_addrs: vec![v6],
            ..Default::default()
        };
        assert_eq!(cache.effective_ttl(&unknown_with_v6), Duration::from_secs(30));

        // 4. Verified IPv4 NAT (Eim / EdmSeq / EdmRand) -> 300s positive TTL.
        let valid_edm = LocalNatProfile {
            udp_nat: UdpNatType::EdmRand,
            external_ipv4: Some(Ipv4Addr::new(198, 51, 100, 9)),
            external_ipv4s: vec![Ipv4Addr::new(198, 51, 100, 9)],
            ..Default::default()
        };
        assert_eq!(cache.effective_ttl(&valid_edm), Duration::from_secs(300));
    }
}

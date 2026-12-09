use hbb_common::{
    log,
    rand::{self, RngCore},
    tokio::{self, net::UdpSocket, sync::mpsc, time},
};
use std::{
    collections::{HashMap, HashSet},
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::{
        atomic::{AtomicBool, Ordering},
        RwLock,
    },
    time::{Duration, Instant},
};

pub const DEFAULT_STUN_HOSTS: &[&str] = &[
    "stun.miwifi.com:3478",
    "stun.cloudflare.com:3478",
    "stun.qq.com:3478",
    "stun.nextcloud.com:443",
    "stun.antisip.com:3478",
];

const STUN_HEADER_LEN: usize = 20;
const STUN_BINDING_REQUEST: u16 = 0x0001;
const STUN_BINDING_SUCCESS: u16 = 0x0101;
const STUN_MAGIC_COOKIE: u32 = 0x2112_A442;
const ATTR_MAPPED_ADDRESS: u16 = 0x0001;
const ATTR_XOR_MAPPED_ADDRESS: u16 = 0x0020;

const STUN_RESOLVE_TIMEOUT: Duration = Duration::from_millis(1500);
const STUN_RESOLVE_BUDGET: Duration = Duration::from_millis(600);
const STUN_PROBE_TOTAL_TIMEOUT: Duration = Duration::from_millis(2000);
const STUN_RETRY_AFTER: Duration = Duration::from_millis(350);
const STUN_EARLY_SETTLE_AFTER: Duration = Duration::from_millis(900);
const NAT_CACHE_TTL: Duration = Duration::from_secs(300);
const NAT_NEGATIVE_CACHE_TTL: Duration = Duration::from_secs(15);
const MAX_LAN_CANDIDATES: usize = 8;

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
    pub ipv6_addrs: Vec<Ipv6Addr>,
    pub probed_at: Instant,
}

impl Default for LocalNatProfile {
    fn default() -> Self {
        Self {
            udp_nat: UdpNatType::Unknown,
            external_ipv4: None,
            ipv6_addrs: Vec::new(),
            probed_at: Instant::now(),
        }
    }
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

            let first_port = ordered[0].1.port();
            if ordered.iter().all(|(_, s)| s.port() == first_port) {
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
/// or `None` if unusable (loopback, link-local, enterprise ZTNA Fake-IP, multicast, etc.).
pub fn is_usable_lan_or_vpn_ipv4(ip: Ipv4Addr) -> Option<u8> {
    let o = ip.octets();
    // Unspecified 0.0.0.0/8, loopback 127.0.0.0/8, link-local 169.254.0.0/16
    if o[0] == 0 || o[0] == 127 || (o[0] == 169 && o[1] == 254) {
        return None;
    }
    // Multicast / reserved / broadcast 224.0.0.0/4+
    if o[0] >= 224 {
        return None;
    }
    // Enterprise ZTNA Fake-IP ranges: 6.6.0.0/16 and 198.18.0.0/15
    if (o[0] == 6 && o[1] == 6) || (o[0] == 198 && (o[1] == 18 || o[1] == 19)) {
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

pub fn collect_lan_candidates(port: u16) -> Vec<SocketAddr> {
    if port == 0 {
        return Vec::new();
    }
    let mut ranked: Vec<(u8, Ipv4Addr)> = Vec::new();
    #[cfg(not(target_os = "ios"))]
    {
        for iface in default_net::get_interfaces() {
            for net in &iface.ipv4 {
                if let Some(rank) = is_usable_lan_or_vpn_ipv4(net.addr) {
                    ranked.push((rank, net.addr));
                }
            }
        }
    }
    ranked.sort_unstable();
    ranked.dedup();
    ranked
        .into_iter()
        .take(MAX_LAN_CANDIDATES)
        .map(|(_, ip)| SocketAddr::new(IpAddr::V4(ip), port))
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

    #[cfg(not(target_os = "ios"))]
    {
        if let Ok(iface_v6) = tokio::task::spawn_blocking(|| {
            let mut found = Vec::new();
            for iface in default_net::get_interfaces() {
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

    addrs.truncate(4);
    addrs
}

pub async fn probe_udp_nat_single_socket() -> (UdpNatType, Option<Ipv4Addr>) {
    let Ok(socket) = UdpSocket::bind("0.0.0.0:0").await else {
        return (UdpNatType::Unknown, None);
    };

    // Resolve STUN hosts concurrently and proceed as soon as >= 3 unique IPv4 targets are ready
    // or the 600ms fast budget elapses with >= 1 target (prevents a single slow overseas DNS
    // lookup from stalling the entire probe for 1500ms).
    let (dns_tx, mut dns_rx) = mpsc::channel::<Option<SocketAddr>>(DEFAULT_STUN_HOSTS.len());
    for &host in DEFAULT_STUN_HOSTS {
        let tx = dns_tx.clone();
        tokio::spawn(async move {
            let resolved = match time::timeout(STUN_RESOLVE_TIMEOUT, tokio::net::lookup_host(host))
                .await
            {
                Ok(Ok(mut iter)) => iter.find(|a| a.is_ipv4()),
                _ => None,
            };
            let _ = tx.send(resolved).await;
        });
    }
    drop(dns_tx);

    let mut targets: Vec<SocketAddr> = Vec::new();
    let mut seen_ips: HashSet<IpAddr> = HashSet::new();
    let fast_deadline = time::Instant::now() + STUN_RESOLVE_BUDGET;
    let hard_deadline = time::Instant::now() + STUN_RESOLVE_TIMEOUT;
    loop {
        if targets.len() >= 3 {
            break;
        }
        let active_deadline = if targets.is_empty() {
            hard_deadline
        } else {
            fast_deadline
        };
        let remaining = active_deadline.saturating_duration_since(time::Instant::now());
        if remaining.is_zero() {
            break;
        }
        match time::timeout(remaining, dns_rx.recv()).await {
            Ok(Some(Some(addr))) => {
                if seen_ips.insert(addr.ip()) {
                    targets.push(addr);
                }
            }
            Ok(Some(None)) => {}
            Ok(None) | Err(_) => break,
        }
    }
    if targets.is_empty() {
        log::debug!("vibe_p2p nat_probe: no STUN servers resolved");
        return (UdpNatType::Unknown, None);
    }

    let mut pending: HashMap<[u8; 12], (usize, SocketAddr)> =
        HashMap::with_capacity(targets.len());
    let mut send_idx: usize = 0;
    for target in &targets {
        let mut tx_id = [0u8; 12];
        rand::thread_rng().fill_bytes(&mut tx_id);
        let req = build_stun_binding_request(&tx_id);
        if socket.send_to(&req, target).await.is_ok() {
            pending.insert(tx_id, (send_idx, *target));
            send_idx += 1;
        }
    }
    if pending.is_empty() {
        return (UdpNatType::UdpBlocked, None);
    }

    let started = Instant::now();
    let deadline = time::Instant::now() + STUN_PROBE_TOTAL_TIMEOUT;
    let mut retried = false;
    let mut samples: Vec<(usize, SocketAddr)> = Vec::new();
    let mut buf = [0u8; 512];

    while !pending.is_empty() {
        let now = time::Instant::now();
        if now >= deadline {
            break;
        }
        if samples.len() >= 3 {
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
                deadline.saturating_duration_since(now)
            } else {
                retry_at.saturating_duration_since(now)
            }
        } else {
            deadline.saturating_duration_since(now)
        };

        match time::timeout(next_wait, socket.recv_from(&mut buf)).await {
            Ok(Ok((n, _from))) if n >= STUN_HEADER_LEN => {
                let mut tx_id = [0u8; 12];
                tx_id.copy_from_slice(&buf[8..20]);
                if let Some(&(idx, _)) = pending.get(&tx_id) {
                    if let Some(mapped) = parse_stun_binding_response(&buf[..n], &tx_id) {
                        pending.remove(&tx_id);
                        samples.push((idx, mapped));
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
                } else {
                    break;
                }
            }
        }
    }

    let nat = classify_udp_nat_ordered(&samples);
    let external_ipv4 = samples.iter().find_map(|(_, addr)| match addr.ip() {
        IpAddr::V4(v4) => Some(v4),
        IpAddr::V6(_) => None,
    });
    log::info!(
        "vibe_p2p nat_probe: udp_nat={} samples={} elapsed_ms={}",
        nat.as_wire_str(),
        samples.len(),
        started.elapsed().as_millis()
    );
    (nat, external_ipv4)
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
    refreshing: AtomicBool,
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
            refreshing: AtomicBool::new(false),
        }
    }

    fn effective_ttl(&self, profile: &LocalNatProfile) -> Duration {
        if profile.udp_nat == UdpNatType::Unknown
            && profile.external_ipv4.is_none()
            && profile.ipv6_addrs.is_empty()
        {
            self.negative_ttl
        } else {
            self.ttl
        }
    }

    fn is_fresh(&self, profile: &LocalNatProfile) -> bool {
        profile.probed_at.elapsed() < self.effective_ttl(profile)
    }

    pub fn cached(&self) -> Option<LocalNatProfile> {
        let guard = self.entry.read().unwrap_or_else(|e| e.into_inner());
        guard.as_ref().filter(|p| self.is_fresh(p)).cloned()
    }

    /// Returns the last probed profile even if its TTL has expired (stale-while-revalidate).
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
            tokio::spawn(async move {
                let _reset = ResetAtomicBoolOnDrop(&self.refreshing);
                let _ = self.probe_and_store().await;
            });
        }
        snapshot
    }

    #[allow(dead_code)]
    pub fn invalidate(&self) {
        let mut guard = self.entry.write().unwrap_or_else(|e| e.into_inner());
        *guard = None;
    }

    async fn probe_and_store(&self) -> LocalNatProfile {
        let ((udp_nat, external_ipv4), ipv6_addrs) =
            tokio::join!(probe_udp_nat_single_socket(), discover_public_ipv6());
        let profile = LocalNatProfile {
            udp_nat,
            external_ipv4,
            ipv6_addrs,
            probed_at: Instant::now(),
        };
        let mut guard = self.entry.write().unwrap_or_else(|e| e.into_inner());
        *guard = Some(profile.clone());
        profile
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
            ipv6_addrs: Vec::new(),
            probed_at: Instant::now() - Duration::from_secs(20),
        };
        assert_eq!(cache.effective_ttl(&offline), Duration::from_secs(15));
        *cache.entry.write().unwrap() = Some(offline);
        assert!(cache.cached().is_none());

        // Valid probed result stays fresh within 300s and remains available stale-ok after 300s.
        let valid_stale = LocalNatProfile {
            udp_nat: UdpNatType::Eim,
            external_ipv4: Some(Ipv4Addr::new(198, 51, 100, 9)),
            ipv6_addrs: vec!["2409:8a00:1234::1".parse().unwrap()],
            probed_at: Instant::now() - Duration::from_secs(310),
        };
        assert_eq!(cache.effective_ttl(&valid_stale), Duration::from_secs(300));
        *cache.entry.write().unwrap() = Some(valid_stale.clone());
        assert!(cache.cached().is_none());
        let stale = cache
            .snapshot_stale_ok()
            .expect("stale profile must remain readable for zero-block offer handling");
        assert_eq!(stale.udp_nat, UdpNatType::Eim);
        assert_eq!(stale.ipv6_addrs, valid_stale.ipv6_addrs);
    }
}

use super::native;
use crate::vibe_p2p::nat_probe::{is_proxy_tun_pseudo_ipv4, is_virtual_proxy_or_tun_iface_name};
use base::config::keys;
use hbb_common::{config::LocalConfig, libc, log};
use serde::{Deserialize, Serialize};
use std::{
    fmt,
    net::{Ipv4Addr, SocketAddrV4, UdpSocket},
    sync::atomic::{AtomicBool, Ordering},
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

pub const WOL_UDP_PORT: u16 = 9;
pub const WOL_BURST_COUNT: usize = 3;
pub const WOL_BURST_INTERVAL: Duration = Duration::from_millis(100);
pub const WOL_MAGIC_PACKET_LEN: usize = 102;
pub const WOL_RECONNECT_WAKE_WINDOW: Duration = Duration::from_secs(45);
pub const WOL_CACHE_MAX_PEERS: usize = 16;

static WOL_BURST_IN_FLIGHT: AtomicBool = AtomicBool::new(false);

struct AtomicFlagResetGuard(&'static AtomicBool);

impl Drop for AtomicFlagResetGuard {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub struct WolMac([u8; 6]);

impl WolMac {
    /// Validates a 6-byte unicast hardware MAC address.
    /// Rejects non-6-byte slices, all-zero, broadcast (`FF:FF:FF:FF:FF:FF`), and multicast
    /// (`(bytes[0] & 0x01) != 0`).
    pub fn from_bytes(bytes: &[u8]) -> Option<Self> {
        if bytes.len() != 6 {
            return None;
        }
        let arr: [u8; 6] = [bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5]];
        if arr == [0u8; 6] || arr == [0xFFu8; 6] || (arr[0] & 0x01) != 0 {
            return None;
        }
        Some(Self(arr))
    }

    pub fn as_bytes(&self) -> &[u8; 6] {
        &self.0
    }

    /// Parses a hex MAC string (12-char `aabbccddeeff` or `:`/`-`-separated) for `LocalConfig`
    /// storage only.
    pub fn from_hex_str(raw: &str) -> Option<Self> {
        let trimmed = raw.trim();
        let mut bytes = [0u8; 6];
        if trimmed.len() == 12 {
            for (i, slot) in bytes.iter_mut().enumerate() {
                *slot = u8::from_str_radix(&trimmed[i * 2..i * 2 + 2], 16).ok()?;
            }
            return Self::from_bytes(&bytes);
        }
        if trimmed.len() == 17 {
            let sep = trimmed.as_bytes()[2];
            if sep != b':' && sep != b'-' {
                return None;
            }
            let raw_bytes = trimmed.as_bytes();
            for pos in [2, 5, 8, 11, 14] {
                if raw_bytes[pos] != sep {
                    return None;
                }
            }
            for (i, slot) in bytes.iter_mut().enumerate() {
                let start = i * 3;
                *slot = u8::from_str_radix(&trimmed[start..start + 2], 16).ok()?;
            }
            return Self::from_bytes(&bytes);
        }
        None
    }

    /// Lowercase 12-char hex string strictly for `LocalConfig` JSON storage — NEVER log!
    pub fn to_hex_string(&self) -> String {
        format!(
            "{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}",
            self.0[0], self.0[1], self.0[2], self.0[3], self.0[4], self.0[5]
        )
    }
}

impl fmt::Debug for WolMac {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("WolMac([REDACTED])")
    }
}

/// Constructs a standard 102-byte Wake-on-LAN Magic Packet (`[0xFF; 6]` + 16 × MAC).
pub fn build_magic_packet(mac: WolMac) -> [u8; WOL_MAGIC_PACKET_LEN] {
    let mut packet = [0u8; WOL_MAGIC_PACKET_LEN];
    packet[..6].fill(0xFF);
    let mac_bytes = mac.as_bytes();
    for i in 0..16 {
        let offset = 6 + i * 6;
        packet[offset..offset + 6].copy_from_slice(mac_bytes);
    }
    packet
}

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WolCacheEntry {
    pub peer_id: String,
    pub mac_hex: String,
    #[serde(default)]
    pub subnet_broadcasts: Vec<String>,
    #[serde(default)]
    pub updated_at_ms: u64,
}

impl fmt::Debug for WolCacheEntry {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("WolCacheEntry")
            .field("peer_id", &"[REDACTED]")
            .field("mac", &"[REDACTED]")
            .field("subnet_broadcast_count", &self.subnet_broadcasts.len())
            .field("updated_at_ms", &self.updated_at_ms)
            .finish()
    }
}

#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct WolCache {
    #[serde(default)]
    entries: Vec<WolCacheEntry>,
}

impl fmt::Debug for WolCache {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("WolCache")
            .field("peer_count", &self.entries.len())
            .finish()
    }
}

fn now_unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

impl WolCache {
    pub fn from_json_str(raw: &str) -> Self {
        if raw.trim().is_empty() {
            return Self::default();
        }
        let Ok(mut parsed) = serde_json::from_str::<Self>(raw) else {
            return Self::default();
        };
        parsed.entries.retain(|e| {
            !e.peer_id.trim().is_empty() && WolMac::from_hex_str(&e.mac_hex).is_some()
        });
        if parsed.entries.len() > WOL_CACHE_MAX_PEERS {
            let excess = parsed.entries.len() - WOL_CACHE_MAX_PEERS;
            parsed.entries.drain(0..excess);
        }
        parsed
    }

    pub fn to_json_string(&self) -> Option<String> {
        serde_json::to_string(self).ok()
    }

    pub fn load_from_local_config() -> Self {
        let raw = LocalConfig::get_option(keys::OPTION_VIBE_DESK_SYNC_WOL_CACHE_JSON);
        Self::from_json_str(&raw)
    }

    pub fn save_to_local_config(&self) {
        if let Some(json) = self.to_json_string() {
            LocalConfig::set_option(
                keys::OPTION_VIBE_DESK_SYNC_WOL_CACHE_JSON.to_owned(),
                json,
            );
        }
    }

    pub fn clear_local_config() {
        LocalConfig::set_option(
            keys::OPTION_VIBE_DESK_SYNC_WOL_CACHE_JSON.to_owned(),
            String::new(),
        );
    }

    pub fn upsert(
        &mut self,
        peer_id: &str,
        mac: WolMac,
        subnet_broadcasts: Vec<Ipv4Addr>,
    ) {
        let key = peer_id.trim();
        if key.is_empty() {
            return;
        }
        self.entries.retain(|e| e.peer_id != key);

        let mut dedup_subnets: Vec<String> = Vec::new();
        for ip in subnet_broadcasts {
            if is_valid_private_broadcast(ip) {
                let s = ip.to_string();
                if !dedup_subnets.contains(&s) {
                    dedup_subnets.push(s);
                }
            }
        }

        self.entries.push(WolCacheEntry {
            peer_id: key.to_owned(),
            mac_hex: mac.to_hex_string(),
            subnet_broadcasts: dedup_subnets,
            updated_at_ms: now_unix_ms(),
        });

        while self.entries.len() > WOL_CACHE_MAX_PEERS {
            self.entries.remove(0);
        }
    }

    pub fn remove(&mut self, peer_id: &str) -> bool {
        let key = peer_id.trim();
        let before = self.entries.len();
        self.entries.retain(|e| e.peer_id != key);
        self.entries.len() != before
    }

    pub fn get(&self, peer_id: &str) -> Option<(WolMac, Vec<Ipv4Addr>)> {
        let key = peer_id.trim();
        let entry = self.entries.iter().find(|e| e.peer_id == key)?;
        let mac = WolMac::from_hex_str(&entry.mac_hex)?;
        let mut broadcasts = Vec::new();
        for raw in &entry.subnet_broadcasts {
            if let Ok(ip) = raw.parse::<Ipv4Addr>() {
                if is_valid_private_broadcast(ip) && !broadcasts.contains(&ip) {
                    broadcasts.push(ip);
                }
            }
        }
        Some((mac, broadcasts))
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }
}

fn is_valid_private_broadcast(ip: Ipv4Addr) -> bool {
    ip.is_private()
        && !ip.is_loopback()
        && !ip.is_multicast()
        && !ip.is_unspecified()
        && !ip.is_broadcast()
        && !ip.is_link_local()
        && !is_proxy_tun_pseudo_ipv4(ip)
}

/// Computes the directed subnet broadcast IPv4 address for `(ip, prefix_len)`.
/// Rejects `prefix_len == 0 || prefix_len >= 32` as well as loopback, multicast, unspecified,
/// limited broadcast, link-local (`169.254.0.0/16`), and proxy/TUN pseudo-addresses.
pub fn compute_subnet_broadcast(ip: Ipv4Addr, prefix_len: u8) -> Option<Ipv4Addr> {
    if prefix_len == 0 || prefix_len >= 32 {
        return None;
    }
    if ip.is_loopback()
        || ip.is_multicast()
        || ip.is_unspecified()
        || ip.is_broadcast()
        || ip.is_link_local()
        || is_proxy_tun_pseudo_ipv4(ip)
    {
        return None;
    }
    let mask = u32::MAX.checked_shl(32 - u32::from(prefix_len)).unwrap_or(0);
    let bcast = Ipv4Addr::from(u32::from(ip) | !mask);
    if bcast.is_unspecified()
        || bcast.is_loopback()
        || bcast.is_multicast()
        || bcast.is_broadcast()
        || bcast.is_link_local()
    {
        return None;
    }
    Some(bcast)
}

fn usable_lan_subnet_broadcast(ip: Ipv4Addr, prefix_len: u8) -> Option<Ipv4Addr> {
    if !ip.is_private() || is_proxy_tun_pseudo_ipv4(ip) {
        return None;
    }
    let bcast = compute_subnet_broadcast(ip, prefix_len)?;
    if !is_valid_private_broadcast(bcast) {
        return None;
    }
    Some(bcast)
}

/// Discovers the local Mac's active wired Ethernet interface MAC address.
/// Strictly excludes Wi-Fi (`IEEE80211`), bridges, loopback, TUN/proxy interfaces, and interfaces
/// without a usable private LAN IPv4 (`prefix_len < 32`). Prefers an interface with a gateway.
pub fn discover_local_wired_ethernet_mac() -> Option<WolMac> {
    let mut fallback: Option<WolMac> = None;
    for iface in default_net::get_interfaces() {
        let is_running = (iface.flags & (libc::IFF_RUNNING as u32)) != 0;
        if !iface.is_up()
            || !is_running
            || iface.is_loopback()
            || iface.is_point_to_point()
            || iface.is_tun()
            || is_virtual_proxy_or_tun_iface_name(&iface.name)
            || !native::is_wired_ethernet_iface(&iface.name)
        {
            continue;
        }
        let has_usable_lan_v4 = iface
            .ipv4
            .iter()
            .any(|net| usable_lan_subnet_broadcast(net.addr, net.prefix_len).is_some());
        if !has_usable_lan_v4 {
            continue;
        }
        let Some(mac) = iface
            .mac_addr
            .and_then(|m| WolMac::from_bytes(&m.octets()))
        else {
            continue;
        };
        if iface.gateway.is_some() {
            return Some(mac);
        }
        if fallback.is_none() {
            fallback = Some(mac);
        }
    }
    fallback
}

/// Collects deduplicated directed subnet broadcast IPv4 addresses from active physical
/// non-loopback, non-TUN, non-proxy interfaces with usable private LAN IPv4 (`prefix_len < 32`).
pub fn discover_local_subnet_broadcasts() -> Vec<Ipv4Addr> {
    let mut broadcasts = Vec::new();
    for iface in default_net::get_interfaces() {
        let is_running = (iface.flags & (libc::IFF_RUNNING as u32)) != 0;
        if !iface.is_up()
            || !is_running
            || iface.is_loopback()
            || iface.is_point_to_point()
            || iface.is_tun()
            || is_virtual_proxy_or_tun_iface_name(&iface.name)
        {
            continue;
        }
        for net in &iface.ipv4 {
            if let Some(bcast) = usable_lan_subnet_broadcast(net.addr, net.prefix_len) {
                if !broadcasts.contains(&bcast) {
                    broadcasts.push(bcast);
                }
            }
        }
    }
    broadcasts
}

/// Computes safe WoL directed broadcast targets:
/// - Filters `current_local` strictly to private non-link-local directed broadcasts.
/// - If `cached` is non-empty, returns the ordered, deduplicated intersection of `cached` and
///   `current_local` (so moving to a different LAN never sprays WoL on an unrelated subnet).
/// - If `cached` is empty, falls back to the deduplicated valid `current_local` subnets.
/// - Never returns public IPs or non-matching subnets.
pub fn resolve_wol_broadcast_targets(
    cached: &[Ipv4Addr],
    current_local: &[Ipv4Addr],
) -> Vec<Ipv4Addr> {
    let mut local_valid: Vec<Ipv4Addr> = Vec::new();
    for &ip in current_local {
        if is_valid_private_broadcast(ip) && !local_valid.contains(&ip) {
            local_valid.push(ip);
        }
    }
    if cached.is_empty() {
        return local_valid;
    }
    let mut targets = Vec::new();
    for &ip in cached {
        if local_valid.contains(&ip) && !targets.contains(&ip) {
            targets.push(ip);
        }
    }
    targets
}

/// Dispatches a bounded 3× 102-byte WoL Magic Packet burst spaced by 100 ms over UDP :9
/// (`SO_BROADCAST`) on a single-flight background thread (`vibe-desk-wol`).
/// Never logs MAC addresses, IP addresses, or peer IDs.
pub fn send_wol_burst_async(mac: WolMac, targets: Vec<Ipv4Addr>) -> bool {
    let mut safe_targets: Vec<Ipv4Addr> = Vec::new();
    for ip in targets {
        if is_valid_private_broadcast(ip) && !safe_targets.contains(&ip) {
            safe_targets.push(ip);
        }
    }
    if safe_targets.is_empty() {
        return false;
    }
    if WOL_BURST_IN_FLIGHT
        .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
        .is_err()
    {
        return false;
    }

    let spawn_res = thread::Builder::new()
        .name("vibe-desk-wol".to_owned())
        .spawn(move || {
            let _reset = AtomicFlagResetGuard(&WOL_BURST_IN_FLIGHT);
            let packet = build_magic_packet(mac);
            let sock = match UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)) {
                Ok(s) => s,
                Err(_) => {
                    log::warn!("Desk Sync failed to bind UDP socket for WoL burst");
                    return;
                }
            };
            if sock.set_broadcast(true).is_err() {
                log::warn!("Desk Sync failed to enable SO_BROADCAST for WoL burst");
                return;
            }
            let mut sent_ok = 0usize;
            for burst_idx in 0..WOL_BURST_COUNT {
                for target in &safe_targets {
                    if sock
                        .send_to(&packet, SocketAddrV4::new(*target, WOL_UDP_PORT))
                        .is_ok()
                    {
                        sent_ok += 1;
                    }
                }
                if burst_idx + 1 < WOL_BURST_COUNT {
                    thread::sleep(WOL_BURST_INTERVAL);
                }
            }
            log::info!(
                "Desk Sync dispatched WoL burst (targets={}, packets_sent={sent_ok})",
                safe_targets.len()
            );
        });

    if let Err(err) = spawn_res {
        WOL_BURST_IN_FLIGHT.store(false, Ordering::Release);
        log::warn!("Desk Sync failed to spawn WoL helper thread: {err}");
        return false;
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn magic_packet_has_exact_102_byte_structure() {
        let mac = WolMac::from_bytes(&[0x02, 0x11, 0x22, 0x33, 0x44, 0x55]).unwrap();
        let packet = build_magic_packet(mac);
        assert_eq!(packet.len(), WOL_MAGIC_PACKET_LEN);
        assert_eq!(&packet[..6], &[0xFF; 6]);
        for i in 0..16 {
            let offset = 6 + i * 6;
            assert_eq!(&packet[offset..offset + 6], &[0x02, 0x11, 0x22, 0x33, 0x44, 0x55]);
        }
    }

    #[test]
    fn wol_mac_validation_rejects_invalid_and_accepts_unicast() {
        assert_eq!(WolMac::from_bytes(&[]), None);
        assert_eq!(WolMac::from_bytes(&[0x02, 0x11, 0x22, 0x33, 0x44]), None);
        assert_eq!(
            WolMac::from_bytes(&[0x02, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66]),
            None
        );
        assert_eq!(WolMac::from_bytes(&[0x00; 6]), None);
        assert_eq!(WolMac::from_bytes(&[0xFF; 6]), None);
        // Multicast bit (LSB of first octet = 1) must be rejected.
        assert_eq!(
            WolMac::from_bytes(&[0x01, 0x00, 0x5E, 0x00, 0x00, 0x01]),
            None
        );
        assert_eq!(
            WolMac::from_bytes(&[0x33, 0x33, 0x00, 0x00, 0x00, 0x01]),
            None
        );

        let valid = WolMac::from_bytes(&[0x02, 0xAB, 0xCD, 0xEF, 0x12, 0x34]).unwrap();
        assert_eq!(valid.to_hex_string(), "02abcdef1234");
        assert_eq!(WolMac::from_hex_str("02abcdef1234"), Some(valid));
        assert_eq!(WolMac::from_hex_str("02:AB:CD:EF:12:34"), Some(valid));
        assert_eq!(WolMac::from_hex_str("02-ab-cd-ef-12-34"), Some(valid));
        assert_eq!(WolMac::from_hex_str("01:00:5e:00:00:01"), None);
        assert_eq!(WolMac::from_hex_str("00:00:00:00:00:00"), None);
        assert_eq!(WolMac::from_hex_str("ff:ff:ff:ff:ff:ff"), None);
        assert_eq!(WolMac::from_hex_str("02:ab-cd:ef:12:34"), None);
        assert_eq!(WolMac::from_hex_str("not-a-mac"), None);
    }

    #[test]
    fn wol_types_debug_output_is_strictly_redacted() {
        let mac = WolMac::from_bytes(&[0x02, 0xDE, 0xAD, 0xBE, 0xEF, 0x42]).unwrap();
        let mut cache = WolCache::default();
        cache.upsert(
            "secret-peer-99887766",
            mac,
            vec![
                Ipv4Addr::new(192, 168, 88, 255),
                Ipv4Addr::new(10, 42, 7, 255),
            ],
        );

        let mac_dbg = format!("{mac:?}");
        let entry_dbg = format!("{:?}", cache.entries[0]);
        let cache_dbg = format!("{cache:?}");

        assert_eq!(mac_dbg, "WolMac([REDACTED])");
        for combined in [&mac_dbg, &entry_dbg, &cache_dbg] {
            let lower = combined.to_ascii_lowercase();
            assert!(!lower.contains("dead"), "leaked MAC in {combined}");
            assert!(!lower.contains("beef"), "leaked MAC in {combined}");
            assert!(!lower.contains("02deadbeef42"), "leaked MAC in {combined}");
            assert!(!lower.contains("192.168"), "leaked IP in {combined}");
            assert!(!lower.contains("10.42"), "leaked IP in {combined}");
            assert!(
                !lower.contains("secret-peer-99887766"),
                "leaked peer_id in {combined}"
            );
        }
    }

    #[test]
    fn compute_subnet_broadcast_handles_valid_and_rejects_invalid() {
        assert_eq!(
            compute_subnet_broadcast(Ipv4Addr::new(192, 168, 1, 42), 24),
            Some(Ipv4Addr::new(192, 168, 1, 255))
        );
        assert_eq!(
            compute_subnet_broadcast(Ipv4Addr::new(10, 20, 30, 40), 19),
            Some(Ipv4Addr::new(10, 20, 31, 255))
        );
        assert_eq!(
            compute_subnet_broadcast(Ipv4Addr::new(172, 16, 5, 9), 16),
            Some(Ipv4Addr::new(172, 16, 255, 255))
        );
        // Reject /0, /32, loopback, link-local, multicast, unspecified, proxy pseudo-IP.
        assert_eq!(compute_subnet_broadcast(Ipv4Addr::new(192, 168, 1, 42), 0), None);
        assert_eq!(compute_subnet_broadcast(Ipv4Addr::new(192, 168, 1, 42), 32), None);
        assert_eq!(compute_subnet_broadcast(Ipv4Addr::new(127, 0, 0, 1), 8), None);
        assert_eq!(compute_subnet_broadcast(Ipv4Addr::new(169, 254, 10, 20), 16), None);
        assert_eq!(compute_subnet_broadcast(Ipv4Addr::new(224, 0, 0, 1), 24), None);
        assert_eq!(compute_subnet_broadcast(Ipv4Addr::new(0, 0, 0, 0), 24), None);
        assert_eq!(compute_subnet_broadcast(Ipv4Addr::new(198, 18, 0, 10), 24), None);
    }

    #[test]
    fn resolve_wol_broadcast_targets_intersects_and_falls_back_safely() {
        let lan_a = Ipv4Addr::new(192, 168, 1, 255);
        let lan_b = Ipv4Addr::new(10, 0, 1, 255);
        let lan_c = Ipv4Addr::new(172, 16, 0, 255);
        let public_ip = Ipv4Addr::new(8, 8, 8, 255);
        let link_local = Ipv4Addr::new(169, 254, 255, 255);

        // Intersection preserves cached order & deduplicates.
        assert_eq!(
            resolve_wol_broadcast_targets(&[lan_b, lan_a, lan_b, public_ip], &[lan_a, lan_b, public_ip]),
            vec![lan_b, lan_a]
        );
        // Non-empty cached with zero subnet match -> empty (never sprays wrong LAN).
        assert_eq!(resolve_wol_broadcast_targets(&[lan_c], &[lan_a, lan_b]), Vec::<Ipv4Addr>::new());
        // Empty cached -> falls back to deduplicated private local broadcasts (no public/link-local).
        assert_eq!(
            resolve_wol_broadcast_targets(&[], &[public_ip, lan_a, link_local, lan_a, lan_b]),
            vec![lan_a, lan_b]
        );
    }

    #[test]
    fn wol_cache_upsert_get_remove_eviction_and_json_roundtrip() {
        let mut cache = WolCache::default();
        let bcast = Ipv4Addr::new(192, 168, 50, 255);

        for idx in 0..(WOL_CACHE_MAX_PEERS + 4) {
            let mac = WolMac::from_bytes(&[0x02, 0x00, 0x00, 0x00, 0x01, idx as u8]).unwrap();
            cache.upsert(&format!("peer-{idx}"), mac, vec![bcast]);
        }
        assert_eq!(cache.len(), WOL_CACHE_MAX_PEERS);
        // Oldest 4 peers (0..4) evicted; newest 16 (4..20) retained.
        assert_eq!(cache.get("peer-0"), None);
        assert_eq!(cache.get("peer-3"), None);
        let (mac4, subs4) = cache.get("peer-4").unwrap();
        assert_eq!(mac4.as_bytes(), &[0x02, 0x00, 0x00, 0x00, 0x01, 4]);
        assert_eq!(subs4, vec![bcast]);

        // JSON round-trip preserves entries accurately.
        let json = cache.to_json_string().unwrap();
        let decoded = WolCache::from_json_str(&json);
        assert_eq!(decoded.len(), WOL_CACHE_MAX_PEERS);
        assert_eq!(decoded.get("peer-19"), cache.get("peer-19"));

        // Remove works cleanly.
        assert!(cache.remove("peer-19"));
        assert!(!cache.remove("peer-19"));
        assert_eq!(cache.get("peer-19"), None);
    }
}

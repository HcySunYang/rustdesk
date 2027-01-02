use hbb_common::{
    log,
    rand::{self, RngCore},
    tokio::{self, net::UdpSocket, sync::watch, time},
};
use std::{
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, RwLock,
    },
    time::Duration,
};
use url::Url;

pub const PORT_MAP_LIFETIME_SECS: u32 = 1800;
const PORT_MAP_MIN_RENEW_SECS: u64 = 30;
const PORT_MAP_MAX_RENEW_SECS: u64 = 900;

/// Computes the renewal interval from the router-granted lease lifetime (RFC 5351 / RFC 6887:
/// renew at half the granted lifetime, clamped to `[30s, 900s]`).
pub fn compute_renewal_interval(lifetime_secs: u32) -> Duration {
    Duration::from_secs(
        ((lifetime_secs / 2) as u64).clamp(PORT_MAP_MIN_RENEW_SECS, PORT_MAP_MAX_RENEW_SECS),
    )
}
const PCP_NATPMP_PORT: u16 = 5351;
const PROTO_UDP: u8 = 17;
const PCP_VERSION: u8 = 2;
const PCP_OPCODE_MAP: u8 = 1;
const PCP_RESPONSE_BIT: u8 = 0x80;
const NATPMP_VERSION: u8 = 0;
const NATPMP_OP_EXT_ADDR: u8 = 0;
const NATPMP_OP_MAP_UDP: u8 = 1;
const GATEWAY_RPC_TIMEOUT: Duration = Duration::from_millis(600);
const UPNP_TOTAL_TIMEOUT: Duration = Duration::from_millis(1500);
const UPNP_MAX_BODY_BYTES: usize = 64 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MappingProtocol {
    Pcp,
    NatPmp,
    UpnpIgd,
}

impl MappingProtocol {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Pcp => "PCP",
            Self::NatPmp => "NAT-PMP",
            Self::UpnpIgd => "UPnP-IGD",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PortMapping {
    pub protocol: MappingProtocol,
    pub gateway_ip: Ipv4Addr,
    pub local_ip: Ipv4Addr,
    pub internal_port: u16,
    pub external_ip: Ipv4Addr,
    pub external_port: u16,
    pub lifetime_secs: u32,
}

const MAX_CONSECUTIVE_RENEWAL_FAILURES: u8 = 2;

pub struct PortMappingGuard {
    pub mapping: PortMapping,
    live_mapping: Arc<RwLock<PortMapping>>,
    expired: Arc<AtomicBool>,
    pcp_nonce: Option<[u8; 12]>,
    upnp_control: Option<(String, String)>,
    renew_stop: Option<watch::Sender<bool>>,
}

impl PortMappingGuard {
    fn new(
        mapping: PortMapping,
        pcp_nonce: Option<[u8; 12]>,
        upnp_control: Option<(String, String)>,
    ) -> Self {
        Self {
            mapping,
            live_mapping: Arc::new(RwLock::new(mapping)),
            expired: Arc::new(AtomicBool::new(false)),
            pcp_nonce,
            upnp_control,
            renew_stop: None,
        }
    }

    pub fn is_expired(&self) -> bool {
        self.expired.load(Ordering::Acquire)
    }

    pub fn current_mapping(&self) -> PortMapping {
        *self
            .live_mapping
            .read()
            .unwrap_or_else(|e| e.into_inner())
    }

    pub fn external_addr(&self) -> Option<SocketAddr> {
        if self.is_expired() {
            return None;
        }
        let m = self.current_mapping();
        Some(SocketAddr::new(IpAddr::V4(m.external_ip), m.external_port))
    }

    /// Returns true iff this mapping is still healthy and matches the current network context
    /// (gateway IP, local IPv4, and latest STUN-observed public IPv4).
    pub fn matches_network(
        &self,
        current_gw_local: Option<(Ipv4Addr, Ipv4Addr)>,
        stun_external_ipv4: Option<Ipv4Addr>,
    ) -> bool {
        if self.is_expired() {
            return false;
        }
        let Some((gw_ip, local_ip)) = current_gw_local else {
            return false;
        };
        let m = self.current_mapping();
        if m.gateway_ip != gw_ip || m.local_ip != local_ip {
            return false;
        }
        if let Some(ext) = stun_external_ipv4 {
            if ext != m.external_ip {
                return false;
            }
        }
        true
    }

    pub fn start_renewal(&mut self) {
        if self.renew_stop.is_some() {
            return;
        }
        let (tx, mut rx) = watch::channel(false);
        self.renew_stop = Some(tx);
        let live_mapping = self.live_mapping.clone();
        let expired = self.expired.clone();
        let pcp_nonce = self.pcp_nonce;
        let upnp_control = self.upnp_control.clone();
        let mut renew_interval = compute_renewal_interval(self.current_mapping().lifetime_secs);
        let mut consecutive_failures: u8 = 0;
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = time::sleep(renew_interval) => {
                        let m = *live_mapping.read().unwrap_or_else(|e| e.into_inner());
                        let renewed = match m.protocol {
                            MappingProtocol::Pcp => {
                                if let Some(nonce) = pcp_nonce {
                                    if let Some((new_ip, new_port, granted_lifetime)) = send_pcp_map(
                                        m.gateway_ip,
                                        m.local_ip,
                                        m.internal_port,
                                        m.external_port,
                                        PORT_MAP_LIFETIME_SECS,
                                        nonce,
                                    ).await {
                                        if new_port > 0 && granted_lifetime > 0 && verify_mapping_not_cgnat(new_ip, None) {
                                            let mut w = live_mapping.write().unwrap_or_else(|e| e.into_inner());
                                            w.external_ip = new_ip;
                                            w.external_port = new_port;
                                            w.lifetime_secs = granted_lifetime;
                                            renew_interval = compute_renewal_interval(granted_lifetime);
                                            true
                                        } else {
                                            false
                                        }
                                    } else {
                                        false
                                    }
                                } else {
                                    false
                                }
                            }
                            MappingProtocol::NatPmp => {
                                let ext_ip_opt = send_natpmp_external_addr(m.gateway_ip).await;
                                let map_opt = send_natpmp_map(
                                    m.gateway_ip,
                                    m.internal_port,
                                    m.external_port,
                                    PORT_MAP_LIFETIME_SECS,
                                ).await;
                                if let (Some(new_ip), Some((_, new_port, granted_lifetime))) = (ext_ip_opt, map_opt) {
                                    if new_port > 0 && granted_lifetime > 0 && verify_mapping_not_cgnat(new_ip, None) {
                                        let mut w = live_mapping.write().unwrap_or_else(|e| e.into_inner());
                                        w.external_ip = new_ip;
                                        w.external_port = new_port;
                                        w.lifetime_secs = granted_lifetime;
                                        renew_interval = compute_renewal_interval(granted_lifetime);
                                        true
                                    } else {
                                        false
                                    }
                                } else {
                                    false
                                }
                            }
                            MappingProtocol::UpnpIgd => {
                                if let Some((ref control_url, ref service_type)) = upnp_control {
                                    let ext_ok = if let Some(client) = build_upnp_http_client(UPNP_TOTAL_TIMEOUT) {
                                        upnp_get_external_ip(&client, control_url, service_type).await
                                    } else {
                                        None
                                    };
                                    let map_ok = upnp_add_port_mapping(
                                        control_url,
                                        service_type,
                                        m.local_ip,
                                        m.internal_port,
                                        m.external_port,
                                        PORT_MAP_LIFETIME_SECS,
                                    ).await.is_some();
                                    if let (Some(new_ip), true) = (ext_ok, map_ok) {
                                        if verify_mapping_not_cgnat(new_ip, None) {
                                            let mut w = live_mapping.write().unwrap_or_else(|e| e.into_inner());
                                            w.external_ip = new_ip;
                                            true
                                        } else {
                                            false
                                        }
                                    } else {
                                        false
                                    }
                                } else {
                                    false
                                }
                            }
                        };
                        if renewed {
                            consecutive_failures = 0;
                        } else {
                            consecutive_failures = consecutive_failures.saturating_add(1);
                            if consecutive_failures >= MAX_CONSECUTIVE_RENEWAL_FAILURES {
                                log::info!(
                                    "vibe_p2p upnp: marking {} mapping expired after {} consecutive renewal failures",
                                    m.protocol.as_str(),
                                    consecutive_failures
                                );
                                expired.store(true, Ordering::Release);
                                break;
                            }
                        }
                    }
                    changed = rx.changed() => {
                        if changed.is_err() || *rx.borrow() {
                            break;
                        }
                    }
                }
            }
        });
    }
}

impl Drop for PortMappingGuard {
    fn drop(&mut self) {
        if let Some(tx) = self.renew_stop.take() {
            let _ = tx.send(true);
        }
        let m = self.current_mapping();
        let gw = SocketAddr::new(IpAddr::V4(m.gateway_ip), PCP_NATPMP_PORT);
        match m.protocol {
            MappingProtocol::Pcp => {
                if let Some(nonce) = self.pcp_nonce {
                    let pkt = build_pcp_map_request(
                        m.local_ip,
                        m.internal_port,
                        m.external_port,
                        0,
                        nonce,
                    );
                    if let Ok(sock) = std::net::UdpSocket::bind("0.0.0.0:0") {
                        let _ = sock.set_nonblocking(true);
                        let _ = sock.send_to(&pkt, gw);
                    }
                }
            }
            MappingProtocol::NatPmp => {
                let pkt = build_natpmp_map_request(m.internal_port, 0, 0);
                if let Ok(sock) = std::net::UdpSocket::bind("0.0.0.0:0") {
                    let _ = sock.set_nonblocking(true);
                    let _ = sock.send_to(&pkt, gw);
                }
            }
            MappingProtocol::UpnpIgd => {
                if let Some((control_url, service_type)) = self.upnp_control.take() {
                    let ext_port = m.external_port;
                    if let Ok(handle) = tokio::runtime::Handle::try_current() {
                        handle.spawn(async move {
                            let _ = time::timeout(
                                Duration::from_secs(1),
                                upnp_delete_port_mapping(&control_url, &service_type, ext_port),
                            )
                            .await;
                        });
                    }
                }
            }
        }
    }
}

pub fn build_pcp_map_request(
    client_ip: Ipv4Addr,
    internal_port: u16,
    suggested_external_port: u16,
    lifetime_secs: u32,
    nonce: [u8; 12],
) -> [u8; 60] {
    let mut pkt = [0u8; 60];
    pkt[0] = PCP_VERSION;
    pkt[1] = PCP_OPCODE_MAP;
    pkt[4..8].copy_from_slice(&lifetime_secs.to_be_bytes());
    // Client IP as IPv4-mapped IPv6 (::ffff:a.b.c.d)
    pkt[18] = 0xff;
    pkt[19] = 0xff;
    pkt[20..24].copy_from_slice(&client_ip.octets());
    // MAP opcode payload
    pkt[24..36].copy_from_slice(&nonce);
    pkt[36] = PROTO_UDP;
    pkt[40..42].copy_from_slice(&internal_port.to_be_bytes());
    pkt[42..44].copy_from_slice(&suggested_external_port.to_be_bytes());
    // Suggested external IP = ::ffff:0.0.0.0
    pkt[54] = 0xff;
    pkt[55] = 0xff;
    pkt
}

pub fn parse_pcp_map_response(
    resp: &[u8],
    expected_nonce: &[u8; 12],
) -> Option<(Ipv4Addr, u16, u32)> {
    if resp.len() < 60 {
        return None;
    }
    if resp[0] != PCP_VERSION || resp[1] != (PCP_RESPONSE_BIT | PCP_OPCODE_MAP) {
        return None;
    }
    // Byte 3 is result code (0 = SUCCESS).
    if resp[3] != 0 {
        return None;
    }
    if &resp[24..36] != expected_nonce {
        return None;
    }
    if resp[36] != PROTO_UDP {
        return None;
    }
    let lifetime = u32::from_be_bytes([resp[4], resp[5], resp[6], resp[7]]);
    let ext_port = u16::from_be_bytes([resp[42], resp[43]]);
    // Verify IPv4-mapped IPv6 prefix ::ffff:0:0/96
    if resp[44..54] != [0u8; 10] || resp[54] != 0xff || resp[55] != 0xff {
        return None;
    }
    let ext_ip = Ipv4Addr::new(resp[56], resp[57], resp[58], resp[59]);
    Some((ext_ip, ext_port, lifetime))
}

pub fn build_natpmp_external_addr_request() -> [u8; 2] {
    [NATPMP_VERSION, NATPMP_OP_EXT_ADDR]
}

pub fn parse_natpmp_external_addr_response(resp: &[u8]) -> Option<Ipv4Addr> {
    if resp.len() < 12 {
        return None;
    }
    if resp[0] != NATPMP_VERSION || resp[1] != (128 + NATPMP_OP_EXT_ADDR) {
        return None;
    }
    let result_code = u16::from_be_bytes([resp[2], resp[3]]);
    if result_code != 0 {
        return None;
    }
    Some(Ipv4Addr::new(resp[8], resp[9], resp[10], resp[11]))
}

pub fn build_natpmp_map_request(
    internal_port: u16,
    suggested_external_port: u16,
    lifetime_secs: u32,
) -> [u8; 12] {
    let mut pkt = [0u8; 12];
    pkt[0] = NATPMP_VERSION;
    pkt[1] = NATPMP_OP_MAP_UDP;
    pkt[4..6].copy_from_slice(&internal_port.to_be_bytes());
    pkt[6..8].copy_from_slice(&suggested_external_port.to_be_bytes());
    pkt[8..12].copy_from_slice(&lifetime_secs.to_be_bytes());
    pkt
}

pub fn parse_natpmp_map_response(resp: &[u8]) -> Option<(u16, u16, u32)> {
    if resp.len() < 16 {
        return None;
    }
    if resp[0] != NATPMP_VERSION || resp[1] != (128 + NATPMP_OP_MAP_UDP) {
        return None;
    }
    let result_code = u16::from_be_bytes([resp[2], resp[3]]);
    if result_code != 0 {
        return None;
    }
    let internal_port = u16::from_be_bytes([resp[8], resp[9]]);
    let external_port = u16::from_be_bytes([resp[10], resp[11]]);
    let lifetime = u32::from_be_bytes([resp[12], resp[13], resp[14], resp[15]]);
    Some((internal_port, external_port, lifetime))
}

pub fn is_public_ipv4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    if o[0] == 0
        || o[0] == 10
        || o[0] == 127
        || o[0] >= 224
        || (o[0] == 100 && (o[1] & 0xc0) == 64)
        || (o[0] == 169 && o[1] == 254)
        || (o[0] == 172 && (16..=31).contains(&o[1]))
        || (o[0] == 192 && o[1] == 168)
        || (o[0] == 198 && (o[1] == 18 || o[1] == 19))
        || (o[0] == 6 && o[1] == 6)
    {
        return false;
    }
    true
}

/// Cross-verifies a gateway-reported external IPv4 against STUN to detect upstream CGNAT.
pub fn verify_mapping_not_cgnat(mapped_ip: Ipv4Addr, stun_ip: Option<Ipv4Addr>) -> bool {
    if !is_public_ipv4(mapped_ip) {
        return false;
    }
    match stun_ip {
        Some(ext) => ext == mapped_ip,
        None => true,
    }
}

pub async fn current_gateway_and_local_ipv4() -> Option<(Ipv4Addr, Ipv4Addr)> {
    resolve_gateway_and_local_ipv4().await
}

async fn resolve_gateway_and_local_ipv4() -> Option<(Ipv4Addr, Ipv4Addr)> {
    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        None
    }
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let gw_ip = tokio::task::spawn_blocking(|| {
            default_net::get_default_gateway()
                .ok()
                .and_then(|gw| match gw.ip_addr {
                    IpAddr::V4(v4) => Some(v4),
                    IpAddr::V6(_) => None,
                })
        })
        .await
        .ok()??;

        let sock = UdpSocket::bind("0.0.0.0:0").await.ok()?;
        sock.connect(SocketAddr::new(IpAddr::V4(gw_ip), PCP_NATPMP_PORT))
            .await
            .ok()?;
        let local_ip = match sock.local_addr().ok()?.ip() {
            IpAddr::V4(v4) => v4,
            IpAddr::V6(_) => return None,
        };
        Some((gw_ip, local_ip))
    }
}

async fn send_pcp_map(
    gateway_ip: Ipv4Addr,
    local_ip: Ipv4Addr,
    internal_port: u16,
    suggested_external_port: u16,
    lifetime_secs: u32,
    nonce: [u8; 12],
) -> Option<(Ipv4Addr, u16, u32)> {
    let sock = UdpSocket::bind("0.0.0.0:0").await.ok()?;
    let gw = SocketAddr::new(IpAddr::V4(gateway_ip), PCP_NATPMP_PORT);
    sock.connect(gw).await.ok()?;
    let pkt = build_pcp_map_request(
        local_ip,
        internal_port,
        suggested_external_port,
        lifetime_secs,
        nonce,
    );
    sock.send(&pkt).await.ok()?;
    let mut buf = [0u8; 128];
    let n = time::timeout(GATEWAY_RPC_TIMEOUT, sock.recv(&mut buf))
        .await
        .ok()?
        .ok()?;
    parse_pcp_map_response(&buf[..n], &nonce)
}

async fn send_natpmp_external_addr(gateway_ip: Ipv4Addr) -> Option<Ipv4Addr> {
    let sock = UdpSocket::bind("0.0.0.0:0").await.ok()?;
    let gw = SocketAddr::new(IpAddr::V4(gateway_ip), PCP_NATPMP_PORT);
    sock.connect(gw).await.ok()?;
    let req = build_natpmp_external_addr_request();
    sock.send(&req).await.ok()?;
    let mut buf = [0u8; 64];
    let n = time::timeout(GATEWAY_RPC_TIMEOUT, sock.recv(&mut buf))
        .await
        .ok()?
        .ok()?;
    parse_natpmp_external_addr_response(&buf[..n])
}

async fn send_natpmp_map(
    gateway_ip: Ipv4Addr,
    internal_port: u16,
    suggested_external_port: u16,
    lifetime_secs: u32,
) -> Option<(u16, u16, u32)> {
    let sock = UdpSocket::bind("0.0.0.0:0").await.ok()?;
    let gw = SocketAddr::new(IpAddr::V4(gateway_ip), PCP_NATPMP_PORT);
    sock.connect(gw).await.ok()?;
    let req = build_natpmp_map_request(internal_port, suggested_external_port, lifetime_secs);
    sock.send(&req).await.ok()?;
    let mut buf = [0u8; 64];
    let n = time::timeout(GATEWAY_RPC_TIMEOUT, sock.recv(&mut buf))
        .await
        .ok()?
        .ok()?;
    parse_natpmp_map_response(&buf[..n])
}

const UPNP_READONLY_PROBE_TIMEOUT: Duration = Duration::from_millis(1000);

/// Read-only gateway external IPv4 discovery (`NAT-PMP -> UPnP-IGD GetExternalIPAddress`)
/// without creating any router port mapping. Used by `NatProfileCache` so the GUI process
/// accurately reflects local router UPnP/NAT-PMP capability even when macOS `--server` runs
/// in a separate LaunchAgent process or when incoming connections are disabled.
pub async fn probe_gateway_external_ipv4() -> Option<Ipv4Addr> {
    let (gateway_ip, _local_ip) = resolve_gateway_and_local_ipv4().await?;
    if let Some(ext_ip) = send_natpmp_external_addr(gateway_ip).await {
        return Some(ext_ip);
    }
    match time::timeout(
        UPNP_READONLY_PROBE_TIMEOUT,
        probe_upnp_igd_external_ip(gateway_ip),
    )
    .await
    {
        Ok(ip) => ip,
        Err(_) => None,
    }
}

async fn probe_upnp_igd_external_ip(gateway_ip: Ipv4Addr) -> Option<Ipv4Addr> {
    let parsed_loc = discover_upnp_location(gateway_ip).await?;
    let client = build_upnp_http_client(UPNP_READONLY_PROBE_TIMEOUT)?;
    let resp = client.get(parsed_loc.clone()).send().await.ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let body_bytes = resp.bytes().await.ok()?;
    if body_bytes.len() > UPNP_MAX_BODY_BYTES {
        return None;
    }
    let xml = std::str::from_utf8(&body_bytes).ok()?;
    let (service_type, raw_control_url) = extract_upnp_wan_control(xml)?;
    let control_url = resolve_safe_upnp_control_url(&parsed_loc, &raw_control_url)?.to_string();
    upnp_get_external_ip(&client, &control_url, &service_type).await
}

/// Attempts `PCP -> NAT-PMP -> UPnP-IGD` port mapping and cross-verifies against STUN to reject CGNAT.
/// If CGNAT is detected, the mapping is immediately released via `PortMappingGuard::drop`.
pub async fn try_map_udp_port(
    internal_port: u16,
    stun_external_ipv4: Option<Ipv4Addr>,
) -> Option<PortMappingGuard> {
    if internal_port == 0 {
        return None;
    }
    let (gateway_ip, local_ip) = resolve_gateway_and_local_ipv4().await?;

    // 1. PCP (RFC 6887)
    let mut nonce = [0u8; 12];
    rand::thread_rng().fill_bytes(&mut nonce);
    if let Some((ext_ip, ext_port, lifetime)) = send_pcp_map(
        gateway_ip,
        local_ip,
        internal_port,
        internal_port,
        PORT_MAP_LIFETIME_SECS,
        nonce,
    )
    .await
    {
        if ext_port > 0 && lifetime > 0 {
            let guard = PortMappingGuard::new(
                PortMapping {
                    protocol: MappingProtocol::Pcp,
                    gateway_ip,
                    local_ip,
                    internal_port,
                    external_ip: ext_ip,
                    external_port: ext_port,
                    lifetime_secs: lifetime,
                },
                Some(nonce),
                None,
            );
            if verify_mapping_not_cgnat(ext_ip, stun_external_ipv4) {
                log::info!(
                    "vibe_p2p upnp: mapped via {} (lifetime={}s)",
                    guard.mapping.protocol.as_str(),
                    lifetime
                );
                return Some(guard);
            }
            log::debug!("vibe_p2p upnp: PCP mapping rejected by STUN CGNAT verification");
            drop(guard);
            return None;
        }
    }

    // 2. NAT-PMP (RFC 5351)
    if let Some(ext_ip) = send_natpmp_external_addr(gateway_ip).await {
        if let Some((_, ext_port, lifetime)) =
            send_natpmp_map(gateway_ip, internal_port, internal_port, PORT_MAP_LIFETIME_SECS).await
        {
            if ext_port > 0 && lifetime > 0 {
                let guard = PortMappingGuard::new(
                    PortMapping {
                        protocol: MappingProtocol::NatPmp,
                        gateway_ip,
                        local_ip,
                        internal_port,
                        external_ip: ext_ip,
                        external_port: ext_port,
                        lifetime_secs: lifetime,
                    },
                    None,
                    None,
                );
                if verify_mapping_not_cgnat(ext_ip, stun_external_ipv4) {
                    log::info!("vibe_p2p upnp: mapped via NAT-PMP (lifetime={}s)", lifetime);
                    return Some(guard);
                }
                log::debug!("vibe_p2p upnp: NAT-PMP mapping rejected by STUN CGNAT verification");
                drop(guard);
                return None;
            }
        }
    }

    // 3. UPnP-IGD v1/v2 best-effort fallback (strictly bounded by 1.5s & 64KB)
    match time::timeout(
        UPNP_TOTAL_TIMEOUT,
        try_upnp_igd_map(gateway_ip, local_ip, internal_port, stun_external_ipv4),
    )
    .await
    {
        Ok(guard) => guard,
        Err(_) => None,
    }
}

fn build_upnp_http_client(timeout: Duration) -> Option<reqwest::Client> {
    reqwest::Client::builder()
        .timeout(timeout)
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .ok()
}

/// SSRF guard for SSDP `LOCATION`: must be plain HTTP on the exact default LAN gateway IP.
pub fn parse_safe_upnp_location(location: &str, gateway_ip: Ipv4Addr) -> Option<Url> {
    let parsed = Url::parse(location.trim()).ok()?;
    if parsed.scheme() != "http" {
        return None;
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return None;
    }
    let host_ip: Ipv4Addr = parsed.host_str()?.parse().ok()?;
    if host_ip != gateway_ip {
        return None;
    }
    if super::nat_probe::is_usable_lan_or_vpn_ipv4(host_ip) != Some(1) {
        return None;
    }
    Some(parsed)
}

/// SSRF guard for `<controlURL>`: after resolving relative to `loc`, scheme, host, and port
/// must match `loc` identically so an untrusted XML body cannot redirect SOAP POSTs elsewhere.
pub fn resolve_safe_upnp_control_url(loc: &Url, raw_control_url: &str) -> Option<Url> {
    let trimmed = raw_control_url.trim();
    if trimmed.is_empty() {
        return None;
    }
    let joined = loc.join(trimmed).ok()?;
    if joined.scheme() != "http" {
        return None;
    }
    if !joined.username().is_empty() || joined.password().is_some() {
        return None;
    }
    if joined.host() != loc.host()
        || joined.port_or_known_default() != loc.port_or_known_default()
    {
        return None;
    }
    Some(joined)
}

async fn try_upnp_igd_map(
    gateway_ip: Ipv4Addr,
    local_ip: Ipv4Addr,
    internal_port: u16,
    stun_external_ipv4: Option<Ipv4Addr>,
) -> Option<PortMappingGuard> {
    let parsed_loc = discover_upnp_location(gateway_ip).await?;

    let client = build_upnp_http_client(UPNP_TOTAL_TIMEOUT)?;
    let resp = client.get(parsed_loc.clone()).send().await.ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let body_bytes = resp.bytes().await.ok()?;
    if body_bytes.len() > UPNP_MAX_BODY_BYTES {
        return None;
    }
    let xml = std::str::from_utf8(&body_bytes).ok()?;
    let (service_type, raw_control_url) = extract_upnp_wan_control(xml)?;
    let control_url = resolve_safe_upnp_control_url(&parsed_loc, &raw_control_url)?.to_string();

    let ext_ip = upnp_get_external_ip(&client, &control_url, &service_type).await?;
    if !verify_mapping_not_cgnat(ext_ip, stun_external_ipv4) {
        log::debug!("vibe_p2p upnp: UPnP-IGD external IP rejected by STUN CGNAT check");
        return None;
    }

    upnp_add_port_mapping(
        &control_url,
        &service_type,
        local_ip,
        internal_port,
        internal_port,
        PORT_MAP_LIFETIME_SECS,
    )
    .await?;

    log::info!(
        "vibe_p2p upnp: mapped via UPnP-IGD (lifetime={}s)",
        PORT_MAP_LIFETIME_SECS
    );
    Some(PortMappingGuard::new(
        PortMapping {
            protocol: MappingProtocol::UpnpIgd,
            gateway_ip,
            local_ip,
            internal_port,
            external_ip: ext_ip,
            external_port: internal_port,
            lifetime_secs: PORT_MAP_LIFETIME_SECS,
        },
        None,
        Some((control_url, service_type)),
    ))
}

fn extract_ssdp_location(packet: &[u8]) -> Option<String> {
    let text = std::str::from_utf8(packet).ok()?;
    for line in text.lines() {
        if let Some((k, v)) = line.split_once(':') {
            if k.trim().eq_ignore_ascii_case("location") {
                let loc = v.trim();
                if !loc.is_empty() {
                    return Some(loc.to_owned());
                }
            }
        }
    }
    None
}

fn match_gateway_ssdp_response(
    src_ip: std::net::IpAddr,
    packet: &[u8],
    gateway_ip: Ipv4Addr,
) -> Option<Url> {
    if src_ip != std::net::IpAddr::V4(gateway_ip) {
        return None;
    }
    let location = extract_ssdp_location(packet)?;
    parse_safe_upnp_location(&location, gateway_ip)
}

async fn discover_upnp_location(gateway_ip: Ipv4Addr) -> Option<Url> {
    let sock = UdpSocket::bind("0.0.0.0:0").await.ok()?;
    let ssdp_addr: SocketAddr = "239.255.255.250:1900".parse().ok()?;
    for st in [
        "urn:schemas-upnp-org:service:WANIPConnection:1",
        "urn:schemas-upnp-org:service:WANPPPConnection:1",
    ] {
        let req = format!(
            "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: {st}\r\n\r\n"
        );
        let _ = sock.send_to(req.as_bytes(), ssdp_addr).await;
    }
    let deadline = time::Instant::now() + Duration::from_millis(500);
    let mut buf = [0u8; 2048];
    loop {
        let remaining = deadline.saturating_duration_since(time::Instant::now());
        if remaining.is_zero() {
            return None;
        }
        let Ok(Ok((n, src))) = time::timeout(remaining, sock.recv_from(&mut buf)).await else {
            return None;
        };
        if let Some(url) = match_gateway_ssdp_response(src.ip(), &buf[..n], gateway_ip) {
            return Some(url);
        }
    }
}

fn extract_xml_tag<'a>(xml: &'a str, tag: &str) -> Option<&'a str> {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    let start = xml.find(&open)? + open.len();
    let end = xml[start..].find(&close)?;
    Some(xml[start..start + end].trim())
}

fn extract_upnp_wan_control(xml: &str) -> Option<(String, String)> {
    for service_block in xml.split("<service>").skip(1) {
        let block = service_block.split("</service>").next().unwrap_or("");
        let Some(st) = extract_xml_tag(block, "serviceType") else {
            continue;
        };
        if st.contains("WANIPConnection") || st.contains("WANPPPConnection") {
            if let Some(ctrl) = extract_xml_tag(block, "controlURL") {
                return Some((st.to_owned(), ctrl.to_owned()));
            }
        }
    }
    None
}

async fn upnp_get_external_ip(
    client: &reqwest::Client,
    control_url: &str,
    service_type: &str,
) -> Option<Ipv4Addr> {
    let soap = format!(
        "<?xml version=\"1.0\"?>\
         <s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" \
         s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">\
         <s:Body><u:GetExternalIPAddress xmlns:u=\"{service_type}\"/></s:Body></s:Envelope>"
    );
    let resp = client
        .post(control_url)
        .header("Content-Type", "text/xml; charset=\"utf-8\"")
        .header("SOAPAction", format!("\"{service_type}#GetExternalIPAddress\""))
        .body(soap)
        .send()
        .await
        .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let bytes = resp.bytes().await.ok()?;
    if bytes.len() > UPNP_MAX_BODY_BYTES {
        return None;
    }
    let xml = std::str::from_utf8(&bytes).ok()?;
    extract_xml_tag(xml, "NewExternalIPAddress")?.parse().ok()
}

async fn upnp_add_port_mapping(
    control_url: &str,
    service_type: &str,
    local_ip: Ipv4Addr,
    internal_port: u16,
    external_port: u16,
    lifetime_secs: u32,
) -> Option<()> {
    let client = build_upnp_http_client(UPNP_TOTAL_TIMEOUT)?;
    let soap = format!(
        "<?xml version=\"1.0\"?>\
         <s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" \
         s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">\
         <s:Body><u:AddPortMapping xmlns:u=\"{service_type}\">\
         <NewRemoteHost></NewRemoteHost>\
         <NewExternalPort>{external_port}</NewExternalPort>\
         <NewProtocol>UDP</NewProtocol>\
         <NewInternalPort>{internal_port}</NewInternalPort>\
         <NewInternalClient>{local_ip}</NewInternalClient>\
         <NewEnabled>1</NewEnabled>\
         <NewPortMappingDescription>VibeRemote</NewPortMappingDescription>\
         <NewLeaseDuration>{lifetime_secs}</NewLeaseDuration>\
         </u:AddPortMapping></s:Body></s:Envelope>"
    );
    let resp = client
        .post(control_url)
        .header("Content-Type", "text/xml; charset=\"utf-8\"")
        .header("SOAPAction", format!("\"{service_type}#AddPortMapping\""))
        .body(soap)
        .send()
        .await
        .ok()?;
    resp.status().is_success().then_some(())
}

async fn upnp_delete_port_mapping(
    control_url: &str,
    service_type: &str,
    external_port: u16,
) -> Option<()> {
    let client = build_upnp_http_client(Duration::from_secs(1))?;
    let soap = format!(
        "<?xml version=\"1.0\"?>\
         <s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" \
         s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">\
         <s:Body><u:DeletePortMapping xmlns:u=\"{service_type}\">\
         <NewRemoteHost></NewRemoteHost>\
         <NewExternalPort>{external_port}</NewExternalPort>\
         <NewProtocol>UDP</NewProtocol>\
         </u:DeletePortMapping></s:Body></s:Envelope>"
    );
    let resp = client
        .post(control_url)
        .header("Content-Type", "text/xml; charset=\"utf-8\"")
        .header("SOAPAction", format!("\"{service_type}#DeletePortMapping\""))
        .body(soap)
        .send()
        .await
        .ok()?;
    resp.status().is_success().then_some(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pcp_map_packet_encode_and_response_decode() {
        let client_ip = Ipv4Addr::new(192, 168, 1, 25);
        let nonce = [0x11u8; 12];
        let req = build_pcp_map_request(client_ip, 51234, 51234, 1800, nonce);
        assert_eq!(req.len(), 60);
        assert_eq!(req[0], 2);
        assert_eq!(req[1], 1);
        assert_eq!(u32::from_be_bytes([req[4], req[5], req[6], req[7]]), 1800);
        assert_eq!(&req[18..24], &[0xff, 0xff, 192, 168, 1, 25]);
        assert_eq!(&req[24..36], &nonce);
        assert_eq!(req[36], PROTO_UDP);
        assert_eq!(u16::from_be_bytes([req[40], req[41]]), 51234);

        let mut resp = req;
        resp[1] = PCP_RESPONSE_BIT | PCP_OPCODE_MAP;
        resp[3] = 0; // SUCCESS
        resp[42..44].copy_from_slice(&52000u16.to_be_bytes());
        resp[54] = 0xff;
        resp[55] = 0xff;
        resp[56..60].copy_from_slice(&[203, 0, 113, 9]);

        assert_eq!(
            parse_pcp_map_response(&resp, &nonce),
            Some((Ipv4Addr::new(203, 0, 113, 9), 52000, 1800))
        );
        // Nonce mismatch must fail.
        assert_eq!(parse_pcp_map_response(&resp, &[0x22u8; 12]), None);
        // Non-zero result code must fail.
        resp[3] = 2;
        assert_eq!(parse_pcp_map_response(&resp, &nonce), None);
    }

    #[test]
    fn natpmp_packet_encode_and_response_decode() {
        assert_eq!(build_natpmp_external_addr_request(), [0, 0]);
        let ext_resp = [0, 128, 0, 0, 0, 0, 1, 0, 198, 51, 100, 7];
        assert_eq!(
            parse_natpmp_external_addr_response(&ext_resp),
            Some(Ipv4Addr::new(198, 51, 100, 7))
        );

        let map_req = build_natpmp_map_request(45000, 45000, 1800);
        assert_eq!(map_req[0], 0);
        assert_eq!(map_req[1], 1);
        assert_eq!(u16::from_be_bytes([map_req[4], map_req[5]]), 45000);
        assert_eq!(u32::from_be_bytes([map_req[8], map_req[9], map_req[10], map_req[11]]), 1800);

        let mut map_resp = [0u8; 16];
        map_resp[0] = 0;
        map_resp[1] = 129;
        map_resp[8..10].copy_from_slice(&45000u16.to_be_bytes());
        map_resp[10..12].copy_from_slice(&45123u16.to_be_bytes());
        map_resp[12..16].copy_from_slice(&1800u32.to_be_bytes());
        assert_eq!(
            parse_natpmp_map_response(&map_resp),
            Some((45000, 45123, 1800))
        );
    }

    #[test]
    fn cgnat_cross_verification() {
        let pub_ip = Ipv4Addr::new(203, 0, 113, 10);
        let other_pub = Ipv4Addr::new(198, 51, 100, 20);
        assert!(verify_mapping_not_cgnat(pub_ip, Some(pub_ip)));
        assert!(verify_mapping_not_cgnat(pub_ip, None));
        // Upstream CGNAT mismatch -> rejected
        assert!(!verify_mapping_not_cgnat(pub_ip, Some(other_pub)));
        // Private / CGNAT / link-local mapped IPs -> always rejected
        assert!(!verify_mapping_not_cgnat(Ipv4Addr::new(100, 64, 1, 2), None));
        assert!(!verify_mapping_not_cgnat(Ipv4Addr::new(10, 0, 0, 1), None));
        assert!(!verify_mapping_not_cgnat(Ipv4Addr::new(192, 168, 1, 1), None));
        assert!(!verify_mapping_not_cgnat(Ipv4Addr::new(169, 254, 1, 1), None));
        assert!(!verify_mapping_not_cgnat(Ipv4Addr::new(127, 0, 0, 1), None));
    }

    #[test]
    fn upnp_ssrf_guards_enforce_gateway_origin_on_location_and_control_url() {
        let gw = Ipv4Addr::new(192, 168, 1, 1);
        let loc = parse_safe_upnp_location("http://192.168.1.1:5000/rootDesc.xml", gw)
            .expect("exact LAN gateway http URL must be accepted");

        // Reject non-gateway RFC1918 host, localhost, metadata IP, https, and credentials
        assert!(parse_safe_upnp_location("http://192.168.1.99:5000/rootDesc.xml", gw).is_none());
        assert!(parse_safe_upnp_location("http://127.0.0.1:5000/rootDesc.xml", gw).is_none());
        assert!(parse_safe_upnp_location("http://169.254.169.254/latest", gw).is_none());
        assert!(parse_safe_upnp_location("https://192.168.1.1:5000/rootDesc.xml", gw).is_none());
        assert!(parse_safe_upnp_location("http://user:pass@192.168.1.1:5000/desc.xml", gw).is_none());

        // Relative and same-origin control URLs are allowed
        assert_eq!(
            resolve_safe_upnp_control_url(&loc, "/ctl/IPConn").unwrap().as_str(),
            "http://192.168.1.1:5000/ctl/IPConn"
        );
        assert_eq!(
            resolve_safe_upnp_control_url(&loc, "http://192.168.1.1:5000/upnp/control/WANIPConn1")
                .unwrap()
                .as_str(),
            "http://192.168.1.1:5000/upnp/control/WANIPConn1"
        );

        // SSRF controlURL redirects to localhost, metadata, another LAN IP, another port, or https are rejected
        assert!(resolve_safe_upnp_control_url(&loc, "http://127.0.0.1:8080/admin").is_none());
        assert!(resolve_safe_upnp_control_url(&loc, "http://169.254.169.254/latest").is_none());
        assert!(resolve_safe_upnp_control_url(&loc, "http://192.168.1.2:5000/ctl").is_none());
        assert!(resolve_safe_upnp_control_url(&loc, "http://192.168.1.1:9999/ctl").is_none());
        assert!(resolve_safe_upnp_control_url(&loc, "https://192.168.1.1:5000/ctl").is_none());
        assert!(resolve_safe_upnp_control_url(&loc, "//127.0.0.1:5000/ctl").is_none());
    }

    #[test]
    fn ssdp_gateway_matcher_skips_non_gateway_devices_and_accepts_router() {
        let gw = Ipv4Addr::new(192, 168, 1, 1);
        let nas_ip = std::net::IpAddr::V4(Ipv4Addr::new(192, 168, 1, 50));
        let gw_ip = std::net::IpAddr::V4(gw);

        let nas_resp = b"HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.50:5000/desc.xml\r\n\r\n";
        let spoofed_nas = b"HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.1:5000/desc.xml\r\n\r\n";
        let router_resp = b"HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.1:1900/igd.xml\r\n\r\n";

        assert!(match_gateway_ssdp_response(nas_ip, nas_resp, gw).is_none());
        assert!(match_gateway_ssdp_response(nas_ip, spoofed_nas, gw).is_none());
        assert_eq!(
            match_gateway_ssdp_response(gw_ip, router_resp, gw)
                .unwrap()
                .as_str(),
            "http://192.168.1.1:1900/igd.xml"
        );
    }

    #[test]
    fn compute_renewal_interval_respects_short_and_long_router_leases() {
        assert_eq!(compute_renewal_interval(0), Duration::from_secs(30));
        assert_eq!(compute_renewal_interval(60), Duration::from_secs(30));
        assert_eq!(compute_renewal_interval(120), Duration::from_secs(60));
        assert_eq!(compute_renewal_interval(300), Duration::from_secs(150));
        assert_eq!(compute_renewal_interval(1800), Duration::from_secs(900));
        assert_eq!(compute_renewal_interval(7200), Duration::from_secs(900));
    }

    #[test]
    fn port_mapping_guard_detects_network_or_ip_change_and_expiry() {
        let gw = Ipv4Addr::new(192, 168, 1, 1);
        let local = Ipv4Addr::new(192, 168, 1, 100);
        let pub_a = Ipv4Addr::new(203, 0, 113, 10);
        let pub_b = Ipv4Addr::new(198, 51, 100, 42);
        let guard = PortMappingGuard::new(
            PortMapping {
                protocol: MappingProtocol::Pcp,
                gateway_ip: gw,
                local_ip: local,
                internal_port: 51234,
                external_ip: pub_a,
                external_port: 51234,
                lifetime_secs: 1800,
            },
            None,
            None,
        );

        assert_eq!(
            guard.external_addr(),
            Some(SocketAddr::new(IpAddr::V4(pub_a), 51234))
        );
        assert!(guard.matches_network(Some((gw, local)), Some(pub_a)));
        assert!(guard.matches_network(Some((gw, local)), None));

        // PPPoE public IP rotation -> stale mapping invalidated immediately
        assert!(!guard.matches_network(Some((gw, local)), Some(pub_b)));
        // Switching Wi-Fi / gateway or local IP -> stale mapping invalidated
        assert!(!guard.matches_network(Some((Ipv4Addr::new(10, 0, 0, 1), local)), Some(pub_a)));
        assert!(!guard.matches_network(Some((gw, Ipv4Addr::new(192, 168, 1, 200))), Some(pub_a)));
        assert!(!guard.matches_network(None, Some(pub_a)));

        // Consecutive renewal failure expiry suppresses external_addr immediately
        guard.expired.store(true, Ordering::Release);
        assert!(guard.is_expired());
        assert_eq!(guard.external_addr(), None);
        assert!(!guard.matches_network(Some((gw, local)), Some(pub_a)));
    }
}

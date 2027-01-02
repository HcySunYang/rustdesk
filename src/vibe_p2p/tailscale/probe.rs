#[cfg(not(any(target_os = "ios", target_os = "android")))]
use hbb_common::tokio::process::Command;
use hbb_common::{
    anyhow::{anyhow, bail},
    base64::{engine::general_purpose::STANDARD as BASE64_STANDARD, Engine},
    log,
    tokio::{
        self,
        io::{AsyncRead, AsyncReadExt, AsyncWriteExt},
        net::TcpStream,
        sync::Mutex as TokioMutex,
        time,
    },
    ResultType,
};
use lazy_static::lazy_static;
use serde::{Deserialize, Serialize};
#[cfg(not(any(target_os = "ios", target_os = "android")))]
use std::process::Stdio;
use std::{
    collections::HashMap,
    future::Future,
    io::Read,
    net::{IpAddr, Ipv4Addr, Ipv6Addr},
    path::Path,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        RwLock,
    },
    time::{Duration, Instant},
};

pub const LOCAL_API_TIMEOUT: Duration = Duration::from_millis(400);
pub const LOCAL_API_MAX_BODY_BYTES: usize = 512 * 1024;
const LOCAL_API_MAX_HEADER_BYTES: usize = 16 * 1024;
const LOCAL_API_MAX_CHUNKED_WIRE_OVERHEAD: usize = 64 * 1024;
#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub const CLI_TIMEOUT: Duration = Duration::from_millis(1_500);
pub const DISCO_WAKE_BUDGET: Duration = Duration::from_millis(1_200);
pub const STATUS_CACHE_TTL: Duration = Duration::from_secs(20);
pub const MAX_SAMEUSERPROOF_BYTES: usize = 256;

const STANDALONE_IPNPORT_PATH: &str = "/Library/Tailscale/ipnport";
const STANDALONE_DIR: &str = "/Library/Tailscale";
const LOCAL_API_HOST_HEADER: &str = "local-tailscaled.sock";
const UNIX_SOCKET_PATHS: [&str; 2] = [
    "/var/run/tailscaled.socket",
    "/var/run/tailscale/tailscaled.sock",
];

#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub const CLI_WHITELIST_PATHS: [&str; 3] = [
    "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
    "/opt/homebrew/bin/tailscale",
    "/usr/local/bin/tailscale",
];

lazy_static! {
    static ref GLOBAL_TAILSCALE_CACHE: TailscaleStatusCache = TailscaleStatusCache::new();
}

pub fn global_tailscale_cache() -> &'static TailscaleStatusCache {
    &GLOBAL_TAILSCALE_CACHE
}

/// Ephemeral wrapper around `sameuserproof-<port>` with intentionally omitted `Debug` / `Display`
/// implementations and explicit zeroization on `Drop`, guaranteeing credentials never leak.
struct EphemeralAuthToken(Vec<u8>);

impl EphemeralAuthToken {
    fn basic_header_value(&self) -> String {
        let mut raw = Vec::with_capacity(1 + self.0.len());
        raw.push(b':');
        raw.extend_from_slice(&self.0);
        let encoded = BASE64_STANDARD.encode(&raw);
        raw.fill(0);
        encoded
    }
}

impl Drop for EphemeralAuthToken {
    fn drop(&mut self) {
        self.0.fill(0);
    }
}

/// Returns true if `ip` is in Tailscale's CGNAT IPv4 range (`100.64.0.0/10`).
pub fn is_tailscale_ipv4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    o[0] == 100 && (o[1] & 0xc0) == 64
}

/// Returns true if `ip` is in Tailscale's ULA IPv6 range (`fd7a:115c:a1e0::/48`).
pub fn is_tailscale_ipv6(ip: Ipv6Addr) -> bool {
    let s = ip.segments();
    s[0] == 0xfd7a && s[1] == 0x115c && s[2] == 0xa1e0
}

pub fn is_tailscale_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_tailscale_ipv4(v4),
        IpAddr::V6(v6) => is_tailscale_ipv6(v6),
    }
}

#[allow(dead_code)]
pub fn mask_tailscale_ip(ip: IpAddr) -> String {
    match ip {
        IpAddr::V4(v4) if is_tailscale_ipv4(v4) => "100.64.*.*".to_owned(),
        IpAddr::V6(v6) if is_tailscale_ipv6(v6) => "fd7a:115c:a1e0::*".to_owned(),
        IpAddr::V4(_) => "*.*.*.*".to_owned(),
        IpAddr::V6(_) => "*::*".to_owned(),
    }
}

#[allow(dead_code)]
pub fn mask_tailnet_name(name: &str) -> String {
    if name.trim().is_empty() {
        String::new()
    } else {
        "tailnet-***".to_owned()
    }
}

/// Matches Tailscale tunnel interface names across Darwin (`utun*`) and Android/Linux (`tun*`, `tailscale*`).
pub fn is_tailscale_tun_iface_name(name: &str) -> bool {
    let lower = name.trim().to_ascii_lowercase();
    lower.starts_with("utun") || lower.starts_with("tun") || lower.starts_with("tailscale")
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
pub(crate) fn collect_tailscale_utun_ips_from_ifaddrs(
    entries: &[crate::vibe_p2p::nat_probe::IfAddrEntry],
) -> Vec<IpAddr> {
    let mut out = Vec::new();
    for entry in entries {
        if !entry.is_up || entry.is_loopback {
            continue;
        }
        if !is_tailscale_tun_iface_name(&entry.name) {
            continue;
        }
        for &(ip, _) in &entry.ipv4 {
            if is_tailscale_ipv4(ip) {
                out.push(IpAddr::V4(ip));
            }
        }
        for &ip6 in &entry.ipv6 {
            if is_tailscale_ipv6(ip6) {
                out.push(IpAddr::V6(ip6));
            }
        }
    }
    out.sort_unstable();
    out.dedup();
    out
}

/// Collects active non-loopback `utun*` / `tun*` Tailscale IPv4 (`100.64.0.0/10`) and IPv6
/// (`fd7a:115c:a1e0::/48`) addresses, sorted and deduplicated.
pub fn collect_local_tailscale_utun_ips() -> Vec<IpAddr> {
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let mut out = Vec::new();
        for iface in default_net::get_interfaces() {
            if !iface.is_up() || iface.is_loopback() {
                continue;
            }
            if !is_tailscale_tun_iface_name(&iface.name) {
                continue;
            }
            for net in &iface.ipv4 {
                if is_tailscale_ipv4(net.addr) {
                    out.push(IpAddr::V4(net.addr));
                }
            }
            for net in &iface.ipv6 {
                if is_tailscale_ipv6(net.addr) {
                    out.push(IpAddr::V6(net.addr));
                }
            }
        }
        out.sort_unstable();
        out.dedup();
        out
    }
    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        let entries = crate::vibe_p2p::nat_probe::enumerate_unix_ifaddrs();
        collect_tailscale_utun_ips_from_ifaddrs(&entries)
    }
}

/// Fast filesystem-only check for whether Tailscale appears installed on this machine
/// (zero subprocesses, zero network/interface enumeration). Used by the controlled-side listener
/// to keep zero background timers on machines without Tailscale while allowing cross-process
/// config recovery when Tailscale is installed.
pub fn has_tailscale_installation_markers() -> bool {
    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        !collect_local_tailscale_utun_ips().is_empty()
    }
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        Path::new(STANDALONE_IPNPORT_PATH).is_file()
            || UNIX_SOCKET_PATHS.iter().any(|p| Path::new(p).exists())
            || CLI_WHITELIST_PATHS.iter().any(|p| Path::new(p).exists())
            || Path::new("/Applications/Tailscale.app").exists()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DetectionTier {
    LocalApiStandalone,
    LocalApiUnixSocket,
    CliFallback,
    InterfaceOnly,
    NotInstalled,
}

impl DetectionTier {
    #[allow(dead_code)]
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::LocalApiStandalone => "localapi_standalone",
            Self::LocalApiUnixSocket => "localapi_unix_socket",
            Self::CliFallback => "cli_fallback",
            Self::InterfaceOnly => "interface_only",
            Self::NotInstalled => "not_installed",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TailscalePeerPath {
    Direct,
    PeerRelay,
    Derp,
    Offline,
    Unknown,
}

impl TailscalePeerPath {
    #[allow(dead_code)]
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Direct => "direct",
            Self::PeerRelay => "peer_relay",
            Self::Derp => "derp",
            Self::Offline => "offline",
            Self::Unknown => "unknown",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TailscalePeerInfo {
    pub id: String,
    pub host_name: String,
    pub dns_name: String,
    pub tailscale_ips: Vec<IpAddr>,
    pub online: bool,
    pub active: bool,
    pub cur_addr: String,
    pub peer_relay: String,
    pub relay: String,
    pub os: String,
}

pub fn classify_peer_info(peer: &TailscalePeerInfo) -> TailscalePeerPath {
    if !peer.online {
        return TailscalePeerPath::Offline;
    }
    if !peer.cur_addr.trim().is_empty() {
        return TailscalePeerPath::Direct;
    }
    if !peer.peer_relay.trim().is_empty() {
        return TailscalePeerPath::PeerRelay;
    }
    if !peer.relay.trim().is_empty() {
        return TailscalePeerPath::Derp;
    }
    TailscalePeerPath::Unknown
}

#[allow(dead_code)]
#[derive(Debug, Clone)]
pub struct TailscaleStatusSnapshot {
    pub installed: bool,
    pub running: bool,
    pub backend_state: String,
    pub detection_tier: DetectionTier,
    pub self_id: String,
    pub self_dns_name: String,
    pub self_ips: Vec<IpAddr>,
    pub tailnet_name: String,
    pub magic_dns_suffix: String,
    pub peers: Vec<TailscalePeerInfo>,
    pub probed_at: Instant,
}

impl TailscaleStatusSnapshot {
    pub fn not_installed() -> Self {
        Self {
            installed: false,
            running: false,
            backend_state: "NotInstalled".to_owned(),
            detection_tier: DetectionTier::NotInstalled,
            self_id: String::new(),
            self_dns_name: String::new(),
            self_ips: Vec::new(),
            tailnet_name: String::new(),
            magic_dns_suffix: String::new(),
            peers: Vec::new(),
            probed_at: Instant::now(),
        }
    }

    pub fn interface_only(utun_ips: Vec<IpAddr>) -> Self {
        Self {
            installed: true,
            running: true,
            backend_state: "InterfaceOnly".to_owned(),
            detection_tier: DetectionTier::InterfaceOnly,
            self_id: String::new(),
            self_dns_name: String::new(),
            self_ips: utun_ips,
            tailnet_name: String::new(),
            magic_dns_suffix: String::new(),
            peers: Vec::new(),
            probed_at: Instant::now(),
        }
    }

    /// Produces a fully masked JSON status payload matching `spec.md §4.5` (zero real IPs,
    /// zero real Tailnet names, zero credentials).
    #[allow(dead_code)]
    pub fn to_sanitized_json(
        &self,
        listening_port: Option<u16>,
        policy: &str,
    ) -> serde_json::Value {
        let self_tailscale_ip_masked = self
            .self_ips
            .iter()
            .copied()
            .find(|ip| ip.is_ipv4())
            .or_else(|| self.self_ips.first().copied())
            .map(mask_tailscale_ip)
            .unwrap_or_default();
        let tailnet_name_masked = mask_tailnet_name(&self.tailnet_name);
        let online_peers_count = self.peers.iter().filter(|p| p.online).count();
        let direct_peers_count = self
            .peers
            .iter()
            .filter(|p| classify_peer_info(p) == TailscalePeerPath::Direct)
            .count();

        serde_json::json!({
            "installed": self.installed,
            "running": self.running,
            "backend_state": self.backend_state,
            "detection_tier": self.detection_tier.as_str(),
            "self_tailscale_ip_masked": self_tailscale_ip_masked,
            "tailnet_name_masked": tailnet_name_masked,
            "online_peers_count": online_peers_count,
            "direct_peers_count": direct_peers_count,
            "listening_port": listening_port,
            "policy": policy,
        })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct DiscoWakeResult {
    pub path: TailscalePeerPath,
    pub rtt_ms: Option<f64>,
    pub derp_region: Option<String>,
    pub attempts: u8,
}

impl DiscoWakeResult {
    pub fn unknown() -> Self {
        Self {
            path: TailscalePeerPath::Unknown,
            rtt_ms: None,
            derp_region: None,
            attempts: 0,
        }
    }
}

pub fn lookup_peer_by_ip(
    snapshot: &TailscaleStatusSnapshot,
    ip: IpAddr,
) -> Option<&TailscalePeerInfo> {
    snapshot
        .peers
        .iter()
        .find(|peer| peer.tailscale_ips.contains(&ip))
}

pub fn lookup_peer_by_id<'a>(
    snapshot: &'a TailscaleStatusSnapshot,
    node_id: &str,
) -> Option<&'a TailscalePeerInfo> {
    let needle = node_id.trim();
    if needle.is_empty() {
        return None;
    }
    snapshot
        .peers
        .iter()
        .find(|peer| peer.id.trim() == needle)
}

pub fn lookup_peer_by_dns_name<'a>(
    snapshot: &'a TailscaleStatusSnapshot,
    host: &str,
) -> Option<&'a TailscalePeerInfo> {
    let needle = host.trim().trim_end_matches('.');
    if needle.is_empty() {
        return None;
    }
    snapshot.peers.iter().find(|peer| {
        let candidate = peer.dns_name.trim().trim_end_matches('.');
        !candidate.is_empty() && candidate.eq_ignore_ascii_case(needle)
    })
}

pub fn parse_ipn_port(raw: &str) -> Option<u16> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 5 || !trimmed.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let port = trimmed.parse::<u16>().ok()?;
    (port >= 1024).then_some(port)
}

pub fn parse_sameuserproof(raw: &str) -> Option<String> {
    let trimmed = raw.trim_end_matches(&['\r', '\n'][..]).trim();
    if trimmed.is_empty() || trimmed.len() > MAX_SAMEUSERPROOF_BYTES {
        return None;
    }
    if trimmed.bytes().any(|b| b < 0x20 || b == 0x7f) {
        return None;
    }
    Some(trimmed.to_owned())
}

fn read_small_bytes_bounded(path: &Path, max_bytes: usize) -> Option<Vec<u8>> {
    let file = std::fs::File::open(path).ok()?;
    let mut buf = Vec::with_capacity(max_bytes.min(512));
    let n = file
        .take((max_bytes.saturating_add(1)) as u64)
        .read_to_end(&mut buf)
        .ok()?;
    if n > max_bytes {
        buf.fill(0);
        return None;
    }
    Some(buf)
}

fn read_standalone_credentials() -> Option<(u16, EphemeralAuthToken)> {
    let raw_port_bytes = read_small_bytes_bounded(Path::new(STANDALONE_IPNPORT_PATH), 64)?;
    let raw_port = std::str::from_utf8(&raw_port_bytes).ok()?;
    let port = parse_ipn_port(raw_port)?;
    let proof_path = Path::new(STANDALONE_DIR).join(format!("sameuserproof-{port}"));
    let mut raw_proof_bytes =
        read_small_bytes_bounded(&proof_path, MAX_SAMEUSERPROOF_BYTES + 16)?;
    let parsed = std::str::from_utf8(&raw_proof_bytes)
        .ok()
        .and_then(parse_sameuserproof);
    raw_proof_bytes.fill(0);
    let token = parsed?;
    Some((port, EphemeralAuthToken(token.into_bytes())))
}

fn find_header_end(buf: &[u8]) -> Option<usize> {
    buf.windows(4).position(|w| w == b"\r\n\r\n")
}

struct ParsedHeaders {
    content_length: Option<usize>,
    is_chunked: bool,
}

fn parse_http_headers(header_bytes: &[u8], max_body_bytes: usize) -> ResultType<ParsedHeaders> {
    let header_str = std::str::from_utf8(header_bytes)
        .map_err(|_| anyhow!("LocalAPI response headers not valid UTF-8"))?;
    let mut lines = header_str.split("\r\n");
    let status_line = lines
        .next()
        .ok_or_else(|| anyhow!("LocalAPI empty status line"))?;
    let mut status_parts = status_line.split_whitespace();
    let http_ver = status_parts
        .next()
        .ok_or_else(|| anyhow!("LocalAPI missing HTTP version"))?;
    let status_code = status_parts
        .next()
        .ok_or_else(|| anyhow!("LocalAPI missing status code"))?;
    if !http_ver.starts_with("HTTP/1.") {
        bail!("LocalAPI unsupported HTTP version");
    }
    if status_code != "200" {
        bail!("LocalAPI returned non-200 HTTP status ({status_code})");
    }

    let mut content_length: Option<usize> = None;
    let mut is_chunked = false;
    for line in lines {
        if line.is_empty() {
            continue;
        }
        let Some((name, value)) = line.split_once(':') else {
            continue;
        };
        let key = name.trim();
        let val = value.trim();
        if key.eq_ignore_ascii_case("content-length") {
            let parsed = val
                .parse::<usize>()
                .map_err(|_| anyhow!("LocalAPI invalid Content-Length"))?;
            if parsed > max_body_bytes {
                bail!("LocalAPI Content-Length exceeds cap");
            }
            if let Some(prev) = content_length {
                if prev != parsed {
                    bail!("LocalAPI conflicting Content-Length headers");
                }
            }
            content_length = Some(parsed);
        } else if key.eq_ignore_ascii_case("transfer-encoding") {
            if val
                .split(',')
                .any(|part| part.trim().eq_ignore_ascii_case("chunked"))
            {
                is_chunked = true;
            }
        }
    }

    Ok(ParsedHeaders {
        content_length,
        is_chunked,
    })
}

async fn read_chunked_body_bounded<R: AsyncRead + Unpin>(
    reader: &mut R,
    initial: &[u8],
    max_body_bytes: usize,
) -> ResultType<Vec<u8>> {
    let max_wire_bytes = max_body_bytes.saturating_add(LOCAL_API_MAX_CHUNKED_WIRE_OVERHEAD);
    let mut wire = Vec::with_capacity(initial.len().min(max_wire_bytes));
    wire.extend_from_slice(initial);
    let mut total_wire_read = wire.len();
    if total_wire_read > max_wire_bytes {
        bail!("LocalAPI chunked wire stream exceeded cap");
    }

    let mut cursor = 0usize;
    let mut out = Vec::new();
    let mut tmp = [0u8; 4096];

    loop {
        // Locate chunk size line ending in `\r\n`.
        let line_end = loop {
            if let Some(rel) = wire[cursor..].windows(2).position(|w| w == b"\r\n") {
                break cursor + rel;
            }
            if wire.len() - cursor > 1024 {
                bail!("LocalAPI chunk size line too long");
            }
            let n = reader.read(&mut tmp).await?;
            if n == 0 {
                bail!("LocalAPI unexpected EOF in chunk size line");
            }
            total_wire_read = total_wire_read.saturating_add(n);
            if total_wire_read > max_wire_bytes {
                bail!("LocalAPI chunked wire stream exceeded cap");
            }
            wire.extend_from_slice(&tmp[..n]);
        };

        let size_line = std::str::from_utf8(&wire[cursor..line_end])
            .map_err(|_| anyhow!("LocalAPI invalid chunk size UTF-8"))?;
        let hex_part = size_line.split(';').next().unwrap_or("").trim();
        if hex_part.is_empty() || hex_part.len() > 16 {
            bail!("LocalAPI malformed chunk size");
        }
        let chunk_size = usize::from_str_radix(hex_part, 16)
            .map_err(|_| anyhow!("LocalAPI invalid hex chunk size"))?;
        cursor = line_end + 2;

        if chunk_size == 0 {
            return Ok(out);
        }

        let new_body_len = out
            .len()
            .checked_add(chunk_size)
            .ok_or_else(|| anyhow!("LocalAPI chunked body overflow"))?;
        if new_body_len > max_body_bytes {
            bail!("LocalAPI chunked body exceeded cap");
        }

        let need = chunk_size.saturating_add(2);
        while wire.len() - cursor < need {
            let n = reader.read(&mut tmp).await?;
            if n == 0 {
                bail!("LocalAPI unexpected EOF inside chunk");
            }
            total_wire_read = total_wire_read.saturating_add(n);
            if total_wire_read > max_wire_bytes {
                bail!("LocalAPI chunked wire stream exceeded cap");
            }
            wire.extend_from_slice(&tmp[..n]);
        }

        if &wire[cursor + chunk_size..cursor + chunk_size + 2] != b"\r\n" {
            bail!("LocalAPI missing CRLF after chunk payload");
        }
        out.extend_from_slice(&wire[cursor..cursor + chunk_size]);
        cursor += need;

        // Compact already-consumed wire prefix to keep memory tightly bounded.
        if cursor >= 8192 {
            wire.drain(..cursor);
            cursor = 0;
        }
    }
}

/// Reads an HTTP/1.1 response with strict header and body size caps (plain, `Content-Length`,
/// or `Transfer-Encoding: chunked`). Rejects oversized or non-200 responses cleanly without
/// allocating unbounded buffers.
pub(crate) async fn read_http_response_bounded<R: AsyncRead + Unpin>(
    reader: &mut R,
    max_header_bytes: usize,
    max_body_bytes: usize,
) -> ResultType<Vec<u8>> {
    let mut raw = Vec::with_capacity(4096);
    let mut tmp = [0u8; 4096];

    let header_end = loop {
        if let Some(pos) = find_header_end(&raw) {
            break pos;
        }
        if raw.len() > max_header_bytes {
            bail!("LocalAPI response headers exceeded cap");
        }
        let n = reader.read(&mut tmp).await?;
        if n == 0 {
            bail!("LocalAPI unexpected EOF before end of headers");
        }
        raw.extend_from_slice(&tmp[..n]);
        if raw.len() > max_header_bytes.saturating_add(4096) && find_header_end(&raw).is_none() {
            bail!("LocalAPI response headers exceeded cap");
        }
    };

    if header_end > max_header_bytes {
        bail!("LocalAPI response headers exceeded cap");
    }

    let parsed = parse_http_headers(&raw[..header_end], max_body_bytes)?;
    let body_prefix = &raw[header_end + 4..];

    if parsed.is_chunked {
        return read_chunked_body_bounded(reader, body_prefix, max_body_bytes).await;
    }

    if let Some(expected_len) = parsed.content_length {
        if body_prefix.len() > expected_len {
            return Ok(body_prefix[..expected_len].to_vec());
        }
        let mut body = Vec::with_capacity(expected_len);
        body.extend_from_slice(body_prefix);
        while body.len() < expected_len {
            let remaining = expected_len - body.len();
            let to_read = remaining.min(tmp.len());
            let n = reader.read(&mut tmp[..to_read]).await?;
            if n == 0 {
                bail!("LocalAPI unexpected EOF before Content-Length satisfied");
            }
            body.extend_from_slice(&tmp[..n]);
        }
        return Ok(body);
    }

    if body_prefix.len() > max_body_bytes {
        bail!("LocalAPI response body exceeded cap");
    }
    let mut body = Vec::with_capacity(body_prefix.len().min(max_body_bytes));
    body.extend_from_slice(body_prefix);
    loop {
        let n = reader.read(&mut tmp).await?;
        if n == 0 {
            return Ok(body);
        }
        if body.len().saturating_add(n) > max_body_bytes {
            bail!("LocalAPI response body exceeded cap");
        }
        body.extend_from_slice(&tmp[..n]);
    }
}

async fn local_api_tcp_request(
    port: u16,
    token: &EphemeralAuthToken,
    method: &str,
    path_and_query: &str,
    timeout_dur: Duration,
) -> ResultType<Vec<u8>> {
    let basic = token.basic_header_value();
    let req = format!(
        "{method} {path_and_query} HTTP/1.1\r\nHost: {LOCAL_API_HOST_HEADER}\r\nAuthorization: Basic {basic}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
    );
    drop(basic);

    let mut req_bytes = req.into_bytes();
    let fut = async move {
        let mut stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port)).await?;
        let write_res = stream.write_all(&req_bytes).await;
        req_bytes.fill(0);
        write_res?;
        stream.flush().await?;
        read_http_response_bounded(
            &mut stream,
            LOCAL_API_MAX_HEADER_BYTES,
            LOCAL_API_MAX_BODY_BYTES,
        )
        .await
    };
    time::timeout(timeout_dur, fut)
        .await
        .map_err(|_| anyhow!("LocalAPI TCP request timeout"))?
}

#[cfg(unix)]
async fn local_api_unix_request(
    socket_path: &str,
    method: &str,
    path_and_query: &str,
    timeout_dur: Duration,
) -> ResultType<Vec<u8>> {
    let req = format!(
        "{method} {path_and_query} HTTP/1.1\r\nHost: {LOCAL_API_HOST_HEADER}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
    );
    let fut = async move {
        let mut stream = tokio::net::UnixStream::connect(socket_path).await?;
        stream.write_all(req.as_bytes()).await?;
        stream.flush().await?;
        read_http_response_bounded(
            &mut stream,
            LOCAL_API_MAX_HEADER_BYTES,
            LOCAL_API_MAX_BODY_BYTES,
        )
        .await
    };
    time::timeout(timeout_dur, fut)
        .await
        .map_err(|_| anyhow!("LocalAPI Unix socket request timeout"))?
}

#[derive(Deserialize, Default)]
struct RawStatusResponse {
    #[serde(rename = "BackendState", default)]
    backend_state: String,
    #[serde(rename = "Self", default)]
    self_node: Option<RawSelfNode>,
    #[serde(rename = "CurrentTailnet", default)]
    current_tailnet: Option<RawCurrentTailnet>,
    #[serde(rename = "Peer", default)]
    peer: Option<HashMap<String, Option<RawPeerNode>>>,
}

#[derive(Deserialize, Default)]
struct RawSelfNode {
    #[serde(rename = "ID", default)]
    id: String,
    #[serde(rename = "DNSName", default)]
    dns_name: String,
    #[serde(rename = "TailscaleIPs", default)]
    tailscale_ips: Option<Vec<String>>,
    #[serde(rename = "Online", default)]
    online: bool,
}

#[derive(Deserialize, Default)]
struct RawCurrentTailnet {
    #[serde(rename = "Name", default)]
    name: String,
    #[serde(rename = "MagicDNSSuffix", default)]
    magic_dns_suffix: String,
}

#[derive(Deserialize, Default)]
struct RawPeerNode {
    #[serde(rename = "ID", default)]
    id: String,
    #[serde(rename = "HostName", default)]
    host_name: String,
    #[serde(rename = "DNSName", default)]
    dns_name: String,
    #[serde(rename = "TailscaleIPs", default)]
    tailscale_ips: Option<Vec<String>>,
    #[serde(rename = "Online", default)]
    online: bool,
    #[serde(rename = "Active", default)]
    active: bool,
    #[serde(rename = "CurAddr", default)]
    cur_addr: String,
    #[serde(rename = "PeerRelay", default)]
    peer_relay: String,
    #[serde(rename = "Relay", default)]
    relay: String,
    #[serde(rename = "OS", default)]
    os: String,
}

fn parse_tailscale_ip_list(raw_ips: &[String]) -> Vec<IpAddr> {
    let mut out: Vec<IpAddr> = raw_ips
        .iter()
        .filter_map(|s| s.trim().parse::<IpAddr>().ok())
        .filter(|ip| is_tailscale_ip(*ip))
        .collect();
    out.sort_unstable();
    out.dedup();
    out
}

pub fn parse_status_json(bytes: &[u8], tier: DetectionTier) -> ResultType<TailscaleStatusSnapshot> {
    if bytes.len() > LOCAL_API_MAX_BODY_BYTES {
        bail!("tailscale status JSON exceeds cap");
    }
    let raw: RawStatusResponse = serde_json::from_slice(bytes)
        .map_err(|_| anyhow!("tailscale status JSON malformed"))?;

    let backend_state = raw.backend_state.trim().to_owned();
    let (self_id, self_dns_name, self_ips, self_online) = match raw.self_node {
        Some(node) => (
            node.id,
            node.dns_name,
            parse_tailscale_ip_list(node.tailscale_ips.as_deref().unwrap_or(&[])),
            node.online,
        ),
        None => (String::new(), String::new(), Vec::new(), false),
    };
    let (tailnet_name, magic_dns_suffix) = match raw.current_tailnet {
        Some(tn) => (tn.name, tn.magic_dns_suffix),
        None => (String::new(), String::new()),
    };

    let mut peers: Vec<TailscalePeerInfo> = raw
        .peer
        .unwrap_or_default()
        .into_values()
        .flatten()
        .map(|p| TailscalePeerInfo {
            id: p.id,
            host_name: p.host_name,
            dns_name: p.dns_name,
            tailscale_ips: parse_tailscale_ip_list(p.tailscale_ips.as_deref().unwrap_or(&[])),
            online: p.online,
            active: p.active,
            cur_addr: p.cur_addr,
            peer_relay: p.peer_relay,
            relay: p.relay,
            os: p.os,
        })
        .collect();
    peers.sort_by(|a, b| a.id.cmp(&b.id).then_with(|| a.host_name.cmp(&b.host_name)));

    let running = backend_state == "Running" || (backend_state.is_empty() && self_online);
    Ok(TailscaleStatusSnapshot {
        installed: true,
        running,
        backend_state,
        detection_tier: tier,
        self_id,
        self_dns_name,
        self_ips,
        tailnet_name,
        magic_dns_suffix,
        peers,
        probed_at: Instant::now(),
    })
}

#[derive(Deserialize, Default)]
struct RawPingResponse {
    #[serde(rename = "Err", default)]
    err: String,
    #[serde(rename = "Endpoint", default)]
    endpoint: String,
    #[serde(rename = "DERPRegionCode", default)]
    derp_region_code: String,
    #[serde(rename = "PeerRelay", default)]
    peer_relay: String,
    #[serde(rename = "LatencySeconds", default)]
    latency_seconds: Option<f64>,
}

pub fn parse_ping_json(bytes: &[u8]) -> ResultType<DiscoWakeResult> {
    if bytes.len() > LOCAL_API_MAX_BODY_BYTES {
        bail!("tailscale ping JSON exceeds cap");
    }
    let raw: RawPingResponse =
        serde_json::from_slice(bytes).map_err(|_| anyhow!("tailscale ping JSON malformed"))?;
    if !raw.err.trim().is_empty() {
        bail!("tailscale ping returned error");
    }
    let rtt_ms = raw
        .latency_seconds
        .filter(|s| s.is_finite() && *s >= 0.0)
        .map(|s| s * 1000.0);
    let derp_code = raw.derp_region_code.trim();
    let path = if !raw.endpoint.trim().is_empty() {
        TailscalePeerPath::Direct
    } else if !raw.peer_relay.trim().is_empty() {
        TailscalePeerPath::PeerRelay
    } else if !derp_code.is_empty() {
        TailscalePeerPath::Derp
    } else {
        TailscalePeerPath::Unknown
    };
    let derp_region = if path == TailscalePeerPath::Derp {
        Some(derp_code.to_owned())
    } else {
        None
    };

    Ok(DiscoWakeResult {
        path,
        rtt_ms,
        derp_region,
        attempts: 1,
    })
}

fn format_ping_path(peer_ip: IpAddr) -> String {
    match peer_ip {
        IpAddr::V4(v4) => format!("/localapi/v0/ping?ip={v4}&type=disco"),
        IpAddr::V6(v6) => {
            let encoded = v6.to_string().replace(':', "%3A");
            format!("/localapi/v0/ping?ip={encoded}&type=disco")
        }
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn is_whitelisted_executable(path: &Path) -> bool {
    let Ok(meta) = std::fs::metadata(path) else {
        return false;
    };
    if !meta.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        (meta.permissions().mode() & 0o111) != 0
    }
    #[cfg(not(unix))]
    {
        true
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
fn find_whitelisted_cli() -> Option<&'static str> {
    CLI_WHITELIST_PATHS
        .iter()
        .copied()
        .find(|p| is_whitelisted_executable(Path::new(p)))
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
async fn run_cli_status_bounded(
    cli_path: &str,
    timeout_dur: Duration,
    max_body_bytes: usize,
) -> ResultType<Vec<u8>> {
    let mut child = Command::new(cli_path)
        .args(["status", "--json"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .kill_on_drop(true)
        .spawn()?;

    let Some(mut stdout) = child.stdout.take() else {
        let _ = child.kill().await;
        let _ = child.wait().await;
        bail!("tailscale CLI stdout pipe missing");
    };

    let deadline = time::Instant::now() + timeout_dur;
    let mut out = Vec::with_capacity(8192);
    let mut tmp = [0u8; 4096];

    let read_res: ResultType<()> = loop {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem.is_zero() {
            break Err(anyhow!("tailscale CLI status timeout"));
        }
        match time::timeout(rem, stdout.read(&mut tmp)).await {
            Ok(Ok(0)) => break Ok(()),
            Ok(Ok(n)) => {
                if out.len().saturating_add(n) > max_body_bytes {
                    break Err(anyhow!("tailscale CLI stdout exceeded cap"));
                }
                out.extend_from_slice(&tmp[..n]);
            }
            Ok(Err(err)) => break Err(err.into()),
            Err(_) => break Err(anyhow!("tailscale CLI status timeout")),
        }
    };

    if let Err(err) = read_res {
        let _ = child.kill().await;
        let _ = child.wait().await;
        return Err(err);
    }

    let rem = deadline.saturating_duration_since(time::Instant::now());
    if rem.is_zero() {
        let _ = child.kill().await;
        let _ = child.wait().await;
        bail!("tailscale CLI wait timeout");
    }
    let status = match time::timeout(rem, child.wait()).await {
        Ok(Ok(status)) => status,
        Ok(Err(err)) => {
            let _ = child.kill().await;
            let _ = child.wait().await;
            return Err(err.into());
        }
        Err(_) => {
            let _ = child.kill().await;
            let _ = child.wait().await;
            bail!("tailscale CLI wait timeout");
        }
    };
    if !status.success() {
        bail!("tailscale CLI exited with non-zero status");
    }
    Ok(out)
}

struct LocalProbeHints {
    utun_ips: Vec<IpAddr>,
    has_standalone_ipnport: bool,
    unix_socket_path: Option<&'static str>,
}

fn discover_local_probe_hints() -> LocalProbeHints {
    let utun_ips = collect_local_tailscale_utun_ips();
    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        LocalProbeHints {
            utun_ips,
            has_standalone_ipnport: false,
            unix_socket_path: None,
        }
    }
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let has_standalone_ipnport = Path::new(STANDALONE_IPNPORT_PATH).is_file();
        let unix_socket_path = UNIX_SOCKET_PATHS
            .iter()
            .copied()
            .find(|p| Path::new(p).exists());
        LocalProbeHints {
            utun_ips,
            has_standalone_ipnport,
            unix_socket_path,
        }
    }
}

async fn resolve_three_tier_status<F1A, F1B, F2, Fut1A, Fut1B, Fut2>(
    utun_ips: Vec<IpAddr>,
    has_standalone_ipnport: bool,
    has_unix_socket: bool,
    try_tier1a: F1A,
    try_tier1b: F1B,
    try_tier2: F2,
) -> TailscaleStatusSnapshot
where
    F1A: FnOnce() -> Fut1A,
    Fut1A: Future<Output = Option<TailscaleStatusSnapshot>>,
    F1B: FnOnce() -> Fut1B,
    Fut1B: Future<Output = Option<TailscaleStatusSnapshot>>,
    F2: FnOnce() -> Fut2,
    Fut2: Future<Output = Option<TailscaleStatusSnapshot>>,
{
    // Zero-overhead short-circuit: no utun Tailscale IP and no LocalAPI files => NotInstalled.
    if utun_ips.is_empty() && !has_standalone_ipnport && !has_unix_socket {
        return TailscaleStatusSnapshot::not_installed();
    }

    if has_standalone_ipnport {
        if let Some(snap) = try_tier1a().await {
            return snap;
        }
    }

    if has_unix_socket {
        if let Some(snap) = try_tier1b().await {
            return snap;
        }
    }

    if !utun_ips.is_empty() {
        if let Some(snap) = try_tier2().await {
            return snap;
        }
        return TailscaleStatusSnapshot::interface_only(utun_ips);
    }

    TailscaleStatusSnapshot::not_installed()
}

async fn probe_tier1a_standalone() -> Option<TailscaleStatusSnapshot> {
    let creds = tokio::task::spawn_blocking(read_standalone_credentials)
        .await
        .ok()??;
    let (port, token) = creds;
    let body = match local_api_tcp_request(
        port,
        &token,
        "GET",
        "/localapi/v0/status",
        LOCAL_API_TIMEOUT,
    )
    .await
    {
        Ok(b) => b,
        Err(_) => {
            log::trace!("tailscale Tier 1A standalone LocalAPI unavailable");
            return None;
        }
    };
    drop(token);
    parse_status_json(&body, DetectionTier::LocalApiStandalone).ok()
}

async fn probe_tier1b_unix(socket_path: Option<&'static str>) -> Option<TailscaleStatusSnapshot> {
    #[cfg(unix)]
    {
        let path = socket_path?;
        let body =
            match local_api_unix_request(path, "GET", "/localapi/v0/status", LOCAL_API_TIMEOUT)
                .await
            {
                Ok(b) => b,
                Err(_) => {
                    log::trace!("tailscale Tier 1B unix LocalAPI unavailable");
                    return None;
                }
            };
        parse_status_json(&body, DetectionTier::LocalApiUnixSocket).ok()
    }
    #[cfg(not(unix))]
    {
        let _ = socket_path;
        None
    }
}

async fn probe_tier2_cli() -> Option<TailscaleStatusSnapshot> {
    #[cfg(any(target_os = "ios", target_os = "android"))]
    {
        None
    }
    #[cfg(not(any(target_os = "ios", target_os = "android")))]
    {
        let cli_path = tokio::task::spawn_blocking(find_whitelisted_cli)
            .await
            .ok()??;
        let stdout =
            match run_cli_status_bounded(cli_path, CLI_TIMEOUT, LOCAL_API_MAX_BODY_BYTES).await {
                Ok(bytes) => bytes,
                Err(_) => {
                    log::trace!("tailscale Tier 2 CLI fallback unavailable");
                    return None;
                }
            };
        parse_status_json(&stdout, DetectionTier::CliFallback).ok()
    }
}

async fn probe_tailscale_status() -> TailscaleStatusSnapshot {
    let hints = match tokio::task::spawn_blocking(discover_local_probe_hints).await {
        Ok(h) => h,
        Err(_) => return TailscaleStatusSnapshot::not_installed(),
    };
    let unix_socket = hints.unix_socket_path;
    resolve_three_tier_status(
        hints.utun_ips,
        hints.has_standalone_ipnport,
        unix_socket.is_some(),
        probe_tier1a_standalone,
        move || probe_tier1b_unix(unix_socket),
        probe_tier2_cli,
    )
    .await
}

fn path_rank(path: TailscalePeerPath) -> u8 {
    match path {
        TailscalePeerPath::Direct => 4,
        TailscalePeerPath::PeerRelay => 3,
        TailscalePeerPath::Derp => 2,
        TailscalePeerPath::Offline => 1,
        TailscalePeerPath::Unknown => 0,
    }
}

async fn run_localapi_disco_ping_loop<F, Fut>(
    budget: Duration,
    mut ping_once: F,
) -> DiscoWakeResult
where
    F: FnMut(Duration) -> Fut,
    Fut: Future<Output = ResultType<DiscoWakeResult>>,
{
    let effective_budget = budget.min(DISCO_WAKE_BUDGET);
    if effective_budget.is_zero() {
        return DiscoWakeResult::unknown();
    }
    let deadline = time::Instant::now() + effective_budget;
    let mut best = DiscoWakeResult::unknown();

    for attempt in 1u8..=2u8 {
        let rem = deadline.saturating_duration_since(time::Instant::now());
        if rem < Duration::from_millis(50) {
            break;
        }
        let step_budget = if attempt == 1 {
            rem.min(Duration::from_millis(650))
        } else {
            rem
        };
        if let Ok(mut res) = ping_once(step_budget).await {
            res.attempts = attempt;
            if res.path == TailscalePeerPath::Direct {
                return res;
            }
            if path_rank(res.path) > path_rank(best.path) {
                best = res;
            } else {
                best.attempts = attempt;
            }
        } else {
            best.attempts = attempt;
        }
    }
    best
}

pub struct TailscaleStatusCache {
    entry: RwLock<Option<TailscaleStatusSnapshot>>,
    ttl: Duration,
    stale: AtomicBool,
    generation: AtomicU64,
    probe_lock: TokioMutex<()>,
}

impl TailscaleStatusCache {
    pub fn new() -> Self {
        Self::with_ttl(STATUS_CACHE_TTL)
    }

    pub fn with_ttl(ttl: Duration) -> Self {
        Self {
            entry: RwLock::new(None),
            ttl,
            stale: AtomicBool::new(false),
            generation: AtomicU64::new(0),
            probe_lock: TokioMutex::new(()),
        }
    }

    fn is_fresh(&self, snap: &TailscaleStatusSnapshot) -> bool {
        !self.stale.load(Ordering::Acquire) && snap.probed_at.elapsed() < self.ttl
    }

    pub fn cached(&self) -> Option<TailscaleStatusSnapshot> {
        let guard = self.entry.read().unwrap_or_else(|e| e.into_inner());
        guard.as_ref().filter(|s| self.is_fresh(s)).cloned()
    }

    pub fn snapshot_stale_ok(&self) -> Option<TailscaleStatusSnapshot> {
        let guard = self.entry.read().unwrap_or_else(|e| e.into_inner());
        guard.clone()
    }

    /// Non-blocking cache invalidation safe for macOS `SCDynamicStore` callbacks.
    pub fn mark_stale(&self) {
        self.generation.fetch_add(1, Ordering::AcqRel);
        self.stale.store(true, Ordering::Release);
    }

    fn store_if_current(
        &self,
        started_gen: u64,
        snapshot: TailscaleStatusSnapshot,
    ) -> TailscaleStatusSnapshot {
        let mut guard = self.entry.write().unwrap_or_else(|e| e.into_inner());
        if self.generation.load(Ordering::Acquire) == started_gen {
            *guard = Some(snapshot.clone());
            self.stale.store(false, Ordering::Release);
            snapshot
        } else if guard.is_none() {
            *guard = Some(snapshot.clone());
            snapshot
        } else {
            guard.clone().unwrap_or(snapshot)
        }
    }

    pub async fn get_or_probe(&self) -> TailscaleStatusSnapshot {
        if let Some(fresh) = self.cached() {
            return fresh;
        }
        let _probe_guard = self.probe_lock.lock().await;
        if let Some(fresh) = self.cached() {
            return fresh;
        }
        let started_gen = self.generation.load(Ordering::Acquire);
        let probed = probe_tailscale_status().await;
        self.store_if_current(started_gen, probed)
    }

    #[allow(dead_code)]
    pub async fn force_refresh(&self) -> TailscaleStatusSnapshot {
        self.mark_stale();
        let _probe_guard = self.probe_lock.lock().await;
        let started_gen = self.generation.load(Ordering::Acquire);
        let probed = probe_tailscale_status().await;
        self.store_if_current(started_gen, probed)
    }

    pub async fn force_probe_if_stale(&self, max_age: Duration) -> TailscaleStatusSnapshot {
        {
            let guard = self.entry.read().unwrap_or_else(|e| e.into_inner());
            if let Some(snap) = guard.as_ref() {
                if !self.stale.load(Ordering::Acquire) && snap.probed_at.elapsed() < max_age {
                    return snap.clone();
                }
            }
        }
        let _probe_guard = self.probe_lock.lock().await;
        {
            let guard = self.entry.read().unwrap_or_else(|e| e.into_inner());
            if let Some(snap) = guard.as_ref() {
                if !self.stale.load(Ordering::Acquire) && snap.probed_at.elapsed() < max_age {
                    return snap.clone();
                }
            }
        }
        let started_gen = self.generation.load(Ordering::Acquire);
        let probed = probe_tailscale_status().await;
        self.store_if_current(started_gen, probed)
    }

    /// Sends a bounded (`<= 1,200 ms`) read-only `disco` wake-up ping via LocalAPI when Tier 1A
    /// or Tier 1B is available. Never spawns extra CLI subprocesses on Tier 2 / Tier 3.
    pub async fn wake_peer_disco(&self, peer_ip: IpAddr, budget: Duration) -> DiscoWakeResult {
        if !is_tailscale_ip(peer_ip) {
            return DiscoWakeResult::unknown();
        }
        let effective_budget = budget.min(DISCO_WAKE_BUDGET);
        if effective_budget.is_zero() {
            return DiscoWakeResult::unknown();
        }

        let snap = match self.snapshot_stale_ok() {
            Some(s) => s,
            None => self.get_or_probe().await,
        };
        let path_and_query = format_ping_path(peer_ip);

        match snap.detection_tier {
            DetectionTier::LocalApiStandalone => {
                let Some((port, token)) = tokio::task::spawn_blocking(read_standalone_credentials)
                    .await
                    .ok()
                    .flatten()
                else {
                    return DiscoWakeResult::unknown();
                };
                let result = run_localapi_disco_ping_loop(effective_budget, |step_timeout| {
                    let token_ref = &token;
                    let pq = path_and_query.as_str();
                    async move {
                        let body =
                            local_api_tcp_request(port, token_ref, "POST", pq, step_timeout)
                                .await?;
                        parse_ping_json(&body)
                    }
                })
                .await;
                drop(token);
                result
            }
            DetectionTier::LocalApiUnixSocket => {
                #[cfg(unix)]
                {
                    let Some(sock_path) = tokio::task::spawn_blocking(|| {
                        UNIX_SOCKET_PATHS
                            .iter()
                            .copied()
                            .find(|p| Path::new(p).exists())
                    })
                    .await
                    .ok()
                    .flatten() else {
                        return DiscoWakeResult::unknown();
                    };
                    run_localapi_disco_ping_loop(effective_budget, |step_timeout| {
                        let pq = path_and_query.as_str();
                        async move {
                            let body =
                                local_api_unix_request(sock_path, "POST", pq, step_timeout).await?;
                            parse_ping_json(&body)
                        }
                    })
                    .await
                }
                #[cfg(not(unix))]
                {
                    DiscoWakeResult::unknown()
                }
            }
            DetectionTier::CliFallback => match lookup_peer_by_ip(&snap, peer_ip) {
                Some(peer) => {
                    let path = classify_peer_info(peer);
                    let derp_region = if path == TailscalePeerPath::Derp
                        && !peer.relay.trim().is_empty()
                    {
                        Some(peer.relay.trim().to_owned())
                    } else {
                        None
                    };
                    DiscoWakeResult {
                        path,
                        rtt_ms: None,
                        derp_region,
                        attempts: 0,
                    }
                }
                None => DiscoWakeResult::unknown(),
            },
            DetectionTier::InterfaceOnly | DetectionTier::NotInstalled => {
                DiscoWakeResult::unknown()
            }
        }
    }
}

impl Default for TailscaleStatusCache {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicUsize;

    const SAMPLE_STATUS_JSON: &str = r#"{
        "BackendState": "Running",
        "Self": {
            "ID": "nSelf001",
            "DNSName": "studio-mac.tailnet-example.ts.net.",
            "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::10"],
            "Online": true
        },
        "CurrentTailnet": {
            "Name": "tailnet-example.ts.net",
            "MagicDNSSuffix": "tailnet-example.ts.net"
        },
        "Peer": {
            "peer_direct": {
                "ID": "nPeer01",
                "HostName": "work-mac",
                "DNSName": "work-mac.tailnet-example.ts.net.",
                "TailscaleIPs": ["100.64.0.20", "fd7a:115c:a1e0::20"],
                "Online": true,
                "Active": true,
                "CurAddr": "198.51.100.20:41641",
                "PeerRelay": "",
                "Relay": "hkg",
                "OS": "macOS"
            },
            "peer_relay": {
                "ID": "nPeer02",
                "HostName": "relay-mac",
                "DNSName": "relay-mac.tailnet-example.ts.net.",
                "TailscaleIPs": ["100.64.0.21"],
                "Online": true,
                "Active": true,
                "CurAddr": "",
                "PeerRelay": "198.51.100.99:40000:vni:1",
                "Relay": "hkg",
                "OS": "macOS"
            },
            "peer_derp": {
                "ID": "nPeer03",
                "HostName": "derp-mac",
                "DNSName": "derp-mac.tailnet-example.ts.net.",
                "TailscaleIPs": ["100.64.0.22"],
                "Online": true,
                "Active": false,
                "CurAddr": "",
                "PeerRelay": "",
                "Relay": "sin",
                "OS": "macOS"
            },
            "peer_offline": {
                "ID": "nPeer04",
                "HostName": "sleep-mac",
                "DNSName": "sleep-mac.tailnet-example.ts.net.",
                "TailscaleIPs": ["100.64.0.23"],
                "Online": false,
                "Active": false,
                "CurAddr": "198.51.100.23:41641",
                "PeerRelay": "",
                "Relay": "hkg",
                "OS": "macOS"
            }
        }
    }"#;

    #[test]
    fn ip_and_masking_helpers() {
        assert!(is_tailscale_ipv4(Ipv4Addr::new(100, 64, 0, 10)));
        assert!(is_tailscale_ipv4(Ipv4Addr::new(100, 127, 255, 254)));
        assert!(!is_tailscale_ipv4(Ipv4Addr::new(100, 63, 255, 255)));
        assert!(!is_tailscale_ipv4(Ipv4Addr::new(100, 128, 0, 1)));
        assert!(!is_tailscale_ipv4(Ipv4Addr::new(192, 168, 1, 10)));

        let ts_v6: Ipv6Addr = "fd7a:115c:a1e0::10".parse().unwrap();
        let non_ts_v6: Ipv6Addr = "2001:db8::10".parse().unwrap();
        assert!(is_tailscale_ipv6(ts_v6));
        assert!(!is_tailscale_ipv6(non_ts_v6));

        assert_eq!(
            mask_tailscale_ip(IpAddr::V4(Ipv4Addr::new(100, 64, 0, 10))),
            "100.64.*.*"
        );
        assert_eq!(mask_tailscale_ip(IpAddr::V6(ts_v6)), "fd7a:115c:a1e0::*");
        assert_eq!(
            mask_tailscale_ip(IpAddr::V4(Ipv4Addr::new(192, 168, 1, 10))),
            "*.*.*.*"
        );
        assert_eq!(mask_tailscale_ip(IpAddr::V6(non_ts_v6)), "*::*");

        assert_eq!(mask_tailnet_name(""), "");
        assert_eq!(mask_tailnet_name("   "), "");
        assert_eq!(mask_tailnet_name("tailnet-example.ts.net"), "tailnet-***");
    }

    #[test]
    fn ipn_port_and_sameuserproof_bounds() {
        assert_eq!(parse_ipn_port("41112\n"), Some(41112));
        assert_eq!(parse_ipn_port("1024"), Some(1024));
        assert_eq!(parse_ipn_port("65535"), Some(65535));
        assert_eq!(parse_ipn_port("0"), None);
        assert_eq!(parse_ipn_port("1023"), None);
        assert_eq!(parse_ipn_port("65536"), None);
        assert_eq!(parse_ipn_port("-1"), None);
        assert_eq!(parse_ipn_port("41112\n9999"), None);
        assert_eq!(parse_ipn_port("abc"), None);

        assert_eq!(
            parse_sameuserproof("synthetic-token-123\r\n"),
            Some("synthetic-token-123".to_owned())
        );
        assert_eq!(parse_sameuserproof(""), None);
        assert_eq!(parse_sameuserproof("   \n"), None);
        assert_eq!(parse_sameuserproof("tok\r\nX-Injected: 1"), None);
        assert_eq!(parse_sameuserproof("tok\x00null"), None);
        let max_ok = "a".repeat(MAX_SAMEUSERPROOF_BYTES);
        assert_eq!(parse_sameuserproof(&max_ok), Some(max_ok));
        let too_long = "a".repeat(MAX_SAMEUSERPROOF_BYTES + 1);
        assert_eq!(parse_sameuserproof(&too_long), None);
    }

    #[tokio::test]
    async fn http_response_bounded_handles_plain_chunked_oversize_and_errors() {
        // 1. Plain Content-Length response.
        let plain = b"HTTP/1.1 200 OK\r\nContent-Length: 13\r\n\r\n{\"ok\":\"true\"}";
        let body = read_http_response_bounded(&mut &plain[..], 4096, 1024)
            .await
            .unwrap();
        assert_eq!(body, br#"{"ok":"true"}"#);

        // 2. Connection: close without Content-Length.
        let close_resp = b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nhello-tailscale";
        let body = read_http_response_bounded(&mut &close_resp[..], 4096, 1024)
            .await
            .unwrap();
        assert_eq!(body, b"hello-tailscale");

        // 3. Transfer-Encoding: chunked (with chunk extension).
        let chunked =
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5;ext=1\r\nhello\r\n6\r\n world\r\n0\r\n\r\n";
        let body = read_http_response_bounded(&mut &chunked[..], 4096, 1024)
            .await
            .unwrap();
        assert_eq!(body, b"hello world");

        // 4. Rejects non-200 HTTP status.
        let forbidden = b"HTTP/1.1 403 Forbidden\r\nContent-Length: 4\r\n\r\ndeny";
        assert!(read_http_response_bounded(&mut &forbidden[..], 4096, 1024)
            .await
            .is_err());

        // 5. Rejects oversize Content-Length without allocating.
        let oversize_cl = b"HTTP/1.1 200 OK\r\nContent-Length: 9999999\r\n\r\nabc";
        assert!(read_http_response_bounded(&mut &oversize_cl[..], 4096, 1024)
            .await
            .is_err());

        // 6. Rejects oversize close-delimited body.
        let mut oversize_close = b"HTTP/1.1 200 OK\r\n\r\n".to_vec();
        oversize_close.extend_from_slice(&vec![b'x'; 200]);
        assert!(read_http_response_bounded(&mut &oversize_close[..], 4096, 128)
            .await
            .is_err());

        // 7. Rejects oversize chunked body.
        let chunked_oversize =
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n10\r\n0123456789abcdef\r\n0\r\n\r\n";
        assert!(read_http_response_bounded(&mut &chunked_oversize[..], 4096, 8)
            .await
            .is_err());

        // 8. Rejects oversize header.
        let mut oversize_hdr = b"HTTP/1.1 200 OK\r\nX-Pad: ".to_vec();
        oversize_hdr.extend_from_slice(&vec![b'a'; 600]);
        oversize_hdr.extend_from_slice(b"\r\n\r\nok");
        assert!(read_http_response_bounded(&mut &oversize_hdr[..], 256, 1024)
            .await
            .is_err());
    }

    #[test]
    fn status_json_parsing_classification_and_sanitized_masking() {
        let snap = parse_status_json(
            SAMPLE_STATUS_JSON.as_bytes(),
            DetectionTier::LocalApiStandalone,
        )
        .unwrap();
        assert!(snap.installed);
        assert!(snap.running);
        assert_eq!(snap.backend_state, "Running");
        assert_eq!(snap.detection_tier, DetectionTier::LocalApiStandalone);
        assert_eq!(snap.self_ips.len(), 2);

        let p_direct =
            lookup_peer_by_ip(&snap, IpAddr::V4(Ipv4Addr::new(100, 64, 0, 20))).unwrap();
        assert_eq!(classify_peer_info(p_direct), TailscalePeerPath::Direct);

        let p_relay = lookup_peer_by_ip(&snap, IpAddr::V4(Ipv4Addr::new(100, 64, 0, 21))).unwrap();
        assert_eq!(classify_peer_info(p_relay), TailscalePeerPath::PeerRelay);

        let p_derp = lookup_peer_by_ip(&snap, IpAddr::V4(Ipv4Addr::new(100, 64, 0, 22))).unwrap();
        assert_eq!(classify_peer_info(p_derp), TailscalePeerPath::Derp);

        let p_off = lookup_peer_by_ip(&snap, IpAddr::V4(Ipv4Addr::new(100, 64, 0, 23))).unwrap();
        assert_eq!(classify_peer_info(p_off), TailscalePeerPath::Offline);

        let sanitized = snap.to_sanitized_json(Some(21120), "auto");
        let serialized = sanitized.to_string();
        assert!(!serialized.contains("100.64.0.10"));
        assert!(!serialized.contains("100.64.0.20"));
        assert!(!serialized.contains("tailnet-example.ts.net"));
        assert_eq!(sanitized["self_tailscale_ip_masked"], "100.64.*.*");
        assert_eq!(sanitized["tailnet_name_masked"], "tailnet-***");
        assert_eq!(sanitized["detection_tier"], "localapi_standalone");
        assert_eq!(sanitized["online_peers_count"], 3);
        assert_eq!(sanitized["direct_peers_count"], 1);
        assert_eq!(sanitized["listening_port"], 21120);
        assert_eq!(sanitized["policy"], "auto");
    }

    #[test]
    fn status_json_handles_go_null_peer_and_tailscale_ips() {
        let stopped_json = br#"{
            "BackendState": "Stopped",
            "Self": { "ID": "self-1", "DNSName": "", "TailscaleIPs": null, "Online": false },
            "CurrentTailnet": null,
            "Peer": null
        }"#;
        let stopped =
            parse_status_json(stopped_json, DetectionTier::LocalApiStandalone).unwrap();
        assert!(stopped.installed);
        assert!(!stopped.running);
        assert_eq!(stopped.backend_state, "Stopped");
        assert!(stopped.self_ips.is_empty());
        assert!(stopped.peers.is_empty());

        let running_with_null_peer_ips = br#"{
            "BackendState": "Running",
            "Self": {
                "ID": "self-1",
                "DNSName": "mac-studio.tailnet-example.ts.net.",
                "TailscaleIPs": ["100.64.0.10"],
                "Online": true
            },
            "CurrentTailnet": { "Name": "tailnet-example.ts.net" },
            "Peer": {
                "nodekey:null-ips": {
                    "ID": "p-null",
                    "HostName": "ephemeral-node",
                    "TailscaleIPs": null,
                    "Online": true
                },
                "nodekey:null-entry": null,
                "nodekey:direct": {
                    "ID": "p-direct",
                    "HostName": "macbook-pro",
                    "TailscaleIPs": ["100.64.0.20"],
                    "Online": true,
                    "CurAddr": "198.51.100.20:41641"
                }
            }
        }"#;
        let running = parse_status_json(
            running_with_null_peer_ips,
            DetectionTier::LocalApiStandalone,
        )
        .unwrap();
        assert!(running.installed);
        assert!(running.running);
        assert_eq!(running.peers.len(), 2);
        let p_direct =
            lookup_peer_by_ip(&running, IpAddr::V4(Ipv4Addr::new(100, 64, 0, 20))).unwrap();
        assert_eq!(classify_peer_info(p_direct), TailscalePeerPath::Direct);
    }

    #[test]
    fn ping_json_parsing_paths() {
        let direct = parse_ping_json(
            br#"{"Endpoint":"198.51.100.20:41641","DERPRegionCode":"hkg","LatencySeconds":0.0185}"#,
        )
        .unwrap();
        assert_eq!(direct.path, TailscalePeerPath::Direct);
        assert!((direct.rtt_ms.unwrap() - 18.5).abs() < 0.01);
        assert_eq!(direct.derp_region, None);

        let peer_relay = parse_ping_json(
            br#"{"Endpoint":"","PeerRelay":"198.51.100.99:40000:vni:1","LatencySeconds":0.042}"#,
        )
        .unwrap();
        assert_eq!(peer_relay.path, TailscalePeerPath::PeerRelay);
        assert!((peer_relay.rtt_ms.unwrap() - 42.0).abs() < 0.01);

        let derp = parse_ping_json(
            br#"{"Endpoint":"","DERPRegionCode":"sin","LatencySeconds":0.165}"#,
        )
        .unwrap();
        assert_eq!(derp.path, TailscalePeerPath::Derp);
        assert_eq!(derp.derp_region.as_deref(), Some("sin"));

        assert!(parse_ping_json(br#"{"Err":"timeout waiting for pong"}"#).is_err());
    }

    #[tokio::test]
    async fn three_tier_degradation_and_short_circuit() {
        let utun = vec![IpAddr::V4(Ipv4Addr::new(100, 64, 0, 10))];
        let snap_for = |tier| parse_status_json(SAMPLE_STATUS_JSON.as_bytes(), tier).unwrap();

        // 1. Short-circuit: no utun and no files => 0 probes invoked.
        let calls = AtomicUsize::new(0);
        let res = resolve_three_tier_status(
            Vec::new(),
            false,
            false,
            || async {
                calls.fetch_add(1, Ordering::SeqCst);
                None
            },
            || async {
                calls.fetch_add(1, Ordering::SeqCst);
                None
            },
            || async {
                calls.fetch_add(1, Ordering::SeqCst);
                None
            },
        )
        .await;
        assert_eq!(res.detection_tier, DetectionTier::NotInstalled);
        assert_eq!(calls.load(Ordering::SeqCst), 0);

        // 2. Tier 1A succeeds => skips Tier 1B and Tier 2.
        let calls = AtomicUsize::new(0);
        let res = resolve_three_tier_status(
            utun.clone(),
            true,
            true,
            || async {
                calls.fetch_add(1, Ordering::SeqCst);
                Some(snap_for(DetectionTier::LocalApiStandalone))
            },
            || async {
                calls.fetch_add(10, Ordering::SeqCst);
                None
            },
            || async {
                calls.fetch_add(100, Ordering::SeqCst);
                None
            },
        )
        .await;
        assert_eq!(res.detection_tier, DetectionTier::LocalApiStandalone);
        assert_eq!(calls.load(Ordering::SeqCst), 1);

        // 3. Tier 1A fails => Tier 1B succeeds => skips Tier 2.
        let res = resolve_three_tier_status(
            utun.clone(),
            true,
            true,
            || async { None },
            || async { Some(snap_for(DetectionTier::LocalApiUnixSocket)) },
            || async { panic!("Tier 2 must not be invoked when Tier 1B succeeds") },
        )
        .await;
        assert_eq!(res.detection_tier, DetectionTier::LocalApiUnixSocket);

        // 4. Tier 1A & 1B fail with utun => Tier 2 CLI succeeds.
        let res = resolve_three_tier_status(
            utun.clone(),
            true,
            true,
            || async { None },
            || async { None },
            || async { Some(snap_for(DetectionTier::CliFallback)) },
        )
        .await;
        assert_eq!(res.detection_tier, DetectionTier::CliFallback);

        // 5. Tier 1A, 1B, 2 all fail with utun => Tier 3 InterfaceOnly.
        let res = resolve_three_tier_status(
            utun.clone(),
            true,
            true,
            || async { None },
            || async { None },
            || async { None },
        )
        .await;
        assert_eq!(res.detection_tier, DetectionTier::InterfaceOnly);
        assert_eq!(res.self_ips, utun);

        // 6. Stale ipnport file with NO utun => Tier 2 CLI is NOT invoked, returns NotInstalled.
        let res = resolve_three_tier_status(
            Vec::new(),
            true,
            false,
            || async { None },
            || async { None },
            || async { panic!("Tier 2 must not run when utun_ips is empty") },
        )
        .await;
        assert_eq!(res.detection_tier, DetectionTier::NotInstalled);
    }

    #[tokio::test]
    async fn disco_wake_loop_stops_immediately_on_direct_and_keeps_best_fallback() {
        let count = AtomicUsize::new(0);
        let res = run_localapi_disco_ping_loop(DISCO_WAKE_BUDGET, |_| async {
            let n = count.fetch_add(1, Ordering::SeqCst);
            if n == 0 {
                Ok(DiscoWakeResult {
                    path: TailscalePeerPath::Direct,
                    rtt_ms: Some(12.0),
                    derp_region: None,
                    attempts: 1,
                })
            } else {
                panic!("must not issue second ping once Direct succeeded");
            }
        })
        .await;
        assert_eq!(res.path, TailscalePeerPath::Direct);
        assert_eq!(res.attempts, 1);

        let count2 = AtomicUsize::new(0);
        let res2 = run_localapi_disco_ping_loop(DISCO_WAKE_BUDGET, |_| async {
            let n = count2.fetch_add(1, Ordering::SeqCst);
            if n == 0 {
                Ok(DiscoWakeResult {
                    path: TailscalePeerPath::Derp,
                    rtt_ms: Some(190.0),
                    derp_region: Some("hkg".to_owned()),
                    attempts: 1,
                })
            } else {
                Ok(DiscoWakeResult {
                    path: TailscalePeerPath::Direct,
                    rtt_ms: Some(21.0),
                    derp_region: None,
                    attempts: 1,
                })
            }
        })
        .await;
        assert_eq!(res2.path, TailscalePeerPath::Direct);
        assert_eq!(res2.attempts, 2);
    }

    #[tokio::test]
    async fn loopback_local_api_tcp_request_authenticates_and_parses_chunked_status() {
        let listener = tokio::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
            .await
            .unwrap();
        let port = listener.local_addr().unwrap().port();
        let expected_auth = format!(
            "Authorization: Basic {}",
            BASE64_STANDARD.encode(":synthetic-proof-token")
        );

        let server = tokio::spawn(async move {
            let (mut sock, _) = listener.accept().await.unwrap();
            let mut req_buf = [0u8; 1024];
            let n = sock.read(&mut req_buf).await.unwrap();
            let req_text = std::str::from_utf8(&req_buf[..n]).unwrap();
            assert!(req_text.starts_with("GET /localapi/v0/status HTTP/1.1\r\n"));
            assert!(req_text.contains("Host: local-tailscaled.sock\r\n"));
            assert!(req_text.contains(&expected_auth));

            let body = SAMPLE_STATUS_JSON.as_bytes();
            let resp = format!(
                "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n{:x}\r\n",
                body.len()
            );
            sock.write_all(resp.as_bytes()).await.unwrap();
            sock.write_all(body).await.unwrap();
            sock.write_all(b"\r\n0\r\n\r\n").await.unwrap();
            sock.shutdown().await.unwrap();
        });

        let token = EphemeralAuthToken(b"synthetic-proof-token".to_vec());
        let body = local_api_tcp_request(
            port,
            &token,
            "GET",
            "/localapi/v0/status",
            LOCAL_API_TIMEOUT,
        )
        .await
        .unwrap();
        server.await.unwrap();

        let snap = parse_status_json(&body, DetectionTier::LocalApiStandalone).unwrap();
        assert!(snap.running);
        assert_eq!(snap.peers.len(), 4);
    }

    #[test]
    fn status_cache_mark_stale_invalidates_cached_but_preserves_stale_snapshot() {
        let cache = TailscaleStatusCache::with_ttl(Duration::from_secs(60));
        let snap = parse_status_json(
            SAMPLE_STATUS_JSON.as_bytes(),
            DetectionTier::LocalApiStandalone,
        )
        .unwrap();
        let gen = cache.generation.load(Ordering::Acquire);
        let _ = cache.store_if_current(gen, snap);
        assert!(cache.cached().is_some());
        assert!(cache.snapshot_stale_ok().is_some());

        cache.mark_stale();
        assert!(cache.cached().is_none());
        assert!(cache.snapshot_stale_ok().is_some());
    }

    #[test]
    fn collect_tailscale_utun_ips_from_ifaddrs_filters_sorts_and_dedups() {
        use crate::vibe_p2p::nat_probe::IfAddrEntry;

        let ts_v4_a = Ipv4Addr::new(100, 64, 0, 12);
        let ts_v4_b = Ipv4Addr::new(100, 100, 1, 2);
        let ts_v6: Ipv6Addr = "fd7a:115c:a1e0::42".parse().unwrap();

        let entries = vec![
            // Non-utun with CGNAT IP must be ignored
            IfAddrEntry {
                name: "pdp_ip0".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![(Ipv4Addr::new(100, 64, 99, 99), 32)],
                ipv6: vec![],
            },
            // Down utun must be ignored
            IfAddrEntry {
                name: "utun1".to_owned(),
                is_up: false,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![(Ipv4Addr::new(100, 64, 88, 88), 32)],
                ipv6: vec![],
            },
            // Active utun with Tailscale v4 + v6 + non-Tailscale IPs + duplicates
            IfAddrEntry {
                name: "utun4".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![
                    (ts_v4_b, 32),
                    (Ipv4Addr::new(10, 0, 0, 1), 24),
                    (ts_v4_a, 32),
                ],
                ipv6: vec![
                    "fe80::1".parse().unwrap(),
                    ts_v6,
                ],
            },
            IfAddrEntry {
                name: "utun5".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![(ts_v4_a, 32)],
                ipv6: vec![ts_v6],
            },
        ];

        assert_eq!(
            collect_tailscale_utun_ips_from_ifaddrs(&entries),
            vec![IpAddr::V4(ts_v4_a), IpAddr::V4(ts_v4_b), IpAddr::V6(ts_v6)]
        );
    }

    #[test]
    fn collect_tailscale_tun_ips_supports_android_tun_and_tailscale_ifaces() {
        use crate::vibe_p2p::nat_probe::IfAddrEntry;

        let ts_v4 = Ipv4Addr::new(100, 88, 2, 15);
        let ts_v6: Ipv6Addr = "fd7a:115c:a1e0::aa".parse().unwrap();

        assert!(is_tailscale_tun_iface_name("tun0"));
        assert!(is_tailscale_tun_iface_name("utun3"));
        assert!(is_tailscale_tun_iface_name("tailscale0"));
        assert!(!is_tailscale_tun_iface_name("wlan0"));
        assert!(!is_tailscale_tun_iface_name("rmnet_data0"));

        let entries = vec![
            IfAddrEntry {
                name: "rmnet_data0".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![(Ipv4Addr::new(100, 64, 1, 1), 32)],
                ipv6: vec![],
            },
            IfAddrEntry {
                name: "tun0".to_owned(),
                is_up: true,
                is_loopback: false,
                is_point_to_point: true,
                ipv4: vec![(ts_v4, 32), (Ipv4Addr::new(192, 168, 1, 5), 24)],
                ipv6: vec![ts_v6, "fe80::2".parse().unwrap()],
            },
        ];

        assert_eq!(
            collect_tailscale_utun_ips_from_ifaddrs(&entries),
            vec![IpAddr::V4(ts_v4), IpAddr::V6(ts_v6)]
        );
    }
}

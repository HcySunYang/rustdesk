use base::config::keys;
use hbb_common::{config, log};
use std::{
    collections::HashMap,
    net::{IpAddr, Ipv6Addr},
    sync::{
        atomic::{AtomicBool, Ordering},
        RwLock,
    },
};
use url::Url;

static HAS_BUILD_DEFAULTS: AtomicBool = AtomicBool::new(false);
static BUILTIN_RENDEZVOUS_HOST: RwLock<Option<String>> = RwLock::new(None);

#[inline]
pub(crate) fn has_build_defaults() -> bool {
    HAS_BUILD_DEFAULTS.load(Ordering::Acquire)
}

#[cfg_attr(not(feature = "flutter"), allow(dead_code))]
pub(crate) fn portal_base_url() -> Option<String> {
    parse_portal_url(option_env!("VR_PORTAL_URL"))
}

pub(crate) fn app_build_number() -> u64 {
    parse_build_number(option_env!("VR_APP_BUILD_NUMBER"))
}

/// Omits `vr/api`'s Bearer `access_token` when dialing the built-in OSS `hbbs` server:
/// classic open-source `hbbs` neither consumes `vr/api` tokens nor sends a server-initiated
/// `KeyExchange` packet, so forwarding a non-empty token triggers `legacy_secure` -> `secure_tcp`
/// and stalls 30s (`Failed to secure tcp: deadline has elapsed`).
pub(crate) fn rendezvous_token_for_session(raw_token: String) -> String {
    if raw_token.is_empty() || !has_build_defaults() {
        return raw_token;
    }
    let builtin_host = BUILTIN_RENDEZVOUS_HOST
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone();
    let active_custom = config::Config::get_option(keys::OPTION_CUSTOM_RENDEZVOUS_SERVER);
    let active_server = if !active_custom.trim().is_empty() {
        active_custom
    } else {
        config::Config::get_rendezvous_server()
    };
    if should_omit_rendezvous_token_for(builtin_host.as_deref(), &active_server) {
        String::new()
    } else {
        raw_token
    }
}

fn should_omit_rendezvous_token_for(builtin_host: Option<&str>, active_server: &str) -> bool {
    let Some(builtin) = builtin_host.and_then(normalize_rendezvous_host) else {
        return false;
    };
    let Some(active) = normalize_rendezvous_host(active_server) else {
        return false;
    };
    active == builtin
}

fn normalize_rendezvous_host(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let host_only = if let Some(rest) = trimmed.strip_prefix('[') {
        rest.split_once(']')?.0
    } else if trimmed.parse::<Ipv6Addr>().is_ok() {
        trimmed
    } else if let Some((h, port)) = trimmed.rsplit_once(':') {
        if port.parse::<u16>().is_ok() {
            h
        } else {
            trimmed
        }
    } else {
        trimmed
    };
    let normalized = host_only.trim().trim_end_matches('.').to_ascii_lowercase();
    (!normalized.is_empty()).then_some(normalized)
}

const DEFAULT_VIBE_ORG: &str = "com.viberemote";
const LEGACY_MACOS_ORG: &str = "com.carriez";
const DEFAULT_WS_PORT: u16 = 9443;
const DEFAULT_RELAY_FALLBACK_DELAY: &str = "1";
const DEFAULT_APPROVE_MODE: &str = "both";
const DEFAULT_VERIFICATION_METHOD: &str = "use-both-passwords";
const DEFAULT_ENABLE_TRUSTED_DEVICES: &str = "Y";
const DEFAULT_VIBE_ICE_SERVERS: &str = "stun:162.159.207.0:3478,stun:74.125.250.129:19302,stun:111.206.174.3:3478,stun:180.76.162.88:3478,stun:46.225.95.169:443,stun:stun.cloudflare.com:3478,stun:stun.miwifi.com:3478,stun:stun.qq.com:3478,stun:stun.nextcloud.com:443,stun:stun.antisip.com:3478";
const MAX_APP_NAME_CHARS: usize = 64;
const MIN_RELAY_FALLBACK_DELAY_SECS: f64 = 0.1;
const MAX_RELAY_FALLBACK_DELAY_SECS: f64 = 30.0;

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub(crate) struct VibeBuildConfig<'a> {
    pub app_name: Option<&'a str>,
    pub rendezvous_server: Option<&'a str>,
    pub relay_server: Option<&'a str>,
    pub api_server: Option<&'a str>,
    pub rs_pub_key: Option<&'a str>,
    pub ws_port: Option<&'a str>,
    pub allow_websocket: Option<&'a str>,
    pub relay_fallback_delay: Option<&'a str>,
    pub id_whitelist: Option<&'a str>,
    pub approve_mode: Option<&'a str>,
    pub verification_method: Option<&'a str>,
    pub enable_trusted_devices: Option<&'a str>,
    pub p2p_signal_enabled: Option<&'a str>,
}

impl VibeBuildConfig<'static> {
    pub(crate) fn from_build_env() -> Self {
        Self {
            app_name: option_env!("VR_APP_NAME"),
            rendezvous_server: option_env!("VR_RENDEZVOUS_SERVER"),
            relay_server: option_env!("VR_RELAY_SERVER"),
            api_server: option_env!("VR_API_SERVER"),
            rs_pub_key: option_env!("VR_RS_PUB_KEY"),
            ws_port: option_env!("VR_WS_PORT"),
            allow_websocket: option_env!("VR_ALLOW_WEBSOCKET"),
            relay_fallback_delay: option_env!("VR_RELAY_FALLBACK_DELAY"),
            id_whitelist: option_env!("VR_ID_WHITELIST"),
            approve_mode: option_env!("VR_APPROVE_MODE"),
            verification_method: option_env!("VR_VERIFICATION_METHOD"),
            enable_trusted_devices: option_env!("VR_ENABLE_TRUSTED_DEVICES"),
            p2p_signal_enabled: option_env!("VR_P2P_SIGNAL_ENABLED"),
        }
    }
}

impl VibeBuildConfig<'_> {
    fn is_all_empty(&self) -> bool {
        [
            self.app_name,
            self.rendezvous_server,
            self.relay_server,
            self.api_server,
            self.rs_pub_key,
            self.ws_port,
            self.allow_websocket,
            self.relay_fallback_delay,
            self.id_whitelist,
            self.approve_mode,
            self.verification_method,
            self.enable_trusted_devices,
            self.p2p_signal_enabled,
        ]
        .into_iter()
        .all(|v| v.map_or(true, |s| s.trim().is_empty()))
    }
}

#[derive(Debug, Default, PartialEq, Eq)]
struct ResolvedVibeDefaults {
    app_name: Option<String>,
    org: Option<String>,
    default_settings: Vec<(&'static str, String)>,
    default_local_settings: Vec<(&'static str, String)>,
    default_display_settings: Vec<(&'static str, String)>,
    private_server_active: bool,
    ws_enabled: bool,
    ws_port: Option<u16>,
    whitelist_count: usize,
}

impl ResolvedVibeDefaults {
    fn is_noop(&self) -> bool {
        self.app_name.is_none()
            && self.org.is_none()
            && self.default_settings.is_empty()
            && self.default_local_settings.is_empty()
            && self.default_display_settings.is_empty()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ParsedPort {
    Unset,
    Valid(u16),
    Invalid,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ParsedBool {
    Unset,
    True,
    False,
    Invalid,
}

/// Applies compile-time `VR_*` defaults into `APP_NAME`, `DEFAULT_SETTINGS`, and
/// `DEFAULT_LOCAL_SETTINGS` (never `OVERWRITE_*`, so local user config always wins).
///
/// WSS boundary note (Phase 0 Branch A):
/// `src/rendezvous_mediator.rs` (controlled host), `src/client.rs` (controlling client),
/// `src/common.rs`, and `libs/hbb_common/src/websocket.rs::check_ws` all share the single
/// global `hbb_common::config::use_ws()` switch, and OSS `hbbs` rejects controlled-side
/// registration over WebSocket. Under Branch A (`21116/udp` reachable), `OPTION_ALLOW_WEBSOCKET`
/// stays disabled by default while `OPTION_WEBSOCKET_PORT` is pre-populated to `9443`.
/// Decoupling controlled-side UDP registration from controlling-side WSS outbound would require
/// modifying the `libs/hbb_common` submodule and ~15 core network call sites, which is
/// intentionally avoided here to stay minimally invasive.
pub fn apply_build_defaults() {
    let cfg = VibeBuildConfig::from_build_env();
    apply_config(&cfg);
}

fn apply_config(cfg: &VibeBuildConfig<'_>) {
    if cfg.is_all_empty() {
        return;
    }
    let resolved = resolve_build_defaults(cfg);
    if resolved.is_noop() {
        return;
    }
    #[cfg(target_os = "macos")]
    let org_slot = Some(&*config::ORG);
    #[cfg(not(target_os = "macos"))]
    let org_slot: Option<&RwLock<String>> = None;

    apply_resolved_to(
        &resolved,
        &config::APP_NAME,
        org_slot,
        &config::DEFAULT_SETTINGS,
        &config::DEFAULT_LOCAL_SETTINGS,
        &config::DEFAULT_DISPLAY_SETTINGS,
    );
    #[cfg(target_os = "macos")]
    if let (Some(ref app_name), Some(ref new_org)) = (&resolved.app_name, &resolved.org) {
        if app_name != "RustDesk" && new_org != LEGACY_MACOS_ORG {
            migrate_legacy_macos_prefs_if_needed(app_name, LEGACY_MACOS_ORG, new_org);
        }
    }
    if !resolved.default_settings.is_empty()
        || !resolved.default_local_settings.is_empty()
        || !resolved.default_display_settings.is_empty()
    {
        let builtin_host = resolved
            .default_settings
            .iter()
            .find(|(k, _)| *k == keys::OPTION_CUSTOM_RENDEZVOUS_SERVER)
            .and_then(|(_, v)| normalize_rendezvous_host(v));
        *BUILTIN_RENDEZVOUS_HOST
            .write()
            .unwrap_or_else(|e| e.into_inner()) = builtin_host;
        HAS_BUILD_DEFAULTS.store(true, Ordering::Release);
    }
    log::info!(
        "Applied VibeRemote build defaults (private_server={}, ws={}, ws_port={:?}, whitelist_entries={})",
        resolved.private_server_active,
        resolved.ws_enabled,
        resolved.ws_port,
        resolved.whitelist_count,
    );
}

fn apply_resolved_to(
    resolved: &ResolvedVibeDefaults,
    app_name_slot: &RwLock<String>,
    org_slot: Option<&RwLock<String>>,
    default_settings: &RwLock<HashMap<String, String>>,
    default_local_settings: &RwLock<HashMap<String, String>>,
    default_display_settings: &RwLock<HashMap<String, String>>,
) {
    if let Some(ref name) = resolved.app_name {
        *app_name_slot.write().unwrap_or_else(|e| e.into_inner()) = name.clone();
    }
    if let (Some(slot), Some(ref org)) = (org_slot, &resolved.org) {
        *slot.write().unwrap_or_else(|e| e.into_inner()) = org.clone();
    }
    if !resolved.default_settings.is_empty() {
        let mut settings = default_settings.write().unwrap_or_else(|e| e.into_inner());
        for (k, v) in &resolved.default_settings {
            settings.insert((*k).to_owned(), v.clone());
        }
    }
    if !resolved.default_local_settings.is_empty() {
        let mut local_settings = default_local_settings
            .write()
            .unwrap_or_else(|e| e.into_inner());
        for (k, v) in &resolved.default_local_settings {
            local_settings.insert((*k).to_owned(), v.clone());
        }
    }
    if !resolved.default_display_settings.is_empty() {
        let mut display_settings = default_display_settings
            .write()
            .unwrap_or_else(|e| e.into_inner());
        for (k, v) in &resolved.default_display_settings {
            display_settings.insert((*k).to_owned(), v.clone());
        }
    }
}

fn resolve_build_defaults(cfg: &VibeBuildConfig<'_>) -> ResolvedVibeDefaults {
    if cfg.is_all_empty() {
        return ResolvedVibeDefaults::default();
    }

    let mut out = ResolvedVibeDefaults {
        app_name: parse_app_name(cfg.app_name),
        ..Default::default()
    };

    let rendezvous_server = parse_server_addr(cfg.rendezvous_server, "VR_RENDEZVOUS_SERVER");
    let relay_server = parse_server_addr(cfg.relay_server, "VR_RELAY_SERVER");
    let api_server = parse_api_server(cfg.api_server);
    let rs_pub_key = parse_rs_pub_key(cfg.rs_pub_key);

    let private_server_active = rendezvous_server.is_some()
        || relay_server.is_some()
        || api_server.is_some()
        || rs_pub_key.is_some();
    out.private_server_active = private_server_active;
    if private_server_active || out.app_name.as_deref().map_or(false, |n| n != "RustDesk") {
        out.org = Some(DEFAULT_VIBE_ORG.to_owned());
    }

    if let Some(ref server) = rendezvous_server {
        out.default_settings
            .push((keys::OPTION_CUSTOM_RENDEZVOUS_SERVER, server.clone()));
    }
    if let Some(ref relay) = relay_server {
        out.default_settings
            .push((keys::OPTION_RELAY_SERVER, relay.clone()));
    }
    if let Some(ref api) = api_server {
        out.default_settings
            .push((keys::OPTION_API_SERVER, api.clone()));
    }
    if let Some(key) = rs_pub_key {
        out.default_settings.push((keys::OPTION_KEY, key));
    }

    let ws_port_input = parse_ws_port(cfg.ws_port);
    let effective_ws_port = match ws_port_input {
        ParsedPort::Valid(port) => Some(port),
        ParsedPort::Unset | ParsedPort::Invalid => {
            if private_server_active {
                Some(DEFAULT_WS_PORT)
            } else {
                None
            }
        }
    };
    if let Some(port) = effective_ws_port {
        out.ws_port = Some(port);
        out.default_settings
            .push((keys::OPTION_WEBSOCKET_PORT, port.to_string()));
    }

    if parse_bool_flag(cfg.allow_websocket, "VR_ALLOW_WEBSOCKET") == ParsedBool::True {
        // Prevent check_ws() from omitting the port (which would hit co-hosted 443)
        // or downgrading to plaintext ws:// when prerequisites are unmet.
        let has_pure_domain = rendezvous_server
            .as_deref()
            .map_or(false, is_pure_domain);
        let has_https_api = api_server
            .as_deref()
            .map_or(false, |u| u.starts_with("https://"));
        let has_valid_ws_port = ws_port_input != ParsedPort::Invalid && effective_ws_port.is_some();

        if has_pure_domain && has_https_api && has_valid_ws_port {
            out.ws_enabled = true;
            out.default_settings
                .push((keys::OPTION_ALLOW_WEBSOCKET, "Y".to_owned()));
        } else {
            let mut reasons = Vec::new();
            if !has_pure_domain {
                reasons.push("VR_RENDEZVOUS_SERVER must be a pure domain without port or IP");
            }
            if !has_https_api {
                reasons.push("VR_API_SERVER must start with https://");
            }
            if !has_valid_ws_port {
                reasons.push("VR_WS_PORT must be a valid non-zero port");
            }
            log::warn!(
                "Downgrading VR_ALLOW_WEBSOCKET to disabled to prevent port-443/plaintext fallback: {}",
                reasons.join("; ")
            );
        }
    }

    if let Some((whitelist, count)) = parse_id_whitelist(cfg.id_whitelist) {
        out.whitelist_count = count;
        out.default_settings
            .push((keys::OPTION_ID_WHITELIST, whitelist));
    }

    let approve_mode = parse_approve_mode(cfg.approve_mode).or_else(|| {
        private_server_active.then(|| DEFAULT_APPROVE_MODE.to_owned())
    });
    if let Some(mode) = approve_mode {
        out.default_settings.push((keys::OPTION_APPROVE_MODE, mode));
    }

    let verification_method =
        parse_verification_method(cfg.verification_method).or_else(|| {
            private_server_active.then(|| DEFAULT_VERIFICATION_METHOD.to_owned())
        });
    if let Some(method) = verification_method {
        out.default_settings
            .push((keys::OPTION_VERIFICATION_METHOD, method));
    }

    let trusted_devices = match parse_bool_flag(
        cfg.enable_trusted_devices,
        "VR_ENABLE_TRUSTED_DEVICES",
    ) {
        ParsedBool::True => Some("Y".to_owned()),
        ParsedBool::False => Some("N".to_owned()),
        ParsedBool::Unset | ParsedBool::Invalid => {
            private_server_active.then(|| DEFAULT_ENABLE_TRUSTED_DEVICES.to_owned())
        }
    };
    if let Some(flag) = trusted_devices {
        out.default_settings
            .push((keys::OPTION_ENABLE_TRUSTED_DEVICES, flag));
    }

    let relay_delay = parse_relay_fallback_delay(cfg.relay_fallback_delay).or_else(|| {
        private_server_active.then(|| DEFAULT_RELAY_FALLBACK_DELAY.to_owned())
    });
    if let Some(delay) = relay_delay {
        out.default_local_settings
            .push((keys::OPTION_RELAY_FALLBACK_DELAY, delay));
    }

    if private_server_active {
        out.default_settings.push((
            keys::OPTION_ICE_SERVERS,
            DEFAULT_VIBE_ICE_SERVERS.to_owned(),
        ));
        let p2p_flag = match parse_bool_flag(cfg.p2p_signal_enabled, "VR_P2P_SIGNAL_ENABLED") {
            ParsedBool::False => "N",
            ParsedBool::True | ParsedBool::Unset | ParsedBool::Invalid => "Y",
        };
        out.default_local_settings
            .push((keys::OPTION_ENABLE_VIBE_P2P, p2p_flag.to_owned()));
        out.default_local_settings
            .push((keys::OPTION_DISABLE_GROUP_PANEL, "Y".to_owned()));
        // common::get_local_option() defaults UDP punch to "N" for non-rustdesk.com rendezvous
        // servers unless explicitly set. Keep WebRTC at upstream's "N" default because classic
        // OSS hbbs does not send KeyExchange, which would stall secure_tcp_required for 30s.
        out.default_local_settings
            .push((keys::OPTION_ENABLE_UDP_PUNCH, "Y".to_owned()));
        // Default desktop sessions to Adaptive scaling (fit window, no unexpected mouse-chasing
        // pan) and scrollbar scroll style when Original 1:1 is manually chosen.
        out.default_display_settings
            .push((keys::OPTION_VIEW_STYLE, "adaptive".to_owned()));
        out.default_display_settings
            .push((keys::OPTION_SCROLL_STYLE, "scrollbar".to_owned()));
        out.default_display_settings
            .push((keys::OPTION_ENABLE_FILE_COPY_PASTE, "Y".to_owned()));
    }

    out
}

fn non_empty_trimmed(raw: Option<&str>) -> Option<&str> {
    raw.map(str::trim).filter(|s| !s.is_empty())
}

fn parse_app_name(raw: Option<&str>) -> Option<String> {
    let trimmed = non_empty_trimmed(raw)?;
    let mut bytes = trimmed.bytes();
    let valid = trimmed.len() <= MAX_APP_NAME_CHARS
        && bytes
            .next()
            .map_or(false, |b| b.is_ascii_alphanumeric() || b == b'_')
        && bytes.all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
    if valid {
        Some(trimmed.to_owned())
    } else {
        log::warn!("Ignoring invalid VR_APP_NAME build config");
        None
    }
}

fn parse_server_addr(raw: Option<&str>, env_name: &str) -> Option<String> {
    let trimmed = non_empty_trimmed(raw)?;
    if trimmed.contains("://")
        || trimmed.chars().any(|c| {
            c.is_whitespace() || c.is_control() || matches!(c, '/' | '?' | '#' | '@')
        })
    {
        log::warn!("Ignoring invalid {} build config", env_name);
        return None;
    }

    if trimmed.parse::<IpAddr>().is_ok() {
        return Some(trimmed.to_owned());
    }

    if let Some(rest) = trimmed.strip_prefix('[') {
        if let Some((ip_part, port_part)) = rest.split_once("]:") {
            if ip_part.parse::<Ipv6Addr>().is_ok() && parse_nonzero_u16(port_part).is_some() {
                return Some(trimmed.to_owned());
            }
        }
        log::warn!("Ignoring invalid {} build config", env_name);
        return None;
    }

    if let Some((host_part, port_part)) = trimmed.split_once(':') {
        if !port_part.contains(':')
            && parse_nonzero_u16(port_part).is_some()
            && (host_part.parse::<std::net::Ipv4Addr>().is_ok() || is_valid_hostname(host_part))
        {
            return Some(trimmed.to_owned());
        }
        log::warn!("Ignoring invalid {} build config", env_name);
        return None;
    }

    if is_valid_hostname(trimmed) {
        Some(trimmed.to_owned())
    } else {
        log::warn!("Ignoring invalid {} build config", env_name);
        None
    }
}

fn is_valid_hostname(host: &str) -> bool {
    if host.is_empty() || host.len() > 253 {
        return false;
    }
    host.split('.').all(|label| {
        !label.is_empty()
            && label.len() <= 63
            && !label.starts_with('-')
            && !label.ends_with('-')
            && label.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
    })
}

fn is_pure_domain(host: &str) -> bool {
    if host.is_empty()
        || host.contains(':')
        || host.parse::<IpAddr>().is_ok()
        || hbb_common::is_ip_str(host)
        || !is_valid_hostname(host)
    {
        return false;
    }
    let Some((_, tld)) = host.rsplit_once('.') else {
        return false;
    };
    tld.len() >= 2 && tld.bytes().all(|b| b.is_ascii_alphabetic())
}

fn parse_api_server(raw: Option<&str>) -> Option<String> {
    let trimmed = non_empty_trimmed(raw)?;
    if trimmed.chars().any(|c| c.is_whitespace() || c.is_control()) {
        log::warn!("Ignoring invalid VR_API_SERVER build config");
        return None;
    }
    let Ok(parsed) = Url::parse(trimmed) else {
        log::warn!("Ignoring invalid VR_API_SERVER build config");
        return None;
    };
    let scheme_ok = matches!(parsed.scheme(), "http" | "https");
    let clean_url = scheme_ok
        && parsed.has_host()
        && parsed.username().is_empty()
        && parsed.password().is_none()
        && parsed.query().is_none()
        && parsed.fragment().is_none();
    if !clean_url {
        log::warn!("Ignoring invalid VR_API_SERVER build config");
        return None;
    }
    Some(parsed.as_str().trim_end_matches('/').to_owned())
}

fn parse_portal_url(raw: Option<&str>) -> Option<String> {
    let trimmed = non_empty_trimmed(raw)?;
    if trimmed.chars().any(|c| c.is_whitespace() || c.is_control()) {
        log::warn!("Ignoring invalid VR_PORTAL_URL build config");
        return None;
    }
    let Ok(parsed) = Url::parse(trimmed) else {
        log::warn!("Ignoring invalid VR_PORTAL_URL build config");
        return None;
    };
    let host_ok = match parsed.host() {
        Some(url::Host::Domain(domain)) => is_valid_hostname(domain),
        Some(url::Host::Ipv4(_)) | Some(url::Host::Ipv6(_)) => true,
        None => false,
    };
    let clean_url = parsed.scheme() == "https"
        && host_ok
        && parsed.username().is_empty()
        && parsed.password().is_none()
        && parsed.query().is_none()
        && parsed.fragment().is_none();
    if !clean_url {
        log::warn!("Ignoring invalid VR_PORTAL_URL build config");
        return None;
    }
    Some(parsed.as_str().trim_end_matches('/').to_owned())
}

fn parse_build_number(raw: Option<&str>) -> u64 {
    non_empty_trimmed(raw)
        .and_then(|s| s.parse::<u64>().ok())
        .unwrap_or(0)
}

fn parse_rs_pub_key(raw: Option<&str>) -> Option<String> {
    let trimmed = non_empty_trimmed(raw)?;
    if trimmed.chars().any(|c| c.is_whitespace() || c.is_control())
        || crate::get_rs_pk(trimmed).is_none()
    {
        log::warn!(
            "Ignoring invalid VR_RS_PUB_KEY build config (expected 32-byte base64 public key)"
        );
        return None;
    }
    Some(trimmed.to_owned())
}

fn parse_nonzero_u16(raw: &str) -> Option<u16> {
    raw.parse::<u16>().ok().filter(|&p| p > 0)
}

fn parse_ws_port(raw: Option<&str>) -> ParsedPort {
    let Some(trimmed) = non_empty_trimmed(raw) else {
        return ParsedPort::Unset;
    };
    match parse_nonzero_u16(trimmed) {
        Some(port) => ParsedPort::Valid(port),
        None => {
            log::warn!("Ignoring invalid VR_WS_PORT build config; expected port in 1..=65535");
            ParsedPort::Invalid
        }
    }
}

fn parse_bool_flag(raw: Option<&str>, env_name: &str) -> ParsedBool {
    let Some(trimmed) = non_empty_trimmed(raw) else {
        return ParsedBool::Unset;
    };
    match trimmed.to_ascii_lowercase().as_str() {
        "y" | "1" | "true" => ParsedBool::True,
        "n" | "0" | "false" => ParsedBool::False,
        _ => {
            log::warn!("Ignoring invalid {} build config", env_name);
            ParsedBool::Invalid
        }
    }
}

fn parse_relay_fallback_delay(raw: Option<&str>) -> Option<String> {
    let trimmed = non_empty_trimmed(raw)?;
    match trimmed.parse::<f64>() {
        Ok(secs)
            if secs.is_finite()
                && (MIN_RELAY_FALLBACK_DELAY_SECS..=MAX_RELAY_FALLBACK_DELAY_SECS)
                    .contains(&secs) =>
        {
            Some(format_delay_secs(secs))
        }
        _ => {
            log::warn!(
                "Ignoring invalid VR_RELAY_FALLBACK_DELAY build config; expected finite seconds in {}..={}",
                MIN_RELAY_FALLBACK_DELAY_SECS,
                MAX_RELAY_FALLBACK_DELAY_SECS
            );
            None
        }
    }
}

fn format_delay_secs(secs: f64) -> String {
    let rounded = secs.round();
    if (secs - rounded).abs() < 1e-9 {
        format!("{}", rounded as u64)
    } else {
        let formatted = format!("{:.3}", secs);
        formatted
            .trim_end_matches('0')
            .trim_end_matches('.')
            .to_owned()
    }
}

fn parse_id_whitelist(raw: Option<&str>) -> Option<(String, usize)> {
    let trimmed = non_empty_trimmed(raw)?;
    let mut entries = Vec::new();
    for part in trimmed.split(',') {
        let item = part.trim();
        if item.is_empty() {
            continue;
        }
        if item.chars().any(|c| c.is_control()) {
            log::warn!("Ignoring control characters in VR_ID_WHITELIST entry");
            continue;
        }
        entries.push(item);
    }
    if entries.is_empty() {
        None
    } else {
        let count = entries.len();
        Some((entries.join(","), count))
    }
}

fn parse_approve_mode(raw: Option<&str>) -> Option<String> {
    let trimmed = non_empty_trimmed(raw)?;
    match trimmed {
        "password" | "both" | "click" => Some(trimmed.to_owned()),
        _ => {
            log::warn!("Ignoring invalid VR_APPROVE_MODE build config");
            None
        }
    }
}

fn parse_verification_method(raw: Option<&str>) -> Option<String> {
    let trimmed = non_empty_trimmed(raw)?;
    match trimmed {
        "use-permanent-password" | "use-both-passwords" | "use-temporary-password" => {
            Some(trimmed.to_owned())
        }
        _ => {
            log::warn!("Ignoring invalid VR_VERIFICATION_METHOD build config");
            None
        }
    }
}

#[cfg(target_os = "macos")]
fn migrate_legacy_macos_prefs_if_needed(app_name: &str, legacy_org: &str, new_org: &str) {
    // Derive Preferences root via `Config::path("")` so root LaunchDaemons running
    // without `$HOME` still resolve `/var/root/Library/Preferences` via `directories_next`.
    let config_dir = config::Config::path("");
    let prefs_root = config_dir
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .map(std::path::Path::to_path_buf)
        .or_else(|| {
            std::env::var_os("HOME")
                .map(|home| std::path::PathBuf::from(home).join("Library/Preferences"))
        });
    let Some(prefs_root) = prefs_root else {
        return;
    };
    if let Err(err) = migrate_legacy_macos_prefs_in_dir(&prefs_root, app_name, legacy_org, new_org)
    {
        log::warn!(
            "Failed to migrate legacy macOS preferences ({} -> {}): {}",
            legacy_org,
            new_org,
            err
        );
    }
}

#[cfg(any(target_os = "macos", test))]
fn migrate_legacy_macos_prefs_in_dir(
    prefs_root: &std::path::Path,
    app_name: &str,
    legacy_org: &str,
    new_org: &str,
) -> std::io::Result<bool> {
    if app_name.is_empty() || legacy_org == new_org {
        return Ok(false);
    }
    let legacy_dir = prefs_root.join(format!("{legacy_org}.{app_name}"));
    if !legacy_dir.is_dir() {
        return Ok(false);
    }
    let new_dir = prefs_root.join(format!("{new_org}.{app_name}"));
    let has_new_config = new_dir.join(format!("{app_name}.toml")).exists()
        || new_dir.join(format!("{app_name}2.toml")).exists();
    if has_new_config {
        return Ok(false);
    }
    copy_dir_non_destructive(&legacy_dir, &new_dir)?;
    log::info!(
        "Migrated macOS preferences from {}.{} to {}.{}",
        legacy_org,
        app_name,
        new_org,
        app_name
    );
    Ok(true)
}

#[cfg(any(target_os = "macos", test))]
fn copy_dir_non_destructive(src: &std::path::Path, dst: &std::path::Path) -> std::io::Result<()> {
    use std::fs;
    fs::create_dir_all(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let file_type = entry.file_type()?;
        if file_type.is_symlink() {
            continue;
        }
        let target = dst.join(entry.file_name());
        if file_type.is_dir() {
            copy_dir_non_destructive(&entry.path(), &target)?;
        } else if file_type.is_file() && !target.exists() {
            fs::copy(entry.path(), target)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::{
        config::{use_ws, Config, LocalConfig},
        password_security::{approve_mode, ApproveMode},
        websocket::check_ws,
    };
    use std::{fs, process::Command};

    // Valid synthetic 32-byte Ed25519 test key (all 0x11 bytes in base64; NOT a real server key).
    const TEST_PUB_KEY: &str = "ERERERERERERERERERERERERERERERERERERERERERE=";
    const CHILD_ENV: &str = "VR_VIBE_CONFIG_TEST_CHILD";

    fn to_map(pairs: &[(&'static str, String)]) -> HashMap<&'static str, String> {
        pairs.iter().map(|(k, v)| (*k, v.clone())).collect()
    }

    fn base_private_cfg() -> VibeBuildConfig<'static> {
        VibeBuildConfig {
            app_name: Some("VibeRemote"),
            rendezvous_server: Some("vr.example.com"),
            relay_server: Some("vr.example.com"),
            api_server: Some("https://vr.example.com:9443/"),
            rs_pub_key: Some(TEST_PUB_KEY),
            id_whitelist: Some(" 100001 , , 100002 "),
            ..Default::default()
        }
    }

    #[test]
    fn empty_build_config_is_noop() {
        let cfg = VibeBuildConfig::default();
        let resolved = resolve_build_defaults(&cfg);
        assert!(resolved.is_noop());

        let app_name = RwLock::new("RustDesk".to_owned());
        let org = RwLock::new(LEGACY_MACOS_ORG.to_owned());
        let defaults = RwLock::new(HashMap::new());
        let local_defaults = RwLock::new(HashMap::new());
        let display_defaults = RwLock::new(HashMap::new());
        apply_resolved_to(
            &resolved,
            &app_name,
            Some(&org),
            &defaults,
            &local_defaults,
            &display_defaults,
        );

        assert_eq!(*app_name.read().unwrap(), "RustDesk");
        assert_eq!(*org.read().unwrap(), LEGACY_MACOS_ORG);
        assert!(defaults.read().unwrap().is_empty());
        assert!(local_defaults.read().unwrap().is_empty());
        assert!(display_defaults.read().unwrap().is_empty());
    }

    #[test]
    fn whitespace_only_build_config_is_noop() {
        let cfg = VibeBuildConfig {
            app_name: Some("   "),
            rendezvous_server: Some("\t\n"),
            api_server: Some(" "),
            rs_pub_key: Some("  "),
            ..Default::default()
        };
        assert!(resolve_build_defaults(&cfg).is_noop());
    }

    #[test]
    fn private_build_resolves_buckets_and_defaults_branch_a() {
        let cfg = base_private_cfg();
        let resolved = resolve_build_defaults(&cfg);

        assert_eq!(resolved.app_name.as_deref(), Some("VibeRemote"));
        assert!(resolved.private_server_active);
        assert!(!resolved.ws_enabled);
        assert_eq!(resolved.ws_port, Some(9443));
        assert_eq!(resolved.whitelist_count, 2);

        let ds = to_map(&resolved.default_settings);
        let dls = to_map(&resolved.default_local_settings);
        let dds = to_map(&resolved.default_display_settings);

        assert_eq!(
            ds.get(keys::OPTION_CUSTOM_RENDEZVOUS_SERVER).map(String::as_str),
            Some("vr.example.com")
        );
        assert_eq!(
            ds.get(keys::OPTION_RELAY_SERVER).map(String::as_str),
            Some("vr.example.com")
        );
        assert_eq!(
            ds.get(keys::OPTION_API_SERVER).map(String::as_str),
            Some("https://vr.example.com:9443")
        );
        assert_eq!(
            ds.get(keys::OPTION_KEY).map(String::as_str),
            Some(TEST_PUB_KEY)
        );
        assert_eq!(
            ds.get(keys::OPTION_WEBSOCKET_PORT).map(String::as_str),
            Some("9443")
        );
        assert!(!ds.contains_key(keys::OPTION_ALLOW_WEBSOCKET));
        assert_eq!(
            ds.get(keys::OPTION_ID_WHITELIST).map(String::as_str),
            Some("100001,100002")
        );
        assert_eq!(
            ds.get(keys::OPTION_APPROVE_MODE).map(String::as_str),
            Some("both")
        );
        assert_eq!(
            ds.get(keys::OPTION_VERIFICATION_METHOD).map(String::as_str),
            Some("use-both-passwords")
        );
        assert_eq!(
            ds.get(keys::OPTION_ENABLE_TRUSTED_DEVICES).map(String::as_str),
            Some("Y")
        );

        assert_eq!(
            dls.get(keys::OPTION_RELAY_FALLBACK_DELAY).map(String::as_str),
            Some("1")
        );
        assert_eq!(
            ds.get(keys::OPTION_ICE_SERVERS).map(String::as_str),
            Some(DEFAULT_VIBE_ICE_SERVERS)
        );
        assert_eq!(
            dls.get(keys::OPTION_ENABLE_VIBE_P2P).map(String::as_str),
            Some("Y")
        );
        assert_eq!(
            dls.get(keys::OPTION_DISABLE_GROUP_PANEL).map(String::as_str),
            Some("Y")
        );
        assert_eq!(
            dls.get(keys::OPTION_ENABLE_UDP_PUNCH).map(String::as_str),
            Some("Y")
        );
        assert!(!dls.contains_key(keys::OPTION_ENABLE_WEBRTC));
        assert_eq!(
            dds.get(keys::OPTION_VIEW_STYLE).map(String::as_str),
            Some("adaptive")
        );
        assert_eq!(
            dds.get(keys::OPTION_SCROLL_STYLE).map(String::as_str),
            Some("scrollbar")
        );
        assert_eq!(
            dds.get(keys::OPTION_ENABLE_FILE_COPY_PASTE)
                .map(String::as_str),
            Some("Y")
        );
    }

    #[test]
    fn p2p_signal_enabled_defaults_and_override() {
        let mut cfg = base_private_cfg();
        cfg.p2p_signal_enabled = Some("false");
        let resolved = resolve_build_defaults(&cfg);
        let ds = to_map(&resolved.default_settings);
        let dls = to_map(&resolved.default_local_settings);
        assert_eq!(
            ds.get(keys::OPTION_ICE_SERVERS).map(String::as_str),
            Some(DEFAULT_VIBE_ICE_SERVERS)
        );
        assert_eq!(
            dls.get(keys::OPTION_ENABLE_VIBE_P2P).map(String::as_str),
            Some("N")
        );

        cfg.p2p_signal_enabled = Some("true");
        let dls = to_map(&resolve_build_defaults(&cfg).default_local_settings);
        assert_eq!(
            dls.get(keys::OPTION_ENABLE_VIBE_P2P).map(String::as_str),
            Some("Y")
        );

        cfg.p2p_signal_enabled = Some("invalid");
        let dls = to_map(&resolve_build_defaults(&cfg).default_local_settings);
        assert_eq!(
            dls.get(keys::OPTION_ENABLE_VIBE_P2P).map(String::as_str),
            Some("Y")
        );
    }

    #[test]
    fn ws_port_and_relay_delay_boundary_validation() {
        let mut cfg = base_private_cfg();
        cfg.ws_port = Some("10443");
        cfg.relay_fallback_delay = Some("0.5");
        let resolved = resolve_build_defaults(&cfg);
        let ds = to_map(&resolved.default_settings);
        let dls = to_map(&resolved.default_local_settings);
        assert_eq!(
            ds.get(keys::OPTION_WEBSOCKET_PORT).map(String::as_str),
            Some("10443")
        );
        assert_eq!(
            dls.get(keys::OPTION_RELAY_FALLBACK_DELAY).map(String::as_str),
            Some("0.5")
        );

        cfg.relay_fallback_delay = Some("2.0");
        let dls = to_map(&resolve_build_defaults(&cfg).default_local_settings);
        assert_eq!(
            dls.get(keys::OPTION_RELAY_FALLBACK_DELAY).map(String::as_str),
            Some("2")
        );

        for invalid_port in ["0", "65536", "-1", "abc"] {
            let mut bad = base_private_cfg();
            bad.ws_port = Some(invalid_port);
            let ds = to_map(&resolve_build_defaults(&bad).default_settings);
            assert_eq!(
                ds.get(keys::OPTION_WEBSOCKET_PORT).map(String::as_str),
                Some("9443"),
                "invalid port {invalid_port} should fall back to 9443"
            );
        }

        for invalid_delay in ["0", "-1", "0.05", "30.1", "NaN", "inf", "abc"] {
            let mut bad = base_private_cfg();
            bad.relay_fallback_delay = Some(invalid_delay);
            let dls = to_map(&resolve_build_defaults(&bad).default_local_settings);
            assert_eq!(
                dls.get(keys::OPTION_RELAY_FALLBACK_DELAY).map(String::as_str),
                Some("1"),
                "invalid delay {invalid_delay} should fall back to 1s"
            );
        }
    }

    #[test]
    fn ws_guard_rejects_unsafe_combinations_and_allows_valid_domain_https_port() {
        // Valid: pure domain + https API + implicit default 9443
        let mut valid_cfg = base_private_cfg();
        valid_cfg.allow_websocket = Some("true");
        let resolved = resolve_build_defaults(&valid_cfg);
        assert!(resolved.ws_enabled);
        let ds = to_map(&resolved.default_settings);
        assert_eq!(
            ds.get(keys::OPTION_ALLOW_WEBSOCKET).map(String::as_str),
            Some("Y")
        );
        assert_eq!(
            ds.get(keys::OPTION_WEBSOCKET_PORT).map(String::as_str),
            Some("9443")
        );

        // Reject IP rendezvous server
        let mut ip_cfg = valid_cfg;
        ip_cfg.rendezvous_server = Some("203.0.113.10");
        let resolved = resolve_build_defaults(&ip_cfg);
        assert!(!resolved.ws_enabled);
        assert!(!to_map(&resolved.default_settings).contains_key(keys::OPTION_ALLOW_WEBSOCKET));

        // Reject rendezvous server with explicit port
        let mut port_host_cfg = valid_cfg;
        port_host_cfg.rendezvous_server = Some("vr.example.com:21116");
        let resolved = resolve_build_defaults(&port_host_cfg);
        assert!(!resolved.ws_enabled);
        assert!(!to_map(&resolved.default_settings).contains_key(keys::OPTION_ALLOW_WEBSOCKET));

        // Reject http:// API server (would downgrade to plaintext ws://)
        let mut http_cfg = valid_cfg;
        http_cfg.api_server = Some("http://vr.example.com:9443");
        let resolved = resolve_build_defaults(&http_cfg);
        assert!(!resolved.ws_enabled);
        assert!(!to_map(&resolved.default_settings).contains_key(keys::OPTION_ALLOW_WEBSOCKET));

        // Reject missing API server
        let mut no_api_cfg = valid_cfg;
        no_api_cfg.api_server = None;
        let resolved = resolve_build_defaults(&no_api_cfg);
        assert!(!resolved.ws_enabled);
        assert!(!to_map(&resolved.default_settings).contains_key(keys::OPTION_ALLOW_WEBSOCKET));

        // Reject explicitly invalid VR_WS_PORT
        let mut bad_port_cfg = valid_cfg;
        bad_port_cfg.ws_port = Some("0");
        let resolved = resolve_build_defaults(&bad_port_cfg);
        assert!(!resolved.ws_enabled);
        let ds = to_map(&resolved.default_settings);
        assert!(!ds.contains_key(keys::OPTION_ALLOW_WEBSOCKET));
        assert_eq!(
            ds.get(keys::OPTION_WEBSOCKET_PORT).map(String::as_str),
            Some("9443")
        );
    }

    #[test]
    fn app_name_and_key_and_auth_validation() {
        assert_eq!(parse_app_name(Some("VibeRemote")).as_deref(), Some("VibeRemote"));
        assert_eq!(parse_app_name(Some("  Vibe_Remote-1  ")).as_deref(), Some("Vibe_Remote-1"));
        assert_eq!(parse_app_name(Some("_VibeRemote")).as_deref(), Some("_VibeRemote"));
        assert_eq!(parse_app_name(Some("")), None);
        assert_eq!(parse_app_name(Some("..")), None);
        assert_eq!(parse_app_name(Some("Vibe/Remote")), None);
        assert_eq!(parse_app_name(Some("Vibe\\Remote")), None);
        assert_eq!(parse_app_name(Some("Vibe\nRemote")), None);
        assert_eq!(parse_app_name(Some("Vibe Remote")), None);
        assert_eq!(parse_app_name(Some("\"VibeRemote\"")), None);
        assert_eq!(parse_app_name(Some("-VibeRemote")), None);

        assert_eq!(parse_rs_pub_key(Some(TEST_PUB_KEY)).as_deref(), Some(TEST_PUB_KEY));
        assert_eq!(parse_rs_pub_key(Some("not-valid-base64!!!")), None);
        assert_eq!(parse_rs_pub_key(Some("AAAA")), None); // valid base64, wrong length (<32 bytes)

        let mut cfg = base_private_cfg();
        cfg.approve_mode = Some("invalid");
        cfg.verification_method = Some("invalid");
        cfg.enable_trusted_devices = Some("maybe");
        let ds = to_map(&resolve_build_defaults(&cfg).default_settings);
        assert_eq!(ds.get(keys::OPTION_APPROVE_MODE).map(String::as_str), Some("both"));
        assert_eq!(
            ds.get(keys::OPTION_VERIFICATION_METHOD).map(String::as_str),
            Some("use-both-passwords")
        );
        assert_eq!(
            ds.get(keys::OPTION_ENABLE_TRUSTED_DEVICES).map(String::as_str),
            Some("Y")
        );

        cfg.approve_mode = Some("password");
        cfg.verification_method = Some("use-permanent-password");
        cfg.enable_trusted_devices = Some("N");
        let ds = to_map(&resolve_build_defaults(&cfg).default_settings);
        assert_eq!(ds.get(keys::OPTION_APPROVE_MODE).map(String::as_str), Some("password"));
        assert_eq!(
            ds.get(keys::OPTION_VERIFICATION_METHOD).map(String::as_str),
            Some("use-permanent-password")
        );
        assert_eq!(
            ds.get(keys::OPTION_ENABLE_TRUSTED_DEVICES).map(String::as_str),
            Some("N")
        );
    }

    #[test]
    fn rendezvous_token_omitted_only_for_builtin_oss_server() {
        assert!(should_omit_rendezvous_token_for(
            Some("vr.example.com"),
            "vr.example.com"
        ));
        assert!(should_omit_rendezvous_token_for(
            Some("vr.example.com"),
            "VR.EXAMPLE.COM:21116"
        ));
        assert!(should_omit_rendezvous_token_for(
            Some("[2001:db8::1]:21116"),
            "2001:db8::1"
        ));
        assert!(!should_omit_rendezvous_token_for(
            Some("vr.example.com"),
            "pro.other.example.com:21116"
        ));
        assert!(!should_omit_rendezvous_token_for(None, "vr.example.com"));
        assert!(!should_omit_rendezvous_token_for(Some("vr.example.com"), ""));
    }

    #[test]
    fn macos_legacy_prefs_migration_copies_once_and_preserves_existing() {
        let root = std::env::temp_dir().join(format!(
            "viberemote-prefs-migration-{}",
            uuid::Uuid::new_v4()
        ));
        let legacy = root.join("com.carriez.VibeRemote");
        let new_dir = root.join("com.viberemote.VibeRemote");
        fs::create_dir_all(legacy.join("peers")).unwrap();
        fs::write(legacy.join("VibeRemote.toml"), "id = '123456'\n").unwrap();
        fs::write(legacy.join("VibeRemote2.toml"), "key = 'abc'\n").unwrap();
        fs::write(legacy.join("peers/111.toml"), "alias = 'MacBook'\n").unwrap();

        let migrated = migrate_legacy_macos_prefs_in_dir(
            &root,
            "VibeRemote",
            LEGACY_MACOS_ORG,
            DEFAULT_VIBE_ORG,
        )
        .unwrap();
        assert!(migrated);
        assert_eq!(
            fs::read_to_string(new_dir.join("VibeRemote.toml")).unwrap(),
            "id = '123456'\n"
        );
        assert_eq!(
            fs::read_to_string(new_dir.join("peers/111.toml")).unwrap(),
            "alias = 'MacBook'\n"
        );

        // Second run is a no-op and never overwrites updated config in new_dir.
        fs::write(new_dir.join("VibeRemote.toml"), "id = '999999'\n").unwrap();
        let second = migrate_legacy_macos_prefs_in_dir(
            &root,
            "VibeRemote",
            LEGACY_MACOS_ORG,
            DEFAULT_VIBE_ORG,
        )
        .unwrap();
        assert!(!second);
        assert_eq!(
            fs::read_to_string(new_dir.join("VibeRemote.toml")).unwrap(),
            "id = '999999'\n"
        );

        let _ = fs::remove_dir_all(&root);
    }

    // Runs against real hbb_common globals in an isolated child test process so it cannot
    // race with parallel tests in `trusted_devices` or touch the user's real config directory.
    #[test]
    fn integration_global_config_check_ws_and_local_override_priority() {
        if std::env::var_os(CHILD_ENV).is_none() {
            let output = Command::new(std::env::current_exe().unwrap())
                .args([
                    "--exact",
                    "vibe_config::tests::integration_global_config_check_ws_and_local_override_priority",
                    "--nocapture",
                ])
                .env(CHILD_ENV, "1")
                .output()
                .expect("failed to spawn isolated vibe_config integration test");
            assert!(
                output.status.success(),
                "isolated child test failed:\nstdout:\n{}\nstderr:\n{}",
                String::from_utf8_lossy(&output.stdout),
                String::from_utf8_lossy(&output.stderr)
            );
            return;
        }

        // 1. Unconfigured build is 100% no-op on real globals (with stock APP_NAME == "RustDesk").
        apply_config(&VibeBuildConfig::default());
        assert_eq!(*config::APP_NAME.read().unwrap(), "RustDesk");
        assert!(config::DEFAULT_SETTINGS.read().unwrap().is_empty());
        assert!(config::DEFAULT_LOCAL_SETTINGS.read().unwrap().is_empty());
        assert!(!has_build_defaults());
        assert!(!crate::common::is_custom_client());

        // 2. Branch A private build defaults without VR_APP_NAME (APP_NAME stays "RustDesk",
        // while has_build_defaults() and is_custom_client() become true before any disk I/O).
        let mut branch_a = base_private_cfg();
        branch_a.app_name = None;
        apply_config(&branch_a);
        assert_eq!(*config::APP_NAME.read().unwrap(), "RustDesk");
        assert!(has_build_defaults());
        assert!(crate::common::is_custom_client());

        // Switch APP_NAME to a unique temp dir before touching Config/LocalConfig disk storage.
        let isolated_app = format!("VibeConfigTest{}", uuid::Uuid::new_v4());
        *config::APP_NAME.write().unwrap() = isolated_app.clone();
        let config_dir = Config::path("");
        let _cleanup = crate::SimpleCallOnReturn {
            b: true,
            f: Box::new(move || {
                if !config_dir.as_os_str().is_empty() && config_dir.exists() {
                    let _ = fs::remove_dir_all(&config_dir);
                }
            }),
        };

        assert_eq!(Config::get_option(keys::OPTION_CUSTOM_RENDEZVOUS_SERVER), "vr.example.com");
        assert_eq!(Config::get_option(keys::OPTION_API_SERVER), "https://vr.example.com:9443");
        assert_eq!(Config::get_option(keys::OPTION_KEY), TEST_PUB_KEY);
        assert_eq!(Config::get_option(keys::OPTION_WEBSOCKET_PORT), "9443");
        assert_eq!(Config::get_option(keys::OPTION_ID_WHITELIST), "100001,100002");
        assert_eq!(Config::get_option(keys::OPTION_APPROVE_MODE), "both");
        assert_eq!(
            Config::get_option(keys::OPTION_VERIFICATION_METHOD),
            "use-both-passwords"
        );
        assert_eq!(Config::get_option(keys::OPTION_ENABLE_TRUSTED_DEVICES), "Y");
        assert!(!use_ws());
        assert_eq!(check_ws("vr.example.com:21116"), "vr.example.com:21116");
        assert_eq!(
            rendezvous_token_for_session("vr-api-session-token".to_owned()),
            ""
        );

        assert_eq!(LocalConfig::get_option(keys::OPTION_RELAY_FALLBACK_DELAY), "1");
        assert_eq!(LocalConfig::get_option(keys::OPTION_DISABLE_GROUP_PANEL), "Y");
        assert_eq!(crate::common::get_local_option(keys::OPTION_ENABLE_UDP_PUNCH), "Y");
        assert_eq!(crate::common::get_local_option(keys::OPTION_ENABLE_WEBRTC), "N");
        assert_eq!(
            config::UserDefaultConfig::load().get(keys::OPTION_VIEW_STYLE),
            "adaptive"
        );
        assert_eq!(
            config::UserDefaultConfig::load().get(keys::OPTION_SCROLL_STYLE),
            "scrollbar"
        );
        assert_eq!(
            config::UserDefaultConfig::load().get(keys::OPTION_ENABLE_FILE_COPY_PASTE),
            "Y"
        );
        assert!(
            !config::OVERWRITE_DISPLAY_SETTINGS
                .read()
                .unwrap()
                .contains_key(keys::OPTION_ENABLE_FILE_COPY_PASTE),
            "enable-file-copy-paste must stay a default, never locked in OVERWRITE_*"
        );
        let mut user_defaults = config::UserDefaultConfig::load();
        user_defaults.set(
            keys::OPTION_ENABLE_FILE_COPY_PASTE.to_owned(),
            "N".to_owned(),
        );
        assert_eq!(
            config::UserDefaultConfig::load().get(keys::OPTION_ENABLE_FILE_COPY_PASTE),
            "N"
        );
        // Re-applying build defaults must not overwrite explicit user "N" choice.
        apply_config(&branch_a);
        assert_eq!(
            config::UserDefaultConfig::load().get(keys::OPTION_ENABLE_FILE_COPY_PASTE),
            "N"
        );
        user_defaults.set(
            keys::OPTION_ENABLE_FILE_COPY_PASTE.to_owned(),
            "Y".to_owned(),
        );
        assert_eq!(
            config::UserDefaultConfig::load().get(keys::OPTION_ENABLE_FILE_COPY_PASTE),
            "Y"
        );

        // 3. Explicit WSS opt-in verifies check_ws() produces wss://vr.example.com:9443/ws/{id,relay}
        // and never omits :9443 (which would hit co-hosted port 443).
        let mut wss_cfg = branch_a;
        wss_cfg.allow_websocket = Some("Y");
        apply_config(&wss_cfg);
        assert!(use_ws());
        assert_eq!(
            check_ws("vr.example.com:21116"),
            "wss://vr.example.com:9443/ws/id"
        );
        assert_eq!(
            check_ws("vr.example.com:21117"),
            "wss://vr.example.com:9443/ws/relay"
        );

        // 4. User local config (CONFIG2 / LOCAL_CONFIG) strictly overrides build defaults.
        Config::set_option(
            keys::OPTION_CUSTOM_RENDEZVOUS_SERVER.to_owned(),
            "custom-user.example.com".to_owned(),
        );
        Config::set_option(keys::OPTION_APPROVE_MODE.to_owned(), "click".to_owned());
        LocalConfig::set_option(
            keys::OPTION_RELAY_FALLBACK_DELAY.to_owned(),
            "3.5".to_owned(),
        );
        LocalConfig::set_option(keys::OPTION_ENABLE_UDP_PUNCH.to_owned(), "N".to_owned());

        assert_eq!(
            Config::get_option(keys::OPTION_CUSTOM_RENDEZVOUS_SERVER),
            "custom-user.example.com"
        );
        assert_eq!(
            rendezvous_token_for_session("pro-session-token".to_owned()),
            "pro-session-token"
        );
        assert_eq!(Config::get_option(keys::OPTION_APPROVE_MODE), "click");
        assert_eq!(LocalConfig::get_option(keys::OPTION_RELAY_FALLBACK_DELAY), "3.5");
        assert_eq!(crate::common::get_local_option(keys::OPTION_ENABLE_UDP_PUNCH), "N");

        // Custom-client GUI sentinels must override build defaults instead of falling back.
        Config::set_option(
            keys::OPTION_APPROVE_MODE.to_owned(),
            "password".to_owned(),
        );
        Config::set_option(keys::OPTION_ID_WHITELIST.to_owned(), ",".to_owned());
        Config::set_option(keys::OPTION_ALLOW_WEBSOCKET.to_owned(), "N".to_owned());
        assert_eq!(approve_mode(), ApproveMode::Password);
        let raw_whitelist = Config::get_option(keys::OPTION_ID_WHITELIST);
        let cleaned_whitelist: Vec<&str> = raw_whitelist
            .split(',')
            .map(str::trim)
            .filter(|x| !x.is_empty())
            .collect();
        assert!(cleaned_whitelist.is_empty());
        assert!(!use_ws());

        // Clearing user override cleanly falls back to build default.
        Config::set_option(keys::OPTION_APPROVE_MODE.to_owned(), "".to_owned());
        LocalConfig::set_option(keys::OPTION_ENABLE_UDP_PUNCH.to_owned(), "".to_owned());
        assert_eq!(Config::get_option(keys::OPTION_APPROVE_MODE), "both");
        assert_eq!(approve_mode(), ApproveMode::Both);
        assert_eq!(crate::common::get_local_option(keys::OPTION_ENABLE_UDP_PUNCH), "Y");

        // 5. VR_APP_NAME valid vs invalid on real APP_NAME global.
        let mut invalid_name_cfg = VibeBuildConfig::default();
        invalid_name_cfg.app_name = Some("../bad");
        apply_config(&invalid_name_cfg);
        assert_eq!(*config::APP_NAME.read().unwrap(), isolated_app);

        let mut valid_name_cfg = VibeBuildConfig::default();
        valid_name_cfg.app_name = Some("VibeRemote");
        apply_config(&valid_name_cfg);
        assert_eq!(*config::APP_NAME.read().unwrap(), "VibeRemote");
    }

    #[test]
    fn portal_url_accepts_clean_https_and_strips_trailing_slash() {
        assert_eq!(
            parse_portal_url(Some("https://viberemote.example.com")),
            Some("https://viberemote.example.com".to_owned())
        );
        assert_eq!(
            parse_portal_url(Some("  https://viberemote.example.com///  ")),
            Some("https://viberemote.example.com".to_owned())
        );
        assert_eq!(
            parse_portal_url(Some("https://viberemote.example.com:8443/")),
            Some("https://viberemote.example.com:8443".to_owned())
        );
    }

    #[test]
    fn portal_url_rejects_empty_plaintext_creds_query_fragment_or_bad_host() {
        for invalid in [
            None,
            Some(""),
            Some("   "),
            Some("http://viberemote.example.com"),
            Some("ftp://viberemote.example.com"),
            Some("https://user:pass@viberemote.example.com"),
            Some("https://user@viberemote.example.com"),
            Some("https://viberemote.example.com?foo=bar"),
            Some("https://viberemote.example.com#section"),
            Some("https://bad host.example.com"),
            Some("https://-bad.example.com"),
            Some("viberemote.example.com"),
        ] {
            assert_eq!(parse_portal_url(invalid), None, "expected None for {invalid:?}");
        }
    }

    #[test]
    fn build_number_parses_digits_and_falls_back_to_zero() {
        assert_eq!(parse_build_number(Some("81")), 81);
        assert_eq!(parse_build_number(Some("  42  ")), 42);
        assert_eq!(parse_build_number(None), 0);
        assert_eq!(parse_build_number(Some("")), 0);
        assert_eq!(parse_build_number(Some("abc")), 0);
        assert!(app_build_number() > 0);
    }
}

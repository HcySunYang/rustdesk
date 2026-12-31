#[cfg(test)]
mod bench_l1_transport;
pub mod diag;
pub mod fast_input;
pub mod fec;
pub mod nat_probe;
pub mod punch;
pub mod qos;
pub mod signaling;
pub mod tailscale;
pub mod telemetry;
pub mod upgrade;
pub mod upnp;
pub mod video_channel;

use base::config::keys;
use hbb_common::{
    anyhow::bail,
    config::{Config, LocalConfig},
    tokio::{self, sync::watch},
    ResultType,
};
use lazy_static::lazy_static;

use nat_probe::{NatProfileCache, UdpNatType};
pub use punch::VibeP2pResult;
pub use signaling::notify_service_state_changed;
#[cfg(not(target_os = "ios"))]
use crate::server::ServerPtr;

pub const STAGE1_GRACE_UDP_REACHABLE_MS: u64 = 1_800;
pub const STAGE1_GRACE_FAST_FALLBACK_MS: u64 = 200;

lazy_static! {
    static ref GLOBAL_NAT_CACHE: NatProfileCache = NatProfileCache::new();
}

pub fn global_nat_cache() -> &'static NatProfileCache {
    &GLOBAL_NAT_CACHE
}

pub fn resolve_signal_ws_url() -> Option<String> {
    let api_server = crate::get_api_server(
        Config::get_option(keys::OPTION_API_SERVER),
        Config::get_option(keys::OPTION_CUSTOM_RENDEZVOUS_SERVER),
    );
    signaling::api_url_to_signal_ws_url(&api_server)
}

pub fn is_vibe_p2p_enabled_local() -> bool {
    LocalConfig::get_option(keys::OPTION_ENABLE_VIBE_P2P) == "Y"
}

#[cfg(not(target_os = "ios"))]
pub async fn is_vibe_p2p_enabled_for_server() -> bool {
    let file_val = hbb_common::tokio::task::spawn_blocking(|| {
        LocalConfig::get_option_from_file(keys::OPTION_ENABLE_VIBE_P2P)
    })
    .await
    .unwrap_or_default();
    if !file_val.is_empty() {
        return file_val == "Y";
    }
    LocalConfig::get_option(keys::OPTION_ENABLE_VIBE_P2P) == "Y"
}

/// Returns true only when all preconditions for Stage 1 `vibe_p2p` racing are met.
/// When false, `Client::_start` bypasses `vibe_p2p` completely and runs the untouched legacy path.
pub fn is_enabled_for_client(is_policy_relay: bool) -> bool {
    if is_policy_relay || Config::is_proxy() || !is_vibe_p2p_enabled_local() {
        return false;
    }
    if resolve_signal_ws_url().is_none() {
        return false;
    }
    if Config::get_id().is_empty() {
        return false;
    }
    !LocalConfig::get_option("access_token").trim().is_empty()
}

/// Peer-scoped check for Stage 1 `vibe_p2p` racing: also respects in-memory temporary force-relay.
pub fn is_enabled_for_client_peer(peer_id: &str, is_policy_relay: bool) -> bool {
    if diag::is_temp_force_relay(peer_id) {
        return false;
    }
    is_enabled_for_client(is_policy_relay)
}

/// Adaptive Stage 1 preference window: holds an early Relay result for `1800ms` when UDP P2P is
/// viable (including orthogonal IPv6 paths when IPv4 is `UdpBlocked`), or drops to `200ms` when
/// UDP is blocked with no IPv6 path, or dual random-symmetric without IPv6/UPnP.
pub fn compute_stage1_grace_ms(
    local_nat: UdpNatType,
    remote_nat: Option<UdpNatType>,
    has_ipv6: bool,
    has_upnp: bool,
) -> u64 {
    if (local_nat == UdpNatType::UdpBlocked || remote_nat == Some(UdpNatType::UdpBlocked))
        && !has_ipv6
    {
        return STAGE1_GRACE_FAST_FALLBACK_MS;
    }
    if local_nat == UdpNatType::EdmRand
        && remote_nat == Some(UdpNatType::EdmRand)
        && !has_ipv6
        && !has_upnp
    {
        return STAGE1_GRACE_FAST_FALLBACK_MS;
    }
    STAGE1_GRACE_UDP_REACHABLE_MS
}

pub fn stage1_grace_window_ms() -> u64 {
    let Some(cached) = GLOBAL_NAT_CACHE.snapshot_stale_ok() else {
        return STAGE1_GRACE_UDP_REACHABLE_MS;
    };
    compute_stage1_grace_ms(
        cached.udp_nat,
        None,
        cached.has_ipv6_udp_candidate(),
        cached.upnp_available,
    )
}

#[cfg(not(target_os = "ios"))]
pub async fn start_controlled_signaling(server: ServerPtr) {
    let ts_server = server.clone();
    tokio::spawn(async move {
        tailscale::listener::run_controlled_tailscale_listener(ts_server).await;
    });
    signaling::run_controlled_signal_loop(server).await;
}

pub async fn connect_p2p_stage1(
    peer_id: &str,
    key: &str,
    pk_rx: watch::Receiver<Option<Vec<u8>>>,
    record_diag: bool,
    allow_fast_input: bool,
) -> ResultType<VibeP2pResult> {
    let Some(ws_url) = resolve_signal_ws_url() else {
        bail!("vibe_p2p requires https:// api_server");
    };
    let my_id = Config::get_id();
    let access_token = LocalConfig::get_option("access_token");
    if my_id.is_empty() || access_token.trim().is_empty() {
        bail!("vibe_p2p requires logged-in access_token and device_id");
    }
    if peer_id.is_empty() || peer_id == my_id {
        bail!("vibe_p2p invalid peer_id");
    }

    // Trigger single-flight background NAT refresh if cold/stale without blocking Stage 1.
    let _ = GLOBAL_NAT_CACHE.snapshot_and_refresh_bg();

    punch::race_l0_to_l3(
        peer_id,
        key,
        &ws_url,
        access_token.trim(),
        &my_id,
        &GLOBAL_NAT_CACHE,
        pk_rx,
        record_diag,
        allow_fast_input,
    )
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compute_stage1_grace_ms_cases() {
        assert_eq!(
            compute_stage1_grace_ms(UdpNatType::Eim, None, false, false),
            STAGE1_GRACE_UDP_REACHABLE_MS
        );
        assert_eq!(
            compute_stage1_grace_ms(UdpNatType::Unknown, None, false, false),
            STAGE1_GRACE_UDP_REACHABLE_MS
        );
        // IPv4 UdpBlocked WITHOUT IPv6 fast-falls back to 200ms.
        assert_eq!(
            compute_stage1_grace_ms(UdpNatType::UdpBlocked, None, false, true),
            STAGE1_GRACE_FAST_FALLBACK_MS
        );
        assert_eq!(
            compute_stage1_grace_ms(UdpNatType::Eim, Some(UdpNatType::UdpBlocked), false, true),
            STAGE1_GRACE_FAST_FALLBACK_MS
        );
        // Orthogonal IPv6 path: IPv4 UdpBlocked WITH IPv6 MUST keep full 1800ms grace window for L1!
        assert_eq!(
            compute_stage1_grace_ms(UdpNatType::UdpBlocked, None, true, false),
            STAGE1_GRACE_UDP_REACHABLE_MS
        );
        assert_eq!(
            compute_stage1_grace_ms(UdpNatType::Eim, Some(UdpNatType::UdpBlocked), true, false),
            STAGE1_GRACE_UDP_REACHABLE_MS
        );
        assert_eq!(
            compute_stage1_grace_ms(UdpNatType::EdmRand, Some(UdpNatType::EdmRand), false, false),
            STAGE1_GRACE_FAST_FALLBACK_MS
        );
        // Dual EdmRand WITH IPv6 or UPnP still gets full grace window for L1/L2!
        assert_eq!(
            compute_stage1_grace_ms(UdpNatType::EdmRand, Some(UdpNatType::EdmRand), true, false),
            STAGE1_GRACE_UDP_REACHABLE_MS
        );
        assert_eq!(
            compute_stage1_grace_ms(UdpNatType::EdmRand, Some(UdpNatType::EdmRand), false, true),
            STAGE1_GRACE_UDP_REACHABLE_MS
        );
    }
}

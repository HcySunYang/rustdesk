pub mod cache;
pub mod config;
pub mod connect;
pub mod direct;
pub mod discover;
#[cfg(not(target_os = "ios"))]
pub mod listener;
pub mod probe;

#[allow(unused_imports)]
pub use cache::{
    global_peer_cache, pk_fingerprint_short, CacheUpsertError, CacheUpsertOutcome,
    KeyRotationPolicy, TailscalePeerCache, TailscalePeerCacheEntry, TrustSource,
};
#[allow(unused_imports)]
pub use config::{
    decide_l0_overlay_action, decide_post_wake_l0_overlay, load_config, parse_config_json,
    save_config, should_prefer_derp_over_hbbr, L0OverlayDecision, VibeTailscaleConfig,
    VibeTailscalePolicy, DEFAULT_TAILSCALE_LISTEN_PORT, DERP_VS_HBBR_BONUS_MS,
    PEER_RELAY_AUTO_MAX_RTT_MS,
};
#[allow(unused_imports)]
pub use connect::{
    can_attempt_stage2_tailscale_upgrade, classify_ts_stream_type,
    dial_cold_hole_after_disco_wake, handle_get_common, handle_set_common,
    is_tailscale_stream_type, learn_peer_from_nat_profile, learn_peer_from_platform_additions,
    parse_manual_tailscale_target, push_tailscale_pk_changed_event, push_tailscale_state_event,
    push_tailscale_tofu_confirm_event, record_transport_hit, resolve_peer_candidate_ips,
    stream_type_to_peer_path_str, try_connect_manual_tailscale, try_regular_peer_fast_path,
    ColdHoleWakePlan, ManualTailscaleTarget, RegularFastPathOutcome, TailscaleFastPathSuccess,
    HOT_HOLE_FAST_PATH_TIMEOUT,
};
#[allow(unused_imports)]
pub use direct::{
    complete_controlled_vrts1_session, decode_accept, decode_derp_region, decode_go, decode_hello,
    device_id_hash, dial_vrts1_and_secure, dial_vrts1_for_hot_swap, encode_accept,
    encode_derp_region, encode_go, encode_hello, global_tofu_registry, is_vrts_go_packet,
    local_vrts_caps, negotiate_tailscale_kcp_options, ts_path_from_wire, ts_path_to_wire,
    TailscaleAuthMode, TailscaleDirectConnection, TailscaleDirectError, TailscaleHotSwapTransport,
    TofuPendingGuard, TofuPendingRegistry, TofuRequest, TofuRequestCallback, VrtsAccept, VrtsGo,
    VrtsHello, TAILSCALE_KCP_MTU, VRTS_ACCEPT_LEN, VRTS_CAP_HOT_SWAP, VRTS_CAP_MANUAL_TOFU,
    VRTS_CAP_UPGRADE_MODE, VRTS_CAP_VRF1, VRTS_CAP_VRI1, VRTS_CAP_VRV1, VRTS_DEFAULT_CAPS,
    VRTS_GO_LEN, VRTS_HELLO_MIN_LEN, VRTS_KIND_ACCEPT, VRTS_KIND_DISCOVER_REQ,
    VRTS_KIND_DISCOVER_RSP, VRTS_KIND_GO, VRTS_KIND_HELLO, VRTS_MAGIC, VRTS_VERSION,
};
#[allow(unused_imports)]
pub use discover::{
    decode_discover_req, decode_discover_rsp, encode_discover_req, encode_discover_rsp,
    format_pk_fingerprint_8b, global_discovery_state, local_os_code, mask_device_id,
    os_code_to_str, pk_fingerprint_8b, probe_targets_on_socket, run_controlled_tailnet_scan,
    select_discover_targets, DiscoverTarget, DiscoveredTailnetPeer, TailscaleDiscoveryState,
    VrtsDiscoverReq, VrtsDiscoverRsp, DISCOVER_CACHE_TTL, DISCOVER_RECV_WINDOW,
    MAX_DISCOVER_TARGETS, PEER_DISCOVER_COOLDOWN, SCAN_DEBOUNCE_INTERVAL,
    VRTS_DISCOVER_REQ_LEN, VRTS_DISCOVER_RSP_MAX_LEN,
};
#[cfg(not(target_os = "ios"))]
#[allow(unused_imports)]
pub use listener::{
    active_listening_port, latest_server_config, notify_listener_state_changed,
    run_controlled_tailscale_listener, validate_listener_bind_ip,
};
#[allow(unused_imports)]
pub use probe::{
    classify_peer_info, collect_local_tailscale_utun_ips, global_tailscale_cache,
    has_tailscale_installation_markers, is_tailscale_ip, is_tailscale_ipv4, is_tailscale_ipv6,
    lookup_peer_by_dns_name, lookup_peer_by_id, lookup_peer_by_ip, mask_tailnet_name,
    mask_tailscale_ip, DetectionTier, DiscoWakeResult, TailscalePeerInfo, TailscalePeerPath,
    TailscaleStatusCache, TailscaleStatusSnapshot, DISCO_WAKE_BUDGET,
};

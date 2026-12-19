pub mod cache;
pub mod config;
pub mod direct;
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
pub use direct::{
    complete_controlled_vrts1_session, decode_accept, decode_derp_region, decode_go, decode_hello,
    device_id_hash, dial_vrts1_and_secure, encode_accept, encode_derp_region, encode_go,
    encode_hello, global_tofu_registry, is_vrts_go_packet, local_vrts_caps,
    negotiate_tailscale_kcp_options, ts_path_from_wire, ts_path_to_wire, TailscaleAuthMode,
    TailscaleDirectConnection, TailscaleDirectError, TofuPendingGuard, TofuPendingRegistry,
    TofuRequest, TofuRequestCallback, VrtsAccept, VrtsGo, VrtsHello, TAILSCALE_KCP_MTU,
    VRTS_ACCEPT_LEN, VRTS_CAP_HOT_SWAP, VRTS_CAP_MANUAL_TOFU, VRTS_CAP_VRF1, VRTS_CAP_VRI1,
    VRTS_CAP_VRV1, VRTS_DEFAULT_CAPS, VRTS_GO_LEN, VRTS_HELLO_MIN_LEN, VRTS_KIND_ACCEPT,
    VRTS_KIND_DISCOVER_REQ, VRTS_KIND_DISCOVER_RSP, VRTS_KIND_GO, VRTS_KIND_HELLO, VRTS_MAGIC,
    VRTS_VERSION,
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
    lookup_peer_by_ip, mask_tailnet_name, mask_tailscale_ip, DetectionTier, DiscoWakeResult,
    TailscalePeerInfo, TailscalePeerPath, TailscaleStatusCache, TailscaleStatusSnapshot,
    DISCO_WAKE_BUDGET,
};

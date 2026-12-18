pub mod config;
pub mod probe;

#[allow(unused_imports)]
pub use config::{
    decide_l0_overlay_action, decide_post_wake_l0_overlay, load_config, parse_config_json,
    save_config, should_prefer_derp_over_hbbr, L0OverlayDecision, VibeTailscaleConfig,
    VibeTailscalePolicy, DEFAULT_TAILSCALE_LISTEN_PORT, DERP_VS_HBBR_BONUS_MS,
    PEER_RELAY_AUTO_MAX_RTT_MS,
};
#[allow(unused_imports)]
pub use probe::{
    classify_peer_info, collect_local_tailscale_utun_ips, global_tailscale_cache, is_tailscale_ip,
    is_tailscale_ipv4, is_tailscale_ipv6, lookup_peer_by_ip, mask_tailnet_name, mask_tailscale_ip,
    DetectionTier, DiscoWakeResult, TailscalePeerInfo, TailscalePeerPath, TailscaleStatusCache,
    TailscaleStatusSnapshot, DISCO_WAKE_BUDGET,
};

use base::config::keys;
use hbb_common::{config::LocalConfig, log, ResultType};
use serde::{Deserialize, Serialize};

use super::probe::{DetectionTier, DiscoWakeResult, TailscalePeerPath};

pub const DEFAULT_TAILSCALE_LISTEN_PORT: u16 = 21120;
pub const PEER_RELAY_AUTO_MAX_RTT_MS: f64 = 100.0;
#[allow(dead_code)]
pub const DERP_VS_HBBR_BONUS_MS: f64 = 20.0;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VibeTailscalePolicy {
    Auto,
    StrictTailscale,
    DirectOnly,
    Off,
}

impl VibeTailscalePolicy {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::StrictTailscale => "strict_tailscale",
            Self::DirectOnly => "direct_only",
            Self::Off => "off",
        }
    }

    pub fn from_str_lossy(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "auto" => Self::Auto,
            "strict_tailscale" => Self::StrictTailscale,
            "direct_only" => Self::DirectOnly,
            "off" => Self::Off,
            _ => Self::Auto,
        }
    }
}

fn default_policy() -> String {
    VibeTailscalePolicy::Auto.as_str().to_owned()
}

fn default_listen_port() -> u16 {
    DEFAULT_TAILSCALE_LISTEN_PORT
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct VibeTailscaleConfig {
    #[serde(default = "default_policy")]
    pub policy: String,
    #[serde(default = "default_listen_port")]
    pub listen_port: u16,
    #[serde(default = "default_true")]
    pub allow_peer_relay: bool,
    #[serde(default = "default_true")]
    pub prefer_ipv6_fallback: bool,
    #[serde(default = "default_true")]
    pub enable_tailnet_discovery: bool,
}

impl Default for VibeTailscaleConfig {
    fn default() -> Self {
        Self {
            policy: default_policy(),
            listen_port: DEFAULT_TAILSCALE_LISTEN_PORT,
            allow_peer_relay: true,
            prefer_ipv6_fallback: true,
            enable_tailnet_discovery: true,
        }
    }
}

impl VibeTailscaleConfig {
    pub fn sanitized(mut self) -> Self {
        self.policy = VibeTailscalePolicy::from_str_lossy(&self.policy)
            .as_str()
            .to_owned();
        if self.listen_port < 1024 {
            self.listen_port = DEFAULT_TAILSCALE_LISTEN_PORT;
        }
        self
    }

    pub fn policy_enum(&self) -> VibeTailscalePolicy {
        VibeTailscalePolicy::from_str_lossy(&self.policy)
    }
}

pub fn parse_config_json(raw: &str) -> VibeTailscaleConfig {
    if raw.trim().is_empty() {
        return VibeTailscaleConfig::default();
    }
    match serde_json::from_str::<VibeTailscaleConfig>(raw) {
        Ok(cfg) => cfg.sanitized(),
        Err(err) => {
            log::warn!("tailscale config JSON invalid, using defaults: {err}");
            VibeTailscaleConfig::default()
        }
    }
}

pub fn load_config() -> VibeTailscaleConfig {
    let raw = LocalConfig::get_option(keys::OPTION_VIBE_TAILSCALE_CONFIG_JSON);
    parse_config_json(&raw)
}

#[allow(dead_code)]
pub fn save_config(cfg: &VibeTailscaleConfig) -> ResultType<()> {
    let clean = cfg.clone().sanitized();
    let json = serde_json::to_string(&clean)?;
    LocalConfig::set_option(keys::OPTION_VIBE_TAILSCALE_CONFIG_JSON.to_owned(), json);
    #[cfg(not(target_os = "ios"))]
    super::listener::notify_listener_state_changed();
    Ok(())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum L0OverlayDecision {
    Allow { stream_type: &'static str },
    WakeDiscoThenDecide,
    Deny,
}

fn is_fast_peer_relay_rtt(rtt_ms: Option<f64>) -> bool {
    rtt_ms.is_some_and(|r| r.is_finite() && r >= 0.0 && r < PEER_RELAY_AUTO_MAX_RTT_MS)
}

/// Arbitrates whether an L0 overlay (`100.64.0.0/10`) candidate may be dialed immediately,
/// requires a bounded `disco` wake-up probe first, or must be denied to prevent DERP from
/// hijacking native `L1-L5` paths.
pub fn decide_l0_overlay_action(
    config: &VibeTailscaleConfig,
    tier: DetectionTier,
    peer_path: TailscalePeerPath,
    online: bool,
    rtt_ms: Option<f64>,
) -> L0OverlayDecision {
    let policy = config.policy_enum();
    if policy == VibeTailscalePolicy::Off {
        return L0OverlayDecision::Deny;
    }

    match tier {
        DetectionTier::NotInstalled => L0OverlayDecision::Deny,
        DetectionTier::InterfaceOnly => match policy {
            VibeTailscalePolicy::StrictTailscale if peer_path != TailscalePeerPath::Offline => {
                L0OverlayDecision::Allow {
                    stream_type: "TS/DERP",
                }
            }
            _ => L0OverlayDecision::Deny,
        },
        DetectionTier::LocalApiStandalone
        | DetectionTier::LocalApiUnixSocket
        | DetectionTier::CliFallback => {
            if !online {
                return L0OverlayDecision::Deny;
            }
            match peer_path {
                TailscalePeerPath::Direct => L0OverlayDecision::Allow {
                    stream_type: "P2P/TS",
                },
                TailscalePeerPath::PeerRelay => match policy {
                    VibeTailscalePolicy::StrictTailscale => L0OverlayDecision::Allow {
                        stream_type: "P2P/TS-Relay",
                    },
                    VibeTailscalePolicy::Auto => {
                        if !config.allow_peer_relay {
                            L0OverlayDecision::Deny
                        } else if is_fast_peer_relay_rtt(rtt_ms) {
                            L0OverlayDecision::Allow {
                                stream_type: "P2P/TS-Relay",
                            }
                        } else if rtt_ms.is_none() {
                            L0OverlayDecision::WakeDiscoThenDecide
                        } else {
                            L0OverlayDecision::Deny
                        }
                    }
                    VibeTailscalePolicy::DirectOnly | VibeTailscalePolicy::Off => {
                        L0OverlayDecision::Deny
                    }
                },
                TailscalePeerPath::Derp => match policy {
                    VibeTailscalePolicy::StrictTailscale => L0OverlayDecision::Allow {
                        stream_type: "TS/DERP",
                    },
                    VibeTailscalePolicy::Auto | VibeTailscalePolicy::DirectOnly => {
                        L0OverlayDecision::WakeDiscoThenDecide
                    }
                    VibeTailscalePolicy::Off => L0OverlayDecision::Deny,
                },
                TailscalePeerPath::Offline | TailscalePeerPath::Unknown => L0OverlayDecision::Deny,
            }
        }
    }
}

/// Final L0 overlay verdict after bounded `disco` wake-up completes.
/// In `auto` and `direct_only`, a peer that remains on `Derp` MUST return `None` so native
/// `L1-L5` wins cleanly without DERP race hijacking.
pub fn decide_post_wake_l0_overlay(
    config: &VibeTailscaleConfig,
    wake: &DiscoWakeResult,
) -> Option<&'static str> {
    let policy = config.policy_enum();
    if policy == VibeTailscalePolicy::Off {
        return None;
    }

    match wake.path {
        TailscalePeerPath::Direct => Some("P2P/TS"),
        TailscalePeerPath::PeerRelay => match policy {
            VibeTailscalePolicy::StrictTailscale => Some("P2P/TS-Relay"),
            VibeTailscalePolicy::Auto
                if config.allow_peer_relay && is_fast_peer_relay_rtt(wake.rtt_ms) =>
            {
                Some("P2P/TS-Relay")
            }
            _ => None,
        },
        TailscalePeerPath::Derp => match policy {
            VibeTailscalePolicy::StrictTailscale => Some("TS/DERP"),
            _ => None,
        },
        TailscalePeerPath::Offline | TailscalePeerPath::Unknown => None,
    }
}

/// Decides whether Tailscale DERP should be preferred over VibeRemote's `hbbr` relay when all
/// direct paths are exhausted.
#[allow(dead_code)]
pub fn should_prefer_derp_over_hbbr(
    policy: VibeTailscalePolicy,
    derp_rtt_ms: f64,
    hbbr_rtt_ms: f64,
) -> bool {
    match policy {
        VibeTailscalePolicy::StrictTailscale => true,
        VibeTailscalePolicy::Auto => {
            derp_rtt_ms.is_finite()
                && hbbr_rtt_ms.is_finite()
                && derp_rtt_ms >= 0.0
                && hbbr_rtt_ms >= 0.0
                && derp_rtt_ms <= hbbr_rtt_ms + DERP_VS_HBBR_BONUS_MS
        }
        VibeTailscalePolicy::DirectOnly | VibeTailscalePolicy::Off => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cfg_with(policy: &str, allow_peer_relay: bool) -> VibeTailscaleConfig {
        VibeTailscaleConfig {
            policy: policy.to_owned(),
            listen_port: DEFAULT_TAILSCALE_LISTEN_PORT,
            allow_peer_relay,
            prefer_ipv6_fallback: true,
            enable_tailnet_discovery: true,
        }
    }

    #[test]
    fn config_parsing_and_sanitization() {
        assert_eq!(parse_config_json(""), VibeTailscaleConfig::default());
        assert_eq!(parse_config_json("   "), VibeTailscaleConfig::default());
        assert_eq!(parse_config_json("not-json"), VibeTailscaleConfig::default());

        let parsed = parse_config_json(r#"{"policy":"STRICT_TAILSCALE","listen_port":80}"#);
        assert_eq!(parsed.policy, "strict_tailscale");
        assert_eq!(parsed.policy_enum(), VibeTailscalePolicy::StrictTailscale);
        assert_eq!(parsed.listen_port, DEFAULT_TAILSCALE_LISTEN_PORT);
        assert!(parsed.allow_peer_relay);

        let unknown = parse_config_json(r#"{"policy":"weird_value","listen_port":21125}"#);
        assert_eq!(unknown.policy, "auto");
        assert_eq!(unknown.policy_enum(), VibeTailscalePolicy::Auto);
        assert_eq!(unknown.listen_port, 21125);

        let port_low_ok = parse_config_json(r#"{"listen_port":1024}"#);
        assert_eq!(port_low_ok.listen_port, 1024);
        let port_below = parse_config_json(r#"{"listen_port":1023}"#);
        assert_eq!(port_below.listen_port, DEFAULT_TAILSCALE_LISTEN_PORT);
    }

    #[test]
    fn policy_matrix_for_l0_overlay_action() {
        let auto = cfg_with("auto", true);
        let auto_no_pr = cfg_with("auto", false);
        let strict = cfg_with("strict_tailscale", true);
        let direct_only = cfg_with("direct_only", true);
        let off = cfg_with("off", true);

        // Off and NotInstalled always deny.
        assert_eq!(
            decide_l0_overlay_action(
                &off,
                DetectionTier::LocalApiStandalone,
                TailscalePeerPath::Direct,
                true,
                Some(5.0),
            ),
            L0OverlayDecision::Deny
        );
        assert_eq!(
            decide_l0_overlay_action(
                &strict,
                DetectionTier::NotInstalled,
                TailscalePeerPath::Direct,
                true,
                Some(5.0),
            ),
            L0OverlayDecision::Deny
        );

        // InterfaceOnly: Auto & DirectOnly MUST deny so DERP cannot hijack L0; Strict allows TS/DERP.
        assert_eq!(
            decide_l0_overlay_action(
                &auto,
                DetectionTier::InterfaceOnly,
                TailscalePeerPath::Unknown,
                false,
                None,
            ),
            L0OverlayDecision::Deny
        );
        assert_eq!(
            decide_l0_overlay_action(
                &direct_only,
                DetectionTier::InterfaceOnly,
                TailscalePeerPath::Unknown,
                false,
                None,
            ),
            L0OverlayDecision::Deny
        );
        assert_eq!(
            decide_l0_overlay_action(
                &strict,
                DetectionTier::InterfaceOnly,
                TailscalePeerPath::Unknown,
                false,
                None,
            ),
            L0OverlayDecision::Allow {
                stream_type: "TS/DERP"
            }
        );

        // Direct path on LocalAPI/CLI.
        for cfg in [&auto, &strict, &direct_only] {
            assert_eq!(
                decide_l0_overlay_action(
                    cfg,
                    DetectionTier::LocalApiStandalone,
                    TailscalePeerPath::Direct,
                    true,
                    None,
                ),
                L0OverlayDecision::Allow {
                    stream_type: "P2P/TS"
                }
            );
        }

        // PeerRelay path across policies and RTT thresholds.
        assert_eq!(
            decide_l0_overlay_action(
                &auto,
                DetectionTier::LocalApiStandalone,
                TailscalePeerPath::PeerRelay,
                true,
                Some(42.0),
            ),
            L0OverlayDecision::Allow {
                stream_type: "P2P/TS-Relay"
            }
        );
        assert_eq!(
            decide_l0_overlay_action(
                &auto,
                DetectionTier::LocalApiStandalone,
                TailscalePeerPath::PeerRelay,
                true,
                Some(100.0),
            ),
            L0OverlayDecision::Deny
        );
        assert_eq!(
            decide_l0_overlay_action(
                &auto,
                DetectionTier::LocalApiStandalone,
                TailscalePeerPath::PeerRelay,
                true,
                None,
            ),
            L0OverlayDecision::WakeDiscoThenDecide
        );
        assert_eq!(
            decide_l0_overlay_action(
                &auto_no_pr,
                DetectionTier::LocalApiStandalone,
                TailscalePeerPath::PeerRelay,
                true,
                Some(20.0),
            ),
            L0OverlayDecision::Deny
        );
        assert_eq!(
            decide_l0_overlay_action(
                &strict,
                DetectionTier::LocalApiUnixSocket,
                TailscalePeerPath::PeerRelay,
                true,
                Some(220.0),
            ),
            L0OverlayDecision::Allow {
                stream_type: "P2P/TS-Relay"
            }
        );
        assert_eq!(
            decide_l0_overlay_action(
                &direct_only,
                DetectionTier::CliFallback,
                TailscalePeerPath::PeerRelay,
                true,
                Some(15.0),
            ),
            L0OverlayDecision::Deny
        );

        // DERP cold hole: Auto/DirectOnly wake disco first; Strict allows TS/DERP immediately.
        assert_eq!(
            decide_l0_overlay_action(
                &auto,
                DetectionTier::LocalApiStandalone,
                TailscalePeerPath::Derp,
                true,
                None,
            ),
            L0OverlayDecision::WakeDiscoThenDecide
        );
        assert_eq!(
            decide_l0_overlay_action(
                &direct_only,
                DetectionTier::LocalApiStandalone,
                TailscalePeerPath::Derp,
                true,
                None,
            ),
            L0OverlayDecision::WakeDiscoThenDecide
        );
        assert_eq!(
            decide_l0_overlay_action(
                &strict,
                DetectionTier::LocalApiStandalone,
                TailscalePeerPath::Derp,
                true,
                None,
            ),
            L0OverlayDecision::Allow {
                stream_type: "TS/DERP"
            }
        );

        // Offline & Unknown always deny.
        assert_eq!(
            decide_l0_overlay_action(
                &strict,
                DetectionTier::LocalApiStandalone,
                TailscalePeerPath::Derp,
                false,
                None,
            ),
            L0OverlayDecision::Deny
        );
        assert_eq!(
            decide_l0_overlay_action(
                &strict,
                DetectionTier::LocalApiStandalone,
                TailscalePeerPath::Offline,
                false,
                None,
            ),
            L0OverlayDecision::Deny
        );
    }

    #[test]
    fn post_wake_decision_rejects_derp_under_auto_and_direct_only() {
        let auto = cfg_with("auto", true);
        let strict = cfg_with("strict_tailscale", true);
        let direct_only = cfg_with("direct_only", true);
        let off = cfg_with("off", true);

        let wake_derp = DiscoWakeResult {
            path: TailscalePeerPath::Derp,
            rtt_ms: Some(185.0),
            derp_region: Some("hkg".to_owned()),
            attempts: 2,
        };
        assert_eq!(decide_post_wake_l0_overlay(&auto, &wake_derp), None);
        assert_eq!(decide_post_wake_l0_overlay(&direct_only, &wake_derp), None);
        assert_eq!(decide_post_wake_l0_overlay(&off, &wake_derp), None);
        assert_eq!(
            decide_post_wake_l0_overlay(&strict, &wake_derp),
            Some("TS/DERP")
        );

        let wake_direct = DiscoWakeResult {
            path: TailscalePeerPath::Direct,
            rtt_ms: Some(18.0),
            derp_region: None,
            attempts: 1,
        };
        assert_eq!(
            decide_post_wake_l0_overlay(&auto, &wake_direct),
            Some("P2P/TS")
        );
        assert_eq!(
            decide_post_wake_l0_overlay(&direct_only, &wake_direct),
            Some("P2P/TS")
        );
        assert_eq!(decide_post_wake_l0_overlay(&off, &wake_direct), None);

        let wake_fast_pr = DiscoWakeResult {
            path: TailscalePeerPath::PeerRelay,
            rtt_ms: Some(65.0),
            derp_region: None,
            attempts: 1,
        };
        let wake_slow_pr = DiscoWakeResult {
            path: TailscalePeerPath::PeerRelay,
            rtt_ms: Some(140.0),
            derp_region: None,
            attempts: 1,
        };
        assert_eq!(
            decide_post_wake_l0_overlay(&auto, &wake_fast_pr),
            Some("P2P/TS-Relay")
        );
        assert_eq!(decide_post_wake_l0_overlay(&auto, &wake_slow_pr), None);
        assert_eq!(
            decide_post_wake_l0_overlay(&strict, &wake_slow_pr),
            Some("P2P/TS-Relay")
        );
        assert_eq!(
            decide_post_wake_l0_overlay(&direct_only, &wake_fast_pr),
            None
        );
    }

    #[test]
    fn derp_vs_hbbr_preference_rules() {
        assert!(should_prefer_derp_over_hbbr(
            VibeTailscalePolicy::StrictTailscale,
            250.0,
            20.0
        ));
        assert!(should_prefer_derp_over_hbbr(
            VibeTailscalePolicy::Auto,
            55.0,
            40.0
        ));
        assert!(should_prefer_derp_over_hbbr(
            VibeTailscalePolicy::Auto,
            60.0,
            40.0
        ));
        assert!(!should_prefer_derp_over_hbbr(
            VibeTailscalePolicy::Auto,
            60.1,
            40.0
        ));
        assert!(!should_prefer_derp_over_hbbr(
            VibeTailscalePolicy::Auto,
            f64::NAN,
            40.0
        ));
        assert!(!should_prefer_derp_over_hbbr(
            VibeTailscalePolicy::DirectOnly,
            10.0,
            200.0
        ));
        assert!(!should_prefer_derp_over_hbbr(
            VibeTailscalePolicy::Off,
            10.0,
            200.0
        ));
    }
}

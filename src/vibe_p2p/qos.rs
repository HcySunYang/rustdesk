use std::collections::VecDeque;

pub const QOS_WINDOW_SECS: usize = 5;
pub const QOS_DEGRADED_CONSECUTIVE_SECS: u32 = 15;
pub const QOS_RECOVER_CONSECUTIVE_SECS: u32 = 10;
pub const QOS_LOSS_WEIGHT: f32 = 18.0;
pub const QOS_HIGH_EFFECTIVE_LOSS_PCT: f32 = 3.0;
pub const QOS_FEC_SATURATED_RAW_LOSS_PCT: f32 = 8.0;
#[allow(dead_code)]
pub const QOS_HIGH_LOSS_PCT: f32 = QOS_FEC_SATURATED_RAW_LOSS_PCT;
pub const QOS_SWITCH_COOLDOWN_SECS: u32 = 60;
pub const QOS_LOW_BITRATE_KBPS: u32 = 1_500;
pub const QOS_HIGH_FRAME_DELAY_MS: u32 = 200;
/// Minimum relative RTT inflation over the session's self-calibrated baseline RTT
/// (`robust_rtt > max(baseline * 2, baseline + 150ms)`).
pub const QOS_RTT_INFLATION_DELTA_MS: u32 = 150;
/// Hard absolute RTT ceiling for sessions that begin already severely congested.
pub const QOS_EXTREME_RTT_MS: u32 = 450;
pub const QOS_ACTIVE_FPS_MIN: i32 = 3;

/// Computes the unified path cost score: `rtt_ms + 18.0 * effective_loss_pct.clamp(0.0, 100.0)`
/// (lower is better). Non-finite or negative loss values are sanitized to `0.0`.
pub fn compute_path_score(rtt_ms: u32, effective_loss_pct: f32) -> f32 {
    let loss = if effective_loss_pct.is_finite() {
        effective_loss_pct.clamp(0.0, 100.0)
    } else {
        0.0
    };
    rtt_ms as f32 + QOS_LOSS_WEIGHT * loss
}

#[derive(Debug, Clone, Copy, Default)]
pub struct QosSample {
    pub is_direct_udp_p2p: bool,
    pub rtt_ms: Option<u32>,
    pub packet_loss_pct: Option<f32>,
    pub raw_loss_pct: Option<f32>,
    pub fec_saturated: bool,
    pub speed_bps: u64,
    pub frame_delay_ms: Option<u32>,
    pub active_fps: i32,
    /// Optional monotonic wall-clock remaining path-switch cooldown in milliseconds
    /// (Single Source of Truth from `diag::path_switch_cooldown_remaining_ms`).
    /// When `Some`, supersedes the internal 1s-tick countdown to prevent phase drift
    /// across non-integer-second hot-swaps or reconnects.
    pub switch_cooldown_remaining_ms: Option<u64>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct QosEvaluation {
    pub degraded: bool,
    pub changed: bool,
    pub reason: Option<&'static str>,
    pub window_rtt_p95_ms: Option<u32>,
    pub window_loss_pct: Option<f32>,
    pub window_bitrate_kbps: Option<u32>,
    pub window_score: Option<f32>,
    pub switch_cooldown_remaining_secs: u32,
}

#[derive(Debug, Default)]
pub struct UdpQosMonitor {
    window: VecDeque<QosSample>,
    baseline_rtt_ms: Option<u32>,
    consecutive_degraded: u32,
    consecutive_healthy: u32,
    degraded: bool,
    last_reason: Option<&'static str>,
    switch_cooldown_remaining_secs: u32,
    retrigger_cooldown_remaining_secs: u32,
}

impl UdpQosMonitor {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn reset(&mut self) {
        self.reset_preserving_cooldown();
        self.switch_cooldown_remaining_secs = 0;
        self.retrigger_cooldown_remaining_secs = 0;
    }

    pub fn reset_preserving_cooldown(&mut self) {
        self.window.clear();
        self.baseline_rtt_ms = None;
        self.consecutive_degraded = 0;
        self.consecutive_healthy = 0;
        self.degraded = false;
        self.last_reason = None;
    }

    pub fn start_switch_cooldown(&mut self) {
        self.switch_cooldown_remaining_secs = QOS_SWITCH_COOLDOWN_SECS;
    }

    pub fn set_switch_cooldown_secs(&mut self, secs: u32) {
        self.switch_cooldown_remaining_secs = secs.min(QOS_SWITCH_COOLDOWN_SECS);
    }

    fn is_rtt_inflated(&self, robust_rtt_ms: u32) -> bool {
        if robust_rtt_ms > QOS_EXTREME_RTT_MS {
            return true;
        }
        let Some(base) = self.baseline_rtt_ms else {
            return false;
        };
        let relative_limit = base
            .saturating_mul(2)
            .max(base.saturating_add(QOS_RTT_INFLATION_DELTA_MS));
        robust_rtt_ms > relative_limit
    }

    pub fn push_sample(&mut self, sample: QosSample) -> QosEvaluation {
        if !sample.is_direct_udp_p2p {
            let was_degraded = self.degraded;
            self.reset();
            return QosEvaluation {
                degraded: false,
                changed: was_degraded,
                reason: None,
                window_rtt_p95_ms: None,
                window_loss_pct: None,
                window_bitrate_kbps: None,
                window_score: None,
                switch_cooldown_remaining_secs: 0,
            };
        }

        let switch_cooldown_active = if let Some(rem_ms) = sample.switch_cooldown_remaining_ms {
            let secs = if rem_ms == 0 {
                0
            } else {
                (rem_ms.saturating_add(999) / 1000).min(QOS_SWITCH_COOLDOWN_SECS as u64) as u32
            };
            self.switch_cooldown_remaining_secs = secs;
            rem_ms > 0
        } else {
            self.switch_cooldown_remaining_secs =
                self.switch_cooldown_remaining_secs.saturating_sub(1);
            self.switch_cooldown_remaining_secs > 0
        };
        self.retrigger_cooldown_remaining_secs =
            self.retrigger_cooldown_remaining_secs.saturating_sub(1);

        if let Some(rtt) = sample.rtt_ms.filter(|&r| r > 0) {
            self.baseline_rtt_ms = Some(match self.baseline_rtt_ms {
                Some(prev) => prev.min(rtt),
                None => rtt,
            });
        }

        if self.window.len() >= QOS_WINDOW_SECS {
            self.window.pop_front();
        }
        self.window.push_back(sample);

        let mut rtts: Vec<u32> = self
            .window
            .iter()
            .filter_map(|s| s.rtt_ms.filter(|&r| r > 0))
            .collect();
        rtts.sort_unstable();
        // Trim a single transient outlier when >= 4 samples exist so one jitter spike never pins
        // the 5-second window; report the true high-percentile trend.
        let window_rtt_p95_ms = if rtts.is_empty() {
            None
        } else if rtts.len() >= 4 {
            Some(rtts[rtts.len() - 2])
        } else {
            Some(rtts[rtts.len() - 1])
        };

        let mut loss_sum = 0.0f32;
        let mut loss_cnt = 0u32;
        let mut raw_loss_sum = 0.0f32;
        let mut raw_loss_cnt = 0u32;
        let mut fec_saturated_cnt = 0usize;
        for s in &self.window {
            if let Some(loss) = s.packet_loss_pct {
                if loss.is_finite() {
                    loss_sum += loss;
                    loss_cnt += 1;
                }
            }
            if let Some(raw_loss) = s.raw_loss_pct {
                if raw_loss.is_finite() {
                    raw_loss_sum += raw_loss;
                    raw_loss_cnt += 1;
                }
            }
            if s.fec_saturated {
                fec_saturated_cnt += 1;
            }
        }
        let window_loss_pct = if loss_cnt > 0 {
            Some(loss_sum / loss_cnt as f32)
        } else {
            None
        };
        let window_raw_loss_pct = if raw_loss_cnt > 0 {
            Some(raw_loss_sum / raw_loss_cnt as f32)
        } else {
            None
        };
        let fec_saturated_in_window = fec_saturated_cnt * 2 >= self.window.len();

        let window_score = window_rtt_p95_ms
            .map(|r| compute_path_score(r, window_loss_pct.unwrap_or(0.0)));

        let win_len = self.window.len() as u64;
        let bitrate_sum_kbps: u64 = self
            .window
            .iter()
            .map(|s| s.speed_bps.saturating_mul(8) / 1000)
            .sum();
        let avg_bitrate_kbps = (bitrate_sum_kbps / win_len).min(u32::MAX as u64) as u32;

        let max_frame_delay_ms = self
            .window
            .iter()
            .filter_map(|s| s.frame_delay_ms)
            .max()
            .unwrap_or(0);

        let fps_sum: i64 = self.window.iter().map(|s| s.active_fps.max(0) as i64).sum();
        let avg_fps = (fps_sum / self.window.len() as i64) as i32;

        let tick_reason = if self.window.len() >= QOS_WINDOW_SECS {
            if fec_saturated_in_window
                && window_raw_loss_pct.is_some_and(|l| l > QOS_FEC_SATURATED_RAW_LOSS_PCT)
            {
                Some("fec_saturated_loss")
            } else if window_loss_pct.is_some_and(|l| l > QOS_HIGH_EFFECTIVE_LOSS_PCT) {
                Some("high_loss")
            } else if avg_fps >= QOS_ACTIVE_FPS_MIN
                && avg_bitrate_kbps < QOS_LOW_BITRATE_KBPS
                && (max_frame_delay_ms > QOS_HIGH_FRAME_DELAY_MS
                    || window_rtt_p95_ms.is_some_and(|r| self.is_rtt_inflated(r)))
            {
                Some("low_bitrate_high_delay")
            } else {
                None
            }
        } else {
            None
        };

        let mut changed = false;
        if let Some(reason) = tick_reason {
            self.consecutive_degraded = self.consecutive_degraded.saturating_add(1);
            self.consecutive_healthy = 0;
            self.last_reason = Some(reason);
            if !self.degraded
                && self.consecutive_degraded >= QOS_DEGRADED_CONSECUTIVE_SECS
                && !switch_cooldown_active
                && self.retrigger_cooldown_remaining_secs == 0
            {
                self.degraded = true;
                self.retrigger_cooldown_remaining_secs = QOS_SWITCH_COOLDOWN_SECS;
                changed = true;
            }
        } else {
            self.consecutive_degraded = 0;
            if self.degraded {
                self.consecutive_healthy = self.consecutive_healthy.saturating_add(1);
                if self.consecutive_healthy >= QOS_RECOVER_CONSECUTIVE_SECS {
                    self.degraded = false;
                    self.consecutive_healthy = 0;
                    self.last_reason = None;
                    changed = true;
                }
            }
        }

        QosEvaluation {
            degraded: self.degraded,
            changed,
            reason: if self.degraded { self.last_reason } else { None },
            window_rtt_p95_ms,
            window_loss_pct,
            window_bitrate_kbps: Some(avg_bitrate_kbps),
            window_score,
            switch_cooldown_remaining_secs: self.switch_cooldown_remaining_secs,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn healthy_sample() -> QosSample {
        QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(75),
            packet_loss_pct: Some(0.5),
            speed_bps: 1_500_000, // 12 Mbps
            frame_delay_ms: Some(12),
            active_fps: 30,
            ..Default::default()
        }
    }

    #[test]
    fn compute_path_score_handles_normal_and_invalid_loss() {
        // Cross-border degraded P2P (220ms, 4% residual loss) = 292.0 vs Tokyo backup relay (85ms, 0%) = 85.0
        assert_eq!(compute_path_score(220, 4.0), 292.0);
        assert_eq!(compute_path_score(85, 0.0), 85.0);
        assert_eq!(compute_path_score(100, -5.0), 100.0);
        assert_eq!(compute_path_score(100, f32::NAN), 100.0);
        assert_eq!(compute_path_score(100, f32::INFINITY), 100.0);
        assert_eq!(compute_path_score(100, f32::NEG_INFINITY), 100.0);
        assert_eq!(compute_path_score(100, 150.0), 1900.0);
    }

    #[test]
    fn high_loss_triggers_after_15_consecutive_windowed_ticks_and_recovers_after_10() {
        let mut mon = UdpQosMonitor::new();
        let bad = QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(90),
            packet_loss_pct: Some(10.5),
            speed_bps: 1_000_000,
            frame_delay_ms: Some(25),
            active_fps: 20,
            ..Default::default()
        };

        // First 4 ticks fill the 5s window; ticks 5..=18 are 14 degraded ticks (not yet alerted).
        for _ in 0..(QOS_WINDOW_SECS as u32 - 1 + QOS_DEGRADED_CONSECUTIVE_SECS - 1) {
            let ev = mon.push_sample(bad);
            assert!(!ev.degraded);
            assert!(!ev.changed);
        }

        // 15th consecutive degraded tick triggers alert WITHOUT falsely arming real switch cooldown.
        let trigger = mon.push_sample(bad);
        assert!(trigger.degraded);
        assert!(trigger.changed);
        assert_eq!(trigger.reason, Some("high_loss"));
        assert_eq!(trigger.switch_cooldown_remaining_secs, 0);
        assert_eq!(trigger.window_score, Some(compute_path_score(90, 10.5)));

        // 16th stays degraded with changed=false.
        let steady_bad = mon.push_sample(bad);
        assert!(steady_bad.degraded);
        assert!(!steady_bad.changed);

        // Push healthy samples (0.5% loss):
        // ticks 1..3 keep 5s avg > 3.0% (8.5%, 6.5%, 4.5%), tick 4 drops to 2.5% <= 3.0% (1st healthy tick).
        let mut recovered = false;
        let mut healthy_evals_until_recover = 0;
        for _ in 0..20 {
            let ev = mon.push_sample(healthy_sample());
            healthy_evals_until_recover += 1;
            if ev.changed {
                assert!(!ev.degraded);
                assert_eq!(ev.reason, None);
                recovered = true;
                break;
            }
        }
        assert!(recovered);
        // 3 ticks to bring 5s window avg below 3.0% + 10 consecutive healthy ticks = 13 ticks.
        assert_eq!(healthy_evals_until_recover, 13);
    }

    #[test]
    fn graded_effective_loss_3_5_pct_triggers_while_2_0_pct_stays_healthy() {
        let mut mon = UdpQosMonitor::new();
        let mild_loss = QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(120),
            packet_loss_pct: Some(2.0),
            speed_bps: 1_500_000,
            frame_delay_ms: Some(15),
            active_fps: 30,
            ..Default::default()
        };
        for _ in 0..30 {
            let ev = mon.push_sample(mild_loss);
            assert!(!ev.degraded);
            assert!(!ev.changed);
        }

        let cross_border_loss = QosSample {
            packet_loss_pct: Some(3.5),
            ..mild_loss
        };
        let mut triggered = false;
        for _ in 0..25 {
            let ev = mon.push_sample(cross_border_loss);
            if ev.changed && ev.degraded {
                assert_eq!(ev.reason, Some("high_loss"));
                triggered = true;
                break;
            }
        }
        assert!(triggered, "sustained 3.5% effective loss must trigger high_loss");
    }

    #[test]
    fn fec_saturated_with_high_raw_loss_triggers_even_when_effective_loss_is_low() {
        let mut mon = UdpQosMonitor::new();
        let saturated = QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(140),
            packet_loss_pct: Some(2.0), // below 3.0% residual threshold
            raw_loss_pct: Some(9.5),    // above 8.0% raw threshold
            fec_saturated: true,        // 8:3 FEC saturated
            speed_bps: 1_500_000,
            frame_delay_ms: Some(20),
            active_fps: 30,
            ..Default::default()
        };
        let mut triggered = false;
        for _ in 0..(QOS_WINDOW_SECS as u32 + QOS_DEGRADED_CONSECUTIVE_SECS) {
            let ev = mon.push_sample(saturated);
            if ev.changed && ev.degraded {
                assert_eq!(ev.reason, Some("fec_saturated_loss"));
                triggered = true;
                break;
            }
        }
        assert!(triggered, "8:3 FEC saturation with >8% raw loss must trigger");
    }

    #[test]
    fn first_degradation_keeps_switch_cooldown_zero_while_hysteresis_and_real_switch_cooldown_both_hold_60s() {
        let mut mon = UdpQosMonitor::new();
        let bad = QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(100),
            packet_loss_pct: Some(4.5),
            speed_bps: 1_000_000,
            frame_delay_ms: Some(20),
            active_fps: 25,
            ..Default::default()
        };

        // 1. Fresh session (no prior path switch): first degradation triggers with switch_cooldown == 0
        // so auto-relay protection is never self-locked on the initial alert!
        let mut ticks_since_trigger = 0u32;
        let mut initial_triggered = false;
        for _ in 0..30 {
            let ev = mon.push_sample(bad);
            if ev.changed && ev.degraded {
                assert_eq!(ev.switch_cooldown_remaining_secs, 0);
                initial_triggered = true;
                break;
            }
        }
        assert!(initial_triggered);

        // 2. Recover with healthy samples (0.5% loss -> recovers after 10 healthy ticks).
        let mut recovered = false;
        for _ in 0..20 {
            let ev = mon.push_sample(healthy_sample());
            ticks_since_trigger += 1;
            if ev.changed && !ev.degraded {
                recovered = true;
                assert_eq!(ev.switch_cooldown_remaining_secs, 0);
                break;
            }
        }
        assert!(recovered);

        // 3. Re-degrade immediately: internal 60s retrigger hysteresis suppresses a second alert
        // without reporting a fake path-switch cooldown, then allows retrigger once 60s elapses.
        let mut retriggered_at = None;
        while ticks_since_trigger < QOS_SWITCH_COOLDOWN_SECS + 10 {
            let ev = mon.push_sample(bad);
            ticks_since_trigger += 1;
            assert_eq!(ev.switch_cooldown_remaining_secs, 0);
            if ticks_since_trigger < QOS_SWITCH_COOLDOWN_SECS {
                assert!(
                    !ev.degraded,
                    "retrigger hysteresis must suppress ping-pong at tick {ticks_since_trigger}"
                );
                assert!(!ev.changed);
            } else if ev.changed && ev.degraded {
                retriggered_at = Some(ticks_since_trigger);
                assert_eq!(ev.reason, Some("high_loss"));
                break;
            }
        }
        assert_eq!(retriggered_at, Some(QOS_SWITCH_COOLDOWN_SECS));

        // 4. Real path switch (`start_switch_cooldown`): reports switch_cooldown > 0 and blocks
        // degradation for the full 60s post-switch cooldown window.
        mon.reset();
        mon.start_switch_cooldown();
        let mut triggered_after_switch_at = None;
        for tick in 1..=(QOS_SWITCH_COOLDOWN_SECS + 5) {
            let ev = mon.push_sample(bad);
            if tick < QOS_SWITCH_COOLDOWN_SECS {
                assert!(!ev.degraded, "real switch cooldown must block at tick {tick}");
                assert!(!ev.changed);
                assert_eq!(
                    ev.switch_cooldown_remaining_secs,
                    QOS_SWITCH_COOLDOWN_SECS - tick
                );
            } else if ev.changed && ev.degraded {
                triggered_after_switch_at = Some(tick);
                assert_eq!(ev.switch_cooldown_remaining_secs, 0);
                break;
            }
        }
        assert_eq!(triggered_after_switch_at, Some(QOS_SWITCH_COOLDOWN_SECS));
    }

    #[test]
    fn static_code_reading_does_not_false_positive() {
        let mut mon = UdpQosMonitor::new();
        // Low bitrate + high delay, but static screen (active_fps = 1 < 3).
        let static_screen = QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(320),
            packet_loss_pct: None,
            speed_bps: 20_000, // 160 kbps
            frame_delay_ms: Some(250),
            active_fps: 1,
            ..Default::default()
        };
        for _ in 0..40 {
            let ev = mon.push_sample(static_screen);
            assert!(!ev.degraded);
            assert!(!ev.changed);
        }
    }

    #[test]
    fn healthy_cross_border_224ms_typing_never_false_positives() {
        let mut mon = UdpQosMonitor::new();
        // Real-world CN <-> US cross-border P2P baseline (~224 ms) with occasional 260-280 ms
        // jitter while typing in an IDE (12 fps, low-entropy 350 kbps, 0% loss, 5 ms decode).
        for tick in 0..60 {
            let rtt = match tick % 5 {
                0 => 224,
                1 => 228,
                2 => 262,
                3 => 235,
                _ => 275,
            };
            let ev = mon.push_sample(QosSample {
                is_direct_udp_p2p: true,
                rtt_ms: Some(rtt),
                packet_loss_pct: Some(0.0),
                speed_bps: 43_750, // 350 kbps
                frame_delay_ms: Some(5),
                active_fps: 12,
                ..Default::default()
            });
            assert!(
                !ev.degraded,
                "healthy 224ms cross-border typing must not false-positive at tick {tick}"
            );
            assert!(!ev.changed);
        }
    }

    #[test]
    fn cross_border_baseline_inflation_with_low_bitrate_triggers_alert() {
        let mut mon = UdpQosMonitor::new();
        // Establish 220 ms healthy cross-border baseline first.
        for _ in 0..5 {
            let ev = mon.push_sample(QosSample {
                is_direct_udp_p2p: true,
                rtt_ms: Some(220),
                packet_loss_pct: Some(0.0),
                speed_bps: 2_000_000,
                frame_delay_ms: Some(6),
                active_fps: 30,
                ..Default::default()
            });
            assert!(!ev.degraded);
        }

        // Cross-border UDP throttling: RTT inflates to 500 ms (> max(440, 370) & > 450 ms)
        // while active video bitrate collapses to 600 kbps.
        let throttled = QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(500),
            packet_loss_pct: Some(1.5),
            speed_bps: 75_000, // 600 kbps < 1500 kbps
            frame_delay_ms: Some(10),
            active_fps: 12,
            ..Default::default()
        };
        let mut triggered = false;
        for _ in 0..25 {
            let ev = mon.push_sample(throttled);
            if ev.changed && ev.degraded {
                assert_eq!(ev.reason, Some("low_bitrate_high_delay"));
                assert_eq!(ev.window_rtt_p95_ms, Some(500));
                assert_eq!(ev.window_bitrate_kbps, Some(600));
                triggered = true;
                break;
            }
        }
        assert!(triggered, "real cross-border RTT inflation + throttling must trigger");
    }

    #[test]
    fn domestic_low_baseline_relative_inflation_triggers_when_active() {
        let mut mon = UdpQosMonitor::new();
        // Calibrate 35 ms domestic baseline -> relative limit = max(70, 185) = 185 ms.
        for _ in 0..5 {
            assert!(!mon
                .push_sample(QosSample {
                    is_direct_udp_p2p: true,
                    rtt_ms: Some(35),
                    packet_loss_pct: Some(0.0),
                    speed_bps: 2_000_000,
                    frame_delay_ms: Some(5),
                    active_fps: 30,
                    ..Default::default()
                })
                .degraded);
        }

        // Throttled domestic UDP: RTT spikes to 230 ms (> 185 ms) and bitrate drops to 800 kbps.
        let throttled = QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(230),
            packet_loss_pct: None,
            speed_bps: 100_000, // 800 kbps < 1500 kbps
            frame_delay_ms: Some(20),
            active_fps: 15,
            ..Default::default()
        };
        let mut triggered = false;
        for _ in 0..25 {
            let ev = mon.push_sample(throttled);
            if ev.changed && ev.degraded {
                assert_eq!(ev.reason, Some("low_bitrate_high_delay"));
                assert_eq!(ev.window_rtt_p95_ms, Some(230));
                assert_eq!(ev.window_bitrate_kbps, Some(800));
                triggered = true;
                break;
            }
        }
        assert!(triggered);
    }

    #[test]
    fn non_direct_transport_resets_and_clears_degraded() {
        let mut mon = UdpQosMonitor::new();
        let bad = QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(300),
            packet_loss_pct: Some(15.0),
            speed_bps: 50_000,
            frame_delay_ms: Some(250),
            active_fps: 20,
            ..Default::default()
        };
        for _ in 0..(QOS_WINDOW_SECS as u32 + QOS_DEGRADED_CONSECUTIVE_SECS) {
            mon.push_sample(bad);
        }
        let cleared = mon.push_sample(QosSample {
            is_direct_udp_p2p: false,
            ..Default::default()
        });
        assert!(!cleared.degraded);
        assert!(cleared.changed);
        assert_eq!(cleared.reason, None);

        // Subsequent non-direct tick reports changed=false.
        let steady_relay = mon.push_sample(QosSample {
            is_direct_udp_p2p: false,
            ..Default::default()
        });
        assert!(!steady_relay.degraded);
        assert!(!steady_relay.changed);
    }

    #[test]
    fn robust_window_rtt_trims_single_jitter_outlier() {
        let mut mon = UdpQosMonitor::new();
        for rtt in [50u32, 60, 70, 80, 260] {
            mon.push_sample(QosSample {
                is_direct_udp_p2p: true,
                rtt_ms: Some(rtt),
                packet_loss_pct: None,
                speed_bps: 2_000_000,
                frame_delay_ms: Some(10),
                active_fps: 30,
                ..Default::default()
            });
        }
        let ev = mon.push_sample(QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(55),
            packet_loss_pct: None,
            speed_bps: 2_000_000,
            frame_delay_ms: Some(10),
            active_fps: 30,
            ..Default::default()
        });
        // Window is [60, 70, 80, 260, 55] -> sorted [55, 60, 70, 80, 260]; trimmed 2nd-highest = 80.
        assert_eq!(ev.window_rtt_p95_ms, Some(80));
    }

    #[test]
    fn wall_clock_switch_cooldown_ms_is_single_source_of_truth() {
        let mut mon = UdpQosMonitor::new();
        let make_bad = |rem_ms: u64| QosSample {
            is_direct_udp_p2p: true,
            rtt_ms: Some(165),
            packet_loss_pct: Some(4.2),
            speed_bps: 1_200_000,
            frame_delay_ms: Some(18),
            active_fps: 24,
            switch_cooldown_remaining_ms: Some(rem_ms),
            ..Default::default()
        };

        // Even after >= 15 consecutive degraded ticks (e.g. tick 60 after a non-integer-second
        // Stage 2 hot-swap where 500ms of monotonic wall-clock cooldown still remain), `Some(500)`
        // MUST suppress degradation and report 1s remaining.
        for _ in 0..(QOS_WINDOW_SECS as u32 + QOS_DEGRADED_CONSECUTIVE_SECS + 5) {
            let ev = mon.push_sample(make_bad(500));
            assert!(!ev.degraded);
            assert!(!ev.changed);
            assert_eq!(ev.switch_cooldown_remaining_secs, 1);
        }

        // Sub-millisecond residual (`Some(1)`) still blocks.
        let still_blocked = mon.push_sample(make_bad(1));
        assert!(!still_blocked.degraded);
        assert!(!still_blocked.changed);
        assert_eq!(still_blocked.switch_cooldown_remaining_secs, 1);

        // Once the monotonic wall-clock cooldown reaches 0, the very next degraded tick fires
        // immediately with `switch_cooldown_remaining_secs == 0` so edge-triggered auto-relay
        // sees `qos_switch_cooldown_ms == 0`.
        let trigger = mon.push_sample(make_bad(0));
        assert!(trigger.degraded);
        assert!(trigger.changed);
        assert_eq!(trigger.reason, Some("high_loss"));
        assert_eq!(trigger.switch_cooldown_remaining_secs, 0);
    }
}

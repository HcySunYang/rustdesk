use super::*;
use scrap::codec::{Quality, BR_BALANCED, BR_BEST, BR_SPEED};
use std::{
    collections::{HashSet, VecDeque},
    time::{Duration, Instant},
};

/*
FPS adjust:
a. new user connected => set to INIT_FPS
b. TestDelay reply => update the user's fps from the excess delay, the reply's delay
   above the baseline this connection has shown so far:
     startup: two consecutive replies with excess < 50 ms permit doubling toward
       the viewer's cap; a higher excess or a brake ends this acceleration;
     excess < DELAY_THRESHOLD_150MS: a good reply; grows the fps, and after a
       reduction returns to the level held before it after two good replies;
     excess >= DELAY_THRESHOLD_150MS: a bad reply; nothing happens until three in a
       row confirm congestion, including after each reduction. FPS drops by a
       fifth at most; a second of excess cannot wait and halves it immediately.
       A recent fast restore also permits halving at 600 ms of excess.
   While the bitrate can still be reduced (ABR) it is reduced first and the fps keeps
   a floor: bitrate-targeted encoders do not send fewer bytes at fewer frames.
c. probe outstanding for more than two seconds => halve the fps for every further
   second, down to MIN_AUTO_FPS and never above the target it found; the late
   reply does not reduce again. Automatic reductions respect this floor unless
   the viewer requested a lower FPS cap.
d. second timeout / TestDelay reply => real fps is the minimum over all users;
   every user starts at INIT_FPS, adapts from its own target and is capped by its
   own limit, never by that minimum or by another user's limit

ratio adjust:
a. user set image quality => update to the maximum ratio of the latest quality
b. 3 seconds timeout => update ratio according to network delay
    When network delay < DELAY_THRESHOLD_150MS, increase ratio, max 150kbps;
    When a user calls for a reduction (two bad replies in a row, or a probe still
    out at the second tick past two seconds), decrease ratio by the step that user's
    own delay and confirmation call for, the most conservative step over all users;
    one slow reply or one short stall does not, and one user's spike is never paired
    with another user's confirmation.
c. confirmed congestion => decrease ratio at once, when the 3 seconds cooldown allows

delay:
    TestDelay shares the video stream, so it measures the queue in front of it rather
    than the path RTT. The baseline starts at the first reply and follows lower
    delays immediately. Old minima expire after 20 fresh replies; a higher window
    minimum is learned gradually only when the recent floor is no longer rising.
    Outstanding-probe checks and their late replies do not age this window.
*/

// Constants
pub const FPS: u32 = 30;
pub const MIN_FPS: u32 = 1;
pub const MAX_FPS: u32 = 120;
pub const INIT_FPS: u32 = 30;
const INIT_FPS_LOW_QUALITY: u32 = 15;
pub const MIN_MAX_BITRATE_KBPS: u32 = 1_000;
pub const MAX_MAX_BITRATE_KBPS: u32 = 100_000;
const MIN_AUTO_FPS: u32 = 5;

// KCP send-queue congestion thresholds for VibeP2p (`sndwnd = 1024`, `nc = 1`).
const KCP_WAITSND_SEVERE_SEGS: u32 = 768;
const KCP_PACER_SEVERE_PACKETS: u32 = 512;
const KCP_WAITSND_ELEVATED_SEGS: u32 = 256;
const KCP_WAITSND_MIN_LOSS_SEGS: u32 = 64;
const KCP_QUEUE_EXCESS_WARN_MS: u32 = 300;
const KCP_QUEUE_EXCESS_SEVERE_MS: u32 = 500;
const KCP_RESIDUAL_LOSS_WARN_PCT: f32 = 8.0;
const KCP_RESIDUAL_LOSS_SEVERE_PCT: f32 = 12.0;
const KCP_UNINITIALIZED_RTT_FALLBACK_MS: u32 = 150;
const KCP_SEVERE_RATIO_COOLDOWN_SECS: u64 = 2;

#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct KcpCongestionSignal {
    pub waitsnd_segs: u32,
    pub oldest_unacked_ms: u32,
    pub pacer_queue_len: u32,
    pub tx_residual_loss_pct: Option<f32>,
}

// Bitrate ratio constants for different quality levels
const BR_MAX: f32 = 40.0; // 2000 * 2 / 100
const BR_MIN: f32 = 0.2;
const BR_MIN_HIGH_RESOLUTION: f32 = 0.1; // For high resolution, BR_MIN is still too high, so we set a lower limit
const MAX_BR_MULTIPLE: f32 = 1.0;

const HISTORY_DELAY_LEN: usize = 2;
const ADJUST_RATIO_INTERVAL: usize = 3; // Adjust quality ratio every 3 seconds
const CONGESTION_ADJUST_RATIO_INTERVAL: usize = 1; // Fast 1s cooldown for confirmed bitrate cuts
const DYNAMIC_SCREEN_THRESHOLD: usize = 2; // Allow increase quality ratio if encode more than 2 times in one second
const DELAY_THRESHOLD_150MS: u32 = 150; // 150ms is the threshold for good network condition
const RESTORE_GUARD_SAMPLES: u8 = 5; // A restored level that congests this soon is lowered
const SUSTAINED_LOW_BITRATE_ENTER_KBPS: u32 = 2_500;
const SUSTAINED_LOW_BITRATE_EXIT_KBPS: u32 = 3_000;
const SUSTAINED_LOW_BITRATE_HOLD_SECS: u64 = 5;
const EARLY_SESSION_WINDOW_SECS: u64 = 3;
const EARLY_CONGESTION_EXCESS_MS: u32 = 250;

const PROMOTION_120FPS_BASE_CAP: u32 = 60;
const PROMOTION_120FPS_ENTER_BITRATE_KBPS: u32 = 20_000;
const PROMOTION_120FPS_EXIT_BITRATE_KBPS: u32 = 17_000;
const PROMOTION_120FPS_ENTER_SRTT_MS: u32 = 25;
const PROMOTION_120FPS_EXIT_SRTT_MS: u32 = 30;

/// Enabled by default (`!= "N"`). Setting `vibe-decouple-capture-send = "N"` restores
/// the legacy serial `try_wait_next` blocking wait for all connections.
#[inline]
pub fn vibe_decouple_capture_send_enabled() -> bool {
    Config::get_option(base::config::keys::OPTION_VIBE_DECOUPLE_CAPTURE_SEND) != "N"
}

/// Enabled by default (`!= "N"`). Setting `vibe-promotion-120fps = "N"` hard-caps the host
/// at `<= 60 fps` and keeps synchronous `CompleteFrames`.
#[inline]
pub fn vibe_promotion_120fps_enabled() -> bool {
    Config::get_option(base::config::keys::OPTION_VIBE_PROMOTION_120FPS) != "N"
}

#[derive(Default, Debug, Clone)]
struct UserDelay {
    stall_ticks: u8, // timer ticks the outstanding probe has been out beyond two seconds
    delay_history: VecDeque<u32>,
    fps: Option<u32>,
    rtt_calculator: RttCalculator,
    quick_increase_fps_count: usize,
    increase_fps_count: usize,
    consecutive_bad_samples: usize,
    fps_bad_samples: u8, // fresh bad replies since the last FPS reduction
    good_samples: usize, // since the last reduction, capped at 3
    replies_after_bitrate_reduction: Option<u8>,
    fps_before_congestion: Option<u32>, // level to return to once replies are good again
    samples_since_restore: Option<u8>,  // set by a restore, cleared once it proved stable
    stall_reference_fps: Option<u32>,   // fps when the outstanding probe passed two seconds
    startup_good_samples: u8,           // u8::MAX permanently ends startup acceleration
    kcp_congestion_ticks: u8,           // consecutive 1s ticks with KCP send backlog / residual loss
}

impl UserDelay {
    fn add_delay(&mut self, delay: u32) {
        if self.delay_history.len() >= HISTORY_DELAY_LEN {
            self.delay_history.pop_front();
        }
        self.delay_history.push_back(delay);
    }

    fn limit_fps_change(
        &mut self,
        current_fps: u32,
        fps: u32,
        delay: u32,
        bitrate_first: bool,
        braked: bool,
    ) -> u32 {
        // A spike stays in the average for several samples; confirm congestion with fresh samples.
        let delay = delay.saturating_sub(self.rtt_calculator.get_rtt().unwrap_or_default());
        if let Some(samples) = self.samples_since_restore.as_mut() {
            *samples = samples.saturating_add(1);
        }
        if delay < DELAY_THRESHOLD_150MS {
            self.consecutive_bad_samples = 0;
            self.fps_bad_samples = 0;
            self.replies_after_bitrate_reduction = None;
            self.good_samples = (self.good_samples + 1).min(3);
            return self.recover(current_fps, fps);
        }
        self.consecutive_bad_samples = (self.consecutive_bad_samples + 1).min(3);
        self.fps_bad_samples = (self.fps_bad_samples + 1).min(3);
        if let Some(replies) = self.replies_after_bitrate_reduction.as_mut() {
            *replies = (*replies + 1).min(2);
        }
        let failed_restore = delay >= 600
            && self
                .samples_since_restore
                .is_some_and(|samples| samples <= RESTORE_GUARD_SAMPLES);
        // A level that congests right after being restored is not the level to return to.
        if self
            .samples_since_restore
            .is_some_and(|samples| samples <= RESTORE_GUARD_SAMPLES)
            && (failed_restore || self.consecutive_bad_samples >= 3)
        {
            self.fps_before_congestion = Some(current_fps - current_fps / 4);
            self.samples_since_restore = None;
        }
        // The timeout brake already reduced for the probe this reply answers.
        if fps >= current_fps || braked {
            return current_fps;
        }
        // An extra second of delay cannot wait for another confirmation.
        if !failed_restore
            && delay < 1000
            && (self.fps_bad_samples < 3
                || (bitrate_first && self.replies_after_bitrate_reduction.unwrap_or_default() < 2))
        {
            return current_fps;
        }
        // A fast restore probes capacity. Roll it back promptly if the queue grows
        // again, rather than waiting through another ordinary confirmation window.
        let divisor = if delay >= 1000 || failed_restore {
            2
        } else {
            5
        };
        self.on_reduction(current_fps);
        fps.max(current_fps.saturating_sub((current_fps / divisor).max(1)))
    }

    // Fresh low-delay replies permit recovery even while the average contains a spike:
    // a little at first, then back to the level held before congestion.
    fn recover(&mut self, current_fps: u32, fps: u32) -> u32 {
        let gradual = current_fps + (current_fps / 10).max(1);
        let level = self
            .fps_before_congestion
            .filter(|level| *level > current_fps);
        match (self.good_samples, level) {
            (2 | 3, Some(level)) => {
                self.fps_before_congestion = None;
                self.samples_since_restore = Some(0);
                fps.max(level)
            }
            (3, None) => {
                self.fps_before_congestion = None;
                fps.max(current_fps + (current_fps / 5).max(2))
            }
            _ => gradual,
        }
    }

    fn accelerate_startup(
        &mut self,
        current_fps: u32,
        fps: u32,
        cap: u32,
        delay: u32,
        braked: bool,
    ) -> u32 {
        if self.startup_good_samples == u8::MAX {
            return fps;
        }
        let excess = delay.saturating_sub(self.rtt_calculator.get_rtt().unwrap_or_default());
        // A low-load sample does not establish capacity: require two clean replies
        // per step and abandon startup probing on the first sign of queue growth.
        if braked || excess >= 50 || current_fps >= cap {
            self.startup_good_samples = u8::MAX;
            return fps;
        }
        self.startup_good_samples += 1;
        if self.startup_good_samples < 2 {
            return fps;
        }
        self.startup_good_samples = 0;
        let accelerated = fps.max(current_fps.saturating_mul(2)).min(cap);
        if accelerated >= cap {
            self.startup_good_samples = u8::MAX;
        }
        accelerated
    }

    // The first reduction of an episode remembers the level to return to.
    fn on_reduction(&mut self, current_fps: u32) {
        self.startup_good_samples = u8::MAX;
        self.good_samples = 0;
        self.fps_bad_samples = 0;
        if self.fps_before_congestion.is_none() {
            self.fps_before_congestion = Some(current_fps);
        }
    }

    // Bitrate is cut on confirmation only: two bad replies in a row, or a probe still
    // outstanding at the second tick past two seconds.  One slow reply or one short
    // stall is jitter, and a static screen would never earn the cut back.
    fn needs_bitrate_reduction(&self) -> bool {
        self.consecutive_bad_samples >= 2 || self.stall_ticks >= 2
    }

    // The bitrate step this viewer's own evidence calls for, None when it calls for
    // none.  Severity and confirmation come from the same viewer; the controller
    // never pairs one viewer's spike with another viewer's confirmation.
    fn ratio_reduction(&self) -> Option<f32> {
        if !self.needs_bitrate_reduction() {
            return None;
        }
        let excess = self.avg_delay();
        let confirmed = self.consecutive_bad_samples >= 3;
        Some(if excess < 200 {
            0.95
        } else if excess < 300 {
            0.9
        } else if excess < 500 {
            if confirmed {
                0.7
            } else {
                0.85
            }
        } else if confirmed {
            0.5
        } else {
            0.8
        })
    }

    // Average delay above the baseline: what the queue adds on top of the path itself.
    fn avg_delay(&self) -> u32 {
        if self.delay_history.is_empty() {
            return DELAY_THRESHOLD_150MS;
        }
        let avg_delay = self.delay_history.iter().sum::<u32>() / self.delay_history.len() as u32;
        avg_delay.saturating_sub(self.rtt_calculator.get_rtt().unwrap_or_default())
    }
}

// User session data structure
#[derive(Default, Debug, Clone)]
struct UserData {
    auto_adjust_fps: Option<u32>, // reserve for compatibility
    custom_fps: Option<u32>,
    max_bitrate_kbps: Option<u32>,
    quality: Option<(i64, Quality)>, // (time, quality)
    capture_scale_mode: Option<(i64, u32)>, // (time, mode: 0=Auto, 1=Logical1x, 2=NativeRetina)
    delay: UserDelay,
    record: bool,
    is_relay: bool,
    vrv1_target_bitrate_kbps: Option<u32>,
    vrv1_active: bool,
    vrv1_srtt_ms: Option<u32>,
    video_ack_required: bool,
    vrv1_120fps_eligible: bool,
    joined_at: Option<Instant>, // set by on_connection_open; the start-up guard's clock
}

impl UserData {
    // The frame rate this viewer asked for, from its custom or auto-adjust limit.
    fn fps_cap(&self) -> u32 {
        let mut fps = self.custom_fps.unwrap_or(FPS);
        if let Some(auto_adjust_fps) = self.auto_adjust_fps {
            if fps == 0 || auto_adjust_fps < fps {
                fps = auto_adjust_fps;
            }
        }
        fps.clamp(MIN_FPS, MAX_FPS)
    }

    fn refresh_120fps_eligibility(&mut self) -> bool {
        let was_eligible = self.vrv1_120fps_eligible;
        let target_kbps = self.vrv1_target_bitrate_kbps.unwrap_or(0);
        let congested = self.delay.needs_bitrate_reduction();

        if !was_eligible {
            let enter = !self.is_relay
                && self.vrv1_active
                && target_kbps >= PROMOTION_120FPS_ENTER_BITRATE_KBPS
                && self
                    .vrv1_srtt_ms
                    .is_some_and(|ms| ms < PROMOTION_120FPS_ENTER_SRTT_MS)
                && self
                    .max_bitrate_kbps
                    .map_or(true, |c| c >= PROMOTION_120FPS_ENTER_BITRATE_KBPS)
                && !congested;
            self.vrv1_120fps_eligible = enter;
            if enter && self.fps_cap() > PROMOTION_120FPS_BASE_CAP {
                self.delay.startup_good_samples = 0;
            }
        } else {
            let exit = self.is_relay
                || !self.vrv1_active
                || target_kbps < PROMOTION_120FPS_EXIT_BITRATE_KBPS
                || self
                    .vrv1_srtt_ms
                    .map_or(true, |ms| ms >= PROMOTION_120FPS_EXIT_SRTT_MS)
                || self
                    .max_bitrate_kbps
                    .is_some_and(|c| c < PROMOTION_120FPS_ENTER_BITRATE_KBPS)
                || congested;
            if exit {
                self.vrv1_120fps_eligible = false;
                if let Some(fps) = self.delay.fps.as_mut() {
                    *fps = (*fps).min(PROMOTION_120FPS_BASE_CAP);
                }
            }
        }

        self.vrv1_120fps_eligible != was_eligible
    }
}

#[derive(Default, Debug, Clone)]
struct DisplayData {
    send_counter: usize, // Number of times encode during period
    support_changing_quality: bool,
    supports_120fps: bool,
}

// Main QoS controller structure
pub struct VideoQoS {
    fps: u32,
    ratio: f32,
    users: HashMap<i32, UserData>,
    displays: HashMap<String, DisplayData>,
    bitrate_store: u32,
    adjust_ratio_instant: Instant,
    abr_config: bool,
    first_reply_adjusts_ratio: bool, // false on Linux, where it can create vaapi twice
    low_bitrate_since: Option<Instant>,
    high_bitrate_since: Option<Instant>,
    sustained_low_bitrate: bool,
    #[cfg(test)]
    test_now: Option<Instant>,
}

impl Default for VideoQoS {
    fn default() -> Self {
        VideoQoS {
            fps: FPS,
            ratio: BR_BALANCED,
            users: Default::default(),
            displays: Default::default(),
            bitrate_store: 0,
            adjust_ratio_instant: Instant::now(),
            abr_config: true,
            first_reply_adjusts_ratio: !cfg!(target_os = "linux"),
            low_bitrate_since: None,
            high_bitrate_since: None,
            sustained_low_bitrate: false,
            #[cfg(test)]
            test_now: None,
        }
    }
}

// Clock; tests drive a virtual clock so timing is deterministic.
impl VideoQoS {
    fn now(&self) -> Instant {
        #[cfg(test)]
        if let Some(now) = self.test_now {
            return now;
        }
        Instant::now()
    }

    fn since(&self, instant: Instant) -> Duration {
        self.now().saturating_duration_since(instant)
    }

    #[cfg(test)]
    fn advance_ms(&mut self, ms: u64) {
        self.test_now = Some(self.now() + Duration::from_millis(ms));
    }
}

// Basic functionality
impl VideoQoS {
    // Calculate seconds per frame based on current FPS
    pub fn spf(&self) -> Duration {
        Duration::from_secs_f32(1. / (self.fps() as f32))
    }

    // Get current FPS within valid range
    pub fn fps(&self) -> u32 {
        let fps = self.fps;
        if fps >= MIN_FPS && fps <= MAX_FPS {
            fps
        } else {
            FPS
        }
    }

    // Store bitrate for later use
    pub fn store_bitrate(&mut self, bitrate: u32) {
        self.bitrate_store = bitrate;
    }

    // Get stored bitrate
    pub fn bitrate(&self) -> u32 {
        self.bitrate_store
    }

    // Get current bitrate ratio with bounds checking
    pub fn ratio(&mut self) -> f32 {
        if self.ratio < BR_MIN_HIGH_RESOLUTION || self.ratio > BR_MAX {
            self.ratio = BR_BALANCED;
        }
        self.ratio
    }

    // Check if any user is in recording mode
    pub fn record(&self) -> bool {
        self.users.iter().any(|u| u.1.record)
    }

    pub fn set_support_changing_quality(&mut self, video_service_name: &str, support: bool) {
        if let Some(display) = self.displays.get_mut(video_service_name) {
            display.support_changing_quality = support;
        }
    }

    pub fn set_display_supports_120fps(&mut self, video_service_name: &str, supports: bool) {
        if let Some(display) = self.displays.get_mut(video_service_name) {
            display.supports_120fps = supports;
        }
        if self.all_displays_support_120fps() {
            for user in self.users.values_mut() {
                if user.vrv1_120fps_eligible
                    && user.fps_cap() > PROMOTION_120FPS_BASE_CAP
                    && !user.delay.needs_bitrate_reduction()
                    && user.delay.fps.unwrap_or(0) <= PROMOTION_120FPS_BASE_CAP
                {
                    user.delay.startup_good_samples = 0;
                }
            }
        }
        self.adjust_fps();
    }

    // Check if variable bitrate encoding is supported and enabled
    pub fn in_vbr_state(&self) -> bool {
        self.abr_config && self.displays.iter().all(|e| e.1.support_changing_quality)
    }
}

// User session management
impl VideoQoS {
    // Initialize new user session
    pub fn on_connection_open(&mut self, id: i32) {
        let user = UserData {
            joined_at: Some(self.now()),
            ..Default::default()
        };
        self.users.insert(id, user);
        self.abr_config = Config::get_option("enable-abr") != "N";
    }

    // Clean up user session
    pub fn on_connection_close(&mut self, id: i32) {
        self.users.remove(&id);
        if self.users.is_empty() {
            *self = Default::default();
            return;
        }
        // The stream follows the remaining viewers at once; a departed viewer's
        // start-up guard left with its entry.
        self.adjust_fps();
    }

    pub fn user_custom_fps(&mut self, id: i32, fps: u32) {
        if fps < MIN_FPS || fps > MAX_FPS {
            return;
        }
        if let Some(user) = self.users.get_mut(&id) {
            user.custom_fps = Some(fps);
            if fps > PROMOTION_120FPS_BASE_CAP
                && user.vrv1_120fps_eligible
                && !user.delay.needs_bitrate_reduction()
                && user.delay.fps.unwrap_or(0) <= PROMOTION_120FPS_BASE_CAP
            {
                user.delay.startup_good_samples = 0;
            }
        }
    }

    pub fn user_max_bitrate_kbps(&mut self, id: i32, kbps: Option<u32>) {
        let mut changed = false;
        if let Some(user) = self.users.get_mut(&id) {
            user.max_bitrate_kbps =
                kbps.map(|v| v.clamp(MIN_MAX_BITRATE_KBPS, MAX_MAX_BITRATE_KBPS));
            changed = user.refresh_120fps_eligibility();
        }
        if changed {
            self.adjust_fps();
        }
    }

    pub fn user_video_ack_required(&mut self, id: i32, required: bool) {
        if let Some(user) = self.users.get_mut(&id) {
            user.video_ack_required = required;
        }
    }

    pub fn user_vrv1_link_state(
        &mut self,
        id: i32,
        active: bool,
        srtt_ms: Option<u32>,
        target_bitrate_kbps: Option<u32>,
    ) {
        let mut eligibility_changed = false;
        if let Some(user) = self.users.get_mut(&id) {
            user.vrv1_active = active;
            if active {
                user.vrv1_srtt_ms = srtt_ms;
                if let Some(kbps) = target_bitrate_kbps.filter(|&k| k > 0) {
                    user.vrv1_target_bitrate_kbps = Some(kbps);
                }
            } else {
                user.vrv1_srtt_ms = None;
                user.vrv1_target_bitrate_kbps = None;
            }
            eligibility_changed = user.refresh_120fps_eligibility();
        }
        if eligibility_changed {
            self.adjust_fps();
        }
    }

    pub fn retain_blocking_wait_conn_ids(&self, conn_ids: &mut HashSet<i32>) {
        if !vibe_decouple_capture_send_enabled() {
            return;
        }
        conn_ids.retain(|id| {
            !self
                .users
                .get(id)
                .is_some_and(|u| u.vrv1_active && !u.video_ack_required)
        });
    }

    pub fn max_bitrate_kbps(&self) -> Option<u32> {
        self.users.values().filter_map(|u| u.max_bitrate_kbps).min()
    }

    pub fn user_auto_adjust_fps(&mut self, id: i32, fps: u32) {
        if fps < MIN_FPS || fps > MAX_FPS {
            return;
        }
        if let Some(user) = self.users.get_mut(&id) {
            user.auto_adjust_fps = Some(fps);
        }
    }

    fn convert_image_quality(q: i32) -> Quality {
        if q == ImageQuality::Balanced.value() {
            Quality::Balanced
        } else if q == ImageQuality::Low.value() {
            Quality::Low
        } else if q == ImageQuality::Best.value() {
            Quality::Best
        } else {
            let b = ((q >> 8 & 0xFFF) * 2) as f32 / 100.0;
            Quality::Custom(b.clamp(BR_MIN, BR_MAX))
        }
    }

    pub fn user_image_quality(&mut self, id: i32, image_quality: i32) {
        let now = hbb_common::get_time();
        let next_ts = self
            .users
            .values()
            .filter_map(|u| u.quality.map(|(ts, _)| ts))
            .max()
            .map_or(now, |max_ts| now.max(max_ts.saturating_add(1)));
        let quality = Some((next_ts, Self::convert_image_quality(image_quality)));
        if let Some(user) = self.users.get_mut(&id) {
            user.quality = quality;
            // update ratio directly
            self.ratio = self.latest_quality().ratio();
        }
    }

    pub fn user_capture_scale_mode(&mut self, id: i32, mode: u32) {
        if mode > 2 {
            return;
        }
        let now = hbb_common::get_time();
        let next_ts = self
            .users
            .values()
            .filter_map(|u| u.capture_scale_mode.map(|(ts, _)| ts))
            .max()
            .map_or(now, |max_ts| now.max(max_ts.saturating_add(1)));
        if let Some(user) = self.users.get_mut(&id) {
            user.capture_scale_mode = Some((next_ts, mode));
        }
    }

    pub fn latest_capture_scale_mode(&self) -> u32 {
        self.users
            .values()
            .filter_map(|u| u.capture_scale_mode)
            .max_by_key(|(ts, _)| *ts)
            .map_or(0, |(_, mode)| mode)
    }

    pub fn user_set_relay(&mut self, id: i32, is_relay: bool) {
        let mut changed = false;
        if let Some(user) = self.users.get_mut(&id) {
            user.is_relay = is_relay;
            changed = user.refresh_120fps_eligibility();
        }
        if changed {
            self.adjust_fps();
        }
    }

    pub fn has_relay_user(&self) -> bool {
        self.users.values().any(|u| u.is_relay)
    }

    #[cfg(target_os = "macos")]
    pub fn macos_retina_capture_state(&self) -> (scrap::quartz::RetinaCapturePolicy, bool, bool) {
        if self.users.is_empty() {
            return (scrap::quartz::RetinaCapturePolicy::Auto, false, false);
        }
        let policy = scrap::quartz::RetinaCapturePolicy::from_proto(self.latest_capture_scale_mode())
            .unwrap_or(scrap::quartz::RetinaCapturePolicy::Auto);
        let prefer_1x_over_4k = self.latest_quality().ratio() < BR_BEST;
        let prefer_1x_constrained = self.has_relay_user() || self.sustained_low_bitrate;
        (policy, prefer_1x_over_4k, prefer_1x_constrained)
    }

    #[cfg(target_os = "macos")]
    pub fn preview_macos_retina_capture_state(
        &self,
        image_quality: Option<i32>,
        capture_scale_mode: Option<u32>,
        is_relay: bool,
    ) -> (scrap::quartz::RetinaCapturePolicy, bool, bool) {
        let policy = capture_scale_mode
            .and_then(scrap::quartz::RetinaCapturePolicy::from_proto)
            .unwrap_or_else(|| {
                scrap::quartz::RetinaCapturePolicy::from_proto(self.latest_capture_scale_mode())
                    .unwrap_or(scrap::quartz::RetinaCapturePolicy::Auto)
            });
        let quality = image_quality
            .filter(|&q| q > 0)
            .map(Self::convert_image_quality)
            .unwrap_or_else(|| self.latest_quality());
        let prefer_1x_over_4k = quality.ratio() < BR_BEST;
        let prefer_1x_constrained = is_relay || self.has_relay_user() || self.sustained_low_bitrate;
        (policy, prefer_1x_over_4k, prefer_1x_constrained)
    }

    pub fn user_record(&mut self, id: i32, v: bool) {
        if let Some(user) = self.users.get_mut(&id) {
            user.record = v;
        }
    }

    pub fn user_network_delay(&mut self, id: i32, delay: u32) {
        let target_ratio = self.latest_quality().ratio();
        let init_fps = self.init_fps();
        // Fewer frames only save bytes with encoders that size frames for a fixed rate;
        // bitrate-targeted encoders keep the bitrate, so the bitrate has to come down first.
        let bitrate_first = self.can_reduce_bitrate();

        // For bad network, small fps means quick reaction and high quality
        let (min_fps, normal_fps) = if target_ratio >= BR_BEST {
            (8, 16)
        } else if target_ratio >= BR_BALANCED {
            (10, 20)
        } else {
            (12, 24)
        };

        // Calculate minimum acceptable delay-fps product
        let dividend_ms = DELAY_THRESHOLD_150MS * min_fps;

        let now = self.now();
        let all_displays_120 = self.all_displays_support_120fps();
        let mut adjust_ratio = false;
        let mut reduce_bitrate = false;
        if let Some(user) = self.users.get_mut(&id) {
            let delay = delay.max(10);
            // The reply closes the outstanding probe, braked or not.
            user.delay.stall_ticks = 0;
            let braked = user.delay.stall_reference_fps.take().is_some();
            let old_avg_delay = user.delay.avg_delay();
            if !braked {
                user.delay.rtt_calculator.update(delay);
            }
            user.delay.add_delay(delay);
            let mut avg_delay = user.delay.avg_delay();
            avg_delay = avg_delay.max(10);
            let base = user.delay.rtt_calculator.get_rtt().unwrap_or_default();
            let excess = delay.saturating_sub(base);
            // Each viewer adapts from its own target, starts at init_fps and is capped
            // by its own limit.  The stream follows the slowest viewer in adjust_fps;
            // neither that minimum nor another viewer's limit feeds back into it.
            let user_cap = Self::effective_user_fps_cap_with(user, all_displays_120);
            let current_fps = user.delay.fps.unwrap_or(init_fps.min(user_cap));
            let mut fps = current_fps;

            // Adaptive FPS adjustment based on network delay:
            if avg_delay < 50 {
                user.delay.quick_increase_fps_count += 1;
                let mut step = if fps < normal_fps { 1 } else { 0 };
                if user.delay.quick_increase_fps_count >= 3 {
                    // After 3 consecutive good samples, increase more aggressively
                    user.delay.quick_increase_fps_count = 0;
                    step = 5;
                }
                fps = min_fps.max(fps + step);
            } else if avg_delay < 100 {
                let step = if avg_delay < old_avg_delay {
                    if fps < normal_fps {
                        1
                    } else {
                        0
                    }
                } else {
                    0
                };
                fps = min_fps.max(fps + step);
            } else if avg_delay < DELAY_THRESHOLD_150MS {
                fps = min_fps.max(fps);
            } else {
                let devide_fps = ((fps as f32) / (avg_delay as f32 / DELAY_THRESHOLD_150MS as f32))
                    .ceil() as u32;
                if avg_delay < 200 {
                    fps = min_fps.max(devide_fps);
                } else if avg_delay < 300 {
                    fps = min_fps.min(devide_fps);
                } else if avg_delay < 600 {
                    fps = dividend_ms / avg_delay;
                } else {
                    fps = (dividend_ms / avg_delay).min(devide_fps);
                }
            }

            if avg_delay < DELAY_THRESHOLD_150MS {
                user.delay.increase_fps_count += 1;
            } else {
                user.delay.increase_fps_count = 0;
            }
            if user.delay.increase_fps_count >= 3 {
                // After 3 stable samples, try increasing FPS
                user.delay.increase_fps_count = 0;
                fps += 1;
            }

            // Reset quick increase counter if network condition worsens
            if avg_delay > 50 {
                user.delay.quick_increase_fps_count = 0;
            }

            if bitrate_first {
                // While the bitrate can still come down, the frame rate keeps its floor.
                fps = fps.max(min_fps);
            }
            fps = fps.max(MIN_AUTO_FPS.min(user_cap));
            fps = user
                .delay
                .limit_fps_change(current_fps, fps, delay, bitrate_first, braked);
            fps = user
                .delay
                .accelerate_startup(current_fps, fps, user_cap, delay, braked);

            // On constrained relays or during the initial 3s cold-start window, sharp queue growth
            // (>= 250ms excess) confirms bitrate reduction immediately so convergence finishes in < 2s.
            let in_early_window = user.joined_at.is_some_and(|joined| {
                now.saturating_duration_since(joined)
                    <= Duration::from_secs(EARLY_SESSION_WINDOW_SECS)
            });
            if bitrate_first
                && !braked
                && excess >= EARLY_CONGESTION_EXCESS_MS
                && (user.is_relay || in_early_window)
                && user.delay.consecutive_bad_samples < 2
            {
                user.delay.consecutive_bad_samples = 2;
            }
            reduce_bitrate = bitrate_first
                && user.delay.needs_bitrate_reduction()
                && user.delay.replies_after_bitrate_reduction.is_none();
            user.refresh_120fps_eligibility();
            let final_cap = Self::effective_user_fps_cap_with(user, all_displays_120);
            fps = fps.clamp(MIN_FPS, final_cap);
            // first network delay message
            adjust_ratio = user.delay.fps.is_none();
            user.delay.fps = Some(fps);
            log::trace!(
                "qos_trace t={} id={id} delay={delay} base={base} excess={excess} avg={avg_delay} bad={} good={} braked={braked} fps={fps} ratio={:.3} reduce_bitrate={reduce_bitrate}",
                hbb_common::get_time(),
                user.delay.consecutive_bad_samples,
                user.delay.good_samples,
                self.ratio,
            );
        }
        self.adjust_fps();
        // A viewer's first reply is one more trigger of the periodic adjustment and
        // keeps its cooldown: a viewer joining right after a cut must not spend the
        // other viewers' evidence a second time.
        if adjust_ratio
            && self.first_reply_adjusts_ratio
            && self.since(self.adjust_ratio_instant).as_secs() >= ADJUST_RATIO_INTERVAL as u64
        {
            self.adjust_ratio(false);
        }
        if reduce_bitrate
            && self.since(self.adjust_ratio_instant).as_secs()
                >= CONGESTION_ADJUST_RATIO_INTERVAL as u64
        {
            self.adjust_ratio(false);
        }
    }

    pub fn user_delay_response_elapsed(&mut self, id: i32, elapsed: u128) {
        let init_fps = self.init_fps();
        let all_displays_120 = self.all_displays_support_120fps();
        let Some(user) = self.users.get_mut(&id) else {
            return;
        };
        if elapsed <= 2000 {
            return;
        }
        user.delay.stall_ticks = user.delay.stall_ticks.saturating_add(1);
        user.delay.add_delay(elapsed as u32);
        user.refresh_120fps_eligibility();
        let user_cap = Self::effective_user_fps_cap_with(user, all_displays_120);
        // Halve for every second the probe stays out beyond the first: two seconds
        // halve, three quarter, and so on down to the floor.
        let reference = match user.delay.stall_reference_fps {
            Some(reference) => reference,
            None => {
                let reference = user.delay.fps.unwrap_or(init_fps.min(user_cap));
                user.delay.stall_reference_fps = Some(reference);
                user.delay.on_reduction(reference);
                reference
            }
        };
        let divisor = 1u32 << ((elapsed / 1000) as u32).saturating_sub(1).min(5);
        // The floor is a floor, not a lift: a target already below it stays.
        let current = user.delay.fps.unwrap_or(reference);
        let fps = (reference / divisor)
            .clamp(MIN_AUTO_FPS.min(user_cap), user_cap)
            .min(current);
        user.delay.fps = Some(fps);
        log::trace!(
            "qos_trace t={} id={id} timeout={elapsed} fps={fps}",
            hbb_common::get_time()
        );
        self.adjust_fps();
    }

    /// Consumes real KCP send-queue backlog (`waitsnd` + pacer queue + oldest unacked sojourn)
    /// and sender-observed post-FEC residual loss on `VibeP2p` (`nc=1`) streams.
    /// Does NOT touch `rtt_calculator` so synthetic queue pressure never corrupts path RTT.
    pub fn user_kcp_congestion(&mut self, id: i32, signal: KcpCongestionSignal) {
        let init_fps = self.init_fps();
        let all_displays_120 = self.all_displays_support_120fps();
        let bitrate_first = self.can_reduce_bitrate();
        let mut should_reduce_bitrate = false;
        let mut severe = false;
        let mut adjusted_fps = false;

        if let Some(user) = self.users.get_mut(&id) {
            let base_rtt = user
                .delay
                .rtt_calculator
                .get_rtt()
                .unwrap_or(KCP_UNINITIALIZED_RTT_FALLBACK_MS);
            let queue_excess_ms = if signal.waitsnd_segs >= 32 {
                signal.oldest_unacked_ms.saturating_sub(base_rtt)
            } else {
                0
            };
            let residual_loss = signal
                .tx_residual_loss_pct
                .filter(|v| v.is_finite())
                .unwrap_or(0.0);

            let severe_backlog = ((signal.waitsnd_segs >= KCP_WAITSND_SEVERE_SEGS
                || signal.pacer_queue_len >= KCP_PACER_SEVERE_PACKETS)
                && queue_excess_ms >= KCP_QUEUE_EXCESS_WARN_MS)
                || (signal.waitsnd_segs >= KCP_WAITSND_ELEVATED_SEGS
                    && queue_excess_ms >= KCP_QUEUE_EXCESS_SEVERE_MS);
            let moderate_backlog = signal.pacer_queue_len >= KCP_PACER_SEVERE_PACKETS
                || (signal.waitsnd_segs >= KCP_WAITSND_ELEVATED_SEGS
                    && queue_excess_ms >= KCP_QUEUE_EXCESS_WARN_MS)
                || (signal.waitsnd_segs >= KCP_WAITSND_MIN_LOSS_SEGS
                    && residual_loss >= KCP_RESIDUAL_LOSS_WARN_PCT);

            if !severe_backlog && !moderate_backlog {
                user.delay.kcp_congestion_ticks = 0;
                return;
            }

            user.delay.kcp_congestion_ticks = user.delay.kcp_congestion_ticks.saturating_add(1);
            severe = severe_backlog;
            let confirmed = severe || user.delay.kcp_congestion_ticks >= 2;
            if !confirmed {
                return;
            }

            let synthetic_excess_ms = if severe {
                600
            } else if residual_loss >= KCP_RESIDUAL_LOSS_SEVERE_PCT || queue_excess_ms >= 300 {
                350
            } else {
                220
            };
            let synthetic_delay = base_rtt.saturating_add(synthetic_excess_ms);
            user.delay.add_delay(synthetic_delay);
            user.delay.consecutive_bad_samples = user
                .delay
                .consecutive_bad_samples
                .max(if severe { 3 } else { 2 });
            user.delay.good_samples = 0;
            user.delay.startup_good_samples = u8::MAX;

            should_reduce_bitrate = bitrate_first;
            if user.refresh_120fps_eligibility() {
                adjusted_fps = true;
            }
            if !bitrate_first || severe {
                let user_cap = Self::effective_user_fps_cap_with(user, all_displays_120);
                let current_fps = user.delay.fps.unwrap_or(init_fps.min(user_cap));
                let divisor = if severe { 3 } else { 5 };
                let step = (current_fps / divisor).max(1);
                let floor = MIN_AUTO_FPS.min(user_cap);
                let next_fps = current_fps.saturating_sub(step).max(floor);
                if next_fps < current_fps {
                    user.delay.on_reduction(current_fps);
                    user.delay.fps = Some(next_fps);
                    adjusted_fps = true;
                }
            }
            log::trace!(
                "qos_trace t={} id={id} kcp_congestion waitsnd={} pacer={} oldest_ms={} excess_ms={} loss={:.2}% severe={} fps={:?}",
                hbb_common::get_time(),
                signal.waitsnd_segs,
                signal.pacer_queue_len,
                signal.oldest_unacked_ms,
                queue_excess_ms,
                residual_loss,
                severe,
                user.delay.fps,
            );
        }

        if adjusted_fps {
            self.adjust_fps();
        }
        let cooldown = if severe {
            KCP_SEVERE_RATIO_COOLDOWN_SECS
        } else {
            ADJUST_RATIO_INTERVAL as u64
        };
        if should_reduce_bitrate && self.since(self.adjust_ratio_instant).as_secs() >= cooldown {
            self.adjust_ratio(false);
        }
    }

    /// Consumes a 50–100 ms `VRV1` GCC target bitrate update (`target_kbps`) and translates it
    /// smoothly into an encoder quality ratio adjustment within the viewer's quality and
    /// `max_bitrate_kbps` bounds, bypassing the legacy 1s `TestDelay` + 3s cooldown lag.
    /// Leaves non-VRV1 / Relay `TestDelay` paths 100% untouched.
    pub fn user_vrv1_target_bitrate_kbps(&mut self, id: i32, target_kbps: u32) {
        if target_kbps == 0 {
            return;
        }
        let eligibility_changed = {
            let Some(user) = self.users.get_mut(&id) else {
                return;
            };
            user.vrv1_target_bitrate_kbps = Some(target_kbps);
            user.refresh_120fps_eligibility()
        };
        if eligibility_changed {
            self.adjust_fps();
        }
        let effective_target = self
            .active_vrv1_target_bitrate_kbps()
            .unwrap_or(target_kbps);
        self.apply_vrv1_target_bitrate(Some(id), effective_target);
    }

    fn active_vrv1_target_bitrate_kbps(&self) -> Option<u32> {
        self.users
            .values()
            .filter_map(|u| u.vrv1_target_bitrate_kbps)
            .min()
    }

    fn vrv1_max_ratio(&self) -> f32 {
        match self.latest_quality() {
            // Under VRV1 (native sender pacer + 50-100ms GCC), release the legacy KCP-era
            // Balanced (~5.4 Mbps) brake so Balanced smoothly scales up to
            // `min(gcc_target, max_bitrate_kbps)` (e.g. full 12 Mbps default slider) for crisp
            // window-switch / scene-cut frames. Non-VRV1 / Relay paths remain untouched.
            Quality::Balanced => BR_BEST * MAX_BR_MULTIPLE,
            other => other.ratio() * MAX_BR_MULTIPLE,
        }
    }

    fn apply_vrv1_target_bitrate(&mut self, trigger_id: Option<i32>, target_kbps: u32) {
        if !self.in_vbr_state() {
            return;
        }
        let clamped_target = self
            .max_bitrate_kbps()
            .map_or(target_kbps, |cap| target_kbps.min(cap))
            .clamp(MIN_MAX_BITRATE_KBPS, MAX_MAX_BITRATE_KBPS);
        let min_ratio = self.min_ratio();
        let max_ratio = self.vrv1_max_ratio();
        let current_ratio = self.ratio.clamp(min_ratio, max_ratio);

        let other_congested = self
            .users
            .iter()
            .any(|(&uid, u)| Some(uid) != trigger_id && u.delay.needs_bitrate_reduction());

        let next_ratio = if self.bitrate_store > 0 {
            let desired = current_ratio * (clamped_target as f32 / self.bitrate_store as f32);
            if desired < current_ratio {
                // Fast downward convergence to drain shallow router queues promptly.
                (current_ratio * 0.35 + desired * 0.65).clamp(min_ratio, max_ratio)
            } else if other_congested {
                current_ratio
            } else {
                // Smooth bounded upward recovery.
                desired.min(current_ratio * 1.25).clamp(min_ratio, max_ratio)
            }
        } else {
            current_ratio
        };

        self.ratio = next_ratio;
        self.adjust_ratio_instant = self.now();
        log::trace!(
            "qos_trace t={} id={:?} vrv1_gcc target_kbps={target_kbps} clamped={clamped_target} br_store={} ratio={:.3}->{:.3}",
            hbb_common::get_time(),
            trigger_id,
            self.bitrate_store,
            current_ratio,
            self.ratio,
        );
    }

    /// Resets degraded transport history for `id` after a Stage 2 P2P hot-swap commit so
    /// stale relay RTT/FPS/ratio penalties never throttle the freshly upgraded P2P path.
    pub fn reset_user_on_hot_swap(&mut self, id: i32) {
        let Some(user) = self.users.get_mut(&id) else {
            return;
        };
        user.is_relay = false;
        user.vrv1_target_bitrate_kbps = None;
        user.vrv1_active = false;
        user.vrv1_srtt_ms = None;
        user.vrv1_120fps_eligible = false;
        user.delay = UserDelay::default();
        // Session is already running; skip the cold-connect 1s startup guard so the new P2P
        // stream ramps smoothly from `init_fps` to full cap within 2 clean replies.
        user.joined_at = None;
        let any_other_congested = self
            .users
            .iter()
            .any(|(&uid, u)| uid != id && u.delay.needs_bitrate_reduction());
        if !any_other_congested {
            self.low_bitrate_since = None;
            self.high_bitrate_since = None;
            self.sustained_low_bitrate = false;
            self.ratio = self.latest_quality().ratio();
            self.reset_send_counters();
            self.adjust_ratio_instant = self.now();
        }
        self.adjust_fps();
    }
}

// Common adjust functions
impl VideoQoS {
    fn update_sustained_low_bitrate(&mut self) {
        if self.users.is_empty() {
            self.low_bitrate_since = None;
            self.high_bitrate_since = None;
            self.sustained_low_bitrate = false;
            return;
        }
        let br = self.bitrate_store;
        if br == 0 {
            return;
        }
        let now = self.now();
        let target_ratio = self.latest_quality().ratio();
        let max_bitrate_cap = self.max_bitrate_kbps();
        if !self.sustained_low_bitrate {
            let bitrate_constrained = self.ratio < target_ratio * 0.9
                || max_bitrate_cap.is_some_and(|cap| cap < SUSTAINED_LOW_BITRATE_ENTER_KBPS);
            if br < SUSTAINED_LOW_BITRATE_ENTER_KBPS && bitrate_constrained {
                let since = *self.low_bitrate_since.get_or_insert(now);
                if now.saturating_duration_since(since)
                    >= Duration::from_secs(SUSTAINED_LOW_BITRATE_HOLD_SECS)
                {
                    self.sustained_low_bitrate = true;
                    self.high_bitrate_since = None;
                }
            } else {
                self.low_bitrate_since = None;
            }
        } else {
            let abr_recovered = self.ratio >= target_ratio * 0.95
                && !self
                    .users
                    .values()
                    .any(|u| u.delay.needs_bitrate_reduction())
                && max_bitrate_cap.map_or(true, |cap| cap >= SUSTAINED_LOW_BITRATE_EXIT_KBPS);
            if br >= SUSTAINED_LOW_BITRATE_EXIT_KBPS || abr_recovered {
                let since = *self.high_bitrate_since.get_or_insert(now);
                if now.saturating_duration_since(since)
                    >= Duration::from_secs(SUSTAINED_LOW_BITRATE_HOLD_SECS)
                {
                    self.sustained_low_bitrate = false;
                    self.low_bitrate_since = None;
                    self.high_bitrate_since = None;
                }
            } else {
                self.high_bitrate_since = None;
            }
        }
    }

    pub fn new_display(&mut self, video_service_name: String) {
        self.displays
            .insert(video_service_name, DisplayData::default());
    }

    pub fn remove_display(&mut self, video_service_name: &str) {
        self.displays.remove(video_service_name);
    }

    pub fn update_display_data(&mut self, video_service_name: &str, send_counter: usize) {
        if let Some(display) = self.displays.get_mut(video_service_name) {
            display.send_counter += send_counter;
        }
        self.update_sustained_low_bitrate();
        self.adjust_fps();
        let abr_enabled = self.in_vbr_state();
        if abr_enabled {
            if let Some(vrv1_target) = self.active_vrv1_target_bitrate_kbps() {
                if !self
                    .users
                    .values()
                    .any(|u| u.delay.needs_bitrate_reduction())
                {
                    let max_ratio = self.vrv1_max_ratio();
                    let clamped_target = self
                        .max_bitrate_kbps()
                        .map_or(vrv1_target, |cap| vrv1_target.min(cap))
                        .clamp(MIN_MAX_BITRATE_KBPS, MAX_MAX_BITRATE_KBPS);
                    // Continue converging ratio toward GCC's latest target even when GCC is
                    // steady and stops emitting delta updates, so encoder ratio never stays
                    // stranded below GCC's recovered target bitrate.
                    if self.bitrate_store > 0
                        && self.bitrate_store + (self.bitrate_store / 20).max(100) < clamped_target
                        && self.ratio < max_ratio * 0.99
                    {
                        self.apply_vrv1_target_bitrate(None, vrv1_target);
                    }
                }
            }
            if self.since(self.adjust_ratio_instant).as_secs() >= ADJUST_RATIO_INTERVAL as u64 {
                let dynamic_screen = self
                    .displays
                    .iter()
                    .any(|d| d.1.send_counter >= ADJUST_RATIO_INTERVAL * DYNAMIC_SCREEN_THRESHOLD);
                self.adjust_ratio(dynamic_screen);
            }
        } else {
            self.ratio = self.latest_quality().ratio();
        }
    }

    #[inline]
    fn all_displays_support_120fps(&self) -> bool {
        !self.displays.is_empty() && self.displays.values().all(|d| d.supports_120fps)
    }

    #[inline]
    fn effective_user_fps_cap_with(user: &UserData, all_displays_support_120fps: bool) -> u32 {
        let requested = user.fps_cap();
        if requested <= PROMOTION_120FPS_BASE_CAP {
            return requested;
        }
        if vibe_promotion_120fps_enabled()
            && user.vrv1_120fps_eligible
            && all_displays_support_120fps
        {
            requested.min(MAX_FPS)
        } else {
            PROMOTION_120FPS_BASE_CAP
        }
    }

    #[inline]
    fn highest_fps(&self) -> u32 {
        let all_displays_120 = self.all_displays_support_120fps();
        self.users
            .values()
            .map(|u| Self::effective_user_fps_cap_with(u, all_displays_120))
            .min()
            .unwrap_or(FPS)
            .clamp(MIN_FPS, MAX_FPS)
    }

    // Get latest quality settings from all users
    pub fn latest_quality(&self) -> Quality {
        self.users
            .iter()
            .map(|(_, u)| u.quality)
            .filter(|q| *q != None)
            .max_by(|a, b| a.unwrap_or_default().0.cmp(&b.unwrap_or_default().0))
            .flatten()
            .unwrap_or((0, Quality::Balanced))
            .1
    }

    // Lowest ratio the latest quality allows: keeps about 1Mbps at high resolutions.
    fn min_ratio(&self) -> f32 {
        let current_bitrate = self.bitrate();
        let ratio_1mbps = if current_bitrate > 0 {
            Some((self.ratio * 1000.0 / current_bitrate as f32).max(BR_MIN_HIGH_RESOLUTION))
        } else {
            None
        };
        match self.latest_quality() {
            Quality::Best => {
                let mut min = BR_BEST / 2.5;
                if let Some(ratio_1mbps) = ratio_1mbps {
                    if min > ratio_1mbps {
                        min = ratio_1mbps;
                    }
                }
                min.max(BR_MIN)
            }
            Quality::Balanced => {
                let mut min = (BR_BALANCED / 2.0).min(0.4);
                if let Some(ratio_1mbps) = ratio_1mbps {
                    if min > ratio_1mbps {
                        min = ratio_1mbps;
                    }
                }
                min.max(BR_MIN_HIGH_RESOLUTION)
            }
            Quality::Low | Quality::Custom(_) => BR_MIN_HIGH_RESOLUTION,
        }
    }

    // Whether congestion can still be answered with a lower bitrate.  Within two
    // percent of the floor another step is not worth waiting a cooldown for.
    fn can_reduce_bitrate(&self) -> bool {
        self.in_vbr_state() && !self.displays.is_empty() && self.ratio > self.min_ratio() * 1.02
    }

    // Every ratio adjustment starts a new window for the dynamic screen counters.
    fn reset_send_counters(&mut self) {
        self.displays.values_mut().for_each(|d| d.send_counter = 0);
    }

    // Adjust quality ratio based on network delay and screen changes
    fn adjust_ratio(&mut self, dynamic_screen: bool) {
        if !self.in_vbr_state() {
            return;
        }
        // Get maximum delay from all users
        let max_delay = self.users.iter().map(|u| u.1.delay.avg_delay()).max();
        let Some(max_delay) = max_delay else {
            return;
        };
        // Each viewer judges its own delay; the stream takes the most conservative
        // step any viewer asks for.
        let reduction = self
            .users
            .values()
            .filter_map(|u| u.delay.ratio_reduction())
            .reduce(f32::min);
        if reduction.is_none()
            && (max_delay >= DELAY_THRESHOLD_150MS
                || self.active_vrv1_target_bitrate_kbps().is_some())
        {
            // Elevated but unconfirmed, or VRV1 GCC owns upward rate recovery
            // (legacy KCP TestDelay no longer carries video, so bare RTT must not
            // blindly ramp ratio above GCC's bottleneck estimate).
            self.reset_send_counters();
            return;
        }

        let target_ratio = self.latest_quality().ratio();
        let current_ratio = self.ratio;
        let current_bitrate = self.bitrate();

        // Bound quality recovery step per 3 s window: keep +150 kbps at <= 1.5 Mbps,
        // and allow up to +10% on higher-bitrate streams so recovery after transient
        // congestion does not stall for minutes.
        let ratio_add_step = if current_bitrate > 0 {
            let max_step_kbps = (current_bitrate / 10).max(150);
            Some((current_bitrate + max_step_kbps) as f32 * current_ratio / current_bitrate as f32)
        } else {
            None
        };

        let min = self.min_ratio();
        let max = if self.active_vrv1_target_bitrate_kbps().is_some() {
            self.vrv1_max_ratio()
        } else {
            target_ratio * MAX_BR_MULTIPLE
        };

        let mut v = current_ratio;

        // Three bad replies in a row confirm congestion; with a bitrate-targeted
        // encoder the bitrate is then the only thing that drains the queue, so it
        // comes down hard.  Increases need every viewer below the threshold.
        if let Some(factor) = reduction {
            v = current_ratio * factor;
        } else if max_delay < 50 {
            if dynamic_screen {
                v = current_ratio * 1.15;
            }
        } else if max_delay < 100 {
            if dynamic_screen {
                v = current_ratio * 1.1;
            }
        } else if dynamic_screen {
            v = current_ratio * 1.05;
        }

        // Limit quality increase rate for better stability
        if let Some(ratio_add_step) = ratio_add_step {
            if v > ratio_add_step
                && ratio_add_step > current_ratio
                && current_ratio >= BR_SPEED
            {
                v = ratio_add_step;
            }
        }

        if reduction.is_some() {
            for user in self.users.values_mut() {
                if user.delay.needs_bitrate_reduction()
                    && user.delay.replies_after_bitrate_reduction.is_none()
                {
                    // One outstanding probe may have started before the bitrate change.
                    user.delay.replies_after_bitrate_reduction =
                        Some(if v.clamp(min, max) < current_ratio {
                            0
                        } else {
                            2
                        });
                }
            }
        }
        self.ratio = v.clamp(min, max);
        self.reset_send_counters();
        self.adjust_ratio_instant = self.now();
    }

    #[inline]
    fn init_fps(&self) -> u32 {
        match self.latest_quality() {
            Quality::Low => INIT_FPS_LOW_QUALITY,
            Quality::Balanced | Quality::Best | Quality::Custom(_) => INIT_FPS,
        }
    }

    // Adjust fps based on network delay and user response time
    fn adjust_fps(&mut self) {
        let highest_fps = self.highest_fps();
        let init_fps = self.init_fps();
        // Get minimum fps from all users
        let mut fps = self
            .users
            .iter()
            .map(|u| u.1.delay.fps.unwrap_or(init_fps))
            .min()
            .unwrap_or(init_fps);

        // Every viewer inside its first second keeps the stream at init_fps to
        // ensure stability; each viewer carries its own start-up clock.
        if self.users.values().any(|u| {
            u.joined_at
                .is_some_and(|joined| self.since(joined).as_secs() < 1)
        }) {
            fps = fps.min(init_fps);
        }

        // Ensure fps stays within valid range
        self.fps = fps.clamp(MIN_FPS, highest_fps);
    }
}

#[derive(Default, Debug, Clone)]
struct RttCalculator {
    baseline: Option<u32>,
    samples: VecDeque<u32>,
}

impl RttCalculator {
    const WINDOW_SAMPLES: usize = 20;
    const MAX_INCREASE_MS: u32 = 50;

    pub fn update(&mut self, delay: u32) {
        if self.samples.len() >= Self::WINDOW_SAMPLES {
            self.samples.pop_front();
        }
        self.samples.push_back(delay);
        let baseline = self.baseline.unwrap_or(delay).min(delay);
        self.baseline = Some(baseline);

        if self.samples.len() < Self::WINDOW_SAMPLES {
            return;
        }
        let half = Self::WINDOW_SAMPLES / 2;
        let older_min = self.samples.iter().take(half).min().copied();
        let recent_min = self.samples.iter().skip(half).min().copied();
        let (Some(older_min), Some(recent_min)) = (older_min, recent_min) else {
            return;
        };
        // A rising floor can be a growing queue. Allow 10 ms of probe granularity,
        // but wait for it to settle before forgetting the old baseline.
        if recent_min > older_min.saturating_add(10) {
            return;
        }
        let rise = older_min.min(recent_min).saturating_sub(baseline);
        if rise > 0 {
            self.baseline = Some(baseline + (rise / 2).clamp(1, Self::MAX_INCREASE_MS));
        }
    }

    pub fn get_rtt(&self) -> Option<u32> {
        self.baseline
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stable_qos() -> VideoQoS {
        let mut qos = VideoQoS::default();
        qos.advance_ms(2000);
        qos.users.insert(1, UserData::default());
        for _ in 0..12 {
            qos.user_network_delay(1, 10);
        }
        assert_eq!(qos.fps(), FPS);
        qos
    }

    #[test]
    fn occasional_spikes_do_not_accumulate_congestion() {
        let mut qos = stable_qos();
        for delay in [800, 10, 10].repeat(20) {
            qos.user_network_delay(1, delay);
            assert_eq!(qos.fps(), FPS);
        }
    }

    #[test]
    fn delay_history_keeps_two_samples() {
        let mut delay = UserDelay::default();
        for sample in [1, 2, 3] {
            delay.add_delay(sample);
        }
        assert_eq!(delay.delay_history.len(), HISTORY_DELAY_LEN);
    }

    #[test]
    fn response_timeout_recovers_in_two_good_replies() {
        let mut qos = stable_qos();
        qos.user_delay_response_elapsed(1, 3000);
        assert_eq!(qos.fps(), 7);
        qos.user_network_delay(1, 3200);
        assert_eq!(
            qos.fps(),
            7,
            "the late reply belongs to the stall that was braked"
        );
        qos.user_delay_response_elapsed(1, 0);
        qos.user_network_delay(1, 10);
        assert_eq!(
            qos.fps(),
            8,
            "one good reply must not restore the full frame rate"
        );
        qos.user_network_delay(1, 10);
        assert_eq!(
            qos.fps(),
            FPS,
            "the second good reply restores the frame rate"
        );
        qos.user_network_delay(1, 10);
        assert_eq!(qos.fps(), FPS, "the third keeps the restored frame rate");
    }

    #[test]
    fn restore_aims_lower_after_a_restore_that_congested() {
        let mut qos = stable_qos();
        for _ in 0..2 {
            qos.user_network_delay(1, 1200);
        }
        assert_eq!(qos.fps(), 8);
        qos.user_network_delay(1, 10);
        qos.user_network_delay(1, 10);
        assert_eq!(qos.fps(), FPS);
        // The restored level congests at once, so the next restore aims lower.
        for _ in 0..3 {
            qos.user_network_delay(1, 400);
        }
        assert!(qos.fps() < FPS);
        qos.user_network_delay(1, 10);
        qos.user_network_delay(1, 10);
        assert!(
            qos.fps() < FPS,
            "no return to the level that failed: {}",
            qos.fps()
        );
        qos.user_network_delay(1, 10);
        assert_eq!(qos.fps(), FPS, "ordinary recovery can still reach the cap");
    }

    #[test]
    fn user_max_bitrate_clamps_picks_min_clears_and_releases_on_close() {
        let mut qos = VideoQoS::default();
        assert_eq!(qos.max_bitrate_kbps(), None);

        qos.on_connection_open(1);
        qos.on_connection_open(2);

        // Clamps below 1 Mbps and above 100 Mbps.
        qos.user_max_bitrate_kbps(1, Some(500));
        assert_eq!(qos.max_bitrate_kbps(), Some(MIN_MAX_BITRATE_KBPS));
        qos.user_max_bitrate_kbps(1, Some(250_000));
        assert_eq!(qos.max_bitrate_kbps(), Some(MAX_MAX_BITRATE_KBPS));

        // Multiple users take the minimum active cap.
        qos.user_max_bitrate_kbps(1, Some(30_000));
        qos.user_max_bitrate_kbps(2, Some(12_000));
        assert_eq!(qos.max_bitrate_kbps(), Some(12_000));

        // Disconnecting the stricter user releases its cap.
        qos.on_connection_close(2);
        assert_eq!(qos.max_bitrate_kbps(), Some(30_000));

        // Explicit None clears the remaining user's cap.
        qos.user_max_bitrate_kbps(1, None);
        assert_eq!(qos.max_bitrate_kbps(), None);
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_retina_capture_state_aggregates_policy_quality_and_resets_on_disconnect() {
        use scrap::quartz::RetinaCapturePolicy;

        let mut qos = VideoQoS::default();
        // Idle (no viewers): Auto + prefer_1x_over_4k=false + prefer_1x_constrained=false.
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::Auto, false, false)
        );

        // First viewer opens with default Balanced quality -> Auto + prefer_1x_over_4k=true.
        qos.on_connection_open(1);
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::Auto, true, false)
        );

        // Switching to Best (Code Clarity) disables Auto 1x downscale.
        qos.user_image_quality(1, ImageQuality::Best.value());
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::Auto, false, false)
        );

        // Explicit Logical1x overrides even under Best; invalid codes are ignored.
        qos.user_capture_scale_mode(1, 1);
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::Logical1x, false, false)
        );
        qos.user_capture_scale_mode(1, 99);
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::Logical1x, false, false)
        );

        // Second viewer sets Balanced + NativeRetina -> latest update wins.
        qos.on_connection_open(2);
        qos.user_image_quality(2, ImageQuality::Balanced.value());
        qos.user_capture_scale_mode(2, 2);
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::NativeRetina, true, false)
        );

        // Preview during login predicts the exact incoming state without mutating VideoQoS.
        assert_eq!(
            qos.preview_macos_retina_capture_state(Some(ImageQuality::Best.value()), Some(0), true),
            (RetinaCapturePolicy::Auto, false, true)
        );
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::NativeRetina, true, false)
        );

        // Closing viewer 2 falls back to viewer 1; closing viewer 1 resets to idle default.
        qos.on_connection_close(2);
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::Logical1x, false, false)
        );
        qos.on_connection_close(1);
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::Auto, false, false)
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn sustained_low_bitrate_hysteresis_relay_flag_and_hot_swap_reset_retina_state() {
        use scrap::quartz::RetinaCapturePolicy;

        let mut qos = VideoQoS::default();
        qos.new_display("d".to_owned());
        qos.set_support_changing_quality("d", true);
        qos.on_connection_open(1);
        qos.user_image_quality(1, ImageQuality::Best.value());
        qos.user_set_relay(1, false);
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::Auto, false, false)
        );

        // Explicit bitrate cap below 2.5 Mbps for 4s is not sustained yet.
        qos.user_max_bitrate_kbps(1, Some(2_000));
        qos.store_bitrate(2_000);
        qos.update_display_data("d", 10);
        for _ in 0..4 {
            qos.advance_ms(1000);
            qos.update_display_data("d", 10);
        }
        assert_eq!(qos.macos_retina_capture_state().2, false);

        // Reaching 5s below 2.5 Mbps activates prefer_1x_constrained.
        qos.advance_ms(1000);
        qos.update_display_data("d", 10);
        assert_eq!(qos.macos_retina_capture_state().2, true);

        // Hysteresis deadband (2.5–3.0 Mbps) keeps prefer_1x_constrained active.
        qos.user_max_bitrate_kbps(1, Some(2_700));
        qos.store_bitrate(2_700);
        for _ in 0..6 {
            qos.advance_ms(1000);
            qos.update_display_data("d", 10);
        }
        assert_eq!(qos.macos_retina_capture_state().2, true);

        // >= 3.0 Mbps for 4s is still holding; at 5s it clears cleanly.
        qos.user_max_bitrate_kbps(1, None);
        qos.store_bitrate(3_200);
        qos.update_display_data("d", 10);
        for _ in 0..4 {
            qos.advance_ms(1000);
            qos.update_display_data("d", 10);
        }
        assert_eq!(qos.macos_retina_capture_state().2, true);
        qos.advance_ms(1000);
        qos.update_display_data("d", 10);
        assert_eq!(qos.macos_retina_capture_state().2, false);

        // Relay user immediately triggers prefer_1x_constrained; hot-swap to P2P clears both
        // relay and sustained low bitrate immediately.
        qos.user_set_relay(1, true);
        qos.user_max_bitrate_kbps(1, Some(1_800));
        qos.store_bitrate(1_800);
        qos.update_display_data("d", 10);
        qos.advance_ms(5_000);
        qos.update_display_data("d", 10);
        assert_eq!(qos.macos_retina_capture_state().2, true);

        qos.reset_user_on_hot_swap(1);
        assert_eq!(
            qos.macos_retina_capture_state(),
            (RetinaCapturePolicy::Auto, false, false)
        );
    }

    #[test]
    fn healthy_lan_low_nominal_bitrate_never_triggers_sustained_low_bitrate() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d".to_owned());
        qos.set_support_changing_quality("d", true);
        qos.on_connection_open(1);
        qos.user_image_quality(1, ImageQuality::Balanced.value());
        qos.user_set_relay(1, false);
        assert_eq!(qos.ratio(), BR_BALANCED);
        assert_eq!(qos.max_bitrate_kbps(), None);

        // 13" MBA VP9 Balanced nominal bitrate (2233 kbps < 2500) on a healthy LAN for 10s
        // must NEVER false-trigger sustained_low_bitrate.
        qos.store_bitrate(2_233);
        qos.update_display_data("d", 10);
        for _ in 0..10 {
            qos.advance_ms(1000);
            qos.user_network_delay(1, 5);
            qos.store_bitrate(2_233);
            qos.update_display_data("d", 10);
        }
        assert!(!qos.sustained_low_bitrate);
        #[cfg(target_os = "macos")]
        assert!(!qos.macos_retina_capture_state().2);
    }

    #[test]
    fn p2p_congestion_triggers_and_recovers_sustained_low_bitrate_at_low_1x_bitrate() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d".to_owned());
        qos.set_support_changing_quality("d", true);
        qos.on_connection_open(1);
        qos.user_custom_fps(1, 60);
        qos.user_image_quality(1, ImageQuality::Best.value());
        qos.user_set_relay(1, false);
        qos.advance_ms(2000);

        let target_ratio = qos.latest_quality().ratio();
        // Establish clean P2P baseline.
        for _ in 0..4 {
            qos.advance_ms(1000);
            qos.store_bitrate(8_000);
            qos.user_network_delay(1, 30);
            qos.update_display_data("d", qos.fps() as usize);
        }
        assert!(!qos.sustained_low_bitrate);

        // Sustained P2P congestion drops ABR ratio below 0.9 * target while bitrate falls to 1800 kbps.
        for _ in 0..10 {
            qos.advance_ms(1000);
            qos.store_bitrate(1_800);
            qos.user_network_delay(1, 550);
            qos.update_display_data("d", qos.fps() as usize);
        }
        assert!(qos.ratio() < target_ratio * 0.9);
        assert!(
            qos.sustained_low_bitrate,
            "congested P2P with ratio < 0.9 * target and 1800 kbps must enter sustained_low_bitrate"
        );

        // After dropping to 1x capture, nominal bitrate stays at 1940 kbps (< 3000) even when
        // network congestion clears and ABR recovers ratio >= 0.95 * target.
        for _ in 0..60 {
            qos.advance_ms(1000);
            qos.store_bitrate(1_940);
            qos.user_network_delay(1, 30);
            qos.update_display_data("d", qos.fps() as usize);
        }
        assert!(
            qos.ratio() >= target_ratio * 0.95,
            "expected ABR ratio to recover >= 0.95 * target, got {}",
            qos.ratio()
        );
        assert!(
            !qos.sustained_low_bitrate,
            "sustained_low_bitrate must clear after ABR recovers for 5s even when 1x bitrate is 1940 kbps"
        );
        #[cfg(target_os = "macos")]
        assert!(!qos.macos_retina_capture_state().2);
    }

    #[test]
    fn explicit_max_bitrate_cap_triggers_and_clears_sustained_low_bitrate() {
        let mut qos = VideoQoS::default();
        qos.new_display("d".to_owned());
        qos.set_support_changing_quality("d", true);
        qos.on_connection_open(1);
        qos.user_image_quality(1, ImageQuality::Best.value());
        qos.user_set_relay(1, false);

        // Explicit 2000 kbps cap held for 5s activates sustained_low_bitrate.
        qos.user_max_bitrate_kbps(1, Some(2_000));
        qos.store_bitrate(2_000);
        qos.update_display_data("d", 10);
        for _ in 0..4 {
            qos.advance_ms(1000);
            qos.update_display_data("d", 10);
        }
        assert!(!qos.sustained_low_bitrate);
        qos.advance_ms(1000);
        qos.update_display_data("d", 10);
        assert!(qos.sustained_low_bitrate);

        // Raising the explicit cap to >= 3000 kbps (even if nominal 1x bitrate stays 2000 kbps)
        // clears sustained_low_bitrate after 5s.
        qos.user_max_bitrate_kbps(1, Some(3_000));
        qos.update_display_data("d", 10);
        for _ in 0..4 {
            qos.advance_ms(1000);
            qos.update_display_data("d", 10);
        }
        assert!(qos.sustained_low_bitrate);
        qos.advance_ms(1000);
        qos.update_display_data("d", 10);
        assert!(!qos.sustained_low_bitrate);

        // Re-trigger with 2000 kbps cap, then verify clearing cap to None also recovers after 5s.
        qos.user_max_bitrate_kbps(1, Some(2_000));
        qos.update_display_data("d", 10);
        qos.advance_ms(5_000);
        qos.update_display_data("d", 10);
        assert!(qos.sustained_low_bitrate);

        qos.user_max_bitrate_kbps(1, None);
        qos.update_display_data("d", 10);
        qos.advance_ms(5_000);
        qos.update_display_data("d", 10);
        assert!(!qos.sustained_low_bitrate);
    }

    #[test]
    fn relay_and_early_congestion_converge_bitrate_within_two_seconds() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d".to_owned());
        qos.set_support_changing_quality("d", true);
        qos.on_connection_open(1);
        qos.user_set_relay(1, true);
        qos.user_custom_fps(1, 30);
        qos.user_image_quality(1, ImageQuality::Balanced.value());
        qos.store_bitrate(4_000);

        let initial_ratio = qos.ratio();
        // t = 1s: establish clean baseline (40ms).
        qos.advance_ms(1000);
        qos.user_network_delay(1, 40);
        assert_eq!(qos.ratio(), initial_ratio);

        // t = 2s: sharp relay queue buildup (+360ms excess -> 400ms delay).
        // Must cut bitrate immediately (< 2s from congestion onset) rather than waiting 3s+.
        qos.advance_ms(1000);
        qos.user_network_delay(1, 400);
        let after_first_cut = qos.ratio();
        assert!(
            after_first_cut < initial_ratio,
            "expected < 2s bitrate reduction on relay congestion: after={after_first_cut}, initial={initial_ratio}"
        );
    }

    #[test]
    fn cross_border_high_baseline_rtt_steady_and_single_spike_do_not_throttle() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d".to_owned());
        qos.set_support_changing_quality("d", true);
        qos.on_connection_open(1);
        qos.user_custom_fps(1, 60);
        qos.user_image_quality(1, ImageQuality::Balanced.value());
        qos.advance_ms(2000);

        let target_ratio = qos.latest_quality().ratio();
        let step = |qos: &mut VideoQoS, delay: u32| {
            qos.advance_ms(1000);
            let br = (18_000.0 * qos.ratio()) as u32;
            qos.store_bitrate(br);
            qos.user_network_delay(1, delay);
            let br = (18_000.0 * qos.ratio()) as u32;
            qos.store_bitrate(br);
            qos.update_display_data("d", qos.fps() as usize);
        };

        // Steady 150–180 ms cross-border RTT with ±20 ms jitter: must reach 60 FPS and hold full ratio.
        let pattern = [160, 175, 150, 180, 155, 170, 165, 145];
        for i in 0..64 {
            step(&mut qos, pattern[i % pattern.len()]);
        }
        assert_eq!(qos.fps(), 60);
        assert_eq!(qos.ratio(), target_ratio);

        // Single jitter spike (+300 ms above 160 ms baseline) must not cut bitrate or FPS.
        step(&mut qos, 460);
        step(&mut qos, 160);
        step(&mut qos, 165);
        assert_eq!(qos.fps(), 60);
        assert_eq!(qos.ratio(), target_ratio);
    }

    #[test]
    fn high_bitrate_cross_border_congestion_protects_and_recovers_smoothly() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d".to_owned());
        qos.set_support_changing_quality("d", true);
        qos.on_connection_open(1);
        qos.user_custom_fps(1, 60);
        qos.user_image_quality(1, ImageQuality::Best.value());
        qos.advance_ms(2000);

        // Model a 12 Mbps stream at Best (ratio=1.0).
        let target_ratio = qos.latest_quality().ratio();
        let step = |qos: &mut VideoQoS, delay: u32| {
            qos.advance_ms(1000);
            let br = (12_000.0 * qos.ratio()) as u32;
            qos.store_bitrate(br);
            qos.user_network_delay(1, delay);
            let br = (12_000.0 * qos.ratio()) as u32;
            qos.store_bitrate(br);
            qos.update_display_data("d", qos.fps() as usize);
        };

        for _ in 0..20 {
            step(&mut qos, 160);
        }
        assert_eq!(qos.ratio(), target_ratio);
        assert_eq!(qos.fps(), 60);

        // Real sustained congestion (+450 ms queue on top of 160 ms baseline) must cut bitrate.
        for _ in 0..9 {
            step(&mut qos, 610);
        }
        let cut_ratio = qos.ratio();
        assert!(
            cut_ratio < target_ratio * 0.65,
            "sustained congestion must reduce bitrate: cut_ratio={cut_ratio}, target={target_ratio}"
        );

        // Once congestion clears, 12 Mbps stream must recover smoothly within 45 s (not minutes).
        for _ in 0..45 {
            step(&mut qos, 160);
        }
        assert!(
            qos.ratio() >= target_ratio * 0.95,
            "12 Mbps stream failed to recover within 45 s: ratio={}, target={target_ratio}",
            qos.ratio()
        );
        assert_eq!(qos.fps(), 60);
    }

    #[test]
    fn kcp_congestion_signal_throttles_backlog_without_false_positives_on_clean_high_bdp() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d".to_owned());
        qos.set_support_changing_quality("d", true);
        qos.on_connection_open(1);
        qos.user_custom_fps(1, 60);
        qos.user_image_quality(1, ImageQuality::Best.value());
        qos.advance_ms(2000);
        qos.store_bitrate(30_000);

        for _ in 0..4 {
            qos.advance_ms(1000);
            qos.user_network_delay(1, 180);
            qos.update_display_data("d", qos.fps() as usize);
        }
        assert_eq!(qos.fps(), 60);
        let full_ratio = qos.ratio();

        // Clean high-BDP cross-border stream (180 ms RTT, 30 Mbps -> ~550 segments in flight,
        // oldest_unacked ~= RTT, 0% residual loss) MUST NOT false-trigger congestion.
        for _ in 0..5 {
            qos.advance_ms(1000);
            qos.user_kcp_congestion(
                1,
                KcpCongestionSignal {
                    waitsnd_segs: 550,
                    oldest_unacked_ms: 185,
                    pacer_queue_len: 8,
                    tx_residual_loss_pct: Some(0.2),
                },
            );
        }
        assert_eq!(qos.fps(), 60);
        assert_eq!(qos.ratio(), full_ratio);

        // Single-tick transient 4K/5K IDR burst on a healthy 180 ms / 30 Mbps link
        // (`pacer_queue_len = 280`, `waitsnd = 780`, `oldest_unacked_ms = 220` => `excess = 40ms`)
        // MUST NOT false-throttle on a single sample.
        qos.advance_ms(1000);
        qos.user_kcp_congestion(
            1,
            KcpCongestionSignal {
                waitsnd_segs: 780,
                oldest_unacked_ms: 220,
                pacer_queue_len: 280,
                tx_residual_loss_pct: Some(0.0),
            },
        );
        assert_eq!(qos.fps(), 60);
        assert_eq!(qos.ratio(), full_ratio);
        // Clear tick resets the moderate counter so isolated IDR bursts never accumulate.
        qos.advance_ms(1000);
        qos.user_kcp_congestion(
            1,
            KcpCongestionSignal {
                waitsnd_segs: 550,
                oldest_unacked_ms: 185,
                pacer_queue_len: 0,
                tx_residual_loss_pct: Some(0.0),
            },
        );
        assert_eq!(qos.fps(), 60);
        assert_eq!(qos.ratio(), full_ratio);

        // Severe KCP send-queue backlog (e.g. bandwidth-limited UDP while VRI1 still reports 180ms):
        // must immediately cut bitrate & fps instead of ramping up.
        qos.advance_ms(3000);
        qos.user_kcp_congestion(
            1,
            KcpCongestionSignal {
                waitsnd_segs: 820,
                oldest_unacked_ms: 950,
                pacer_queue_len: 180,
                tx_residual_loss_pct: Some(8.5),
            },
        );
        assert!(
            qos.ratio() < full_ratio,
            "expected severe KCP backlog to cut ratio: {} vs {full_ratio}",
            qos.ratio()
        );
        assert!(
            qos.fps() < 60,
            "expected severe KCP backlog to cut fps: {}",
            qos.fps()
        );
    }

    #[test]
    fn stage2_hot_swap_reset_clears_degraded_relay_history_and_ramps_to_60fps() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d".to_owned());
        qos.set_support_changing_quality("d", true);
        qos.on_connection_open(1);
        qos.user_custom_fps(1, 60);
        qos.user_image_quality(1, ImageQuality::Balanced.value());
        qos.advance_ms(2000);
        qos.store_bitrate(6_000);

        let target_ratio = qos.latest_quality().ratio();
        // Simulate severely degraded relay: 3s+ stalls and 1500ms delays collapsing ratio & fps.
        qos.user_network_delay(1, 150);
        for _ in 0..6 {
            qos.advance_ms(3000);
            qos.user_network_delay(1, 1500);
            qos.update_display_data("d", qos.fps() as usize);
        }
        assert!(qos.ratio() < target_ratio * 0.7);
        assert!(qos.fps() < 20);

        // Stage 2 P2P hot-swap commits: immediately restores INIT_FPS (30) and full ratio.
        qos.reset_user_on_hot_swap(1);
        assert_eq!(qos.ratio(), target_ratio);
        assert_eq!(qos.fps(), INIT_FPS);

        // Two clean P2P replies (~2s) double 30 -> 60 fps.
        qos.advance_ms(1000);
        qos.user_network_delay(1, 160);
        qos.advance_ms(1000);
        qos.user_network_delay(1, 160);
        assert_eq!(qos.fps(), 60);
        assert_eq!(qos.ratio(), target_ratio);
    }

    #[test]
    fn cold_start_init_fps_is_30_for_balanced_best_and_15_for_low() {
        for quality in [ImageQuality::Balanced.value(), ImageQuality::Best.value()] {
            let mut qos = VideoQoS::default();
            qos.on_connection_open(1);
            qos.user_custom_fps(1, 60);
            qos.user_image_quality(1, quality);
            qos.adjust_fps();
            assert_eq!(qos.fps(), 30);
            qos.advance_ms(1100);
            qos.user_network_delay(1, 20);
            qos.advance_ms(1000);
            qos.user_network_delay(1, 20);
            assert_eq!(qos.fps(), 60);
        }

        let mut low_qos = VideoQoS::default();
        low_qos.on_connection_open(1);
        low_qos.user_custom_fps(1, 60);
        low_qos.user_image_quality(1, ImageQuality::Low.value());
        low_qos.adjust_fps();
        assert_eq!(low_qos.fps(), 15);
    }

    #[test]
    fn vrv1_target_bitrate_adjusts_ratio_smoothly_and_respects_bounds() {
        let mut qos = VideoQoS::default();
        qos.new_display("d0".to_owned());
        qos.set_support_changing_quality("d0", true);
        qos.on_connection_open(1);
        qos.user_image_quality(1, ImageQuality::Best.value());
        qos.user_max_bitrate_kbps(1, Some(20_000));
        qos.store_bitrate(20_000);
        let init_ratio = qos.ratio();

        // Immediate cut on GCC overuse (10 Mbps vs 20 Mbps) without waiting 3s TestDelay cooldown.
        qos.user_vrv1_target_bitrate_kbps(1, 10_000);
        let after_cut = qos.ratio();
        assert!(after_cut < init_ratio * 0.85, "expected prompt ratio reduction: {after_cut} vs {init_ratio}");
        assert!(after_cut >= qos.min_ratio());

        // Recovery respects user max_bitrate_kbps cap and quality ratio cap.
        qos.store_bitrate(10_000);
        qos.user_vrv1_target_bitrate_kbps(1, 50_000); // exceeds 20 Mbps cap
        let after_rec = qos.ratio();
        assert!(after_rec > after_cut);
        assert!(after_rec <= init_ratio);

        // Unknown user or zero bitrate is a safe no-op.
        let before = qos.ratio();
        qos.user_vrv1_target_bitrate_kbps(999, 5_000);
        qos.user_vrv1_target_bitrate_kbps(1, 0);
        assert_eq!(qos.ratio(), before);
    }

    #[test]
    fn vrv1_gcc_suppresses_legacy_kcp_test_delay_ratio_ramp_while_preserving_legacy_users() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d0".to_owned());
        qos.set_support_changing_quality("d0", true);
        qos.on_connection_open(1);
        qos.user_image_quality(1, ImageQuality::Best.value());
        qos.user_max_bitrate_kbps(1, Some(20_000));
        qos.store_bitrate(20_000);
        let init_ratio = qos.ratio();

        // VRV1 GCC cuts ratio below target_ratio.
        qos.user_vrv1_target_bitrate_kbps(1, 5_000);
        let gcc_ratio = qos.ratio();
        assert!(gcc_ratio < init_ratio * 0.75);

        // Clean KCP TestDelay (< 100ms, no congestion) + dynamic screen must NOT override
        // VRV1 GCC by bumping ratio upward every 3s.
        qos.user_network_delay(1, 25);
        for _ in 0..4 {
            qos.advance_ms(3_500);
            qos.update_display_data("d0", 60);
            assert_eq!(
                qos.ratio(),
                gcc_ratio,
                "legacy KCP TestDelay must not ramp ratio when VRV1 GCC is active"
            );
            qos.user_network_delay(1, 25);
        }

        // Once VRV1 GCC recovers target_bitrate_kbps, ratio recovers smoothly back to target.
        qos.store_bitrate(5_000);
        for _ in 0..12 {
            qos.advance_ms(250);
            qos.user_vrv1_target_bitrate_kbps(1, 20_000);
            let cur_ratio = qos.ratio();
            qos.store_bitrate((20_000.0 * (cur_ratio / init_ratio)) as u32);
        }
        assert!(
            qos.ratio() >= init_ratio * 0.95,
            "expected VRV1 GCC recovery to restore ratio near {init_ratio}, got {}",
            qos.ratio()
        );

        // Non-VRV1 / legacy KCP user still recovers upward via adjust_ratio as before.
        let mut legacy = VideoQoS::default();
        legacy.abr_config = true;
        legacy.new_display("d0".to_owned());
        legacy.set_support_changing_quality("d0", true);
        legacy.on_connection_open(2);
        legacy.user_image_quality(2, ImageQuality::Best.value());
        legacy.store_bitrate(10_000);
        legacy.user_network_delay(2, 25);
        legacy.ratio = init_ratio * 0.5;
        let depressed = legacy.ratio();
        legacy.advance_ms(3_500);
        legacy.update_display_data("d0", 60);
        assert!(
            legacy.ratio() > depressed,
            "non-VRV1 users must still recover via legacy adjust_ratio: {} vs {depressed}",
            legacy.ratio()
        );
    }

    #[test]
    fn vrv1_steady_recovered_target_converges_ratio_and_clears_sustained_low_bitrate() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d0".to_owned());
        qos.set_support_changing_quality("d0", true);
        qos.on_connection_open(1);
        qos.user_image_quality(1, ImageQuality::Best.value());
        qos.user_max_bitrate_kbps(1, Some(12_000));
        qos.store_bitrate(12_000);
        let init_ratio = qos.ratio();

        // Transient GCC dip pushes bitrate down to 1 Mbps and enters sustained_low_bitrate.
        for _ in 0..4 {
            qos.user_vrv1_target_bitrate_kbps(1, 1_000);
            let cur_ratio = qos.ratio();
            qos.store_bitrate(((12_000.0 * (cur_ratio / init_ratio)) as u32).max(1_000));
        }
        assert!(qos.bitrate() < 2_500);
        for _ in 0..6 {
            qos.advance_ms(1_000);
            qos.update_display_data("d0", 30);
        }
        assert!(qos.sustained_low_bitrate);

        // GCC recovers to 12 Mbps and emits only ONCE (then goes steady with diff == 0).
        qos.user_vrv1_target_bitrate_kbps(1, 12_000);
        let after_single_emit = qos.ratio();
        qos.store_bitrate(((12_000.0 * (after_single_emit / init_ratio)) as u32).max(1_000));

        // Subsequent 1s display ticks must keep converging ratio to init_ratio and clear
        // sustained_low_bitrate without needing additional GCC delta events.
        for _ in 0..20 {
            qos.advance_ms(1_000);
            qos.update_display_data("d0", 30);
            let cur_ratio = qos.ratio();
            qos.store_bitrate(((12_000.0 * (cur_ratio / init_ratio)) as u32).max(1_000));
        }
        assert!(
            qos.ratio() >= init_ratio * 0.98,
            "expected steady VRV1 target to converge ratio back to {init_ratio}, got {}",
            qos.ratio()
        );
        assert!(
            !qos.sustained_low_bitrate,
            "sustained_low_bitrate must clear once ratio converges back to recovered VRV1 target"
        );
    }

    #[test]
    fn vrv1_balanced_unlocks_ratio_up_to_br_best_within_slider_cap() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d0".to_owned());
        qos.set_support_changing_quality("d0", true);
        qos.on_connection_open(1);
        qos.user_image_quality(1, ImageQuality::Balanced.value());
        qos.user_max_bitrate_kbps(1, Some(12_000));
        // Under Balanced (0.67) + 12 Mbps slider, MacVtEncoder starts near ~5.4 Mbps.
        qos.store_bitrate(5_419);
        assert!((qos.ratio() - BR_BALANCED).abs() < 1e-4);

        // VRV1 GCC reports 12 Mbps -> Balanced unlocks smoothly above BR_BALANCED up to BR_BEST
        // so the encoder actually delivers the full 12 Mbps slider on window switches.
        qos.user_vrv1_target_bitrate_kbps(1, 12_000);
        for _ in 0..8 {
            let cur_ratio = qos.ratio();
            let sim_br = (5_419.0 * (cur_ratio / BR_BALANCED)).round() as u32;
            qos.store_bitrate(sim_br.min(12_000));
            qos.advance_ms(1_000);
            qos.update_display_data("d0", 30);
        }
        assert!(
            qos.ratio() > BR_BALANCED * 1.5,
            "expected VRV1 Balanced to unlock above BR_BALANCED ({BR_BALANCED}), got {}",
            qos.ratio()
        );
        assert!(qos.ratio() <= BR_BEST + 1e-4);

        // Legacy non-VRV1 Balanced stays strictly bounded at BR_BALANCED.
        let mut legacy = VideoQoS::default();
        legacy.abr_config = true;
        legacy.new_display("d0".to_owned());
        legacy.set_support_changing_quality("d0", true);
        legacy.on_connection_open(2);
        legacy.user_image_quality(2, ImageQuality::Balanced.value());
        legacy.user_max_bitrate_kbps(2, Some(12_000));
        legacy.store_bitrate(5_419);
        legacy.user_network_delay(2, 20);
        legacy.advance_ms(3_500);
        legacy.update_display_data("d0", 60);
        assert!(
            legacy.ratio() <= BR_BALANCED + 1e-4,
            "legacy Balanced must remain capped at BR_BALANCED, got {}",
            legacy.ratio()
        );
    }

    #[test]
    fn vrv1_balanced_adjust_ratio_reduction_does_not_clamp_back_to_br_balanced() {
        let mut qos = VideoQoS::default();
        qos.abr_config = true;
        qos.new_display("d0".to_owned());
        qos.set_support_changing_quality("d0", true);
        qos.on_connection_open(1);
        qos.user_image_quality(1, ImageQuality::Balanced.value());
        qos.user_max_bitrate_kbps(1, Some(12_000));
        qos.store_bitrate(5_419);

        // Ramp VRV1 Balanced up to BR_BEST (1.5).
        qos.user_vrv1_target_bitrate_kbps(1, 12_000);
        for _ in 0..8 {
            let cur_ratio = qos.ratio();
            let sim_br = (5_419.0 * (cur_ratio / BR_BALANCED)).round() as u32;
            qos.store_bitrate(sim_br.min(12_000));
            qos.advance_ms(1_000);
            qos.update_display_data("d0", 30);
        }
        let peak_ratio = qos.ratio();
        assert!(
            peak_ratio > 1.2,
            "expected VRV1 Balanced to ramp well above BR_BALANCED, got {peak_ratio}"
        );

        // Establish baseline RTT and then inject mild TestDelay congestion to trigger a bounded
        // `adjust_ratio` reduction (e.g. factor 0.85). It must step down smoothly from peak_ratio
        // instead of clamping all the way back to BR_BALANCED (0.67).
        qos.user_network_delay(1, 20);
        qos.advance_ms(1_200);
        for _ in 0..3 {
            qos.user_network_delay(1, 190);
            qos.advance_ms(1_100);
        }
        let reduced_ratio = qos.ratio();
        assert!(
            reduced_ratio < peak_ratio,
            "expected reduction below peak ({peak_ratio}), got {reduced_ratio}"
        );
        assert!(
            reduced_ratio > BR_BALANCED + 0.2,
            "VRV1 Balanced reduction must not clamp straight down to BR_BALANCED ({BR_BALANCED}), got {reduced_ratio}"
        );
    }

    static E3_CONFIG_TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    struct ConfigOptionGuard {
        key: &'static str,
        prev: String,
    }

    impl ConfigOptionGuard {
        fn set(key: &'static str, val: &str) -> Self {
            let prev = Config::get_option(key);
            Config::set_option(key.to_owned(), val.to_owned());
            Self { key, prev }
        }
    }

    impl Drop for ConfigOptionGuard {
        fn drop(&mut self) {
            Config::set_option(self.key.to_owned(), self.prev.clone());
        }
    }

    #[test]
    fn promotion_120fps_network_hysteresis_hardware_and_escape_switch_gates() {
        let _lock = E3_CONFIG_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let _promo_on = ConfigOptionGuard::set(base::config::keys::OPTION_VIBE_PROMOTION_120FPS, "");

        let mut qos = VideoQoS::default();
        qos.new_display("d0".to_owned());
        qos.set_support_changing_quality("d0", true);
        qos.set_display_supports_120fps("d0", true);
        qos.on_connection_open(1);
        qos.user_custom_fps(1, 120);
        qos.user_max_bitrate_kbps(1, Some(30_000));
        qos.user_image_quality(1, ImageQuality::Best.value());
        qos.advance_ms(2_000);

        // Before VRV1 meets >=20 Mbps & <25 ms, fps is hard-capped at 60.
        for _ in 0..3 {
            qos.advance_ms(1_000);
            qos.user_network_delay(1, 12);
        }
        assert_eq!(qos.fps(), 60);

        // Boundary check: 19.999 Mbps or 25 ms srtt must NOT enter 120 fps.
        qos.user_vrv1_link_state(1, true, Some(24), Some(19_999));
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 12);
        assert_eq!(qos.fps(), 60);

        qos.user_vrv1_link_state(1, true, Some(25), Some(25_000));
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 12);
        assert_eq!(qos.fps(), 60);

        // Enter gate: >=20 Mbps & <25 ms -> smoothly ramps 60 -> 120 in 2 clean replies.
        qos.user_vrv1_link_state(1, true, Some(15), Some(20_000));
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 12);
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 12);
        assert_eq!(qos.fps(), 120);

        // Hysteresis hold band (17..20 Mbps, 25..29 ms) stays at 120 without oscillation.
        qos.user_vrv1_link_state(1, true, Some(29), Some(17_000));
        assert_eq!(qos.fps(), 120);

        // Exit trigger 1: target_bitrate < 17 Mbps immediately drops back to <= 60.
        qos.user_vrv1_link_state(1, true, Some(15), Some(16_999));
        assert_eq!(qos.fps(), 60);

        // Re-enter requires full >=20 Mbps & <25 ms (18 Mbps / 26 ms stays at 60).
        qos.user_vrv1_link_state(1, true, Some(26), Some(18_000));
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 12);
        assert_eq!(qos.fps(), 60);

        qos.user_vrv1_link_state(1, true, Some(12), Some(24_000));
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 12);
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 12);
        assert_eq!(qos.fps(), 120);

        // Exit trigger 2: srtt >= 30 ms immediately drops back to 60.
        qos.user_vrv1_link_state(1, true, Some(30), Some(24_000));
        assert_eq!(qos.fps(), 60);

        // Sub-0.5 ms wired LAN / Thunderbolt Bridge (`srtt_ms == Some(0)`) MUST enter 120 fps,
        // while missing RTT (`None`) exits cleanly back to 60 fps.
        qos.user_vrv1_link_state(1, true, Some(0), Some(25_000));
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 1);
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 1);
        assert_eq!(qos.fps(), 120, "sub-0.5ms LAN (Some(0)) must qualify for 120 fps");
        qos.user_vrv1_link_state(1, true, None, Some(25_000));
        assert_eq!(qos.fps(), 60, "missing RTT (None) must fall back to 60 fps");

        // Re-enter 120 fps.
        qos.user_vrv1_link_state(1, true, Some(10), Some(25_000));
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 10);
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 10);
        assert_eq!(qos.fps(), 120);

        // Exit trigger 3: relay path immediately drops back to 60.
        qos.user_set_relay(1, true);
        assert_eq!(qos.fps(), 60);
        qos.user_set_relay(1, false);
        qos.user_vrv1_link_state(1, true, Some(10), Some(25_000));
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 10);
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 10);
        assert_eq!(qos.fps(), 120);

        // Exit trigger 4: user lowers max_bitrate slider below 20 Mbps -> drops back to 60.
        qos.user_max_bitrate_kbps(1, Some(12_000));
        assert_eq!(qos.fps(), 60);
        qos.user_max_bitrate_kbps(1, Some(30_000));
        qos.user_vrv1_link_state(1, true, Some(10), Some(25_000));
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 10);
        qos.advance_ms(1_000);
        qos.user_network_delay(1, 10);
        assert_eq!(qos.fps(), 120);

        // Hardware resolution/codec gate: any 4K/5K/H.264 display (supports_120fps = false)
        // immediately caps the host at 60 fps.
        qos.new_display("d1_4k".to_owned());
        qos.set_display_supports_120fps("d1_4k", false);
        assert_eq!(qos.fps(), 60);
        qos.remove_display("d1_4k");
        qos.adjust_fps();
        assert_eq!(qos.fps(), 120);

        // Escape switch `vibe-promotion-120fps = "N"` hard-caps at 60 fps.
        let _promo_off =
            ConfigOptionGuard::set(base::config::keys::OPTION_VIBE_PROMOTION_120FPS, "N");
        qos.adjust_fps();
        assert_eq!(qos.fps(), 60);
    }

    #[test]
    fn retain_blocking_wait_conn_ids_decouples_vrv1_handles_mixed_and_respects_escape_switch() {
        let _lock = E3_CONFIG_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let _decouple_on =
            ConfigOptionGuard::set(base::config::keys::OPTION_VIBE_DECOUPLE_CAPTURE_SEND, "");

        let mut qos = VideoQoS::default();
        qos.on_connection_open(1); // VRV1 without video_ack -> decoupled
        qos.on_connection_open(2); // VRV1 with video_ack_required -> must wait
        qos.on_connection_open(3); // Legacy TCP/Web (not VRV1) -> must wait

        qos.user_video_ack_required(1, false);
        qos.user_vrv1_link_state(1, true, Some(10), Some(20_000));

        qos.user_video_ack_required(2, true);
        qos.user_vrv1_link_state(2, true, Some(10), Some(20_000));

        qos.user_video_ack_required(3, false);
        qos.user_vrv1_link_state(3, false, None, None);

        // Single decoupled VRV1 viewer -> empty wait set.
        let mut only_vrv1: HashSet<i32> = [1].into_iter().collect();
        qos.retain_blocking_wait_conn_ids(&mut only_vrv1);
        assert!(only_vrv1.is_empty());

        // Mixed subscribers -> remove decoupled (1), keep ack-required (2) and TCP/Web (3).
        let mut mixed: HashSet<i32> = [1, 2, 3].into_iter().collect();
        qos.retain_blocking_wait_conn_ids(&mut mixed);
        assert!(!mixed.contains(&1));
        assert!(mixed.contains(&2));
        assert!(mixed.contains(&3));

        // Escape switch `"N"` retains every connection (100% legacy behavior).
        let _decouple_off =
            ConfigOptionGuard::set(base::config::keys::OPTION_VIBE_DECOUPLE_CAPTURE_SEND, "N");
        let mut all_ids: HashSet<i32> = [1, 2, 3].into_iter().collect();
        qos.retain_blocking_wait_conn_ids(&mut all_ids);
        assert_eq!(all_ids.len(), 3);
        assert!(all_ids.contains(&1));
        assert!(all_ids.contains(&2));
        assert!(all_ids.contains(&3));
    }

    mod adaptation;
    mod baseline;
    mod jitter;
    mod recovery;
    mod sim;
    mod smoke;
    mod startup;
}

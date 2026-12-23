pub use super::drag::KvmDragProgressJson;
use super::{
    geometry::{
        ratio_to_entry_pos, DisplayRect, EdgeTriggerConfig, KvmPointerState,
        DEFAULT_CORNER_DEADZONE_PX, DEFAULT_EDGE_DWELL_MS, DEFAULT_EDGE_PUSH_THRESHOLD_PX,
    },
    scroll::{
        encode_macos_scroll_event, make_dock_swipe_msg, normalize_dock_swipe_to_canonical,
        CanonicalDockSwipe, RawMacDockSwipeEvent, RawMacScrollEvent, KVM_DOCK_SWIPE_PHASE_BEGAN,
        KVM_DOCK_SWIPE_PHASE_CANCELLED, KVM_DOCK_SWIPE_PHASE_CHANGED, KVM_DOCK_SWIPE_PHASE_ENDED,
    },
};
use crate::common::input::{
    MOUSE_BUTTON_BACK, MOUSE_BUTTON_FORWARD, MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT,
    MOUSE_BUTTON_WHEEL, MOUSE_TYPE_DOWN, MOUSE_TYPE_KVM_RELATIVE, MOUSE_TYPE_UP,
};
use base::{
    config::keys,
    message_proto::{
        kvm_control, ControlKey, KeyEvent, KeyboardMode, KvmControl, KvmEdge, KvmEdgeReturn,
        KvmEnterRemote, Message, Misc, MouseEvent, TestDelay,
    },
};
use hbb_common::config::{Config, LocalConfig};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeSet, HashMap},
    time::{Duration, Instant},
};

pub const VK_ESCAPE: u16 = 53;
pub const VK_RIGHT_COMMAND: u16 = 54;
pub const VK_COMMAND: u16 = 55;
pub const VK_SHIFT: u16 = 56;
pub const VK_CAPSLOCK: u16 = 57;
pub const VK_OPTION: u16 = 58;
pub const VK_CONTROL: u16 = 59;
pub const VK_RIGHT_SHIFT: u16 = 60;
pub const VK_RIGHT_OPTION: u16 = 61;
pub const VK_RIGHT_CONTROL: u16 = 62;
pub const VK_FUNCTION: u16 = 63;

// CoreGraphics modifier flag masks.
pub const CG_FLAG_SHIFT: u64 = 0x0002_0000;
pub const CG_FLAG_CONTROL: u64 = 0x0004_0000;
pub const CG_FLAG_ALTERNATE: u64 = 0x0008_0000;
pub const CG_FLAG_COMMAND: u64 = 0x0010_0000;
pub const CG_FLAG_SECONDARY_FN: u64 = 0x0080_0000;

pub const CG_HARD_ESCAPE_FLAGS: u64 = CG_FLAG_CONTROL | CG_FLAG_ALTERNATE | CG_FLAG_COMMAND;
pub const CG_RELEVANT_MODIFIER_FLAGS: u64 =
    CG_FLAG_CONTROL | CG_FLAG_ALTERNATE | CG_FLAG_COMMAND | CG_FLAG_SHIFT;

// macOS IOKit device-dependent modifier masks (IOLLEvent.h).
pub const NX_DEVICELCTLKEYMASK: u64 = 0x0000_0001;
pub const NX_DEVICELSHIFTKEYMASK: u64 = 0x0000_0002;
pub const NX_DEVICERSHIFTKEYMASK: u64 = 0x0000_0004;
pub const NX_DEVICELCMDKEYMASK: u64 = 0x0000_0008;
pub const NX_DEVICERCMDKEYMASK: u64 = 0x0000_0010;
pub const NX_DEVICELALTKEYMASK: u64 = 0x0000_0020;
pub const NX_DEVICERALTKEYMASK: u64 = 0x0000_0040;
pub const NX_DEVICERCTLKEYMASK: u64 = 0x0000_2000;

pub const TRIPLE_ESC_WINDOW: Duration = Duration::from_millis(600);
pub const HEARTBEAT_INTERVAL: Duration = Duration::from_millis(500);
pub const HEARTBEAT_TIMEOUT: Duration = Duration::from_millis(1500);
pub const CAPSLOCK_DEDUP_WINDOW: Duration = Duration::from_millis(150);

pub const RECONNECT_BACKOFF_SECS: [u64; 6] = [1, 2, 4, 8, 16, 30];
pub const WAKE_RECONNECT_DEBOUNCE: Duration = Duration::from_millis(500);
pub const WAKE_RECONNECT_MIN_GAP: Duration = Duration::from_millis(1500);

/// Pure, deterministic exponential backoff and wake/network acceleration controller for
/// background KVM auto-reconnect (`1s -> 2s -> 4s -> 8s -> 16s -> 30s`, capped at `30s`).
#[derive(Debug, Default, Clone)]
pub struct KvmReconnectBackoff {
    step: usize,
    next_attempt_at: Option<Instant>,
    last_wake_accel_at: Option<Instant>,
    in_flight: bool,
    ever_connected: bool,
}

impl KvmReconnectBackoff {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn reset(&mut self) {
        self.step = 0;
        self.next_attempt_at = None;
        self.last_wake_accel_at = None;
        self.in_flight = false;
        self.ever_connected = false;
    }

    pub fn mark_dialing(&mut self) {
        self.in_flight = true;
        self.next_attempt_at = None;
    }

    pub fn mark_connected(&mut self) {
        self.step = 0;
        self.next_attempt_at = None;
        self.last_wake_accel_at = None;
        self.in_flight = false;
        self.ever_connected = true;
    }

    /// Returns `true` once the session has successfully connected at least once (and has not been
    /// explicitly stopped or terminated by a fatal local/auth error).
    pub fn should_auto_reconnect(&self) -> bool {
        self.ever_connected
    }

    pub fn is_waiting(&self) -> bool {
        self.next_attempt_at.is_some() && !self.in_flight
    }

    pub fn is_in_flight(&self) -> bool {
        self.in_flight
    }

    /// Schedules the next background reconnect attempt according to `RECONNECT_BACKOFF_SECS`
    /// (`1s -> 2s -> 4s -> 8s -> 16s -> 30s`) and returns the scheduled delay.
    pub fn schedule_next(&mut self, now: Instant) -> Duration {
        let secs = RECONNECT_BACKOFF_SECS[self.step.min(RECONNECT_BACKOFF_SECS.len() - 1)];
        let delay = Duration::from_secs(secs);
        self.step = (self.step + 1).min(RECONNECT_BACKOFF_SECS.len() - 1);
        self.next_attempt_at = Some(now + delay);
        self.in_flight = false;
        delay
    }

    pub fn remaining(&self, now: Instant) -> Option<Duration> {
        if self.in_flight {
            return None;
        }
        self.next_attempt_at.map(|at| at.saturating_duration_since(now))
    }

    pub fn is_due(&self, now: Instant) -> bool {
        !self.in_flight && self.next_attempt_at.is_some_and(|at| now >= at)
    }

    /// Atomically consumes a due reconnect deadline and marks a single-flight attempt in progress.
    pub fn take_due(&mut self, now: Instant) -> bool {
        if !self.is_due(now) {
            return false;
        }
        self.next_attempt_at = None;
        self.in_flight = true;
        true
    }

    /// Accelerates a waiting backoff reconnect on wake / `NWPathMonitor` network change with
    /// `500ms` debounce and a `1500ms` minimum gap throttle to prevent reconnect storms.
    /// Resets the backoff step to `0` (`1s`) for fast post-wake recovery.
    pub fn on_wake_or_network_change(&mut self, now: Instant) -> bool {
        let Some(existing) = self.next_attempt_at else {
            return false;
        };
        if !self.ever_connected || self.in_flight {
            return false;
        }
        if let Some(prev) = self.last_wake_accel_at {
            if now.saturating_duration_since(prev) < WAKE_RECONNECT_MIN_GAP {
                return false;
            }
        }
        self.last_wake_accel_at = Some(now);
        self.step = 0;
        let accelerated = now + WAKE_RECONNECT_DEBOUNCE;
        self.next_attempt_at = Some(existing.min(accelerated));
        true
    }
}

/// Returns `true` when a `SessionEvent::SessionError` message represents an explicit auth,
/// permission, rejection, or configuration failure that must NOT trigger silent auto-reconnect.
pub fn is_fatal_kvm_session_error(message: &str) -> bool {
    let lower = message.trim().to_ascii_lowercase();
    if lower.is_empty() {
        return false;
    }
    const FATAL_PATTERNS: &[&str] = &[
        "password",
        "permission",
        "denied",
        "not allowed",
        "unauthorized",
        "forbidden",
        "rejected",
        "dismissed",
        "closed manually",
        "closed by the peer",
        "whitelist",
        "verification",
        "2fa",
        "two-factor",
        "invalid id",
        "id does not exist",
        "doesn't exist",
        "do not connect to yourself",
        "key mismatch",
        "invalid key",
        "public key",
        "no displays",
        "accessibility",
        "peer_unsupported",
        "not supported",
    ];
    FATAL_PATTERNS.iter().any(|p| lower.contains(p))
}

pub const MIN_CORNER_DEADZONE_PX: u32 = 0;
pub const MAX_CORNER_DEADZONE_PX: u32 = 300;
pub const MIN_EDGE_PUSH_THRESHOLD_PX: u32 = 1;
pub const MAX_EDGE_PUSH_THRESHOLD_PX: u32 = 200;
pub const MIN_DWELL_MS: u64 = 0;
pub const MAX_DWELL_MS: u64 = 2000;
pub const MIN_SCROLL_MULTIPLIER: f32 = 0.25;
pub const MAX_SCROLL_MULTIPLIER: f32 = 4.0;
const RETURN_WARP_INWARD_PX: i32 = 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum KvmStatus {
    Idle,
    Connecting,
    ActiveLocal,
    ActiveRemote,
    Paused,
    Error,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum KvmFocus {
    Local,
    Remote,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KvmHotkeyConfig {
    pub keycode: u16,
    #[serde(default)]
    pub control: bool,
    #[serde(default)]
    pub option: bool,
    #[serde(default)]
    pub command: bool,
    #[serde(default)]
    pub shift: bool,
}

impl KvmHotkeyConfig {
    /// Rejects `⌃⌥⌘Esc` and bare `Esc` so user config can never override hard local escape.
    #[inline]
    pub fn is_forbidden_escape(&self) -> bool {
        if self.keycode != VK_ESCAPE {
            return false;
        }
        let is_hard_combo = self.control && self.option && self.command;
        let is_bare_esc = !self.control && !self.option && !self.command && !self.shift;
        is_hard_combo || is_bare_esc
    }

    pub fn validate(&self) -> Result<(), &'static str> {
        if self.is_forbidden_escape() {
            return Err("hotkey_reserved_for_hard_escape");
        }
        Ok(())
    }

    #[inline]
    pub fn cg_flags_mask(&self) -> u64 {
        let mut mask = 0u64;
        if self.control {
            mask |= CG_FLAG_CONTROL;
        }
        if self.option {
            mask |= CG_FLAG_ALTERNATE;
        }
        if self.command {
            mask |= CG_FLAG_COMMAND;
        }
        if self.shift {
            mask |= CG_FLAG_SHIFT;
        }
        mask
    }
}

pub fn edge_to_str(edge: KvmEdge) -> &'static str {
    match edge {
        KvmEdge::KVM_EDGE_LEFT => "left",
        KvmEdge::KVM_EDGE_RIGHT => "right",
        KvmEdge::KVM_EDGE_TOP => "top",
        KvmEdge::KVM_EDGE_BOTTOM => "bottom",
        KvmEdge::KVM_EDGE_UNSPECIFIED => "right",
    }
}

pub fn str_to_edge(s: &str) -> KvmEdge {
    match s.trim().to_ascii_lowercase().as_str() {
        "left" => KvmEdge::KVM_EDGE_LEFT,
        "right" => KvmEdge::KVM_EDGE_RIGHT,
        "top" => KvmEdge::KVM_EDGE_TOP,
        "bottom" => KvmEdge::KVM_EDGE_BOTTOM,
        _ => KvmEdge::KVM_EDGE_RIGHT,
    }
}

#[inline]
pub fn opposite_edge(edge: KvmEdge) -> KvmEdge {
    match edge {
        KvmEdge::KVM_EDGE_LEFT => KvmEdge::KVM_EDGE_RIGHT,
        KvmEdge::KVM_EDGE_RIGHT => KvmEdge::KVM_EDGE_LEFT,
        KvmEdge::KVM_EDGE_TOP => KvmEdge::KVM_EDGE_BOTTOM,
        KvmEdge::KVM_EDGE_BOTTOM => KvmEdge::KVM_EDGE_TOP,
        KvmEdge::KVM_EDGE_UNSPECIFIED => KvmEdge::KVM_EDGE_UNSPECIFIED,
    }
}

mod serde_kvm_edge {
    use super::{edge_to_str, str_to_edge};
    use base::message_proto::KvmEdge;
    use serde::{Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(edge: &KvmEdge, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(edge_to_str(*edge))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(deserializer: D) -> Result<KvmEdge, D::Error> {
        let s = String::deserialize(deserializer)?;
        Ok(str_to_edge(&s))
    }
}

fn default_edge() -> KvmEdge {
    KvmEdge::KVM_EDGE_RIGHT
}
fn default_true() -> bool {
    true
}
fn default_deadzone() -> u32 {
    DEFAULT_CORNER_DEADZONE_PX
}
fn default_push_threshold() -> u32 {
    DEFAULT_EDGE_PUSH_THRESHOLD_PX
}
fn default_dwell_ms() -> u64 {
    DEFAULT_EDGE_DWELL_MS
}
fn default_scroll_multiplier() -> f32 {
    1.0
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KvmLayoutConfig {
    #[serde(default)]
    pub target_display_id: Option<u32>,
    #[serde(default = "default_edge", with = "serde_kvm_edge")]
    pub edge: KvmEdge,
    #[serde(default = "default_true")]
    pub edge_switch_enabled: bool,
    #[serde(default = "default_deadzone")]
    pub corner_deadzone_px: u32,
    #[serde(default = "default_push_threshold")]
    pub edge_push_threshold_px: u32,
    #[serde(default = "default_dwell_ms")]
    pub dwell_ms: u64,
    #[serde(default)]
    pub toggle_hotkey: Option<KvmHotkeyConfig>,
    #[serde(default)]
    pub scroll_invert: bool,
    #[serde(default = "default_scroll_multiplier")]
    pub scroll_multiplier: f32,
}

impl Default for KvmLayoutConfig {
    fn default() -> Self {
        Self {
            target_display_id: None,
            edge: KvmEdge::KVM_EDGE_RIGHT,
            edge_switch_enabled: true,
            corner_deadzone_px: DEFAULT_CORNER_DEADZONE_PX,
            edge_push_threshold_px: DEFAULT_EDGE_PUSH_THRESHOLD_PX,
            dwell_ms: DEFAULT_EDGE_DWELL_MS,
            toggle_hotkey: None,
            scroll_invert: false,
            scroll_multiplier: 1.0,
        }
    }
}

impl KvmLayoutConfig {
    pub fn sanitized(mut self) -> Self {
        if self.edge == KvmEdge::KVM_EDGE_UNSPECIFIED {
            self.edge = KvmEdge::KVM_EDGE_RIGHT;
        }
        self.corner_deadzone_px = self
            .corner_deadzone_px
            .clamp(MIN_CORNER_DEADZONE_PX, MAX_CORNER_DEADZONE_PX);
        self.edge_push_threshold_px = self
            .edge_push_threshold_px
            .clamp(MIN_EDGE_PUSH_THRESHOLD_PX, MAX_EDGE_PUSH_THRESHOLD_PX);
        self.dwell_ms = self.dwell_ms.clamp(MIN_DWELL_MS, MAX_DWELL_MS);
        if !self.scroll_multiplier.is_finite() {
            self.scroll_multiplier = 1.0;
        } else {
            self.scroll_multiplier = self
                .scroll_multiplier
                .clamp(MIN_SCROLL_MULTIPLIER, MAX_SCROLL_MULTIPLIER);
        }
        if let Some(ref hk) = self.toggle_hotkey {
            if hk.is_forbidden_escape() {
                self.toggle_hotkey = None;
            }
        }
        self
    }

    pub fn edge_trigger_config(&self) -> Option<EdgeTriggerConfig> {
        if !self.edge_switch_enabled || self.edge == KvmEdge::KVM_EDGE_UNSPECIFIED {
            return None;
        }
        Some(EdgeTriggerConfig {
            target_display_id: self.target_display_id,
            edge: self.edge,
            corner_deadzone_px: self.corner_deadzone_px,
            edge_push_threshold_px: self.edge_push_threshold_px,
            dwell_ms: self.dwell_ms,
        })
    }
}

pub fn parse_peer_layouts_json(raw: &str) -> HashMap<String, KvmLayoutConfig> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return HashMap::new();
    }
    serde_json::from_str::<HashMap<String, KvmLayoutConfig>>(trimmed)
        .map(|m| m.into_iter().map(|(k, v)| (k, v.sanitized())).collect())
        .unwrap_or_default()
}

pub fn serialize_peer_layouts_json(map: &HashMap<String, KvmLayoutConfig>) -> String {
    serde_json::to_string(map).unwrap_or_default()
}

fn read_raw_peer_layouts_json() -> String {
    let local = LocalConfig::get_option(keys::OPTION_VIBE_KVM_CONFIG_JSON);
    if !local.trim().is_empty() {
        return local;
    }
    Config::get_option(keys::OPTION_VIBE_KVM_CONFIG_JSON)
}

pub fn load_layout_for_peer(peer_id: &str) -> KvmLayoutConfig {
    let raw = read_raw_peer_layouts_json();
    let mut map = parse_peer_layouts_json(&raw);
    map.remove(peer_id).unwrap_or_default().sanitized()
}

pub fn save_layout_for_peer(peer_id: &str, layout: &KvmLayoutConfig) {
    if peer_id.trim().is_empty() {
        return;
    }
    let raw = read_raw_peer_layouts_json();
    let mut map = parse_peer_layouts_json(&raw);
    map.insert(peer_id.to_owned(), layout.clone().sanitized());
    LocalConfig::set_option(
        keys::OPTION_VIBE_KVM_CONFIG_JSON.to_owned(),
        serialize_peer_layouts_json(&map),
    );
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KvmDisplayJson {
    pub display_id: u32,
    pub x: i32,
    pub y: i32,
    pub width: u32,
    pub height: u32,
    pub is_primary: bool,
}

impl From<&DisplayRect> for KvmDisplayJson {
    fn from(r: &DisplayRect) -> Self {
        Self {
            display_id: r.display_id,
            x: r.x,
            y: r.y,
            width: r.width,
            height: r.height,
            is_primary: r.is_primary,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KvmStateSnapshot {
    pub name: String,
    pub status: KvmStatus,
    pub peer_id: String,
    pub peer_name: String,
    pub focus: KvmFocus,
    pub route: String,
    pub rtt_ms: Option<u32>,
    pub local_displays: Vec<KvmDisplayJson>,
    pub remote_displays: Vec<KvmDisplayJson>,
    pub layout: KvmLayoutConfig,
    pub error_code: Option<String>,
    pub error_message: Option<String>,
    pub needs_password: bool,
    #[serde(default)]
    pub last_focus_reason: Option<String>,
    #[serde(default)]
    pub drag_progress: Option<KvmDragProgressJson>,
}

impl KvmStateSnapshot {
    pub fn to_json_string(&self) -> String {
        serde_json::to_string(self).unwrap_or_else(|_| {
            r#"{"name":"kvm_state","status":"idle","focus":"local"}"#.to_owned()
        })
    }
}

/// Pure Rust mirror of the C++ Layer-1 hard local escape detector, shared for deterministic tests.
#[derive(Debug, Default, Clone)]
pub struct HardEscapeDetector {
    esc_times: [Option<Instant>; 2],
    esc_count: usize,
}

impl HardEscapeDetector {
    pub fn reset(&mut self) {
        self.esc_times = [None, None];
        self.esc_count = 0;
    }

    pub fn on_key_down(
        &mut self,
        keycode: u16,
        flags: u64,
        is_autorepeat: bool,
        now: Instant,
    ) -> bool {
        if is_autorepeat {
            return false;
        }
        if keycode != VK_ESCAPE {
            self.reset();
            return false;
        }
        if (flags & CG_HARD_ESCAPE_FLAGS) == CG_HARD_ESCAPE_FLAGS {
            self.reset();
            return true;
        }
        if (flags & CG_RELEVANT_MODIFIER_FLAGS) != 0 {
            return false;
        }
        if self.esc_count == 2 {
            if let Some(first) = self.esc_times[0] {
                if now.saturating_duration_since(first) <= TRIPLE_ESC_WINDOW {
                    self.reset();
                    return true;
                }
            }
            self.esc_times[0] = self.esc_times[1];
            self.esc_times[1] = Some(now);
            false
        } else {
            self.esc_times[self.esc_count] = Some(now);
            self.esc_count += 1;
            false
        }
    }
}

/// Encodes relative pointer delta for desktop-grade non-centering KVM movement.
pub fn encode_kvm_relative_move(dx: i32, dy: i32) -> Option<Message> {
    if dx == 0 && dy == 0 {
        return None;
    }
    let mut msg = Message::new();
    msg.set_mouse_event(MouseEvent {
        mask: MOUSE_TYPE_KVM_RELATIVE,
        x: dx,
        y: dy,
        ..Default::default()
    });
    Some(msg)
}

/// Encodes a macOS `CGMouseButton` down/up event matching `src/server/input_service.rs` (`mask >> 3`).
/// On `down == true`, populates `MouseEvent.modifiers` from `CGEventFlags` so controlled-side
/// `fix_modifiers` / `en.add_flag` preserves `Cmd+Click`, `Shift+Click`, `Option+Click`, and `Ctrl+Click`.
pub fn encode_mouse_button(button_number: i32, down: bool, flags: u64) -> Option<Message> {
    let button_bit = match button_number {
        0 => MOUSE_BUTTON_LEFT,
        1 => MOUSE_BUTTON_RIGHT,
        2 => MOUSE_BUTTON_WHEEL,
        3 => MOUSE_BUTTON_BACK,
        4 => MOUSE_BUTTON_FORWARD,
        _ => return None,
    };
    let evt_type = if down { MOUSE_TYPE_DOWN } else { MOUSE_TYPE_UP };
    let mut mouse_event = MouseEvent {
        mask: (button_bit << 3) | evt_type,
        ..Default::default()
    };
    if down {
        if (flags & CG_FLAG_ALTERNATE) != 0 {
            mouse_event.modifiers.push(ControlKey::Alt.into());
        }
        if (flags & CG_FLAG_SHIFT) != 0 {
            mouse_event.modifiers.push(ControlKey::Shift.into());
        }
        if (flags & CG_FLAG_CONTROL) != 0 {
            mouse_event.modifiers.push(ControlKey::Control.into());
        }
        if (flags & CG_FLAG_COMMAND) != 0 {
            mouse_event.modifiers.push(ControlKey::Meta.into());
        }
    }
    let mut msg = Message::new();
    msg.set_mouse_event(mouse_event);
    Some(msg)
}

#[inline]
fn scale_scroll_axis(delta: i32, invert: bool, multiplier: f32) -> i32 {
    if delta == 0 {
        return 0;
    }
    let mult = if multiplier.is_finite() {
        multiplier.clamp(MIN_SCROLL_MULTIPLIER, MAX_SCROLL_MULTIPLIER)
    } else {
        1.0
    };
    let mut scaled = (delta as f64 * mult as f64).round();
    if scaled == 0.0 {
        scaled = if delta > 0 { 1.0 } else { -1.0 };
    }
    let clamped = scaled.clamp(i32::MIN as f64 + 1.0, i32::MAX as f64) as i32;
    if invert {
        clamped.saturating_neg()
    } else {
        clamped
    }
}

/// Applies user scroll inversion & multiplier calibration, then encodes via K1's sign-calibrated encoder.
pub fn encode_kvm_scroll(raw: RawMacScrollEvent, invert: bool, multiplier: f32) -> Option<Message> {
    let calibrated = RawMacScrollEvent {
        point_delta_x: scale_scroll_axis(raw.point_delta_x, invert, multiplier),
        point_delta_y: scale_scroll_axis(raw.point_delta_y, invert, multiplier),
        is_continuous: raw.is_continuous,
        scroll_phase: raw.scroll_phase,
        momentum_phase: raw.momentum_phase,
        is_direction_inverted: raw.is_direction_inverted ^ invert,
    };
    let evt = encode_macos_scroll_event(calibrated)?;
    let mut msg = Message::new();
    msg.set_mouse_event(evt);
    Some(msg)
}

/// Encodes a raw macOS virtual keycode in `KeyboardMode::Map`.
pub fn encode_map_key_event(keycode: u16, down: bool) -> Message {
    let mut ke = KeyEvent::new();
    ke.mode = KeyboardMode::Map.into();
    ke.set_chr(keycode as u32);
    ke.down = down;
    let mut msg = Message::new();
    msg.set_key_event(ke);
    msg
}

/// Decodes macOS `kCGEventFlagsChanged` into `Some(down)` for modifier keys (excluding CapsLock,
/// which is emitted as a deduped tap so `handle_remote_capslock_tap` works cleanly).
pub fn decode_modifier_flags_changed(keycode: u16, flags: u64) -> Option<bool> {
    if keycode == VK_FUNCTION {
        return Some((flags & CG_FLAG_SECONDARY_FN) != 0);
    }
    let (generic_mask, this_dev_mask, pair_dev_mask) = match keycode {
        VK_SHIFT => (
            CG_FLAG_SHIFT,
            NX_DEVICELSHIFTKEYMASK,
            NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK,
        ),
        VK_RIGHT_SHIFT => (
            CG_FLAG_SHIFT,
            NX_DEVICERSHIFTKEYMASK,
            NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK,
        ),
        VK_CONTROL => (
            CG_FLAG_CONTROL,
            NX_DEVICELCTLKEYMASK,
            NX_DEVICELCTLKEYMASK | NX_DEVICERCTLKEYMASK,
        ),
        VK_RIGHT_CONTROL => (
            CG_FLAG_CONTROL,
            NX_DEVICERCTLKEYMASK,
            NX_DEVICELCTLKEYMASK | NX_DEVICERCTLKEYMASK,
        ),
        VK_OPTION => (
            CG_FLAG_ALTERNATE,
            NX_DEVICELALTKEYMASK,
            NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK,
        ),
        VK_RIGHT_OPTION => (
            CG_FLAG_ALTERNATE,
            NX_DEVICERALTKEYMASK,
            NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK,
        ),
        VK_COMMAND => (
            CG_FLAG_COMMAND,
            NX_DEVICELCMDKEYMASK,
            NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK,
        ),
        VK_RIGHT_COMMAND => (
            CG_FLAG_COMMAND,
            NX_DEVICERCMDKEYMASK,
            NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK,
        ),
        _ => return None,
    };

    if (flags & generic_mask) == 0 {
        return Some(false);
    }
    if (flags & pair_dev_mask) != 0 {
        Some((flags & this_dev_mask) != 0)
    } else {
        // Fallback for synthetic events that only set the generic CGEventFlags bit.
        Some(true)
    }
}

pub fn make_enter_remote_msg(
    entry_edge: KvmEdge,
    axis_ratio: f32,
    return_edge: KvmEdge,
    corner_deadzone_px: u32,
    edge_push_threshold_px: u32,
) -> Message {
    make_enter_remote_msg_with_drag(
        entry_edge,
        axis_ratio,
        return_edge,
        corner_deadzone_px,
        edge_push_threshold_px,
        false,
    )
}

pub fn make_enter_remote_msg_with_drag(
    entry_edge: KvmEdge,
    axis_ratio: f32,
    return_edge: KvmEdge,
    corner_deadzone_px: u32,
    edge_push_threshold_px: u32,
    dragging_files: bool,
) -> Message {
    let enter = KvmEnterRemote {
        entry_edge: entry_edge.into(),
        axis_ratio: axis_ratio.clamp(0.0, 1.0),
        return_edge: return_edge.into(),
        corner_deadzone_px,
        edge_push_threshold_px,
        dragging_files,
        ..Default::default()
    };
    let mut ctrl = KvmControl::new();
    ctrl.union = Some(kvm_control::Union::EnterRemote(enter));
    let mut misc = Misc::new();
    misc.set_kvm_control(ctrl);
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

pub fn make_leave_remote_msg() -> Message {
    let mut ctrl = KvmControl::new();
    ctrl.union = Some(kvm_control::Union::LeaveRemote(true));
    let mut misc = Misc::new();
    misc.set_kvm_control(ctrl);
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

pub fn make_heartbeat_probe_msg(probe_id: i64) -> Message {
    let mut msg = Message::new();
    msg.set_test_delay(TestDelay {
        time: probe_id,
        from_client: true,
        ..Default::default()
    });
    msg
}

/// Computes an unobtrusive local park anchor on the right border shifted up from the bottom corner
/// (avoiding macOS stock bottom-right Quick Note Hot Corner, bottom auto-hide Dock, top menu bar,
/// and IDE/browser content at screen center) in case WindowServer ignores background cursor hide.
pub fn compute_park_point(
    displays: &[DisplayRect],
    target_display_id: Option<u32>,
) -> (f64, f64) {
    let picked = target_display_id
        .and_then(|id| {
            displays
                .iter()
                .find(|d| d.is_valid() && d.display_id == id)
        })
        .or_else(|| displays.iter().find(|d| d.is_valid() && d.is_primary))
        .or_else(|| displays.iter().find(|d| d.is_valid()));

    match picked {
        Some(d) => {
            let y_offset = ((d.height as i64) / 4).min(80);
            ((d.right() - 1) as f64, (d.bottom() - 1 - y_offset) as f64)
        }
        None => (0.0, 0.0),
    }
}

/// Computes the local return warp point on `local_edge` nudged 2px inward so the cursor
/// never immediately re-triggers the outward edge push.
pub fn compute_return_warp_point(
    displays: &[DisplayRect],
    target_display_id: Option<u32>,
    local_edge: KvmEdge,
    corner_deadzone_px: u32,
    axis_ratio: f32,
) -> Option<(f64, f64)> {
    let (ex, ey) = ratio_to_entry_pos(
        displays,
        target_display_id,
        local_edge,
        corner_deadzone_px,
        axis_ratio,
    )?;
    let (nx, ny) = match local_edge {
        KvmEdge::KVM_EDGE_LEFT => (ex.saturating_add(RETURN_WARP_INWARD_PX), ey),
        KvmEdge::KVM_EDGE_RIGHT => (ex.saturating_sub(RETURN_WARP_INWARD_PX), ey),
        KvmEdge::KVM_EDGE_TOP => (ex, ey.saturating_add(RETURN_WARP_INWARD_PX)),
        KvmEdge::KVM_EDGE_BOTTOM => (ex, ey.saturating_sub(RETURN_WARP_INWARD_PX)),
        KvmEdge::KVM_EDGE_UNSPECIFIED => (ex, ey),
    };
    let containing = displays
        .iter()
        .find(|d| d.is_valid() && d.contains(ex as i64, ey as i64));
    let (cx, cy) = match containing {
        Some(d) => d.clamp_point(nx as i64, ny as i64),
        None => (nx, ny),
    };
    Some((cx as f64, cy as f64))
}

#[derive(Debug, Clone, PartialEq)]
pub enum KvmAction {
    SetNativeModeRemote {
        park_x: f64,
        park_y: f64,
    },
    SetNativeModeLocal {
        warp_x: f64,
        warp_y: f64,
        do_warp: bool,
    },
    SetNativeToggleHotkey(Option<KvmHotkeyConfig>),
    SendPeerMessage(Message),
    EmitState,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FocusTarget {
    Toggle,
    Local,
    Remote,
}

#[derive(Debug)]
pub struct KvmStateMachine {
    status: KvmStatus,
    peer_id: String,
    peer_name: String,
    route: String,
    rtt_ms: Option<u32>,
    local_displays: Vec<DisplayRect>,
    remote_displays: Vec<DisplayRect>,
    layout: KvmLayoutConfig,
    error_code: Option<String>,
    error_message: Option<String>,
    needs_password: bool,
    last_focus_reason: Option<String>,
    drag_progress: Option<KvmDragProgressJson>,

    pointer: KvmPointerState,
    last_local_pos: Option<(i32, i32)>,
    pressed_keys: BTreeSet<u16>,
    pressed_buttons: BTreeSet<i32>,
    active_remote_dock_swipe_motion: Option<u32>,
    last_capslock_tap: Option<Instant>,

    // Layer 2 heartbeat watchdog state (active while status == ActiveRemote).
    next_probe_id: i64,
    in_flight_probes: HashMap<i64, Instant>,
    last_heartbeat_sent: Option<Instant>,
    last_peer_activity: Option<Instant>,
}

impl Default for KvmStateMachine {
    fn default() -> Self {
        Self::new(Vec::new())
    }
}

impl KvmStateMachine {
    pub fn new(local_displays: Vec<DisplayRect>) -> Self {
        Self {
            status: KvmStatus::Idle,
            peer_id: String::new(),
            peer_name: String::new(),
            route: String::new(),
            rtt_ms: None,
            local_displays,
            remote_displays: Vec::new(),
            layout: KvmLayoutConfig::default(),
            error_code: None,
            error_message: None,
            needs_password: false,
            last_focus_reason: None,
            drag_progress: None,
            pointer: KvmPointerState::default(),
            last_local_pos: None,
            pressed_keys: BTreeSet::new(),
            pressed_buttons: BTreeSet::new(),
            active_remote_dock_swipe_motion: None,
            last_capslock_tap: None,
            next_probe_id: 1,
            in_flight_probes: HashMap::new(),
            last_heartbeat_sent: None,
            last_peer_activity: None,
        }
    }

    pub fn status(&self) -> KvmStatus {
        self.status
    }

    pub fn peer_id(&self) -> &str {
        &self.peer_id
    }

    pub fn layout(&self) -> &KvmLayoutConfig {
        &self.layout
    }

    pub fn local_displays(&self) -> &[DisplayRect] {
        &self.local_displays
    }

    pub fn set_drag_progress(&mut self, progress: Option<KvmDragProgressJson>) -> Vec<KvmAction> {
        if self.drag_progress != progress {
            self.drag_progress = progress;
            vec![KvmAction::EmitState]
        } else {
            Vec::new()
        }
    }

    pub fn snapshot(&self) -> KvmStateSnapshot {
        KvmStateSnapshot {
            name: "kvm_state".to_owned(),
            status: self.status,
            peer_id: self.peer_id.clone(),
            peer_name: self.peer_name.clone(),
            focus: if self.status == KvmStatus::ActiveRemote {
                KvmFocus::Remote
            } else {
                KvmFocus::Local
            },
            route: self.route.clone(),
            rtt_ms: self.rtt_ms,
            local_displays: self
                .local_displays
                .iter()
                .map(KvmDisplayJson::from)
                .collect(),
            remote_displays: self
                .remote_displays
                .iter()
                .map(KvmDisplayJson::from)
                .collect(),
            layout: self.layout.clone(),
            error_code: self.error_code.clone(),
            error_message: self.error_message.clone(),
            needs_password: self.needs_password,
            last_focus_reason: self.last_focus_reason.clone(),
            drag_progress: self.drag_progress.clone(),
        }
    }

    pub fn set_local_displays(&mut self, displays: Vec<DisplayRect>) -> Vec<KvmAction> {
        self.local_displays = displays;
        self.pointer.reset();
        self.last_local_pos = None;
        vec![KvmAction::EmitState]
    }

    pub fn set_remote_displays(&mut self, displays: Vec<DisplayRect>, now: Instant) -> Vec<KvmAction> {
        self.remote_displays = displays;
        if self.status == KvmStatus::ActiveRemote {
            self.last_peer_activity = Some(now);
        }
        vec![KvmAction::EmitState]
    }

    pub fn set_route(&mut self, route: String) -> Vec<KvmAction> {
        if self.route != route {
            self.route = route;
            vec![KvmAction::EmitState]
        } else {
            Vec::new()
        }
    }

    pub fn set_rtt_ms(&mut self, rtt_ms: u32) -> Vec<KvmAction> {
        let clamped = rtt_ms.min(60_000);
        if self.rtt_ms != Some(clamped) {
            self.rtt_ms = Some(clamped);
            vec![KvmAction::EmitState]
        } else {
            Vec::new()
        }
    }

    pub fn set_needs_password(&mut self, needs: bool) -> Vec<KvmAction> {
        if self.needs_password != needs {
            self.needs_password = needs;
            vec![KvmAction::EmitState]
        } else {
            Vec::new()
        }
    }

    pub fn start_connecting(
        &mut self,
        peer_id: String,
        peer_name: String,
        layout: KvmLayoutConfig,
        local_displays: Vec<DisplayRect>,
    ) -> Vec<KvmAction> {
        let mut actions = Vec::new();
        if self.status == KvmStatus::ActiveRemote {
            self.leave_remote_internal(false, None, &mut actions);
        }
        self.status = KvmStatus::Connecting;
        self.peer_id = peer_id;
        self.peer_name = peer_name;
        self.route.clear();
        self.rtt_ms = None;
        self.local_displays = local_displays;
        self.remote_displays.clear();
        self.layout = layout.sanitized();
        self.error_code = None;
        self.error_message = None;
        self.needs_password = false;
        self.last_focus_reason = None;
        self.drag_progress = None;
        self.pointer.reset();
        self.last_local_pos = None;
        self.clear_heartbeat();
        actions.push(KvmAction::SetNativeToggleHotkey(None));
        actions.push(KvmAction::EmitState);
        actions
    }

    pub fn on_connected(
        &mut self,
        peer_name: String,
        remote_displays: Vec<DisplayRect>,
    ) -> Vec<KvmAction> {
        if !peer_name.is_empty() {
            self.peer_name = peer_name;
        }
        if !remote_displays.is_empty() {
            self.remote_displays = remote_displays;
        }
        self.needs_password = false;
        self.error_code = None;
        self.error_message = None;
        self.last_focus_reason = None;
        self.pointer.reset();
        self.last_local_pos = None;
        self.status = KvmStatus::ActiveLocal;
        vec![
            KvmAction::SetNativeToggleHotkey(self.layout.toggle_hotkey.clone()),
            KvmAction::EmitState,
        ]
    }

    pub fn on_local_mouse_move(
        &mut self,
        x: i32,
        y: i32,
        dx: i32,
        dy: i32,
        now: Instant,
    ) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveLocal {
            return Vec::new();
        }
        let Some(trigger_cfg) = self.layout.edge_trigger_config() else {
            self.pointer.reset();
            self.last_local_pos = None;
            return Vec::new();
        };
        let Some((prev_x, prev_y)) = self.last_local_pos else {
            self.last_local_pos = Some((x, y));
            return Vec::new();
        };
        let outcome = self.pointer.step_relative_move(
            prev_x,
            prev_y,
            dx,
            dy,
            &self.local_displays,
            Some(&trigger_cfg),
            now,
        );
        // If real OS cursor jumped away from prev+delta (e.g. after a local drag whose *MouseDragged
        // events are intentionally skipped, window snap, app warp, or dropped events), last_local_pos
        // is stale: reset edge accumulator and re-anchor to the live OS coordinate without switching.
        if (x - outcome.new_x).abs() > 4 || (y - outcome.new_y).abs() > 4 {
            self.pointer.reset();
            self.last_local_pos = Some((x, y));
            return Vec::new();
        }
        if let Some(trig) = outcome.edge_trigger {
            self.enter_remote_internal(trig.axis_ratio, now, false)
        } else {
            self.last_local_pos = Some((x, y));
            Vec::new()
        }
    }

    pub fn on_local_pointer_reset(&mut self) {
        self.pointer.reset();
        self.last_local_pos = None;
    }

    /// Evaluates open-edge crossing during local left-mouse dragging WITHOUT switching focus yet,
    /// allowing the caller to probe `NSPasteboardNameDrag` before disturbing local window drags.
    pub fn on_local_mouse_drag(
        &mut self,
        x: i32,
        y: i32,
        dx: i32,
        dy: i32,
        now: Instant,
    ) -> Option<f32> {
        if self.status != KvmStatus::ActiveLocal {
            return None;
        }
        let Some(trigger_cfg) = self.layout.edge_trigger_config() else {
            self.pointer.reset();
            self.last_local_pos = None;
            return None;
        };
        let Some((prev_x, prev_y)) = self.last_local_pos else {
            self.last_local_pos = Some((x, y));
            return None;
        };
        let outcome = self.pointer.step_relative_move(
            prev_x,
            prev_y,
            dx,
            dy,
            &self.local_displays,
            Some(&trigger_cfg),
            now,
        );
        if (x - outcome.new_x).abs() > 8 || (y - outcome.new_y).abs() > 8 {
            self.pointer.reset();
            self.last_local_pos = Some((x, y));
            return None;
        }
        self.last_local_pos = Some((x, y));
        outcome.edge_trigger.map(|trig| trig.axis_ratio)
    }

    pub fn enter_remote_with_drag(&mut self, axis_ratio: f32, now: Instant) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveLocal {
            return Vec::new();
        }
        self.enter_remote_internal(axis_ratio, now, true)
    }

    pub fn on_remote_mouse_move(&mut self, dx: i32, dy: i32) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        encode_kvm_relative_move(dx, dy)
            .map(|m| vec![KvmAction::SendPeerMessage(m)])
            .unwrap_or_default()
    }

    pub fn on_remote_mouse_button(
        &mut self,
        button_number: i32,
        down: bool,
        flags: u64,
    ) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        let Some(msg) = encode_mouse_button(button_number, down, flags) else {
            return Vec::new();
        };
        if down {
            self.pressed_buttons.insert(button_number);
        } else {
            self.pressed_buttons.remove(&button_number);
        }
        vec![KvmAction::SendPeerMessage(msg)]
    }

    pub fn on_remote_scroll(&mut self, raw: RawMacScrollEvent) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        encode_kvm_scroll(raw, self.layout.scroll_invert, self.layout.scroll_multiplier)
            .map(|m| vec![KvmAction::SendPeerMessage(m)])
            .unwrap_or_default()
    }

    pub fn on_remote_dock_swipe(
        &mut self,
        raw: RawMacDockSwipeEvent,
        os_major: u32,
        natural_scrolling: bool,
    ) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        let Some(canon) = normalize_dock_swipe_to_canonical(raw, os_major, natural_scrolling)
        else {
            return Vec::new();
        };
        match canon.phase {
            KVM_DOCK_SWIPE_PHASE_BEGAN | KVM_DOCK_SWIPE_PHASE_CHANGED => {
                self.active_remote_dock_swipe_motion = Some(canon.motion);
            }
            KVM_DOCK_SWIPE_PHASE_ENDED | KVM_DOCK_SWIPE_PHASE_CANCELLED => {
                self.active_remote_dock_swipe_motion = None;
            }
            _ => {}
        }
        vec![KvmAction::SendPeerMessage(make_dock_swipe_msg(canon))]
    }

    pub fn on_remote_key_down(&mut self, keycode: u16) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        self.pressed_keys.insert(keycode);
        vec![KvmAction::SendPeerMessage(encode_map_key_event(
            keycode, true,
        ))]
    }

    pub fn on_remote_key_up(&mut self, keycode: u16) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        self.pressed_keys.remove(&keycode);
        vec![KvmAction::SendPeerMessage(encode_map_key_event(
            keycode, false,
        ))]
    }

    pub fn on_remote_flags_changed(
        &mut self,
        keycode: u16,
        flags: u64,
        now: Instant,
    ) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        if keycode == VK_CAPSLOCK {
            if let Some(prev) = self.last_capslock_tap {
                if now.saturating_duration_since(prev) < CAPSLOCK_DEDUP_WINDOW {
                    return Vec::new();
                }
            }
            self.last_capslock_tap = Some(now);
            return vec![
                KvmAction::SendPeerMessage(encode_map_key_event(VK_CAPSLOCK, true)),
                KvmAction::SendPeerMessage(encode_map_key_event(VK_CAPSLOCK, false)),
            ];
        }
        let Some(down) = decode_modifier_flags_changed(keycode, flags) else {
            return Vec::new();
        };
        if down {
            self.pressed_keys.insert(keycode);
        } else {
            self.pressed_keys.remove(&keycode);
        }
        vec![KvmAction::SendPeerMessage(encode_map_key_event(
            keycode, down,
        ))]
    }

    pub fn on_toggle_hotkey(&mut self, now: Instant) -> Vec<KvmAction> {
        self.switch_focus(FocusTarget::Toggle, now)
    }

    pub fn switch_focus(&mut self, target: FocusTarget, now: Instant) -> Vec<KvmAction> {
        match (self.status, target) {
            (KvmStatus::ActiveLocal, FocusTarget::Toggle | FocusTarget::Remote) => {
                self.enter_remote_internal(0.5, now, false)
            }
            (KvmStatus::ActiveRemote, FocusTarget::Toggle | FocusTarget::Local) => {
                let mut actions = Vec::new();
                self.leave_remote_internal(true, None, &mut actions);
                self.status = KvmStatus::ActiveLocal;
                self.last_focus_reason = Some("manual".to_owned());
                actions.push(KvmAction::EmitState);
                actions
            }
            _ => Vec::new(),
        }
    }

    pub fn on_hard_escape(&mut self) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        let mut actions = Vec::new();
        self.leave_remote_internal(true, None, &mut actions);
        self.status = KvmStatus::ActiveLocal;
        self.last_focus_reason = Some("hard_escape".to_owned());
        actions.push(KvmAction::EmitState);
        actions
    }

    pub fn on_tap_disabled_fallback(&mut self) -> Vec<KvmAction> {
        let mut actions = Vec::new();
        if self.status == KvmStatus::ActiveRemote {
            self.leave_remote_internal(true, None, &mut actions);
            self.status = KvmStatus::ActiveLocal;
        } else {
            actions.push(KvmAction::SetNativeModeLocal {
                warp_x: 0.0,
                warp_y: 0.0,
                do_warp: false,
            });
        }
        self.error_code = Some("tap_disabled".to_owned());
        self.error_message = Some("CGEventTap disabled by system; returned to local".to_owned());
        self.last_focus_reason = Some("tap_disabled".to_owned());
        actions.push(KvmAction::EmitState);
        actions
    }

    pub fn compute_return_warp_for_peer_edge(&self, ret: &KvmEdgeReturn) -> Option<(f64, f64)> {
        let remote_ret_edge = ret
            .return_edge
            .enum_value()
            .unwrap_or(KvmEdge::KVM_EDGE_UNSPECIFIED);
        let local_edge = match opposite_edge(remote_ret_edge) {
            KvmEdge::KVM_EDGE_UNSPECIFIED => self.layout.edge,
            edge => edge,
        };
        compute_return_warp_point(
            &self.local_displays,
            self.layout.target_display_id,
            local_edge,
            self.layout.corner_deadzone_px,
            ret.axis_ratio,
        )
    }

    pub fn on_peer_edge_return(&mut self, ret: &KvmEdgeReturn) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        let warp = self.compute_return_warp_for_peer_edge(ret);
        let mut actions = Vec::new();
        self.leave_remote_internal(true, warp, &mut actions);
        self.status = KvmStatus::ActiveLocal;
        self.last_focus_reason = Some("edge".to_owned());
        actions.push(KvmAction::EmitState);
        actions
    }

    pub fn on_heartbeat_reply(&mut self, probe_id: i64, now: Instant) -> Vec<KvmAction> {
        if self.status == KvmStatus::ActiveRemote {
            self.last_peer_activity = Some(now);
        }
        if let Some(sent_at) = self.in_flight_probes.remove(&probe_id) {
            let rtt = now
                .saturating_duration_since(sent_at)
                .as_millis()
                .min(60_000) as u32;
            return self.set_rtt_ms(rtt);
        }
        Vec::new()
    }

    pub fn on_tick(&mut self, now: Instant) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        if let Some(last_ok) = self.last_peer_activity {
            if now.saturating_duration_since(last_ok) > HEARTBEAT_TIMEOUT {
                let mut actions = Vec::new();
                self.leave_remote_internal(true, None, &mut actions);
                self.status = KvmStatus::ActiveLocal;
                self.error_code = Some("heartbeat_timeout".to_owned());
                self.error_message = Some("Remote peer heartbeat timed out".to_owned());
                self.last_focus_reason = Some("heartbeat_timeout".to_owned());
                actions.push(KvmAction::EmitState);
                return actions;
            }
        }
        let should_send = match self.last_heartbeat_sent {
            Some(prev) => now.saturating_duration_since(prev) >= HEARTBEAT_INTERVAL,
            None => true,
        };
        if should_send {
            let probe_id = self.next_probe_id;
            self.next_probe_id = self.next_probe_id.saturating_add(1).max(1);
            self.last_heartbeat_sent = Some(now);
            // Prune stale probes so the map stays bounded.
            self.in_flight_probes
                .retain(|_, t| now.saturating_duration_since(*t) <= Duration::from_secs(5));
            self.in_flight_probes.insert(probe_id, now);
            return vec![KvmAction::SendPeerMessage(make_heartbeat_probe_msg(
                probe_id,
            ))];
        }
        Vec::new()
    }

    pub fn pause(&mut self) -> Vec<KvmAction> {
        if !matches!(self.status, KvmStatus::ActiveLocal | KvmStatus::ActiveRemote) {
            return Vec::new();
        }
        let mut actions = Vec::new();
        if self.status == KvmStatus::ActiveRemote {
            self.leave_remote_internal(true, None, &mut actions);
        }
        self.status = KvmStatus::Paused;
        self.pointer.reset();
        self.last_local_pos = None;
        actions.push(KvmAction::SetNativeToggleHotkey(None));
        actions.push(KvmAction::EmitState);
        actions
    }

    pub fn resume(&mut self) -> Vec<KvmAction> {
        if self.status != KvmStatus::Paused {
            return Vec::new();
        }
        self.status = KvmStatus::ActiveLocal;
        self.pointer.reset();
        self.last_local_pos = None;
        vec![
            KvmAction::SetNativeToggleHotkey(self.layout.toggle_hotkey.clone()),
            KvmAction::EmitState,
        ]
    }

    pub fn update_layout(&mut self, new_layout: KvmLayoutConfig) -> Vec<KvmAction> {
        let sanitized = new_layout.sanitized();
        let remote_return_changed = self.layout.edge != sanitized.edge
            || self.layout.corner_deadzone_px != sanitized.corner_deadzone_px
            || self.layout.edge_push_threshold_px != sanitized.edge_push_threshold_px;
        self.layout = sanitized;
        self.pointer.reset();
        self.last_local_pos = None;
        let mut actions = Vec::new();
        if self.status == KvmStatus::ActiveRemote && remote_return_changed {
            // Avoid leaving the controlled peer with a stale return_edge/deadzone/threshold
            // while keeping the underlying transport session alive.
            self.leave_remote_internal(true, None, &mut actions);
            self.status = KvmStatus::ActiveLocal;
        }
        if matches!(self.status, KvmStatus::ActiveLocal | KvmStatus::ActiveRemote) {
            actions.push(KvmAction::SetNativeToggleHotkey(
                self.layout.toggle_hotkey.clone(),
            ));
        }
        actions.push(KvmAction::EmitState);
        actions
    }

    pub fn on_error(&mut self, code: &str, message: String) -> Vec<KvmAction> {
        let mut actions = Vec::new();
        if self.status == KvmStatus::ActiveRemote {
            self.leave_remote_internal(false, None, &mut actions);
        } else {
            actions.push(KvmAction::SetNativeModeLocal {
                warp_x: 0.0,
                warp_y: 0.0,
                do_warp: false,
            });
        }
        self.status = KvmStatus::Error;
        self.error_code = Some(code.to_owned());
        self.error_message = Some(message);
        self.pointer.reset();
        self.last_local_pos = None;
        self.clear_heartbeat();
        actions.push(KvmAction::SetNativeToggleHotkey(None));
        actions.push(KvmAction::EmitState);
        actions
    }

    pub fn on_disconnected(&mut self, reason: Option<String>) -> Vec<KvmAction> {
        let mut actions = Vec::new();
        if self.status == KvmStatus::ActiveRemote {
            self.leave_remote_internal(false, None, &mut actions);
        } else {
            actions.push(KvmAction::SetNativeModeLocal {
                warp_x: 0.0,
                warp_y: 0.0,
                do_warp: false,
            });
        }
        if self.status != KvmStatus::Idle && self.status != KvmStatus::Error {
            self.status = KvmStatus::Idle;
            self.error_code = Some("disconnected".to_owned());
            self.error_message = reason;
            self.last_focus_reason = Some("disconnected".to_owned());
        }
        self.needs_password = false;
        self.route.clear();
        self.rtt_ms = None;
        self.drag_progress = None;
        self.pointer.reset();
        self.last_local_pos = None;
        self.clear_heartbeat();
        actions.push(KvmAction::SetNativeToggleHotkey(None));
        actions.push(KvmAction::EmitState);
        actions
    }

    /// Transitions an active (or already reconnecting) session safely back to local control
    /// (`SetNativeModeLocal`) and enters `KvmStatus::Connecting` (`reconnecting`) while awaiting
    /// background exponential-backoff auto-reconnect after sleep / lid-close / network drop.
    pub fn on_reconnecting(&mut self, reason: Option<String>) -> Vec<KvmAction> {
        let mut actions = Vec::new();
        if self.status == KvmStatus::ActiveRemote {
            self.leave_remote_internal(false, None, &mut actions);
        } else {
            actions.push(KvmAction::SetNativeModeLocal {
                warp_x: 0.0,
                warp_y: 0.0,
                do_warp: false,
            });
        }
        self.status = KvmStatus::Connecting;
        self.error_code = Some("reconnecting".to_owned());
        self.error_message = reason;
        self.last_focus_reason = Some("reconnecting".to_owned());
        self.needs_password = false;
        self.route.clear();
        self.rtt_ms = None;
        self.drag_progress = None;
        self.pointer.reset();
        self.last_local_pos = None;
        self.clear_heartbeat();
        actions.push(KvmAction::SetNativeToggleHotkey(None));
        actions.push(KvmAction::EmitState);
        actions
    }

    /// Sends an immediate heartbeat probe when `ActiveRemote` receives a wake / network-change
    /// notification (throttled to at most once per 100ms).
    pub fn trigger_proactive_heartbeat(&mut self, now: Instant) -> Vec<KvmAction> {
        if self.status != KvmStatus::ActiveRemote {
            return Vec::new();
        }
        if let Some(prev) = self.last_heartbeat_sent {
            if now.saturating_duration_since(prev) < Duration::from_millis(100) {
                return Vec::new();
            }
        }
        let probe_id = self.next_probe_id;
        self.next_probe_id = self.next_probe_id.saturating_add(1).max(1);
        self.last_heartbeat_sent = Some(now);
        self.in_flight_probes
            .retain(|_, t| now.saturating_duration_since(*t) <= Duration::from_secs(5));
        self.in_flight_probes.insert(probe_id, now);
        vec![KvmAction::SendPeerMessage(make_heartbeat_probe_msg(
            probe_id,
        ))]
    }

    pub fn stop(&mut self) -> Vec<KvmAction> {
        let mut actions = Vec::new();
        if self.status == KvmStatus::ActiveRemote {
            self.leave_remote_internal(true, None, &mut actions);
        } else {
            actions.push(KvmAction::SetNativeModeLocal {
                warp_x: 0.0,
                warp_y: 0.0,
                do_warp: false,
            });
        }
        self.status = KvmStatus::Idle;
        self.peer_id.clear();
        self.peer_name.clear();
        self.route.clear();
        self.rtt_ms = None;
        self.remote_displays.clear();
        self.error_code = None;
        self.error_message = None;
        self.needs_password = false;
        self.last_focus_reason = None;
        self.drag_progress = None;
        self.pointer.reset();
        self.last_local_pos = None;
        self.clear_heartbeat();
        actions.push(KvmAction::SetNativeToggleHotkey(None));
        actions.push(KvmAction::EmitState);
        actions
    }

    fn enter_remote_internal(
        &mut self,
        axis_ratio: f32,
        now: Instant,
        dragging_files: bool,
    ) -> Vec<KvmAction> {
        let remote_entry = opposite_edge(self.layout.edge);
        let (park_x, park_y) =
            compute_park_point(&self.local_displays, self.layout.target_display_id);
        self.status = KvmStatus::ActiveRemote;
        self.error_code = None;
        self.error_message = None;
        self.last_focus_reason = None;
        self.pointer.reset();
        self.last_local_pos = None;
        self.pressed_keys.clear();
        self.pressed_buttons.clear();
        self.active_remote_dock_swipe_motion = None;
        if dragging_files {
            self.pressed_buttons.insert(0);
        }
        self.last_capslock_tap = None;
        self.last_peer_activity = Some(now);
        self.last_heartbeat_sent = None;
        self.in_flight_probes.clear();

        let enter_msg = make_enter_remote_msg_with_drag(
            remote_entry,
            axis_ratio,
            remote_entry,
            self.layout.corner_deadzone_px,
            self.layout.edge_push_threshold_px,
            dragging_files,
        );
        vec![
            KvmAction::SendPeerMessage(enter_msg),
            KvmAction::SetNativeModeRemote { park_x, park_y },
            KvmAction::EmitState,
        ]
    }

    fn leave_remote_internal(
        &mut self,
        send_peer_leave: bool,
        warp: Option<(f64, f64)>,
        actions: &mut Vec<KvmAction>,
    ) {
        let (warp_x, warp_y, do_warp) = match warp {
            Some((wx, wy)) => (wx, wy, true),
            None => (0.0, 0.0, false),
        };
        actions.push(KvmAction::SetNativeModeLocal {
            warp_x,
            warp_y,
            do_warp,
        });
        let held_keys: Vec<u16> = self.pressed_keys.iter().copied().collect();
        self.pressed_keys.clear();
        let held_buttons: Vec<i32> = self.pressed_buttons.iter().copied().collect();
        self.pressed_buttons.clear();
        let active_swipe_motion = self.active_remote_dock_swipe_motion.take();
        if send_peer_leave {
            if let Some(motion) = active_swipe_motion {
                actions.push(KvmAction::SendPeerMessage(make_dock_swipe_msg(
                    CanonicalDockSwipe {
                        motion,
                        phase: KVM_DOCK_SWIPE_PHASE_CANCELLED,
                        progress: 0.0,
                        velocity_x: 0.0,
                        velocity_y: 0.0,
                    },
                )));
            }
            for btn in held_buttons {
                if let Some(msg) = encode_mouse_button(btn, false, 0) {
                    actions.push(KvmAction::SendPeerMessage(msg));
                }
            }
            for code in held_keys {
                actions.push(KvmAction::SendPeerMessage(encode_map_key_event(
                    code, false,
                )));
            }
            actions.push(KvmAction::SendPeerMessage(make_leave_remote_msg()));
        }
        self.pointer.reset();
        self.last_local_pos = None;
        self.clear_heartbeat();
    }

    fn clear_heartbeat(&mut self) {
        self.last_heartbeat_sent = None;
        self.last_peer_activity = None;
        self.in_flight_probes.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        common::input::{MOUSE_TYPE_MASK, MOUSE_TYPE_TRACKPAD, MOUSE_TYPE_WHEEL},
        vibe_kvm::scroll::{CG_MOMENTUM_PHASE_CONTINUE, CG_SCROLL_PHASE_CHANGED},
    };
    use base::message_proto::message;

    fn dual_mac_mini_displays() -> Vec<DisplayRect> {
        vec![
            DisplayRect {
                display_id: 1,
                x: 0,
                y: 0,
                width: 1920,
                height: 1080,
                is_primary: true,
            },
            DisplayRect {
                display_id: 2,
                x: 1920,
                y: 0,
                width: 1920,
                height: 1080,
                is_primary: false,
            },
        ]
    }

    fn extract_peer_messages(actions: &[KvmAction]) -> Vec<&Message> {
        actions
            .iter()
            .filter_map(|a| match a {
                KvmAction::SendPeerMessage(m) => Some(m),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn full_state_machine_lifecycle_and_edge_switching() {
        let t0 = Instant::now();
        let mut sm = KvmStateMachine::new(dual_mac_mini_displays());
        assert_eq!(sm.status(), KvmStatus::Idle);

        // Idle -> Connecting
        let layout = KvmLayoutConfig {
            target_display_id: Some(2),
            edge: KvmEdge::KVM_EDGE_RIGHT,
            edge_switch_enabled: true,
            corner_deadzone_px: 60,
            edge_push_threshold_px: 12,
            dwell_ms: 70,
            toggle_hotkey: Some(KvmHotkeyConfig {
                keycode: 40, // kVK_ANSI_K
                control: true,
                option: true,
                command: false,
                shift: false,
            }),
            scroll_invert: false,
            scroll_multiplier: 1.0,
        };
        let a = sm.start_connecting(
            "peer-mbp".to_owned(),
            "MacBook Pro".to_owned(),
            layout,
            dual_mac_mini_displays(),
        );
        assert_eq!(sm.status(), KvmStatus::Connecting);
        assert!(a.iter().any(|x| matches!(x, KvmAction::EmitState)));

        // Connecting -> ActiveLocal
        let remote_displays = vec![DisplayRect {
            display_id: 10,
            x: 0,
            y: 0,
            width: 1728,
            height: 1117,
            is_primary: true,
        }];
        let a = sm.on_connected("MacBook Pro".to_owned(), remote_displays);
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        assert!(a
            .iter()
            .any(|x| matches!(x, KvmAction::SetNativeToggleHotkey(Some(_)))));

        // Internal seam between display 1 and display 2 MUST NOT trigger edge switch.
        assert!(sm.on_local_mouse_move(1919, 540, 0, 0, t0).is_empty());
        let seam = sm.on_local_mouse_move(1919, 540, 20, 0, t0 + Duration::from_millis(5));
        assert!(seam.is_empty());
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);

        // Corner deadzone on display 2's right edge (y=20 < 60) MUST NOT trigger.
        assert!(sm
            .on_local_mouse_move(3839, 20, 0, 0, t0 + Duration::from_millis(10))
            .is_empty());
        let corner = sm.on_local_mouse_move(3839, 20, 25, 0, t0 + Duration::from_millis(15));
        assert!(corner.is_empty());
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);

        // Push past right exterior edge of display 2 at y=540 -> ActiveRemote!
        assert!(sm
            .on_local_mouse_move(3839, 540, 0, 520, t0 + Duration::from_millis(20))
            .is_empty());
        let enter_actions = sm.on_local_mouse_move(3839, 540, 20, 0, t0 + Duration::from_millis(25));
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);
        assert!(enter_actions.iter().any(|a| matches!(
            a,
            KvmAction::SetNativeModeRemote { park_x, park_y }
            if (*park_x - 3839.0).abs() < 1.0 && (*park_y - 999.0).abs() < 1.0
        )));
        let sent = extract_peer_messages(&enter_actions);
        assert_eq!(sent.len(), 1);
        match &sent[0].union {
            Some(message::Union::Misc(misc)) => match &misc.union {
                Some(base::message_proto::misc::Union::KvmControl(ctrl)) => match &ctrl.union {
                    Some(kvm_control::Union::EnterRemote(er)) => {
                        assert_eq!(er.entry_edge.enum_value(), Ok(KvmEdge::KVM_EDGE_LEFT));
                        assert_eq!(er.return_edge.enum_value(), Ok(KvmEdge::KVM_EDGE_LEFT));
                        assert!((er.axis_ratio - 0.5).abs() < 0.02);
                    }
                    other => panic!("expected EnterRemote, got {other:?}"),
                },
                other => panic!("expected KvmControl, got {other:?}"),
            },
            other => panic!("expected Misc, got {other:?}"),
        }

        // Peer EdgeReturn from remote Left edge -> warps back to local Right edge nudged 2px inward!
        let ret = KvmEdgeReturn {
            return_edge: KvmEdge::KVM_EDGE_LEFT.into(),
            axis_ratio: 0.5,
            dragging_files: false,
            ..Default::default()
        };
        let back_actions = sm.on_peer_edge_return(&ret);
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        assert!(back_actions.iter().any(|a| matches!(
            a,
            KvmAction::SetNativeModeLocal {
                warp_x,
                warp_y,
                do_warp: true
            } if (*warp_x - 3837.0).abs() < 1.0 && (*warp_y - 540.0).abs() < 2.0
        )));

        // Toggle hotkey switches ActiveLocal -> ActiveRemote -> ActiveLocal
        let a1 = sm.on_toggle_hotkey(t0 + Duration::from_millis(50));
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);
        assert!(!a1.is_empty());
        let _ = sm.on_toggle_hotkey(t0 + Duration::from_millis(60));
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);

        // Pause -> Resume -> Stop -> Idle
        let pa = sm.pause();
        assert_eq!(sm.status(), KvmStatus::Paused);
        assert!(pa
            .iter()
            .any(|x| matches!(x, KvmAction::SetNativeToggleHotkey(None))));
        let ra = sm.resume();
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        assert!(ra
            .iter()
            .any(|x| matches!(x, KvmAction::SetNativeToggleHotkey(Some(_)))));

        let _ = sm.stop();
        assert_eq!(sm.status(), KvmStatus::Idle);
        assert!(sm.peer_id().is_empty());
    }

    #[test]
    fn hard_escape_detector_combo_and_triple_esc_timing_and_autorepeat() {
        let t0 = Instant::now();
        let mut det = HardEscapeDetector::default();

        // 1) Ctrl+Opt+Cmd+Esc fires immediately on non-autorepeat, ignores autorepeat
        assert!(!det.on_key_down(VK_ESCAPE, CG_HARD_ESCAPE_FLAGS, true, t0));
        assert!(det.on_key_down(VK_ESCAPE, CG_HARD_ESCAPE_FLAGS, false, t0));

        // 2) Triple bare Esc within 600ms fires on 3rd press
        assert!(!det.on_key_down(VK_ESCAPE, 0, false, t0 + Duration::from_millis(10)));
        assert!(!det.on_key_down(VK_ESCAPE, 0, true, t0 + Duration::from_millis(50))); // autorepeat ignored
        assert!(!det.on_key_down(VK_ESCAPE, 0, false, t0 + Duration::from_millis(250)));
        assert!(det.on_key_down(VK_ESCAPE, 0, false, t0 + Duration::from_millis(600)));

        // 3) > 600ms span MUST NOT fire
        let t1 = t0 + Duration::from_secs(2);
        assert!(!det.on_key_down(VK_ESCAPE, 0, false, t1));
        assert!(!det.on_key_down(VK_ESCAPE, 0, false, t1 + Duration::from_millis(400)));
        assert!(!det.on_key_down(VK_ESCAPE, 0, false, t1 + Duration::from_millis(700)));
        // But the 2nd+3rd+4th within 600ms (400..950 = 550ms) DOES fire!
        assert!(det.on_key_down(VK_ESCAPE, 0, false, t1 + Duration::from_millis(950)));

        // 4) Intervening non-Esc key resets the sequence
        let t2 = t0 + Duration::from_secs(5);
        assert!(!det.on_key_down(VK_ESCAPE, 0, false, t2));
        assert!(!det.on_key_down(VK_ESCAPE, 0, false, t2 + Duration::from_millis(100)));
        assert!(!det.on_key_down(0, 0, false, t2 + Duration::from_millis(150))); // 'A'
        assert!(!det.on_key_down(VK_ESCAPE, 0, false, t2 + Duration::from_millis(200)));
    }

    #[test]
    fn custom_toggle_hotkey_rejects_hard_escape_and_bare_esc() {
        let hard = KvmHotkeyConfig {
            keycode: VK_ESCAPE,
            control: true,
            option: true,
            command: true,
            shift: false,
        };
        assert!(hard.is_forbidden_escape());
        assert!(hard.validate().is_err());

        let bare = KvmHotkeyConfig {
            keycode: VK_ESCAPE,
            control: false,
            option: false,
            command: false,
            shift: false,
        };
        assert!(bare.is_forbidden_escape());
        assert!(bare.validate().is_err());

        let valid = KvmHotkeyConfig {
            keycode: 40,
            control: true,
            option: true,
            command: false,
            shift: false,
        };
        assert!(!valid.is_forbidden_escape());
        assert!(valid.validate().is_ok());

        let layout = KvmLayoutConfig {
            toggle_hotkey: Some(hard),
            ..Default::default()
        }
        .sanitized();
        assert!(layout.toggle_hotkey.is_none());
    }

    #[test]
    fn heartbeat_watchdog_probes_every_500ms_and_forces_local_after_1500ms() {
        let t0 = Instant::now();
        let mut sm = KvmStateMachine::new(dual_mac_mini_displays());
        sm.start_connecting(
            "p1".to_owned(),
            "MBP".to_owned(),
            KvmLayoutConfig::default(),
            dual_mac_mini_displays(),
        );
        sm.on_connected("MBP".to_owned(), Vec::new());
        sm.switch_focus(FocusTarget::Remote, t0);
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);

        // Hold a key so we verify heartbeat timeout flushes held keys + sends LeaveRemote.
        sm.on_remote_key_down(VK_COMMAND);

        // First tick sends probe 1
        let a = sm.on_tick(t0 + Duration::from_millis(50));
        let msgs = extract_peer_messages(&a);
        assert_eq!(msgs.len(), 1);
        let probe1 = match &msgs[0].union {
            Some(message::Union::TestDelay(td)) => {
                assert!(td.from_client);
                td.time
            }
            other => panic!("expected TestDelay, got {other:?}"),
        };

        // Reply refreshes peer activity and records RTT
        let ra = sm.on_heartbeat_reply(probe1, t0 + Duration::from_millis(62));
        assert!(!ra.is_empty());
        assert_eq!(sm.snapshot().rtt_ms, Some(12));

        // 500ms later, sends probe 2
        let a2 = sm.on_tick(t0 + Duration::from_millis(550));
        assert_eq!(extract_peer_messages(&a2).len(), 1);

        // No reply for > 1500ms after last_peer_activity (62ms + 1501ms = 1563ms) -> forced ActiveLocal!
        let timeout_actions = sm.on_tick(t0 + Duration::from_millis(1600));
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        assert_eq!(
            sm.snapshot().error_code.as_deref(),
            Some("heartbeat_timeout")
        );
        assert!(timeout_actions
            .iter()
            .any(|a| matches!(a, KvmAction::SetNativeModeLocal { .. })));
        let sent = extract_peer_messages(&timeout_actions);
        // KeyUp(VK_COMMAND) followed by LeaveRemote(true)
        assert_eq!(sent.len(), 2);
        match &sent[0].union {
            Some(message::Union::KeyEvent(ke)) => {
                assert_eq!(ke.chr(), VK_COMMAND as u32);
                assert!(!ke.down);
            }
            other => panic!("expected KeyUp flush, got {other:?}"),
        }
        match &sent[1].union {
            Some(message::Union::Misc(m)) => match &m.union {
                Some(base::message_proto::misc::Union::KvmControl(c)) => {
                    assert_eq!(c.union, Some(kvm_control::Union::LeaveRemote(true)));
                }
                other => panic!("expected KvmControl::LeaveRemote, got {other:?}"),
            },
            other => panic!("expected Misc, got {other:?}"),
        }
    }

    #[test]
    fn tap_disabled_fallback_and_disconnect_force_active_local() {
        let t0 = Instant::now();
        let mut sm = KvmStateMachine::new(dual_mac_mini_displays());
        sm.start_connecting(
            "p1".to_owned(),
            "MBP".to_owned(),
            KvmLayoutConfig::default(),
            dual_mac_mini_displays(),
        );
        sm.on_connected("MBP".to_owned(), Vec::new());
        sm.switch_focus(FocusTarget::Remote, t0);
        sm.on_remote_key_down(0); // 'A'

        let fb = sm.on_tap_disabled_fallback();
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        assert_eq!(sm.snapshot().error_code.as_deref(), Some("tap_disabled"));
        assert!(fb
            .iter()
            .any(|a| matches!(a, KvmAction::SetNativeModeLocal { .. })));
        // Held key 'A' flushed + LeaveRemote
        assert_eq!(extract_peer_messages(&fb).len(), 2);

        // Re-enter ActiveRemote then simulate sudden disconnect
        sm.switch_focus(FocusTarget::Remote, t0 + Duration::from_secs(1));
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);
        let disc = sm.on_disconnected(Some("peer reset".to_owned()));
        assert_eq!(sm.status(), KvmStatus::Idle);
        assert_eq!(sm.snapshot().focus, KvmFocus::Local);
        assert_eq!(sm.snapshot().error_code.as_deref(), Some("disconnected"));
        assert!(disc
            .iter()
            .any(|a| matches!(a, KvmAction::SetNativeModeLocal { .. })));
    }

    #[test]
    fn layout_hot_update_clamping_and_persistence_roundtrip() {
        let t0 = Instant::now();
        let mut sm = KvmStateMachine::new(dual_mac_mini_displays());
        sm.start_connecting(
            "peer-1".to_owned(),
            "MBP".to_owned(),
            KvmLayoutConfig::default(),
            dual_mac_mini_displays(),
        );
        sm.on_connected("MBP".to_owned(), Vec::new());

        let dirty = KvmLayoutConfig {
            target_display_id: Some(1),
            edge: KvmEdge::KVM_EDGE_LEFT,
            edge_switch_enabled: true,
            corner_deadzone_px: 9999,
            edge_push_threshold_px: 0,
            dwell_ms: 99_999,
            toggle_hotkey: Some(KvmHotkeyConfig {
                keycode: 12,
                control: false,
                option: true,
                command: true,
                shift: false,
            }),
            scroll_invert: true,
            scroll_multiplier: 99.0,
        };
        let actions = sm.update_layout(dirty);
        assert!(actions
            .iter()
            .any(|a| matches!(a, KvmAction::SetNativeToggleHotkey(Some(_)))));
        assert_eq!(sm.layout().edge, KvmEdge::KVM_EDGE_LEFT);
        assert_eq!(sm.layout().corner_deadzone_px, MAX_CORNER_DEADZONE_PX);
        assert_eq!(sm.layout().edge_push_threshold_px, MIN_EDGE_PUSH_THRESHOLD_PX);
        assert_eq!(sm.layout().dwell_ms, MAX_DWELL_MS);
        assert_eq!(sm.layout().scroll_multiplier, MAX_SCROLL_MULTIPLIER);

        // Immediately takes effect: pushing Left edge of display 1 now triggers ActiveRemote!
        assert!(sm.on_local_mouse_move(0, 540, 0, 0, t0).is_empty());
        let enter = sm.on_local_mouse_move(0, 540, -5, 0, t0 + Duration::from_millis(10));
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);
        assert!(!enter.is_empty());

        // Persistence roundtrip
        let mut map = HashMap::new();
        map.insert("peer-1".to_owned(), sm.layout().clone());
        let json = serialize_peer_layouts_json(&map);
        assert!(json.contains("\"edge\":\"left\""));
        let parsed = parse_peer_layouts_json(&json);
        assert_eq!(parsed.get("peer-1"), Some(sm.layout()));

        // While ActiveRemote, scroll-only hot-update preserves ActiveRemote;
        // edge change cleanly returns to ActiveLocal without dropping peer_id.
        let mut scroll_only = sm.layout().clone();
        scroll_only.scroll_invert = false;
        scroll_only.scroll_multiplier = 2.0;
        let _ = sm.update_layout(scroll_only);
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);

        let mut edge_changed = sm.layout().clone();
        edge_changed.edge = KvmEdge::KVM_EDGE_TOP;
        let edge_actions = sm.update_layout(edge_changed);
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        assert_eq!(sm.peer_id(), "peer-1");
        assert!(edge_actions
            .iter()
            .any(|a| matches!(a, KvmAction::SetNativeModeLocal { .. })));
    }

    #[test]
    fn login_config_handler_kvm_headless_mode_sets_disable_video_without_affecting_default() {
        use crate::client::LoginConfigHandler;
        use base::message_proto::option_message::BoolOption;
        use hbb_common::rendezvous_proto::ConnType;

        let mut default_lc = LoginConfigHandler::default();
        default_lc.conn_type = ConnType::DEFAULT_CONN;
        assert!(!default_lc.disable_video);
        let default_opt = default_lc.get_option_message(true).unwrap();
        assert_eq!(default_opt.disable_video.enum_value(), Ok(BoolOption::NotSet));

        let mut kvm_lc = LoginConfigHandler::default();
        kvm_lc.conn_type = ConnType::DEFAULT_CONN;
        kvm_lc.enable_kvm_headless_mode();
        assert!(kvm_lc.disable_video);
        let kvm_opt = kvm_lc.get_option_message(true).unwrap();
        assert_eq!(kvm_opt.disable_video.enum_value(), Ok(BoolOption::Yes));
        assert_eq!(kvm_opt.disable_audio.enum_value(), Ok(BoolOption::Yes));
        assert_eq!(kvm_opt.disable_clipboard.enum_value(), Ok(BoolOption::No));
        assert_eq!(kvm_opt.enable_file_transfer.enum_value(), Ok(BoolOption::Yes));
        assert_eq!(kvm_opt.disable_keyboard.enum_value(), Ok(BoolOption::No));
    }

    #[test]
    fn modifier_flags_changed_capslock_dedup_and_held_key_flush() {
        // Left vs Right Shift/Ctrl/Opt/Cmd discrimination
        assert_eq!(
            decode_modifier_flags_changed(VK_SHIFT, CG_FLAG_SHIFT | NX_DEVICELSHIFTKEYMASK),
            Some(true)
        );
        assert_eq!(
            decode_modifier_flags_changed(VK_RIGHT_SHIFT, CG_FLAG_SHIFT | NX_DEVICELSHIFTKEYMASK),
            Some(false)
        );
        assert_eq!(
            decode_modifier_flags_changed(VK_RIGHT_SHIFT, CG_FLAG_SHIFT | NX_DEVICERSHIFTKEYMASK),
            Some(true)
        );
        assert_eq!(
            decode_modifier_flags_changed(VK_CONTROL, CG_FLAG_CONTROL | NX_DEVICELCTLKEYMASK),
            Some(true)
        );
        assert_eq!(
            decode_modifier_flags_changed(VK_RIGHT_CONTROL, CG_FLAG_CONTROL | NX_DEVICERCTLKEYMASK),
            Some(true)
        );
        assert_eq!(
            decode_modifier_flags_changed(VK_OPTION, CG_FLAG_ALTERNATE | NX_DEVICELALTKEYMASK),
            Some(true)
        );
        assert_eq!(
            decode_modifier_flags_changed(VK_RIGHT_OPTION, CG_FLAG_ALTERNATE | NX_DEVICERALTKEYMASK),
            Some(true)
        );
        assert_eq!(
            decode_modifier_flags_changed(VK_COMMAND, CG_FLAG_COMMAND | NX_DEVICELCMDKEYMASK),
            Some(true)
        );
        assert_eq!(
            decode_modifier_flags_changed(VK_RIGHT_COMMAND, CG_FLAG_COMMAND | NX_DEVICERCMDKEYMASK),
            Some(true)
        );
        // Generic fallback when device bits absent
        assert_eq!(
            decode_modifier_flags_changed(VK_COMMAND, CG_FLAG_COMMAND),
            Some(true)
        );
        assert_eq!(decode_modifier_flags_changed(VK_COMMAND, 0), Some(false));
        assert_eq!(
            decode_modifier_flags_changed(VK_FUNCTION, CG_FLAG_SECONDARY_FN),
            Some(true)
        );

        // CapsLock tap + 150ms dedup + held-key release flush on hard escape
        let t0 = Instant::now();
        let mut sm = KvmStateMachine::new(dual_mac_mini_displays());
        sm.start_connecting(
            "p".to_owned(),
            "MBP".to_owned(),
            KvmLayoutConfig::default(),
            dual_mac_mini_displays(),
        );
        sm.on_connected("MBP".to_owned(), Vec::new());
        sm.switch_focus(FocusTarget::Remote, t0);

        let caps1 = sm.on_remote_flags_changed(VK_CAPSLOCK, 0x10000, t0);
        assert_eq!(extract_peer_messages(&caps1).len(), 2); // down + up tap
        let caps_dup =
            sm.on_remote_flags_changed(VK_CAPSLOCK, 0, t0 + Duration::from_millis(80));
        assert!(caps_dup.is_empty()); // deduped within 150ms
        let caps2 =
            sm.on_remote_flags_changed(VK_CAPSLOCK, 0, t0 + Duration::from_millis(160));
        assert_eq!(extract_peer_messages(&caps2).len(), 2);

        // Press Shift + 'C', then trigger hard escape -> both flushed as KeyUp before LeaveRemote
        sm.on_remote_flags_changed(VK_SHIFT, CG_FLAG_SHIFT | NX_DEVICELSHIFTKEYMASK, t0);
        sm.on_remote_key_down(8); // 'C'
        let esc = sm.on_hard_escape();
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        assert_eq!(
            sm.snapshot().last_focus_reason.as_deref(),
            Some("hard_escape")
        );
        let msgs = extract_peer_messages(&esc);
        assert_eq!(msgs.len(), 3); // KeyUp(8), KeyUp(VK_SHIFT), LeaveRemote
    }

    #[test]
    fn mouse_button_mask_matches_input_service_and_scroll_calibration() {
        for (btn_num, expected_bit) in [
            (0, MOUSE_BUTTON_LEFT),
            (1, MOUSE_BUTTON_RIGHT),
            (2, MOUSE_BUTTON_WHEEL),
            (3, MOUSE_BUTTON_BACK),
            (4, MOUSE_BUTTON_FORWARD),
        ] {
            let down = encode_mouse_button(btn_num, true, 0).unwrap();
            let up = encode_mouse_button(btn_num, false, 0).unwrap();
            match (&down.union, &up.union) {
                (Some(message::Union::MouseEvent(md)), Some(message::Union::MouseEvent(mu))) => {
                    assert_eq!(md.mask >> 3, expected_bit);
                    assert_eq!(md.mask & MOUSE_TYPE_MASK, MOUSE_TYPE_DOWN);
                    assert!(md.modifiers.is_empty());
                    assert_eq!(mu.mask >> 3, expected_bit);
                    assert_eq!(mu.mask & MOUSE_TYPE_MASK, MOUSE_TYPE_UP);
                    assert!(mu.modifiers.is_empty());
                }
                other => panic!("expected MouseEvent, got {other:?}"),
            }
        }
        assert!(encode_mouse_button(99, true, 0).is_none());

        // Cmd+Click / Shift+Click / Option+Click / Ctrl+Click populate MouseEvent.modifiers on down
        let mod_flags = CG_FLAG_COMMAND | CG_FLAG_SHIFT | CG_FLAG_ALTERNATE | CG_FLAG_CONTROL;
        let mod_down = encode_mouse_button(0, true, mod_flags).unwrap();
        match &mod_down.union {
            Some(message::Union::MouseEvent(md)) => {
                let mods: Vec<ControlKey> = md
                    .modifiers
                    .iter()
                    .filter_map(|m| m.enum_value().ok())
                    .collect();
                assert!(mods.contains(&ControlKey::Meta));
                assert!(mods.contains(&ControlKey::Shift));
                assert!(mods.contains(&ControlKey::Alt));
                assert!(mods.contains(&ControlKey::Control));
                assert_eq!(mods.len(), 4);
            }
            other => panic!("expected MouseEvent with modifiers, got {other:?}"),
        }
        let mod_up = encode_mouse_button(0, false, mod_flags).unwrap();
        match &mod_up.union {
            Some(message::Union::MouseEvent(mu)) => assert!(mu.modifiers.is_empty()),
            other => panic!("expected MouseEvent up, got {other:?}"),
        }

        // Scroll invert + multiplier calibration preserves phase, sign, and flips direction flag
        let raw = RawMacScrollEvent {
            point_delta_x: 4,
            point_delta_y: -10,
            is_continuous: true,
            scroll_phase: CG_SCROLL_PHASE_CHANGED,
            momentum_phase: CG_MOMENTUM_PHASE_CONTINUE,
            is_direction_inverted: true,
        };
        let msg = encode_kvm_scroll(raw, true, 1.5).unwrap();
        match msg.union {
            Some(message::Union::MouseEvent(me)) => {
                assert_eq!(me.mask & MOUSE_TYPE_MASK, MOUSE_TYPE_TRACKPAD);
                assert_eq!(
                    (me.mask >> crate::common::input::MOUSE_SCROLL_DIR_SHIFT)
                        & crate::common::input::MOUSE_SCROLL_DIR_MASK,
                    crate::common::input::MOUSE_SCROLL_DIR_TRADITIONAL
                );
                assert_eq!(me.x, -6);
                assert_eq!(me.y, 15);
            }
            other => panic!("expected MouseEvent, got {other:?}"),
        }

        // Small delta with 0.25x multiplier never vanishes to 0
        let tiny = RawMacScrollEvent {
            point_delta_x: 0,
            point_delta_y: -1,
            is_continuous: false,
            scroll_phase: 0,
            momentum_phase: 0,
            is_direction_inverted: false,
        };
        let msg2 = encode_kvm_scroll(tiny, false, 0.25).unwrap();
        match msg2.union {
            Some(message::Union::MouseEvent(me)) => {
                assert_eq!(me.mask & MOUSE_TYPE_MASK, MOUSE_TYPE_WHEEL);
                assert_eq!(me.y, -1);
            }
            other => panic!("expected MouseEvent, got {other:?}"),
        }
    }

    fn single_1080p_active_local_sm() -> KvmStateMachine {
        let displays = vec![DisplayRect {
            display_id: 1,
            x: 0,
            y: 0,
            width: 1920,
            height: 1080,
            is_primary: true,
        }];
        let layout = KvmLayoutConfig {
            target_display_id: Some(1),
            edge: KvmEdge::KVM_EDGE_RIGHT,
            edge_switch_enabled: true,
            corner_deadzone_px: 60,
            edge_push_threshold_px: 12,
            dwell_ms: 70,
            ..Default::default()
        };
        let mut sm = KvmStateMachine::new(displays.clone());
        sm.start_connecting("peer-1".to_owned(), "MBP".to_owned(), layout, displays);
        sm.on_connected("MBP".to_owned(), Vec::new());
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        sm
    }

    #[test]
    fn sliding_from_interior_to_right_edge_does_not_false_trigger() {
        let t0 = Instant::now();
        let mut sm = single_1080p_active_local_sm();

        // Baseline interior position at (1904, 540).
        assert!(sm.on_local_mouse_move(1904, 540, 0, 0, t0).is_empty());

        // Slide +15px onto the right edge (1919, 540): 0px outward overflow -> must stay local.
        let actions = sm.on_local_mouse_move(1919, 540, 15, 0, t0 + Duration::from_millis(10));
        assert!(actions.is_empty());
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
    }

    #[test]
    fn moving_vertically_along_right_edge_over_100ms_does_not_false_trigger() {
        let t0 = Instant::now();
        let mut sm = single_1080p_active_local_sm();

        assert!(sm.on_local_mouse_move(1919, 540, 0, 0, t0).is_empty());

        for step in 1..=10 {
            let y = 540 + step * 5;
            let actions = sm.on_local_mouse_move(
                1919,
                y,
                0,
                5,
                t0 + Duration::from_millis((step as u64) * 10),
            );
            assert!(actions.is_empty());
            assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        }
    }

    #[test]
    fn pushing_outward_while_at_right_edge_triggers_enter_remote() {
        let t0 = Instant::now();
        let mut sm = single_1080p_active_local_sm();

        // First sample establishes baseline at right edge without triggering.
        assert!(sm.on_local_mouse_move(1919, 540, 0, 0, t0).is_empty());
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);

        // Outward push of +12px while already at (1919, 540) triggers EnterRemote.
        let actions = sm.on_local_mouse_move(1919, 540, 12, 0, t0 + Duration::from_millis(10));
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);
        let sent = extract_peer_messages(&actions);
        assert_eq!(sent.len(), 1);
        match &sent[0].union {
            Some(message::Union::Misc(misc)) => match &misc.union {
                Some(base::message_proto::misc::Union::KvmControl(ctrl)) => {
                    assert!(matches!(
                        ctrl.union,
                        Some(kvm_control::Union::EnterRemote(_))
                    ));
                }
                other => panic!("expected KvmControl, got {other:?}"),
            },
            other => panic!("expected Misc, got {other:?}"),
        }
    }

    #[test]
    fn session_error_followed_by_disconnected_preserves_error_state() {
        let mut sm = single_1080p_active_local_sm();
        let err_actions = sm.on_error("session_error", "Connection Error: Reset by the peer".to_owned());
        assert!(err_actions.iter().any(|a| matches!(a, KvmAction::EmitState)));
        assert_eq!(sm.status(), KvmStatus::Error);

        // Trailing disconnect callback after a fatal SessionError must not clobber Error state.
        let _ = sm.on_disconnected(None);
        let snap = sm.snapshot();
        assert_eq!(snap.status, KvmStatus::Error);
        assert_eq!(snap.error_code.as_deref(), Some("session_error"));
        assert_eq!(
            snap.error_message.as_deref(),
            Some("Connection Error: Reset by the peer")
        );
    }

    #[test]
    fn leaving_remote_flushes_held_mouse_buttons_before_leave_remote() {
        let t0 = Instant::now();
        let mut sm = single_1080p_active_local_sm();
        let _ = sm.switch_focus(FocusTarget::Remote, t0);
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);

        // Press left (0) and right (1) mouse buttons, release right, leave left held.
        assert_eq!(sm.on_remote_mouse_button(0, true, CG_FLAG_COMMAND).len(), 1);
        assert_eq!(sm.on_remote_mouse_button(1, true, 0).len(), 1);
        assert_eq!(sm.on_remote_mouse_button(1, false, 0).len(), 1);

        // Trigger EdgeReturn while left button is still held.
        let ret = KvmEdgeReturn {
            return_edge: KvmEdge::KVM_EDGE_LEFT.into(),
            axis_ratio: 0.5,
            dragging_files: false,
            ..Default::default()
        };
        let leave_actions = sm.on_peer_edge_return(&ret);
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        let sent = extract_peer_messages(&leave_actions);
        assert_eq!(sent.len(), 2, "expected MouseUp(left) + LeaveRemote(true)");
        match &sent[0].union {
            Some(message::Union::MouseEvent(me)) => {
                assert_eq!(me.mask, MOUSE_TYPE_UP | (MOUSE_BUTTON_LEFT << 3));
            }
            other => panic!("expected MouseUp for held left button, got {other:?}"),
        }
        assert!(matches!(
            &sent[1].union,
            Some(message::Union::Misc(m))
                if matches!(
                    &m.union,
                    Some(base::message_proto::misc::Union::KvmControl(c))
                        if matches!(c.union, Some(kvm_control::Union::LeaveRemote(true)))
                )
        ));

        // Re-entering and escaping with middle button (2) held must also flush MouseUp(middle).
        let _ = sm.switch_focus(FocusTarget::Remote, t0 + Duration::from_millis(50));
        assert_eq!(sm.on_remote_mouse_button(2, true, 0).len(), 1);
        let esc_actions = sm.on_hard_escape();
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        let esc_sent = extract_peer_messages(&esc_actions);
        assert_eq!(esc_sent.len(), 2);
        match &esc_sent[0].union {
            Some(message::Union::MouseEvent(me)) => {
                assert_eq!(me.mask, MOUSE_TYPE_UP | (MOUSE_BUTTON_WHEEL << 3));
            }
            other => panic!("expected MouseUp for held middle button, got {other:?}"),
        }
    }

    #[test]
    fn stale_last_local_pos_after_local_drag_never_false_triggers_mid_screen_or_deadzone() {
        let t0 = Instant::now();
        let mut sm = single_1080p_active_local_sm();

        // 1. Cursor rests on right shared edge (1919, 540), establishing last_local_pos.
        assert!(sm.on_local_mouse_move(1919, 540, 0, 0, t0).is_empty());
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);

        // User drags a window border left to (500, 540) (*MouseDragged skipped by macos_kvm.mm),
        // releases mouse, then nudges right by +20px to (520, 540): must NOT switch to remote.
        assert!(sm
            .on_local_mouse_move(520, 540, 20, 0, t0 + Duration::from_millis(20))
            .is_empty());
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);

        // 2. Cursor returns to right edge open span (1919, 540), then user drags vertically
        // into top-right 60px corner deadzone (1919, 20), releases, and pushes right +20px:
        // stale prev_y=540 must NOT bypass the corner deadzone.
        assert!(sm
            .on_local_mouse_move(1919, 540, 0, 0, t0 + Duration::from_millis(40))
            .is_empty());
        assert!(sm
            .on_local_mouse_move(1919, 20, 20, 0, t0 + Duration::from_millis(60))
            .is_empty());
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);

        // Subsequent push inside deadzone still stays local.
        assert!(sm
            .on_local_mouse_move(1919, 20, 20, 0, t0 + Duration::from_millis(80))
            .is_empty());
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
    }

    #[test]
    fn local_mouse_drag_enter_remote_records_left_button_and_drag_progress_snapshot() {
        let t0 = Instant::now();
        let mut sm = single_1080p_active_local_sm();

        assert!(sm.on_local_mouse_drag(1919, 540, 0, 0, t0).is_none());
        let ratio = sm
            .on_local_mouse_drag(1919, 540, 16, 0, t0 + Duration::from_millis(10))
            .expect("expected edge crossing during local drag");
        assert!((ratio - 0.5).abs() < 0.01);
        // Must still be ActiveLocal until caller probes NSPasteboardNameDrag.
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);

        let enter_actions = sm.enter_remote_with_drag(ratio, t0 + Duration::from_millis(10));
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);
        let sent = extract_peer_messages(&enter_actions);
        assert_eq!(sent.len(), 1);
        match &sent[0].union {
            Some(message::Union::Misc(misc)) => match &misc.union {
                Some(base::message_proto::misc::Union::KvmControl(ctrl)) => match &ctrl.union {
                    Some(kvm_control::Union::EnterRemote(enter)) => {
                        assert!(enter.dragging_files);
                    }
                    other => panic!("expected EnterRemote, got {other:?}"),
                },
                other => panic!("expected KvmControl, got {other:?}"),
            },
            other => panic!("expected Misc, got {other:?}"),
        }

        // Snapshot includes KvmDragProgressJson schema fields.
        let _ = sm.set_drag_progress(Some(KvmDragProgressJson {
            drag_id: "drag_12345678".to_owned(),
            direction: "outgoing".to_owned(),
            phase: "transferring".to_owned(),
            file_count: 2,
            primary_file_name: "demo.png".to_owned(),
            bytes_transferred: 1024,
            total_bytes: 2048,
            speed_bps: 4096,
            eager_transfer: true,
            error_code: None,
        }));
        let json = sm.snapshot().to_json_string();
        assert!(json.contains("\"drag_progress\""));
        assert!(json.contains("\"drag_id\":\"drag_12345678\""));
        assert!(json.contains("\"primary_file_name\":\"demo.png\""));

        // Hard escape must flush held Left button (0) + LeaveRemote(true).
        let esc_actions = sm.on_hard_escape();
        let esc_sent = extract_peer_messages(&esc_actions);
        assert_eq!(esc_sent.len(), 2);
        match &esc_sent[0].union {
            Some(message::Union::MouseEvent(me)) => {
                assert_eq!(me.mask, MOUSE_TYPE_UP | (MOUSE_BUTTON_LEFT << 3));
            }
            other => panic!("expected MouseUp(left), got {other:?}"),
        }
    }

    #[test]
    fn reconnect_backoff_schedule_single_flight_and_wake_throttle() {
        let t0 = Instant::now();
        let mut backoff = KvmReconnectBackoff::new();
        assert!(!backoff.should_auto_reconnect());
        assert!(!backoff.is_waiting());

        // Initial connect failure before ever reaching PeerConnected does NOT auto-reconnect.
        backoff.mark_dialing();
        assert!(!backoff.should_auto_reconnect());

        // Once connected, unexpected disconnect enters 1 -> 2 -> 4 -> 8 -> 16 -> 30 -> 30s schedule.
        backoff.mark_connected();
        assert!(backoff.should_auto_reconnect());

        let expected_secs = [1u64, 2, 4, 8, 16, 30, 30];
        let mut cur = t0;
        for &secs in &expected_secs {
            let delay = backoff.schedule_next(cur);
            assert_eq!(delay, Duration::from_secs(secs));
            assert!(backoff.is_waiting());
            assert!(!backoff.take_due(cur + Duration::from_millis(secs * 1000 - 1)));
            assert!(backoff.take_due(cur + Duration::from_secs(secs)));
            // Single-flight: second take_due while in_flight MUST return false.
            assert!(backoff.is_in_flight());
            assert!(!backoff.take_due(cur + Duration::from_secs(secs + 5)));
            cur += Duration::from_secs(secs);
        }

        // Schedule a 30s backoff, then trigger wake/network change -> accelerates to 500ms & resets step.
        assert_eq!(backoff.schedule_next(cur), Duration::from_secs(30));
        let wake_t = cur + Duration::from_secs(1);
        assert!(backoff.on_wake_or_network_change(wake_t));
        assert_eq!(backoff.remaining(wake_t), Some(WAKE_RECONNECT_DEBOUNCE));

        // Rapid duplicate wake/network notifications within 1.5s are throttled/coalesced.
        assert!(!backoff.on_wake_or_network_change(wake_t + Duration::from_millis(100)));
        assert!(!backoff.on_wake_or_network_change(wake_t + Duration::from_millis(1400)));

        // Reconnect attempt fires at wake_t + 500ms; if it fails, next backoff starts fresh at 1s!
        assert!(backoff.take_due(wake_t + WAKE_RECONNECT_DEBOUNCE));
        let after_fail = wake_t + WAKE_RECONNECT_DEBOUNCE + Duration::from_millis(200);
        assert_eq!(backoff.schedule_next(after_fail), Duration::from_secs(1));

        // Explicit Stop / fatal error resets completely.
        backoff.reset();
        assert!(!backoff.should_auto_reconnect());
        assert!(!backoff.is_waiting());
        assert!(!backoff.is_in_flight());
    }

    #[test]
    fn fatal_vs_transient_kvm_session_error_classification() {
        for fatal in [
            "Wrong Password",
            "Connection rejected by peer",
            "Permission denied",
            "Access not allowed by whitelist",
            "Invalid ID",
            "ID does not exist",
            "Do not connect to yourself",
            "Public key mismatch",
            "2FA verification failed",
            "Error: No displays",
        ] {
            assert!(
                is_fatal_kvm_session_error(fatal),
                "expected `{fatal}` to be classified as fatal"
            );
        }

        for transient in [
            "Connection Error: Timeout",
            "Connection Error: Reset by the peer",
            "Remote desktop is offline",
            "Broken pipe",
            "Deadline has elapsed",
            "Network is unreachable",
            "",
        ] {
            assert!(
                !is_fatal_kvm_session_error(transient),
                "expected `{transient}` to be classified as transient"
            );
        }
    }

    #[test]
    fn on_reconnecting_restores_local_control_and_recovers_to_active_local() {
        let t0 = Instant::now();
        let mut sm = single_1080p_active_local_sm();
        let _ = sm.set_route("thunderbolt".to_owned());
        let _ = sm.set_rtt_ms(1);
        let _ = sm.switch_focus(FocusTarget::Remote, t0);
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);

        let recon_actions = sm.on_reconnecting(Some("Connection Error: Timeout".to_owned()));
        assert!(recon_actions
            .iter()
            .any(|a| matches!(a, KvmAction::SetNativeModeLocal { do_warp: false, .. })));
        assert!(recon_actions
            .iter()
            .any(|a| matches!(a, KvmAction::SetNativeToggleHotkey(None))));
        assert!(recon_actions.iter().any(|a| matches!(a, KvmAction::EmitState)));

        let snap = sm.snapshot();
        assert_eq!(snap.status, KvmStatus::Connecting);
        assert_eq!(snap.focus, KvmFocus::Local);
        assert_eq!(snap.error_code.as_deref(), Some("reconnecting"));
        assert_eq!(snap.last_focus_reason.as_deref(), Some("reconnecting"));
        assert!(snap.route.is_empty());
        assert_eq!(snap.rtt_ms, None);

        // Seamless recovery when peer wakes up and reconnects:
        let ok_actions = sm.on_connected("MBP".to_owned(), Vec::new());
        assert!(ok_actions.iter().any(|a| matches!(a, KvmAction::EmitState)));
        let snap2 = sm.snapshot();
        assert_eq!(snap2.status, KvmStatus::ActiveLocal);
        assert_eq!(snap2.error_code, None);
        assert_eq!(snap2.error_message, None);
        assert_eq!(snap2.last_focus_reason, None);
    }

    #[test]
    fn remote_dock_swipe_forwards_only_in_remote_and_cancels_on_escape() {
        use crate::vibe_kvm::scroll::{
            KVM_DOCK_SWIPE_INVERTED_UNKNOWN, KVM_DOCK_SWIPE_MOTION_HORIZONTAL,
        };

        let t0 = Instant::now();
        let mut sm = single_1080p_active_local_sm();

        // Ignored while in ActiveLocal.
        assert!(sm
            .on_remote_dock_swipe(
                RawMacDockSwipeEvent {
                    motion: KVM_DOCK_SWIPE_MOTION_HORIZONTAL,
                    phase: KVM_DOCK_SWIPE_PHASE_BEGAN,
                    progress: 0.0,
                    velocity_x: 0.0,
                    velocity_y: 0.0,
                    inverted_from_device: KVM_DOCK_SWIPE_INVERTED_UNKNOWN,
                },
                27,
                true,
            )
            .is_empty());

        // Enter remote and start a two-finger Magic Mouse swipe toward the right Space.
        let _ = sm.switch_focus(FocusTarget::Remote, t0);
        let began_actions = sm.on_remote_dock_swipe(
            RawMacDockSwipeEvent {
                motion: KVM_DOCK_SWIPE_MOTION_HORIZONTAL,
                phase: KVM_DOCK_SWIPE_PHASE_BEGAN,
                progress: 0.0,
                velocity_x: 0.0,
                velocity_y: 0.0,
                inverted_from_device: KVM_DOCK_SWIPE_INVERTED_UNKNOWN,
            },
            27,
            true,
        );
        let changed_actions = sm.on_remote_dock_swipe(
            RawMacDockSwipeEvent {
                motion: KVM_DOCK_SWIPE_MOTION_HORIZONTAL,
                phase: KVM_DOCK_SWIPE_PHASE_CHANGED,
                progress: -0.45,
                velocity_x: 0.0,
                velocity_y: 0.0,
                inverted_from_device: KVM_DOCK_SWIPE_INVERTED_UNKNOWN,
            },
            27,
            true,
        );
        assert_eq!(began_actions.len(), 1);
        let changed_sent = extract_peer_messages(&changed_actions);
        assert_eq!(changed_sent.len(), 1);
        match &changed_sent[0].union {
            Some(message::Union::Misc(misc)) => match &misc.union {
                Some(base::message_proto::misc::Union::KvmControl(ctrl)) => match &ctrl.union {
                    Some(kvm_control::Union::DockSwipe(ds)) => {
                        assert_eq!(ds.motion, KVM_DOCK_SWIPE_MOTION_HORIZONTAL);
                        assert_eq!(ds.phase, KVM_DOCK_SWIPE_PHASE_CHANGED);
                        assert!((ds.progress - 0.45).abs() < 1e-4);
                    }
                    other => panic!("expected DockSwipe, got {other:?}"),
                },
                other => panic!("expected KvmControl, got {other:?}"),
            },
            other => panic!("expected Misc, got {other:?}"),
        }

        // Escaping mid-swipe must send a Cancelled DockSwipe BEFORE LeaveRemote(true).
        let esc_actions = sm.on_hard_escape();
        let esc_sent = extract_peer_messages(&esc_actions);
        assert_eq!(esc_sent.len(), 2);
        match &esc_sent[0].union {
            Some(message::Union::Misc(misc)) => match &misc.union {
                Some(base::message_proto::misc::Union::KvmControl(ctrl)) => match &ctrl.union {
                    Some(kvm_control::Union::DockSwipe(ds)) => {
                        assert_eq!(ds.motion, KVM_DOCK_SWIPE_MOTION_HORIZONTAL);
                        assert_eq!(ds.phase, KVM_DOCK_SWIPE_PHASE_CANCELLED);
                    }
                    other => panic!("expected Cancelled DockSwipe, got {other:?}"),
                },
                other => panic!("expected KvmControl, got {other:?}"),
            },
            other => panic!("expected Misc, got {other:?}"),
        }
        assert!(matches!(
            &esc_sent[1].union,
            Some(message::Union::Misc(m))
                if matches!(
                    &m.union,
                    Some(base::message_proto::misc::Union::KvmControl(c))
                        if matches!(c.union, Some(kvm_control::Union::LeaveRemote(true)))
                )
        ));
    }
}

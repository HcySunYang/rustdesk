//! Keyboard shortcuts for triggering session actions locally.

use std::sync::{Arc, RwLock};

use hbb_common::log;
use serde::{Deserialize, Serialize};

const LOCAL_CONFIG_KEY: &str = "keyboard-shortcuts";

lazy_static::lazy_static! {
    static ref CACHE: RwLock<Arc<Bindings>> = RwLock::new(Arc::new(Bindings::default()));
}

/// Registry of all valid action ids that may appear in `Binding.action`.
/// Source-of-truth lives on the Flutter side (`flutter/lib/consts.dart`,
/// `kShortcutAction*`); these mirror that vocabulary so Rust code can reach
/// for them without re-stringifying.
#[allow(dead_code)]
pub mod action_id {
    pub const SEND_CTRL_ALT_DEL: &str    = "send_ctrl_alt_del";
    pub const TOGGLE_FULLSCREEN: &str    = "toggle_fullscreen";
    pub const SWITCH_DISPLAY_NEXT: &str  = "switch_display_next";
    pub const SWITCH_DISPLAY_PREV: &str  = "switch_display_prev";
    pub const SWITCH_DISPLAY_ALL: &str   = "switch_display_all";
    pub const SCREENSHOT: &str           = "screenshot";
    pub const INSERT_LOCK: &str          = "insert_lock";
    pub const REFRESH: &str              = "refresh";
    pub const TOGGLE_BLOCK_INPUT: &str   = "toggle_block_input";
    pub const TOGGLE_RECORDING: &str     = "toggle_recording";
    pub const SWITCH_SIDES: &str         = "switch_sides";
    pub const CLOSE_TAB: &str            = "close_tab";
    pub const TOGGLE_TOOLBAR: &str       = "toggle_toolbar";
    pub const RESTART_REMOTE: &str       = "restart_remote";
    pub const RESET_CANVAS: &str         = "reset_canvas";
    pub const TOGGLE_MUTE: &str          = "toggle_mute";
    pub const PIN_TOOLBAR: &str          = "pin_toolbar";
    pub const VIEW_MODE_ORIGINAL: &str   = "view_mode_original";
    pub const VIEW_MODE_ADAPTIVE: &str   = "view_mode_adaptive";
    pub const TOGGLE_CHAT: &str               = "toggle_chat";
    pub const TOGGLE_QUALITY_MONITOR: &str    = "toggle_quality_monitor";
    pub const TOGGLE_SHOW_REMOTE_CURSOR: &str = "toggle_show_remote_cursor";
    pub const TOGGLE_SHOW_MY_CURSOR: &str     = "toggle_show_my_cursor";
    pub const TOGGLE_DISABLE_CLIPBOARD: &str  = "toggle_disable_clipboard";
    pub const PRIVACY_MODE_1: &str            = "privacy_mode_1";
    pub const PRIVACY_MODE_2: &str            = "privacy_mode_2";
    pub const KEYBOARD_MODE_MAP: &str         = "keyboard_mode_map";
    pub const KEYBOARD_MODE_TRANSLATE: &str   = "keyboard_mode_translate";
    pub const KEYBOARD_MODE_LEGACY: &str      = "keyboard_mode_legacy";
    pub const CODEC_AUTO: &str                = "codec_auto";
    pub const CODEC_VP8: &str                 = "codec_vp8";
    pub const CODEC_VP9: &str                 = "codec_vp9";
    pub const CODEC_AV1: &str                 = "codec_av1";
    pub const CODEC_H264: &str                = "codec_h264";
    pub const CODEC_H265: &str                = "codec_h265";
    pub const PLUG_OUT_ALL_VIRTUAL_DISPLAYS: &str = "plug_out_all_virtual_displays";
    pub const TOGGLE_RELATIVE_MOUSE_MODE: &str = "toggle_relative_mouse_mode";
    pub const TOGGLE_FOLLOW_REMOTE_CURSOR: &str = "toggle_follow_remote_cursor";
    pub const TOGGLE_FOLLOW_REMOTE_WINDOW: &str = "toggle_follow_remote_window";
    pub const TOGGLE_ZOOM_CURSOR: &str        = "toggle_zoom_cursor";
    pub const TOGGLE_REVERSE_MOUSE_WHEEL: &str = "toggle_reverse_mouse_wheel";
    pub const TOGGLE_SWAP_LEFT_RIGHT_MOUSE: &str = "toggle_swap_left_right_mouse";
    pub const TOGGLE_LOCK_AFTER_SESSION_END: &str = "toggle_lock_after_session_end";
    pub const TOGGLE_TRUE_COLOR: &str         = "toggle_true_color";
    pub const TOGGLE_SWAP_CTRL_CMD: &str      = "toggle_swap_ctrl_cmd";
    pub const TOGGLE_ENABLE_FILE_COPY_PASTE: &str = "toggle_enable_file_copy_paste";
    pub const VIEW_MODE_CUSTOM: &str          = "view_mode_custom";
    pub const IMAGE_QUALITY_BEST: &str        = "image_quality_best";
    pub const IMAGE_QUALITY_BALANCED: &str    = "image_quality_balanced";
    pub const IMAGE_QUALITY_LOW: &str         = "image_quality_low";
    pub const SEND_CLIPBOARD_KEYSTROKES: &str = "send_clipboard_keystrokes";
    pub const SWITCH_TAB_NEXT: &str           = "switch_tab_next";
    pub const SWITCH_TAB_PREV: &str           = "switch_tab_prev";
    pub const TOGGLE_VOICE_CALL: &str         = "toggle_voice_call";
    pub const TOGGLE_VIEW_ONLY: &str          = "toggle_view_only";
    pub const VIBE_TOGGLE_ORB: &str           = "vibe_toggle_orb";
    pub const VIBE_TOGGLE_PIP: &str           = "vibe_toggle_pip";
    pub const VIBE_ESCAPE_GRAB: &str          = "vibe_escape_grab";
    pub const VIBE_OPEN_FILE_TRANSFER: &str   = "vibe_open_file_transfer";
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Modifier {
    Primary,
    Ctrl,
    Alt,
    Shift,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Binding {
    pub action: String,
    pub mods: Vec<Modifier>,
    pub key: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct Bindings {
    #[serde(default)]
    pub enabled: bool,
    /// Persistent companion to `enabled`: when true, the matcher returns early
    /// and every keystroke flows through to the remote (i.e. all bindings are
    /// suspended). Stored alongside `enabled` and `bindings` so a single
    /// reload refreshes both flags.
    #[serde(default)]
    pub pass_through: bool,
    #[serde(default)]
    pub bindings: Vec<Binding>,
}

pub fn default_bindings() -> Vec<Binding> {
    let prefix = || vec![Modifier::Primary, Modifier::Alt, Modifier::Shift];
    // Defaults align with AnyDesk's M/S/I/C/Delete/Arrow/Digit conventions
    // where applicable; "P" for screenshot also matches AnyDesk.
    vec![
        Binding { action: action_id::SEND_CTRL_ALT_DEL.into(),         mods: prefix(), key: "delete".into() },
        Binding { action: action_id::TOGGLE_FULLSCREEN.into(),         mods: prefix(), key: "enter".into() },
        Binding { action: action_id::SWITCH_DISPLAY_NEXT.into(),       mods: prefix(), key: "arrow_right".into() },
        Binding { action: action_id::SWITCH_DISPLAY_PREV.into(),       mods: prefix(), key: "arrow_left".into() },
        Binding { action: action_id::SCREENSHOT.into(),                mods: prefix(), key: "p".into() },
        Binding { action: action_id::TOGGLE_SHOW_REMOTE_CURSOR.into(), mods: prefix(), key: "m".into() },
        Binding { action: action_id::TOGGLE_MUTE.into(),               mods: prefix(), key: "s".into() },
        Binding { action: action_id::TOGGLE_BLOCK_INPUT.into(),        mods: prefix(), key: "i".into() },
        Binding { action: action_id::TOGGLE_CHAT.into(),               mods: prefix(), key: "c".into() },
    ]
}

/// Match a normalized (key, modifiers) pair against the given bindings.
/// Returns the matched action ID, or None when the matcher is off
/// (`enabled == false`), suspended (`pass_through == true`), or no binding
/// fires for this combo.
///
/// Defense-in-depth: bindings with an empty modifier list are skipped here
/// even though the recording dialog refuses to save them. A hand-edited
/// config (or a future writer-side bug) that lets an empty-mods binding
/// through would otherwise turn that key's every press into a swallowed
/// shortcut, breaking normal typing in the remote session — a much worse
/// failure than the binding simply not firing.
pub fn match_normalized<'a>(key: &str, mods: &[Modifier], b: &'a Bindings) -> Option<&'a str> {
    if !b.enabled || b.pass_through {
        return None;
    }
    for binding in &b.bindings {
        if binding.mods.is_empty() {
            continue;
        }
        if binding.key == key && mods_equal(&binding.mods, mods) {
            return Some(binding.action.as_str());
        }
    }
    None
}

pub fn normalize_modifiers(alt: bool, ctrl: bool, shift: bool, command: bool) -> Vec<Modifier> {
    // iOS shares Apple's keyboard semantics with macOS — recording dialog
    // already treats iOS as `_isMac`, so the matcher must too.
    let mut v = Vec::new();
    if cfg!(any(target_os = "macos", target_os = "ios")) {
        if command { v.push(Modifier::Primary); }
        if ctrl    { v.push(Modifier::Ctrl); }
    } else {
        if ctrl    { v.push(Modifier::Primary); }
    }
    if alt     { v.push(Modifier::Alt); }
    if shift   { v.push(Modifier::Shift); }
    v
}

/// Map an rdev::Event to a string key name, matching the storage schema.
/// Returns None for events we don't intercept (modifier-only presses, releases, etc.).
pub fn event_to_key_name(event: &rdev::Event) -> Option<String> {
    use rdev::{EventType, Key};
    let key = match event.event_type {
        EventType::KeyPress(k) => k,
        _ => return None,
    };
    Some(match key {
        Key::Delete => "delete".into(),
        Key::Backspace => "backspace".into(),
        Key::Tab => "tab".into(),
        Key::Space => "space".into(),
        Key::Home => "home".into(),
        Key::End => "end".into(),
        Key::PageUp => "page_up".into(),
        Key::PageDown => "page_down".into(),
        Key::Insert => "insert".into(),
        // Numpad Enter (`KpReturn`) shares the "enter" name with the main
        // Return key — matches the Web matcher (`NumpadEnter` -> "enter") and
        // matches user expectation that the two physical Enters are
        // interchangeable for shortcuts.
        Key::Return | Key::KpReturn => "enter".into(),
        Key::LeftArrow => "arrow_left".into(),
        Key::RightArrow => "arrow_right".into(),
        Key::UpArrow => "arrow_up".into(),
        Key::DownArrow => "arrow_down".into(),
        Key::KeyA => "a".into(),
        Key::KeyB => "b".into(),
        Key::KeyC => "c".into(),
        Key::KeyD => "d".into(),
        Key::KeyE => "e".into(),
        Key::KeyF => "f".into(),
        Key::KeyG => "g".into(),
        Key::KeyH => "h".into(),
        Key::KeyI => "i".into(),
        Key::KeyJ => "j".into(),
        Key::KeyK => "k".into(),
        Key::KeyL => "l".into(),
        Key::KeyM => "m".into(),
        Key::KeyN => "n".into(),
        Key::KeyO => "o".into(),
        Key::KeyP => "p".into(),
        Key::KeyQ => "q".into(),
        Key::KeyR => "r".into(),
        Key::KeyS => "s".into(),
        Key::KeyT => "t".into(),
        Key::KeyU => "u".into(),
        Key::KeyV => "v".into(),
        Key::KeyW => "w".into(),
        Key::KeyX => "x".into(),
        Key::KeyY => "y".into(),
        Key::KeyZ => "z".into(),
        Key::Num0 => "digit0".into(),
        Key::Num1 => "digit1".into(),
        Key::Num2 => "digit2".into(),
        Key::Num3 => "digit3".into(),
        Key::Num4 => "digit4".into(),
        Key::Num5 => "digit5".into(),
        Key::Num6 => "digit6".into(),
        Key::Num7 => "digit7".into(),
        Key::Num8 => "digit8".into(),
        Key::Num9 => "digit9".into(),
        Key::F1 => "f1".into(),
        Key::F2 => "f2".into(),
        Key::F3 => "f3".into(),
        Key::F4 => "f4".into(),
        Key::F5 => "f5".into(),
        Key::F6 => "f6".into(),
        Key::F7 => "f7".into(),
        Key::F8 => "f8".into(),
        Key::F9 => "f9".into(),
        Key::F10 => "f10".into(),
        Key::F11 => "f11".into(),
        Key::F12 => "f12".into(),
        _ => return None,
    })
}

#[cfg(any(target_os = "macos", test))]
const VIBE_HOTKEYS_FLUTTER_OPTION_KEY: &str = "vibe-control-hotkeys";

#[cfg(any(target_os = "macos", test))]
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct VibeHotkeyBinding {
    pub(crate) key: String,
    pub(crate) control: bool,
    pub(crate) alt: bool,
    pub(crate) meta: bool,
    pub(crate) shift: bool,
}

#[cfg(any(target_os = "macos", test))]
impl VibeHotkeyBinding {
    pub(crate) fn default_toggle_orb() -> Self {
        Self {
            key: "g".into(),
            control: true,
            alt: true,
            meta: false,
            shift: false,
        }
    }

    pub(crate) fn default_toggle_pip() -> Self {
        Self {
            key: "g".into(),
            control: false,
            alt: true,
            meta: false,
            shift: false,
        }
    }

    pub(crate) fn default_escape_grab() -> Self {
        Self {
            key: "escape".into(),
            control: true,
            alt: true,
            meta: false,
            shift: false,
        }
    }

    pub(crate) fn default_switch_display_prev() -> Self {
        Self {
            key: "b".into(),
            control: false,
            alt: true,
            meta: true,
            shift: false,
        }
    }

    pub(crate) fn default_switch_display_next() -> Self {
        Self {
            key: "n".into(),
            control: false,
            alt: true,
            meta: true,
            shift: false,
        }
    }

    pub(crate) fn default_open_file_transfer() -> Self {
        Self {
            key: "f".into(),
            control: true,
            alt: true,
            meta: false,
            shift: false,
        }
    }

    pub(crate) fn default_toggle_hud() -> Self {
        Self {
            key: "n".into(),
            control: true,
            alt: true,
            meta: false,
            shift: false,
        }
    }

    pub(crate) fn has_primary_modifier(&self) -> bool {
        self.control || self.alt || self.meta
    }

    fn matches(&self, key: &str, alt: bool, ctrl: bool, shift: bool, command: bool) -> bool {
        self.has_primary_modifier()
            && !self.key.is_empty()
            && self.key == key
            && self.alt == alt
            && self.control == ctrl
            && self.shift == shift
            && self.meta == command
    }
}

#[cfg(any(target_os = "macos", test))]
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct VibeControlHotkeys {
    pub(crate) toggle_orb: Option<VibeHotkeyBinding>,
    pub(crate) toggle_pip: Option<VibeHotkeyBinding>,
    pub(crate) escape_grab: Option<VibeHotkeyBinding>,
    pub(crate) switch_display_prev: Option<VibeHotkeyBinding>,
    pub(crate) switch_display_next: Option<VibeHotkeyBinding>,
    pub(crate) open_file_transfer: Option<VibeHotkeyBinding>,
    pub(crate) toggle_hud: Option<VibeHotkeyBinding>,
}

#[cfg(any(target_os = "macos", test))]
impl Default for VibeControlHotkeys {
    fn default() -> Self {
        Self {
            toggle_orb: Some(VibeHotkeyBinding::default_toggle_orb()),
            toggle_pip: Some(VibeHotkeyBinding::default_toggle_pip()),
            escape_grab: Some(VibeHotkeyBinding::default_escape_grab()),
            switch_display_prev: Some(VibeHotkeyBinding::default_switch_display_prev()),
            switch_display_next: Some(VibeHotkeyBinding::default_switch_display_next()),
            open_file_transfer: Some(VibeHotkeyBinding::default_open_file_transfer()),
            toggle_hud: Some(VibeHotkeyBinding::default_toggle_hud()),
        }
    }
}

#[cfg(any(target_os = "macos", test))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawVibeHotkeyBinding {
    #[serde(default)]
    rust_key: Option<String>,
    #[serde(default)]
    key_label: Option<String>,
    #[serde(default)]
    control: bool,
    #[serde(default)]
    alt: bool,
    #[serde(default)]
    meta: bool,
    #[serde(default)]
    shift: bool,
}

#[cfg(any(target_os = "macos", test))]
fn normalize_vibe_key_from_label(label: &str) -> Option<String> {
    let trimmed = label.trim();
    if trimmed.is_empty() {
        return None;
    }
    match trimmed {
        "←" => return Some("arrow_left".into()),
        "→" => return Some("arrow_right".into()),
        "↑" => return Some("arrow_up".into()),
        "↓" => return Some("arrow_down".into()),
        "-" => return Some("minus".into()),
        "=" => return Some("equal".into()),
        "[" => return Some("bracket_left".into()),
        "]" => return Some("bracket_right".into()),
        ";" => return Some("semicolon".into()),
        "'" => return Some("quote".into()),
        "," => return Some("comma".into()),
        "." => return Some("period".into()),
        "/" => return Some("slash".into()),
        "\\" => return Some("backslash".into()),
        "`" => return Some("backquote".into()),
        _ => {}
    }
    let lower = trimmed.to_ascii_lowercase();
    if lower.len() == 1 {
        let b = lower.as_bytes()[0];
        if b.is_ascii_lowercase() {
            return Some(lower);
        }
        if b.is_ascii_digit() {
            return Some(format!("digit{}", lower));
        }
        return None;
    }
    match lower.as_str() {
        "space" => Some("space".into()),
        "esc" | "escape" => Some("escape".into()),
        "tab" => Some("tab".into()),
        "enter" | "return" => Some("enter".into()),
        "backspace" => Some("backspace".into()),
        "delete" => Some("delete".into()),
        "arrow_left" | "arrow left" => Some("arrow_left".into()),
        "arrow_right" | "arrow right" => Some("arrow_right".into()),
        "arrow_up" | "arrow up" => Some("arrow_up".into()),
        "arrow_down" | "arrow down" => Some("arrow_down".into()),
        "f1" | "f2" | "f3" | "f4" | "f5" | "f6" | "f7" | "f8" | "f9" | "f10" | "f11" | "f12" => {
            Some(lower)
        }
        _ => None,
    }
}

#[cfg(any(target_os = "macos", test))]
impl RawVibeHotkeyBinding {
    fn into_binding(self) -> Option<VibeHotkeyBinding> {
        let key = self
            .rust_key
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_ascii_lowercase)
            .or_else(|| self.key_label.as_deref().and_then(normalize_vibe_key_from_label))?;
        let binding = VibeHotkeyBinding {
            key,
            control: self.control,
            alt: self.alt,
            meta: self.meta,
            shift: self.shift,
        };
        if !binding.has_primary_modifier() {
            return None;
        }
        Some(binding)
    }
}

#[cfg(any(target_os = "macos", test))]
fn parse_vibe_binding_field(
    obj: &serde_json::Map<String, serde_json::Value>,
    field: &str,
    fallback: VibeHotkeyBinding,
    allow_explicit_null: bool,
) -> Option<VibeHotkeyBinding> {
    match obj.get(field) {
        None => Some(fallback),
        Some(serde_json::Value::Null) => {
            if allow_explicit_null {
                None
            } else {
                Some(fallback)
            }
        }
        Some(val) => match serde_json::from_value::<RawVibeHotkeyBinding>(val.clone()) {
            Ok(raw_binding) => raw_binding.into_binding(),
            Err(e) => {
                log::warn!("Failed to parse vibe control hotkey '{}': {}", field, e);
                Some(fallback)
            }
        },
    }
}

#[cfg(any(target_os = "macos", test))]
pub(crate) fn parse_vibe_control_hotkeys(raw: &str) -> VibeControlHotkeys {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return VibeControlHotkeys::default();
    }
    let value: serde_json::Value = match serde_json::from_str(trimmed) {
        Ok(v) => v,
        Err(e) => {
            log::warn!("Failed to parse vibe control hotkeys config: {}", e);
            return VibeControlHotkeys::default();
        }
    };
    let Some(obj) = value.as_object() else {
        log::warn!("Vibe control hotkeys config is not a JSON object");
        return VibeControlHotkeys::default();
    };
    let toggle_orb = parse_vibe_binding_field(
        obj,
        "toggleOrb",
        VibeHotkeyBinding::default_toggle_orb(),
        false,
    );
    let toggle_pip = parse_vibe_binding_field(
        obj,
        "togglePip",
        VibeHotkeyBinding::default_toggle_pip(),
        false,
    );
    let escape_grab = parse_vibe_binding_field(
        obj,
        "escapeGrab",
        VibeHotkeyBinding::default_escape_grab(),
        false,
    );
    let switch_display_prev = parse_vibe_binding_field(
        obj,
        "switchDisplayPrev",
        VibeHotkeyBinding::default_switch_display_prev(),
        true,
    );
    let switch_display_next = parse_vibe_binding_field(
        obj,
        "switchDisplayNext",
        VibeHotkeyBinding::default_switch_display_next(),
        true,
    );
    let open_file_transfer = parse_vibe_binding_field(
        obj,
        "openFileTransfer",
        VibeHotkeyBinding::default_open_file_transfer(),
        true,
    );
    let toggle_hud = parse_vibe_binding_field(
        obj,
        "toggleHud",
        VibeHotkeyBinding::default_toggle_hud(),
        true,
    );
    // Preserve older saved configs when newly added optional fields were omitted
    // and their defaults collide with an explicitly configured binding.
    let collides_with_explicit = |candidate: &Option<VibeHotkeyBinding>| -> bool {
        let Some(candidate) = candidate else {
            return false;
        };
        [
            ("toggleOrb", &toggle_orb),
            ("togglePip", &toggle_pip),
            ("escapeGrab", &escape_grab),
            ("switchDisplayPrev", &switch_display_prev),
            ("switchDisplayNext", &switch_display_next),
            ("openFileTransfer", &open_file_transfer),
            ("toggleHud", &toggle_hud),
        ]
        .into_iter()
        .any(|(field, binding)| obj.contains_key(field) && binding.as_ref() == Some(candidate))
    };
    let drop_prev =
        !obj.contains_key("switchDisplayPrev") && collides_with_explicit(&switch_display_prev);
    let drop_next =
        !obj.contains_key("switchDisplayNext") && collides_with_explicit(&switch_display_next);
    let drop_file =
        !obj.contains_key("openFileTransfer") && collides_with_explicit(&open_file_transfer);
    let drop_hud = !obj.contains_key("toggleHud") && collides_with_explicit(&toggle_hud);
    let switch_display_prev = if drop_prev { None } else { switch_display_prev };
    let switch_display_next = if drop_next { None } else { switch_display_next };
    let open_file_transfer = if drop_file { None } else { open_file_transfer };
    let toggle_hud = if drop_hud { None } else { toggle_hud };
    let all = [
        &toggle_orb,
        &toggle_pip,
        &escape_grab,
        &switch_display_prev,
        &switch_display_next,
        &open_file_transfer,
        &toggle_hud,
    ];
    for i in 0..all.len() {
        if let Some(left) = all[i] {
            for other in &all[i + 1..] {
                if let Some(right) = other {
                    if left == right {
                        return VibeControlHotkeys::default();
                    }
                }
            }
        }
    }
    VibeControlHotkeys {
        toggle_orb,
        toggle_pip,
        escape_grab,
        switch_display_prev,
        switch_display_next,
        open_file_transfer,
        toggle_hud,
    }
}

#[cfg(any(target_os = "macos", test))]
lazy_static::lazy_static! {
    static ref VIBE_HOTKEYS_CACHE: RwLock<Arc<VibeControlHotkeys>> = RwLock::new(Arc::new(
        parse_vibe_control_hotkeys(&hbb_common::config::LocalConfig::get_flutter_option(
            VIBE_HOTKEYS_FLUTTER_OPTION_KEY,
        ))
    ));
}

#[cfg(any(target_os = "macos", test))]
fn current_vibe_hotkeys() -> Arc<VibeControlHotkeys> {
    match VIBE_HOTKEYS_CACHE.read() {
        Ok(h) => Arc::clone(&h),
        Err(poison) => {
            log::error!("Vibe control hotkeys cache read lock is poisoned");
            Arc::clone(&poison.into_inner())
        }
    }
}

#[cfg(any(target_os = "macos", test))]
pub(crate) fn update_vibe_hotkeys_cache(raw: &str) {
    let parsed = parse_vibe_control_hotkeys(raw);
    match VIBE_HOTKEYS_CACHE.write() {
        Ok(mut w) => {
            *w = Arc::new(parsed);
        }
        Err(poison) => {
            log::error!("Vibe control hotkeys cache write lock is poisoned");
            *poison.into_inner() = Arc::new(parsed);
        }
    }
}

#[cfg(target_os = "macos")]
fn reload_vibe_hotkeys_from_config() {
    let raw = hbb_common::config::LocalConfig::get_flutter_option(VIBE_HOTKEYS_FLUTTER_OPTION_KEY);
    update_vibe_hotkeys_cache(&raw);
}

#[cfg(any(target_os = "macos", test))]
const VIBE_SYSTEM_SHORTCUT_PASSTHROUGH_OPTION_KEY: &str = "vibe-system-shortcut-passthrough";

#[cfg(any(target_os = "macos", test))]
pub(crate) fn parse_system_shortcut_passthrough(raw: &str) -> bool {
    !matches!(raw.trim().to_ascii_lowercase().as_str(), "n" | "false" | "0")
}

#[cfg(any(target_os = "macos", test))]
lazy_static::lazy_static! {
    static ref VIBE_SYSTEM_SHORTCUT_PASSTHROUGH: std::sync::atomic::AtomicBool =
        std::sync::atomic::AtomicBool::new(parse_system_shortcut_passthrough(
            &hbb_common::config::LocalConfig::get_flutter_option(
                VIBE_SYSTEM_SHORTCUT_PASSTHROUGH_OPTION_KEY,
            ),
        ));
}

#[cfg(any(target_os = "macos", test))]
pub(crate) fn is_system_shortcut_passthrough_enabled() -> bool {
    VIBE_SYSTEM_SHORTCUT_PASSTHROUGH.load(std::sync::atomic::Ordering::SeqCst)
}

#[cfg(any(target_os = "macos", test))]
pub(crate) fn update_system_shortcut_passthrough_cache(raw: &str) {
    VIBE_SYSTEM_SHORTCUT_PASSTHROUGH.store(
        parse_system_shortcut_passthrough(raw),
        std::sync::atomic::Ordering::SeqCst,
    );
}

#[cfg(target_os = "macos")]
fn reload_vibe_system_shortcut_passthrough_from_config() {
    let raw = hbb_common::config::LocalConfig::get_flutter_option(
        VIBE_SYSTEM_SHORTCUT_PASSTHROUGH_OPTION_KEY,
    );
    update_system_shortcut_passthrough_cache(&raw);
}

#[cfg(any(target_os = "macos", test))]
const VIBE_CAPS_LOCK_PASSTHROUGH_OPTION_KEY: &str = "vibe-caps-lock-passthrough";

#[cfg(any(target_os = "macos", test))]
pub(crate) fn parse_caps_lock_passthrough(raw: &str) -> bool {
    !matches!(raw.trim().to_ascii_lowercase().as_str(), "n" | "false" | "0")
}

#[cfg(any(target_os = "macos", test))]
lazy_static::lazy_static! {
    static ref VIBE_CAPS_LOCK_PASSTHROUGH: std::sync::atomic::AtomicBool =
        std::sync::atomic::AtomicBool::new(parse_caps_lock_passthrough(
            &hbb_common::config::LocalConfig::get_flutter_option(
                VIBE_CAPS_LOCK_PASSTHROUGH_OPTION_KEY,
            ),
        ));
}

#[cfg(any(target_os = "macos", test))]
pub(crate) fn is_caps_lock_passthrough_enabled() -> bool {
    VIBE_CAPS_LOCK_PASSTHROUGH.load(std::sync::atomic::Ordering::SeqCst)
}

#[cfg(any(target_os = "macos", test))]
pub(crate) fn update_caps_lock_passthrough_cache(raw: &str) {
    VIBE_CAPS_LOCK_PASSTHROUGH.store(
        parse_caps_lock_passthrough(raw),
        std::sync::atomic::Ordering::SeqCst,
    );
}

#[cfg(target_os = "macos")]
fn reload_vibe_caps_lock_passthrough_from_config() {
    let raw = hbb_common::config::LocalConfig::get_flutter_option(
        VIBE_CAPS_LOCK_PASSTHROUGH_OPTION_KEY,
    );
    update_caps_lock_passthrough_cache(&raw);
}

#[cfg(any(target_os = "macos", test))]
pub(crate) fn is_macos_system_shortcut_chord(
    key: rdev::Key,
    alt: bool,
    ctrl: bool,
    shift: bool,
    command: bool,
) -> bool {
    use rdev::Key;
    match key {
        Key::Tab => command && !ctrl && !alt,
        Key::Space => command && !ctrl && !shift,
        Key::BackQuote => command && !ctrl && !alt,
        Key::LeftArrow | Key::RightArrow | Key::UpArrow | Key::DownArrow => {
            ctrl && !command && !alt && !shift
        }
        _ => false,
    }
}

#[cfg(any(target_os = "macos", test))]
pub(crate) fn should_bypass_macos_system_shortcut(event: &rdev::Event, key: rdev::Key) -> bool {
    if is_system_shortcut_passthrough_enabled() {
        return false;
    }
    if super::TO_RELEASE.lock().unwrap().contains_key(&key) {
        return false;
    }
    let (alt, ctrl, shift, command) =
        super::client::get_modifiers_state(false, false, false, false);
    if !is_macos_system_shortcut_chord(key, alt, ctrl, shift, command) {
        return false;
    }
    if let Some(key_name) = vibe_event_to_key_name(event) {
        let hotkeys = current_vibe_hotkeys();
        if match_vibe_control_normalized(&key_name, alt, ctrl, shift, command, &hotkeys).is_some()
        {
            return false;
        }
    }
    match_event(event).is_none()
}

#[cfg(any(target_os = "macos", test))]
fn vibe_event_to_key_name(event: &rdev::Event) -> Option<String> {
    if let Some(name) = event_to_key_name(event) {
        return Some(name);
    }
    use rdev::{EventType, Key};
    let key = match event.event_type {
        EventType::KeyPress(k) => k,
        _ => return None,
    };
    Some(
        match key {
            Key::Escape => "escape",
            Key::Minus => "minus",
            Key::Equal => "equal",
            Key::LeftBracket => "bracket_left",
            Key::RightBracket => "bracket_right",
            Key::SemiColon => "semicolon",
            Key::Quote => "quote",
            Key::Comma => "comma",
            Key::Dot => "period",
            Key::Slash => "slash",
            Key::BackSlash => "backslash",
            Key::BackQuote => "backquote",
            _ => return None,
        }
        .into(),
    )
}

#[cfg(any(target_os = "macos", test))]
fn match_vibe_control_normalized(
    key: &str,
    alt: bool,
    ctrl: bool,
    shift: bool,
    command: bool,
    hotkeys: &VibeControlHotkeys,
) -> Option<&'static str> {
    if let Some(binding) = &hotkeys.escape_grab {
        if binding.matches(key, alt, ctrl, shift, command) {
            return Some(action_id::VIBE_ESCAPE_GRAB);
        }
    }
    if let Some(binding) = &hotkeys.toggle_orb {
        if binding.matches(key, alt, ctrl, shift, command) {
            return Some(action_id::VIBE_TOGGLE_ORB);
        }
    }
    if let Some(binding) = &hotkeys.toggle_pip {
        if binding.matches(key, alt, ctrl, shift, command) {
            return Some(action_id::VIBE_TOGGLE_PIP);
        }
    }
    if let Some(binding) = &hotkeys.switch_display_prev {
        if binding.matches(key, alt, ctrl, shift, command) {
            return Some(action_id::SWITCH_DISPLAY_PREV);
        }
    }
    if let Some(binding) = &hotkeys.switch_display_next {
        if binding.matches(key, alt, ctrl, shift, command) {
            return Some(action_id::SWITCH_DISPLAY_NEXT);
        }
    }
    if let Some(binding) = &hotkeys.open_file_transfer {
        if binding.matches(key, alt, ctrl, shift, command) {
            return Some(action_id::VIBE_OPEN_FILE_TRANSFER);
        }
    }
    if let Some(binding) = &hotkeys.toggle_hud {
        if binding.matches(key, alt, ctrl, shift, command) {
            return Some(action_id::TOGGLE_QUALITY_MONITOR);
        }
    }
    None
}

/// Read keyboard-shortcut bindings from `LocalConfig` and refresh the cache.
///
/// Empty or invalid JSON falls back to `Bindings::default()` (disabled, no
/// bindings). Call this once at startup and again whenever the config is
/// written.
pub fn reload_from_config() {
    let raw = hbb_common::config::LocalConfig::get_option(LOCAL_CONFIG_KEY);
    #[cfg(target_os = "linux")]
    let is_wayland = crate::platform::linux::current_is_wayland();
    #[cfg(not(target_os = "linux"))]
    let is_wayland = false;
    reload_from_raw(&raw, std::env::consts::OS, is_wayland);
    #[cfg(target_os = "macos")]
    {
        reload_vibe_hotkeys_from_config();
        reload_vibe_system_shortcut_passthrough_from_config();
        reload_vibe_caps_lock_passthrough_from_config();
    }
}

fn reload_from_raw(raw: &str, platform: &str, is_wayland: bool) {
    let mut parsed: Bindings = if raw.is_empty() {
        Bindings::default()
    } else {
        match serde_json::from_str(&raw) {
            Ok(parsed) => parsed,
            Err(e) => {
                log::warn!("Failed to parse keyboard shortcut config: {}", e);
                Bindings::default()
            }
        }
    };
    // Match the controller capabilities in ShortcutModel, preserving storage
    // for a later return to another platform or display server.
    parsed.bindings.retain(|b| action_available_on_platform(&b.action, platform, is_wayland));
    match CACHE.write() {
        Ok(mut w) => {
            *w = Arc::new(parsed);
        }
        Err(poison) => {
            log::error!("Keyboard shortcut cache write lock is poisoned");
            *poison.into_inner() = Arc::new(parsed);
        }
    }
}

fn action_available_on_platform(action: &str, platform: &str, is_wayland: bool) -> bool {
    let mobile = matches!(platform, "android" | "ios");
    match action {
        action_id::TOGGLE_RELATIVE_MOUSE_MODE => !mobile && !is_wayland,
        // On macOS, VibeRemote manages display-switch and HUD hotkeys centrally
        // in `vibe-control-hotkeys` (single source of truth).
        action_id::SWITCH_DISPLAY_PREV
        | action_id::SWITCH_DISPLAY_NEXT
        | action_id::TOGGLE_QUALITY_MONITOR => platform != "macos",
        action_id::TOGGLE_FULLSCREEN | action_id::SCREENSHOT | action_id::SWITCH_TAB_NEXT
        | action_id::SWITCH_TAB_PREV | action_id::CLOSE_TAB | action_id::SWITCH_SIDES
        | action_id::TOGGLE_TOOLBAR | action_id::PIN_TOOLBAR | action_id::SWITCH_DISPLAY_ALL
        | action_id::TOGGLE_ENABLE_FILE_COPY_PASTE | action_id::KEYBOARD_MODE_MAP
        | action_id::KEYBOARD_MODE_TRANSLATE | action_id::KEYBOARD_MODE_LEGACY
        | action_id::TOGGLE_SHOW_MY_CURSOR | action_id::TOGGLE_ZOOM_CURSOR => !mobile,
        action_id::RESET_CANVAS => mobile,
        action_id::TOGGLE_RECORDING | action_id::TOGGLE_VOICE_CALL => platform != "ios",
        _ => true,
    }
}

/// Snapshot of the currently cached bindings. Cheap (one atomic increment) —
/// safe to call on every keystroke.
pub fn current() -> Arc<Bindings> {
    match CACHE.read() {
        Ok(b) => Arc::clone(&b),
        Err(poison) => {
            log::error!("Keyboard shortcut cache read lock is poisoned");
            Arc::clone(&poison.into_inner())
        }
    }
}

/// Match an `rdev::Event` against the cached bindings. Returns the matched
/// action id, or `None` if no binding fires.
///
/// A bound chord belongs to RustDesk: it is consumed even when the action is
/// unavailable in the current session (e.g. screenshot on a peer that does not
/// support it), and the Flutter side then does nothing. It is never forwarded
/// to the remote, so what a chord does depends on the binding alone, not on
/// session state the user cannot see.
pub fn match_event(event: &rdev::Event) -> Option<String> {
    // Intercept macOS VibeRemote control hotkeys before upstream `enabled` /
    // `pass_through` gating so `rdev::grab` (`CGEventTap`) still surfaces
    // `vibe_toggle_orb` and `vibe_toggle_pip` to Flutter.
    #[cfg(target_os = "macos")]
    if let Some(key_name) = vibe_event_to_key_name(event) {
        let (alt, ctrl, shift, command) =
            crate::keyboard::client::get_modifiers_state(false, false, false, false);
        if alt || ctrl || command {
            let hotkeys = current_vibe_hotkeys();
            if let Some(action) =
                match_vibe_control_normalized(&key_name, alt, ctrl, shift, command, &hotkeys)
            {
                return Some(action.to_owned());
            }
        }
    }
    let bindings = current();
    if !bindings.enabled || bindings.pass_through {
        return None;
    }
    // Note: `match_normalized` re-checks both flags below — this short-circuit
    // is just to avoid the `event_to_key_name` + `get_modifiers_state` work
    // in the common bypass case.
    let key_name = event_to_key_name(event)?;
    let (alt, ctrl, shift, command) =
        crate::keyboard::client::get_modifiers_state(false, false, false, false);
    let mods = normalize_modifiers(alt, ctrl, shift, command);
    let action = match_normalized(&key_name, &mods, &bindings)?;
    // AltGraph is text input, not the ordinary Alt recorded in a shortcut.
    // Keep the shared modifier snapshot unchanged for remote key encoding.
    #[cfg(target_os = "windows")]
    if unsafe { super::IS_0X021D_DOWN }
        && super::MODIFIERS_STATE.lock().unwrap().get(&rdev::Key::AltGr) == Some(&true)
    {
        return None;
    }
    #[cfg(target_os = "linux")]
    if super::MODIFIERS_STATE.lock().unwrap().get(&rdev::Key::AltGr) == Some(&true) {
        match crate::platform::linux::right_alt_is_level3_shift() {
            Ok(true) => return None,
            Ok(false) => {}
            Err(err) => {
                hbb_common::throttled_log!(std::time::Duration::from_secs(5), warn,
                    "Cannot identify AltGraph for keyboard shortcuts: {}", err);
                return None;
            }
        }
    }
    Some(action.to_owned())
}

#[cfg(feature = "flutter")]
lazy_static::lazy_static! {
    /// Physical keys whose press fired a shortcut and whose release has not
    /// arrived yet. Every event of such a key belongs to RustDesk until its
    /// release, whatever the modifiers do meanwhile: auto repeats and the
    /// release are consumed and never reach the remote.
    ///
    /// Ownership is physical, so it is shared by every session: a shortcut
    /// can switch focus or close its own session before the key is released,
    /// and the session that receives the release is not the one that fired.
    /// It is never dropped with a session. A key whose release is missed
    /// heals itself: its next press is consumed as a repeat and that release
    /// removes it.
    static ref FIRED_KEYS: std::sync::Mutex<std::collections::HashSet<rdev::Key>> =
        Default::default();
    /// Actions waiting for the release of the key that fired them, with the
    /// session that fired them. See `runs_on_release`.
    static ref RELEASE_ACTIONS: std::sync::Mutex<
        std::collections::HashMap<rdev::Key, (hbb_common::SessionID, String)>,
    > = Default::default();
    static ref RELEASED_MODIFIERS: std::sync::Mutex<
        std::collections::HashMap<hbb_common::SessionID, std::collections::HashMap<rdev::Key, rdev::Event>>,
    > = Default::default();
}

/// Actions that move keyboard focus to another session or a dialog. They run when the
/// key that fired them is released, not when it is pressed, so the matcher
/// that consumed the press also sees its repeats and its release. The next
/// session may route its keys through the other matcher (Flutter's legacy
/// path on Linux), which never saw the press. Mirrors
/// `kShortcutActionsRunOnKeyUp` in `shortcut_constants.dart`; both are
/// checked against `flutter/test/fixtures/key_up_shortcut_actions.json`.
const RELEASE_ACTION_IDS: &[&str] = &[
    action_id::CLOSE_TAB,
    action_id::SWITCH_TAB_NEXT,
    action_id::SWITCH_TAB_PREV,
    action_id::RESTART_REMOTE,
    action_id::SWITCH_SIDES,
    action_id::TOGGLE_CHAT,
];

pub fn runs_on_release(action_id: &str) -> bool {
    // A clipboard consent dialog can consume the trigger release. Web keeps
    // this action on key-down for browser clipboard user activation.
    // `VIBE_TOGGLE_PIP`, `VIBE_ESCAPE_GRAB`, and `VIBE_OPEN_FILE_TRANSFER`
    // pause macOS keyboard grab or open a window that shifts focus; firing on
    // release lets the active grab receive the matching KeyRelease and clear
    // `FIRED_KEYS` before focus/grab changes.
    action_id == action_id::SEND_CLIPBOARD_KEYSTROKES
        || action_id == action_id::VIBE_TOGGLE_PIP
        || action_id == action_id::VIBE_ESCAPE_GRAB
        || action_id == action_id::VIBE_OPEN_FILE_TRANSFER
        || RELEASE_ACTION_IDS.contains(&action_id)
}

/// Forget the modifiers a session released on its remote and the actions it
/// still owes on key release. Fired keys are physical and stay owned until
/// their release, whichever session gets it.
#[cfg(feature = "flutter")]
pub fn clear_session_state(session_id: &hbb_common::SessionID) {
    RELEASE_ACTIONS.lock().unwrap().retain(|_, (sid, _)| sid != session_id);
    let held = RELEASED_MODIFIERS.lock().unwrap().remove(session_id);
    if let Some(held) = held {
        {
            let mut state = super::MODIFIERS_STATE.lock().unwrap();
            for key in held.keys() {
                state.insert(*key, false);
            }
        }
        let mut to_release = super::TO_RELEASE.lock().unwrap();
        for key in held.keys() {
            to_release.remove(key);
        }
    }
}

/// Clear local state on focus loss when the shortcut already released the remote key.
#[cfg(feature = "flutter")]
pub(super) fn release_modifier_on_leave(key: rdev::Key) -> bool {
    let sid = crate::flutter::get_cur_session_id();
    let mut released = RELEASED_MODIFIERS.lock().unwrap();
    let Some(held) = released.get_mut(&sid) else { return false };
    if held.remove(&key).is_none() {
        return false;
    }
    if held.is_empty() {
        released.remove(&sid);
    }
    drop(released);
    super::MODIFIERS_STATE.lock().unwrap().insert(key, false);
    true
}

#[cfg(feature = "flutter")]
pub fn enter_view_only(session_id: &hbb_common::SessionID) {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    if super::IS_RDEV_ENABLED.load(std::sync::atomic::Ordering::SeqCst) {
        return;
    }
    // The Flutter input source stops routing key events here, so the release
    // of a fired key can no longer reach this matcher.
    FIRED_KEYS.lock().unwrap().clear();
    RELEASE_ACTIONS.lock().unwrap().clear();
    clear_session_state(session_id);
}

#[cfg(feature = "flutter")]
pub fn transfer_released_modifiers(from: &hbb_common::SessionID, to: &hbb_common::SessionID) {
    if from == to {
        return;
    }
    let mut released = RELEASED_MODIFIERS.lock().unwrap();
    if let Some(held) = released.remove(from) {
        released.entry(*to).or_default().extend(held);
    }
}

/// Match `event` against the cached bindings; if it matched, push a
/// `shortcut_triggered` Flutter session event and return `true` so the caller
/// can `return` early. Returns `false` when no shortcut fired (caller should
/// continue with normal key handling).
///
/// `session_id`:
/// * `Some(&id)` — Flutter FFI path: dispatch to the exact session whose key
///   event we're processing. No dependence on the global focus tracker.
/// * `None` — rdev grab loop: the loop is process-wide and has no way to know
///   which Flutter session id the keystroke was meant for, so route to the
///   globally-current session via `flutter::get_cur_session_id()`.
///
/// `peer` and `send` must belong to the same session as `session_id`, so the
/// remote key releases go to the session the chord was typed into.
#[cfg(feature = "flutter")]
pub fn try_dispatch(
    session_id: Option<&hbb_common::SessionID>,
    event: &rdev::Event,
    keyboard_mode: &str,
    peer: impl FnOnce() -> String,
    send: impl Fn(&base::message_proto::KeyEvent),
) -> bool {
    use rdev::EventType;
    let resolved;
    let sid = match session_id {
        Some(id) => id,
        None => {
            resolved = crate::flutter::get_cur_session_id();
            &resolved
        }
    };
    if let EventType::KeyRelease(key) = event.event_type {
        let mut released = RELEASED_MODIFIERS.lock().unwrap();
        if let Some(held) = released.get_mut(sid) {
            held.remove(&key);
            if held.is_empty() {
                released.remove(sid);
            }
        }
    }
    {
        let mut fired = FIRED_KEYS.lock().unwrap();
        match event.event_type {
            EventType::KeyPress(k) if fired.contains(&k) => return true,
            EventType::KeyRelease(k) if fired.remove(&k) => {
                // X11 Source 1 can report auto-repeat as release/press pairs.
                // Held shortcuts may fire again until the backend normalizes them.
                drop(fired);
                let pending = RELEASE_ACTIONS.lock().unwrap().remove(&k);
                if let Some((sid, action_id)) = pending {
                    push_shortcut_event(&sid, &action_id);
                }
                return true;
            }
            _ => {}
        }
    }
    // A forwarded press keeps ownership through repeats. Adding modifiers
    // while it is held must not consume the key-up owed to the remote.
    let action_id = match event.event_type {
        EventType::KeyPress(key) if super::TO_RELEASE.lock().unwrap().contains_key(&key) => None,
        _ => match_event(event),
    };
    let Some(action_id) = action_id else {
        restore_remote_modifiers(sid, event, keyboard_mode, peer, &send);
        return false;
    };
    let peer = peer();
    if runs_on_release(&action_id)
        || matches!(action_id.as_str(),
            action_id::TOGGLE_VIEW_ONLY | action_id::TOGGLE_SHOW_MY_CURSOR
            | action_id::INSERT_LOCK | action_id::SEND_CTRL_ALT_DEL
            | action_id::KEYBOARD_MODE_MAP | action_id::KEYBOARD_MODE_TRANSLATE
            | action_id::KEYBOARD_MODE_LEGACY)
    {
        release_remote_non_modifiers(keyboard_mode, &peer, &send);
    }
    release_remote_keys(sid, keyboard_mode, &peer, &send);
    if let EventType::KeyPress(k) = event.event_type {
        FIRED_KEYS.lock().unwrap().insert(k);
        let mut pending = RELEASE_ACTIONS.lock().unwrap();
        if runs_on_release(&action_id) {
            pending.insert(k, (*sid, action_id));
            return true;
        }
        pending.remove(&k);
    }
    push_shortcut_event(sid, &action_id);
    true
}

#[cfg(feature = "flutter")]
fn push_shortcut_event(session_id: &hbb_common::SessionID, action_id: &str) {
    if let Some(session) = crate::flutter::sessions::get_session_by_session_id(session_id) {
        session.ui_handler.push_event_to(
            "shortcut_triggered",
            &[("action", action_id)],
            &[session_id],
        );
    }
}

#[cfg(feature = "flutter")]
fn restore_remote_modifiers(
    session_id: &hbb_common::SessionID,
    event: &rdev::Event,
    keyboard_mode: &str,
    peer: impl FnOnce() -> String,
    send: &impl Fn(&base::message_proto::KeyEvent),
) {
    use super::{event_to_key_events, get_keyboard_mode_enum, is_modifier, MODIFIERS_STATE};

    let rdev::EventType::KeyPress(key) = event.event_type else { return };
    if is_modifier(&key) {
        return;
    }
    let held = RELEASED_MODIFIERS.lock().unwrap().remove(session_id);
    let Some(mut held) = held else { return };
    {
        let state = MODIFIERS_STATE.lock().unwrap();
        held.retain(|key, _| state.get(key).copied().unwrap_or(false));
    }
    if held.is_empty() {
        return;
    }
    let peer = peer();
    let mode = get_keyboard_mode_enum(keyboard_mode);
    for event in held.into_values() {
        for key_event in event_to_key_events(peer.clone(), &event, mode, None) {
            send(&key_event);
        }
    }
}

// Actions that move focus, stop input or change its mode must release ordinary
// keys too: their physical key-up may no longer balance the original key-down.
#[cfg(feature = "flutter")]
fn release_remote_non_modifiers(
    keyboard_mode: &str,
    peer: &str,
    send: &impl Fn(&base::message_proto::KeyEvent),
) {
    use super::{event_to_key_events, get_keyboard_mode_enum, is_modifier, TO_RELEASE};
    let held: Vec<_> = TO_RELEASE.lock().unwrap().iter()
        .filter(|(key, _)| !is_modifier(key))
        .map(|(key, event)| (*key, event.clone()))
        .collect();
    let mode = get_keyboard_mode_enum(keyboard_mode);
    for (key, mut event) in held {
        event.event_type = rdev::EventType::KeyRelease(key);
        for key_event in event_to_key_events(peer.to_owned(), &event, mode, None) {
            send(&key_event);
        }
    }
}

/// Release the remote modifiers before an action, preserving unrelated held keys.
///
/// Unlike `keyboard::release_remote_keys` this keeps the local modifier state:
/// the user is still physically holding the modifiers, and the next key of
/// the chord (or an auto repeat) must still see them. It also sends through
/// `send` instead of the globally current session.
#[cfg(feature = "flutter")]
fn release_remote_keys(
    session_id: &hbb_common::SessionID,
    keyboard_mode: &str,
    peer: &str,
    send: &impl Fn(&base::message_proto::KeyEvent),
) {
    use super::{event_to_key_events, get_keyboard_mode_enum, is_modifier, MODIFIERS_STATE, TO_RELEASE};
    use rdev::{EventType, Key};

    let mode = get_keyboard_mode_enum(keyboard_mode);
    let to_release: Vec<_> = TO_RELEASE.lock().unwrap().iter()
        .filter(|(key, _)| is_modifier(key))
        .map(|(key, event)| (*key, event.clone()))
        .collect();
    let held: Vec<(Key, rdev::Event)> = {
        let state = MODIFIERS_STATE.lock().unwrap();
        to_release
            .iter()
            .filter(|(k, _)| state.get(k).copied().unwrap_or(false))
            .map(|(key, event)| (*key, event.clone()))
            .collect()
    };
    let swap_ctrl_cmd = crate::flutter::sessions::get_session_by_session_id(session_id)
        .is_some_and(|session| session.get_toggle_option("allow_swap_key".into()));
    // A consumed Alt/Meta-only chord must not activate Windows menus or Start.
    let neutralize_menu = peer == "windows"
        && !to_release.is_empty()
        && to_release.iter().all(|(key, _)| matches!(key, Key::Alt | Key::AltGr)
            || (swap_ctrl_cmd && matches!(key, Key::ControlLeft | Key::ControlRight))
            || (!swap_ctrl_cmd && matches!(key, Key::MetaLeft | Key::MetaRight)));
    if neutralize_menu {
        send_windows_menu_ctrl(true, swap_ctrl_cmd, send);
    }
    for (key, mut event) in to_release {
        event.event_type = EventType::KeyRelease(key);
        for key_event in event_to_key_events(peer.to_owned(), &event, mode, None) {
            send(&key_event);
        }
    }
    if neutralize_menu {
        send_windows_menu_ctrl(false, swap_ctrl_cmd, send);
    }
    {
        let mut state = MODIFIERS_STATE.lock().unwrap();
        for (key, _) in &held {
            state.insert(*key, true);
        }
    }
    RELEASED_MODIFIERS.lock().unwrap().insert(
        *session_id, held.iter().cloned().collect()
    );
    // Focus-loss cleanup must still reset modifiers released outside the grab.
    TO_RELEASE.lock().unwrap().extend(held);
}

#[cfg(all(feature = "flutter", any(target_os = "macos", test)))]
pub(crate) fn release_remote_modifiers_for_system_bypass(
    keyboard_mode: &str,
    peer: impl FnOnce() -> String,
    send: impl Fn(&base::message_proto::KeyEvent),
) {
    let sid = crate::flutter::get_cur_session_id();
    let peer = peer();
    release_remote_keys(&sid, keyboard_mode, &peer, &send);
}

#[cfg(feature = "flutter")]
fn send_windows_menu_ctrl(
    down: bool,
    swap_ctrl_cmd: bool,
    send: &impl Fn(&base::message_proto::KeyEvent),
) {
    use base::message_proto::{KeyEvent, KeyboardMode};
    const LEFT_CTRL_SCAN_CODE: u32 = 0x1d;
    const LEFT_META_SCAN_CODE: u32 = 0xe05b;
    let mut event = KeyEvent::new();
    // Keep Ctrl in Map mode: Legacy sync could release Alt/Meta before Ctrl.
    event.mode = KeyboardMode::Map.into();
    // The session sender swaps this packet too; the mask must arrive as Ctrl.
    event.set_chr(if swap_ctrl_cmd {
        LEFT_META_SCAN_CODE
    } else {
        LEFT_CTRL_SCAN_CODE
    });
    event.down = down;
    send(&event);
}

fn mods_bits(m: &[Modifier]) -> u8 {
    let mut bits = 0u8;
    for x in m {
        bits |= match x {
            Modifier::Primary => 1,
            Modifier::Alt     => 2,
            Modifier::Shift   => 4,
            // macOS users can bind shortcuts that use Control independently
            // of Command. On Win/Linux this variant should never appear in a
            // saved binding (`normalize_modifiers` collapses Ctrl into
            // Primary), but we still give it a distinct bit so a hand-edited
            // config can't accidentally collide with another modifier.
            Modifier::Ctrl    => 8,
        };
    }
    bits
}

fn mods_equal(a: &[Modifier], b: &[Modifier]) -> bool {
    mods_bits(a) == mods_bits(b)
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;

    fn make_press(k: rdev::Key) -> rdev::Event {
        let mut event = rdev::Event {
            time: std::time::SystemTime::now(),
            unicode: None,
            platform_code: 0,
            position_code: 0,
            event_type: rdev::EventType::KeyPress(k),
            usb_hid: 0,
            #[cfg(any(target_os = "windows", target_os = "macos"))]
            extra_data: 0,
        };
        #[cfg(target_os = "windows")]
        {
            event.platform_code = rdev::win_code_from_key(k).unwrap_or_default();
            event.position_code = rdev::win_scancode_from_key(k).unwrap_or_default();
        }
        #[cfg(target_os = "macos")]
        {
            event.platform_code = rdev::macos_keycode_from_key(k).unwrap_or_default() as _;
            event.position_code = event.platform_code;
        }
        #[cfg(target_os = "linux")]
        {
            event.position_code = rdev::linux_keycode_from_key(k).unwrap_or_default();
            event.platform_code = event.position_code;
        }
        #[cfg(any(target_os = "android", target_os = "ios"))]
        {
            event.usb_hid = rdev::usb_hid_keycode_from_key(k).unwrap_or_default();
        }
        event
    }

    /// Cross-language parity for default bindings. The fixture file is the
    /// shared source of truth — Dart has a mirror test against the same file
    /// (`kDefaultShortcutBindings matches fixture` in
    /// `flutter/test/keyboard_shortcuts_test.dart`). Any drift on either
    /// side breaks one of the two tests.
    #[test]
    fn default_bindings_match_fixture_json() {
        let fixture: serde_json::Value = serde_json::from_str(include_str!(
            "../../flutter/test/fixtures/default_keyboard_shortcuts.json"
        ))
        .expect("fixture is valid JSON");
        let actual: serde_json::Value =
            serde_json::to_value(default_bindings()).expect("serialize defaults");
        assert_eq!(
            fixture, actual,
            "default_bindings() drifted from \
             flutter/test/fixtures/default_keyboard_shortcuts.json — update \
             shortcuts.rs, the fixture, and Dart kDefaultShortcutBindings together"
        );
    }

    #[test]
    fn match_returns_none_when_pass_through() {
        let bindings = Bindings {
            enabled: true,
            pass_through: true,
            bindings: default_bindings(),
        };
        let result = match_normalized(
            "p",
            &[Modifier::Primary, Modifier::Alt, Modifier::Shift],
            &bindings,
        );
        assert_eq!(result, None);
    }

    #[test]
    fn match_returns_none_when_disabled() {
        let bindings = Bindings { enabled: false, pass_through: false, bindings: default_bindings() };
        let result = match_normalized("p", &[Modifier::Primary, Modifier::Alt, Modifier::Shift], &bindings);
        assert_eq!(result, None);
    }

    #[test]
    fn match_screenshot_when_enabled() {
        let bindings = Bindings { enabled: true, pass_through: false, bindings: default_bindings() };
        let result = match_normalized("p", &[Modifier::Primary, Modifier::Alt, Modifier::Shift], &bindings);
        assert_eq!(result, Some(action_id::SCREENSHOT));
    }

    #[test]
    fn match_returns_none_when_modifiers_partial() {
        let bindings = Bindings { enabled: true, pass_through: false, bindings: default_bindings() };
        // missing Shift
        let result = match_normalized("p", &[Modifier::Primary, Modifier::Alt], &bindings);
        assert_eq!(result, None);
    }

    #[test]
    fn match_does_not_fire_on_extra_unbound_keys() {
        let bindings = Bindings { enabled: true, pass_through: false, bindings: default_bindings() };
        let result = match_normalized("z", &[Modifier::Primary, Modifier::Alt, Modifier::Shift], &bindings);
        assert_eq!(result, None);
    }

    #[test]
    fn match_handles_duplicate_modifiers_in_input() {
        // A user-edited config could contain duplicate modifiers; the matcher must
        // treat the modifier list as a set, not a multiset.
        let bindings = Bindings {
            enabled: true,
            pass_through: false,
            bindings: vec![Binding {
                action: "x".into(),
                mods: vec![Modifier::Primary, Modifier::Alt],
                key: "a".into(),
            }],
        };
        // Caller passes Primary twice — must not match a binding with Primary+Alt.
        assert_eq!(
            match_normalized("a", &[Modifier::Primary, Modifier::Primary], &bindings),
            None,
        );
        // Caller passes Primary+Alt with one duplicate — should still match.
        assert_eq!(
            match_normalized("a", &[Modifier::Primary, Modifier::Alt, Modifier::Alt], &bindings),
            Some("x"),
        );
    }

    #[test]
    fn modifier_normalization_primary_resolves_per_os() {
        // On Win/Linux: pressing Ctrl satisfies Primary
        let mods = normalize_modifiers(/*alt=*/true, /*ctrl=*/true, /*shift=*/true, /*command=*/false);
        if cfg!(any(target_os = "macos", target_os = "ios")) {
            // On Apple platforms Ctrl is NOT primary
            assert!(!mods.contains(&Modifier::Primary));
            assert!(mods.contains(&Modifier::Ctrl));
        } else {
            assert!(mods.contains(&Modifier::Primary));
        }
        assert!(mods.contains(&Modifier::Alt));
        assert!(mods.contains(&Modifier::Shift));
    }

    #[test]
    fn modifier_normalization_command_is_primary_on_apple() {
        let mods = normalize_modifiers(true, false, true, /*command=*/true);
        if cfg!(any(target_os = "macos", target_os = "ios")) {
            assert!(mods.contains(&Modifier::Primary));
        } else {
            // On Win/Linux Command/Meta is NOT primary
            assert!(!mods.contains(&Modifier::Primary));
        }
    }

    #[test]
    fn match_refuses_zero_modifier_bindings() {
        // Defense-in-depth: a hand-edited config with empty `mods` must NOT
        // turn every plain "P" press into a screenshot shortcut, which would
        // swallow all typing in the remote session. The recording dialog
        // already refuses to save such bindings, but the matcher must hold
        // the line independently.
        let bindings = Bindings {
            enabled: true,
            pass_through: false,
            bindings: vec![Binding {
                action: "screenshot".into(),
                mods: vec![],
                key: "p".into(),
            }],
        };
        assert_eq!(match_normalized("p", &[], &bindings), None);
        // Even with extra modifiers held by the user, a zero-mod binding
        // still doesn't match (no shape of held modifiers can equal the
        // empty saved set after the empty-check skips the entry).
        assert_eq!(
            match_normalized("p", &[Modifier::Primary], &bindings),
            None,
        );
    }

    /// The native Flutter path turns a key into a name through its USB HID
    /// usage (`rdev::usb_hid_key_from_code` -> `event_to_key_name`); the Dart
    /// recorder does the same through `physicalKeyName`. Both are checked
    /// against the same fixture, so a binding recorded on any keyboard layout
    /// matches the key that was pressed.
    #[test]
    fn usb_hid_keys_match_fixture() {
        let pairs: Vec<(String, u32)> = serde_json::from_str(include_str!(
            "../../flutter/test/fixtures/shortcut_key_usb_hid.json"
        ))
        .expect("parse fixture");
        for (name, usage) in pairs {
            let key = rdev::usb_hid_key_from_code(usage);
            assert_eq!(
                event_to_key_name(&make_press(key)).as_deref(),
                Some(name.as_str()),
                "USB HID {usage:#04x}"
            );
        }
    }

    /// Serializes the tests that write the global `CACHE`.
    pub(in crate::keyboard) static CACHE_TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    #[test]
    fn reload_handles_missing_and_invalid_json() {
        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        // empty (no value set) → defaults
        reload_from_raw("", "windows", false);
        let b = current();
        assert!(!b.enabled);
        assert!(b.bindings.is_empty());

        // invalid JSON → defaults (no panic)
        reload_from_raw("not json", "windows", false);
        let b = current();
        assert!(!b.enabled);
    }

    #[test]
    fn wayland_binding_is_inactive_and_returns_on_x11() {
        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let raw = r#"{
            "enabled": true, "pass_through": false, "bindings": [
                {"action":"toggle_relative_mouse_mode","mods":["primary"],"key":"r"},
                {"action":"toggle_mute","mods":["primary"],"key":"m"}
            ]
        }"#;
        reload_from_raw(raw, "linux", false);
        let original = current();
        for is_wayland in [true, false] {
            reload_from_raw(raw, "linux", is_wayland);
            let active = current();
            assert!(active.enabled);
            assert!(!active.pass_through);
            assert_eq!(
                match_normalized("r", &[Modifier::Primary], &active),
                if is_wayland { None } else { Some(action_id::TOGGLE_RELATIVE_MOUSE_MODE) },
            );
            assert_eq!(match_normalized("m", &[Modifier::Primary], &active), Some(action_id::TOGGLE_MUTE));
        }
        assert_eq!(match_normalized("r", &[Modifier::Primary], &original), Some(action_id::TOGGLE_RELATIVE_MOUSE_MODE));
    }

    #[test]
    fn active_cache_omits_platform_hidden_saved_actions() {
        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let actions = [action_id::SWITCH_DISPLAY_ALL, action_id::KEYBOARD_MODE_MAP,
            action_id::TOGGLE_SHOW_MY_CURSOR, action_id::TOGGLE_ZOOM_CURSOR,
            action_id::TOGGLE_RECORDING, action_id::TOGGLE_VOICE_CALL,
            action_id::RESET_CANVAS, action_id::TOGGLE_MUTE, action_id::SEND_CTRL_ALT_DEL];
        let saved = Bindings { enabled: true, pass_through: false,
            bindings: actions.iter().map(|action| Binding {
                action: (*action).into(), mods: vec![Modifier::Primary], key: "m".into(),
            }).collect() };
        let raw = serde_json::to_string(&saved).unwrap();
        for (platform, expected) in [
            ("android", vec![action_id::TOGGLE_RECORDING, action_id::TOGGLE_VOICE_CALL,
                action_id::RESET_CANVAS, action_id::TOGGLE_MUTE, action_id::SEND_CTRL_ALT_DEL]),
            ("ios", vec![action_id::RESET_CANVAS, action_id::TOGGLE_MUTE, action_id::SEND_CTRL_ALT_DEL]),
            ("macos", actions.iter().copied().filter(|a| *a != action_id::RESET_CANVAS).collect()),
        ] {
            reload_from_raw(&raw, platform, false);
            let active = current();
            assert_eq!(active.bindings.iter().map(|b| b.action.as_str()).collect::<Vec<_>>(), expected, "{platform}");
        }
        assert_eq!(serde_json::from_str::<Bindings>(&raw).unwrap(), saved);
    }

    #[cfg(feature = "flutter")]
    fn make_release(k: rdev::Key) -> rdev::Event {
        let mut e = make_press(k);
        e.event_type = rdev::EventType::KeyRelease(k);
        e
    }

    /// Holding the chord modifiers and pressing two bound keys must fire both
    /// actions once each: releasing the modifiers on the remote must not clear
    /// them locally, and overlapping fired keys each own their repeats and
    /// release.
    #[cfg(feature = "flutter")]
    #[test]
    fn dispatch_consumes_overlapping_fired_keys() {
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let chord = enable_defaults_and_hold_chord();
        // Records the action of every press that dispatched: a press whose key
        // was not already fired before the call.
        let fired = std::cell::RefCell::new(Vec::new());
        let dispatch = |e: &rdev::Event| {
            let before = fired_keys();
            let action = match_event(e);
            let hit = try_dispatch(Some(&SID_A), e, "map", || "windows".into(), |_| {});
            if let rdev::EventType::KeyPress(k) = e.event_type {
                if hit && !before.contains(&k) {
                    fired.borrow_mut().push(action.unwrap_or_default());
                }
            }
            hit
        };

        assert!(dispatch(&make_press(Key::KeyP)));
        {
            let state = super::super::MODIFIERS_STATE.lock().unwrap();
            for k in chord {
                assert_eq!(state.get(&k), Some(&true), "{k:?} must stay held locally");
            }
        }
        assert!(dispatch(&make_press(Key::KeyC)), "second chord key fires");
        assert!(dispatch(&make_press(Key::KeyP)), "P repeat is consumed");
        assert!(dispatch(&make_release(Key::KeyP)), "P release is consumed");
        assert!(dispatch(&make_release(Key::KeyC)), "C release is consumed");
        assert!(fired_keys().is_empty());
        assert_eq!(
            *fired.borrow(),
            vec![action_id::SCREENSHOT.to_owned(), action_id::TOGGLE_CHAT.to_owned()]
        );

        release_chord(chord);
    }

    /// A fired key stays owned until its release even after the modifiers go.
    #[cfg(feature = "flutter")]
    #[test]
    fn dispatch_consumes_fired_key_after_modifiers_release() {
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let chord = enable_defaults_and_hold_chord();
        let dispatch =
            |e: &rdev::Event| try_dispatch(Some(&SID_A), e, "map", || "windows".into(), |_| {});

        assert!(dispatch(&make_press(Key::KeyP)));
        release_chord(chord);
        assert!(dispatch(&make_press(Key::KeyP)), "repeat without modifiers is consumed");
        assert!(dispatch(&make_release(Key::KeyP)), "release without modifiers is consumed");
        assert!(!dispatch(&make_press(Key::KeyP)), "a new press without the chord passes");
        assert!(!dispatch(&make_release(Key::KeyP)));
    }

    /// Close tab is itself a shortcut: the session that fired the key is gone
    /// before the key is released, and the session that receives the rest of
    /// the key's events still owns them.
    #[cfg(feature = "flutter")]
    #[test]
    fn dispatch_keeps_fired_key_after_session_close() {
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let chord = enable_defaults_and_hold_chord();
        let dispatch = |sid: &hbb_common::SessionID, e: &rdev::Event| {
            try_dispatch(Some(sid), e, "map", || "windows".into(), |_| {})
        };

        assert!(dispatch(&SID_A, &make_press(Key::KeyP)));
        clear_session_state(&SID_A);
        assert!(dispatch(&SID_B, &make_press(Key::KeyP)), "repeat stays consumed after A closed");
        release_chord(chord);
        assert!(dispatch(&SID_B, &make_press(Key::KeyP)), "repeat without the chord too");
        assert!(dispatch(&SID_B, &make_release(Key::KeyP)), "release stays consumed after A closed");
        assert!(fired_keys().is_empty());
        assert!(!dispatch(&SID_B, &make_press(Key::KeyP)), "a new press without the chord passes");
        assert!(!dispatch(&SID_B, &make_release(Key::KeyP)));
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn dispatch_consumes_fired_key_after_session_switch() {
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let chord = enable_defaults_and_hold_chord();
        let previous_session = crate::flutter::get_cur_session_id();
        crate::flutter::set_cur_session_id(SID_A);
        let dispatch = |e: &rdev::Event| {
            try_dispatch(None, e, "map", || "windows".into(), |_| {})
        };

        assert!(dispatch(&make_press(Key::KeyP)));
        crate::flutter::set_cur_session_id(SID_B);
        release_chord(chord);
        assert!(dispatch(&make_press(Key::KeyP)), "repeat stays consumed in the new tab");
        clear_session_state(&SID_A);
        crate::flutter::set_cur_session_id(SID_A);
        assert!(dispatch(&make_press(Key::KeyP)), "repeat stays consumed after switching back");
        crate::flutter::set_cur_session_id(SID_B);
        assert!(dispatch(&make_release(Key::KeyP)), "release stays consumed in the new tab");
        crate::flutter::set_cur_session_id(SID_A);
        assert!(!dispatch(&make_press(Key::KeyP)), "new press is not a stale repeat");
        crate::flutter::set_cur_session_id(previous_session);
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn dispatch_preserves_modifier_cleanup_on_leave() {
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let chord = enable_defaults_and_hold_chord();
        assert!(try_dispatch(
            Some(&SID_A), &make_press(Key::KeyP), "map", || "windows".into(), |_| {}
        ));
        super::super::release_remote_keys("map");
        assert_eq!(
            super::super::client::get_modifiers_state(false, false, false, false),
            (false, false, false, false),
            "leaving the remote image must clear modifiers even after a shortcut"
        );
        release_chord(chord);
        reset_fired_keys();
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn repeated_shortcuts_leave_remote_modifiers_released() {
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let chord = enable_defaults_and_hold_chord();
        let remote_held = std::cell::RefCell::new(
            chord.into_iter().collect::<std::collections::HashSet<_>>()
        );
        for key in [Key::KeyP, Key::KeyC] {
            assert!(try_dispatch(
                Some(&SID_A),
                &make_press(key),
                "map",
                || "windows".into(),
                |event| {
                    let key = rdev::win_key_from_scancode(event.chr());
                    assert!(chord.contains(&key), "only held modifiers are released");
                    assert!(
                        key != Key::Alt || !event.down,
                        "pressing Alt again activates the Windows system menu and eats the next character"
                    );
                    if event.down {
                        remote_held.borrow_mut().insert(key);
                    } else {
                        remote_held.borrow_mut().remove(&key);
                    }
                },
            ));
            assert!(remote_held.borrow().is_empty());
        }
        release_chord(chord);
        reset_fired_keys();
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn shortcut_cleanup_keeps_unrelated_keys_held() {
        use base::message_proto::KeyboardMode;
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        for action in [action_id::TOGGLE_MUTE, action_id::TOGGLE_CHAT,
            action_id::TOGGLE_VIEW_ONLY, action_id::TOGGLE_SHOW_MY_CURSOR,
            action_id::INSERT_LOCK, action_id::SEND_CTRL_ALT_DEL,
            action_id::KEYBOARD_MODE_MAP, action_id::KEYBOARD_MODE_TRANSLATE,
            action_id::KEYBOARD_MODE_LEGACY]
        {
            let chord = enable_defaults_and_hold_chord();
            let mut bindings = default_bindings();
            bindings.iter_mut().find(|b| b.key == "s").unwrap().action = action.into();
            *CACHE.write().unwrap() = Arc::new(Bindings { enabled: true, pass_through: false, bindings });
            release_chord(chord);
            super::super::event_to_key_events(
                "windows".into(), &make_press(Key::KeyW), KeyboardMode::Map, Some(0),
            );
            for key in chord {
                super::super::event_to_key_events(
                    "windows".into(), &make_press(key), KeyboardMode::Map, Some(0),
                );
            }
            let sent = std::cell::RefCell::new(Vec::new());
            let consumed = try_dispatch(
                Some(&SID_A), &make_press(Key::KeyS), "map", || "windows".into(),
                |event| sent.borrow_mut().push((rdev::win_key_from_scancode(event.chr()), event.down)),
            );
            let tracked = super::super::TO_RELEASE.lock().unwrap().contains_key(&Key::KeyW);
            super::super::event_to_key_events(
                "windows".into(), &make_release(Key::KeyW), KeyboardMode::Map, Some(0),
            );
            release_chord(chord);
            reset_fired_keys();
            clear_session_state(&SID_A);

            assert!(consumed);
            let keep_held = action == action_id::TOGGLE_MUTE;
            assert_eq!(tracked, keep_held, "held key tracking after {action}");
            let w_events: Vec<_> = sent.borrow().iter()
                .filter(|(key, _)| *key == Key::KeyW).map(|(_, down)| *down).collect();
            assert_eq!(w_events, if keep_held { vec![] } else { vec![false] }, "{action}");
        }
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn repeated_forwarded_key_does_not_start_shortcut() {
        use base::message_proto::KeyboardMode;
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let chord = enable_defaults_and_hold_chord();
        release_chord(chord);
        let press = make_press(Key::KeyS);
        let release = make_release(Key::KeyS);
        assert!(!try_dispatch(Some(&SID_A), &press, "map", || "windows".into(), |_| {}));
        super::super::event_to_key_events("windows".into(), &press, KeyboardMode::Map, Some(0));
        for key in chord {
            super::super::event_to_key_events("windows".into(), &make_press(key), KeyboardMode::Map, Some(0));
        }
        let repeat_consumed = try_dispatch(Some(&SID_A), &press, "map", || "windows".into(), |_| {});
        let release_consumed = try_dispatch(Some(&SID_A), &release, "map", || "windows".into(), |_| {});
        let release_events = if release_consumed { vec![] } else {
            super::super::event_to_key_events("windows".into(), &release, KeyboardMode::Map, Some(0))
        };
        // Cleanup precedes assertions so a failing regression cannot poison other tests.
        super::super::event_to_key_events("windows".into(), &release, KeyboardMode::Map, Some(0));
        release_chord(chord);
        reset_fired_keys();
        clear_session_state(&SID_A);

        assert!(!repeat_consumed, "a repeated forwarded key must not become a shortcut");
        assert!(!release_consumed, "the original keyup must still reach the peer");
        assert_eq!(release_events.len(), 1);
        assert!(!release_events[0].down);
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn alt_only_shortcut_neutralizes_windows_menu() {
        use base::message_proto::KeyEvent;
        #[cfg(windows)]
        use rdev::EventType;
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let mut results = Vec::new();
        for (mode, alt) in ["map", "translate", "legacy"].into_iter()
            .flat_map(|mode| [Key::Alt, Key::AltGr].map(|alt| (mode, alt)))
        {
            #[cfg(any(target_os = "android", target_os = "ios"))]
            if mode == "legacy" { continue; } // Mobile does not encode Legacy events.
            #[cfg(target_os = "macos")]
            if mode == "translate" && alt == Key::AltGr { continue; } // Right Option is filtered.
            reload_from_raw(r#"{"enabled":true,"bindings":[{"action":"toggle_mute","mods":["alt"],"key":"m"}]}"#, "windows", false);
            reset_fired_keys();
            clear_session_state(&SID_A);
            let sent = std::cell::RefCell::new(Vec::new());
            let send = |event: &KeyEvent| {
                sent.borrow_mut().push(windows_shortcut_modifier(event));
            };
            let handle = |event: &rdev::Event| {
                #[cfg(windows)]
                if matches!(event.event_type, EventType::KeyPress(k) | EventType::KeyRelease(k) if k == alt) {
                    rdev::set_modifier(alt, matches!(event.event_type, EventType::KeyPress(_)));
                }
                if !try_dispatch(Some(&SID_A), event, mode, || "windows".into(), &send) {
                    for key in super::super::event_to_key_events(
                        "windows".into(), event, super::super::get_keyboard_mode_enum(mode), Some(0),
                    ) {
                        send(&key);
                    }
                }
            };
            handle(&make_press(alt));
            handle(&make_press(Key::KeyM));
            handle(&make_press(Key::KeyM));
            handle(&make_release(Key::KeyM));
            handle(&make_release(alt));
            reset_fired_keys();
            clear_session_state(&SID_A);
            results.push((mode, alt, sent.into_inner()));
        }
        assert!(results.iter().all(|(_, alt, sent)| *sent == vec![
            (*alt, true), (Key::ControlLeft, true), (*alt, false),
            (Key::ControlLeft, false), (*alt, false),
        ]), "the consumed M must not leave a bare Alt tap on Windows: {results:?}");
    }

    #[cfg(feature = "flutter")]
    fn windows_shortcut_modifier(event: &base::message_proto::KeyEvent) -> (rdev::Key, bool) {
        use base::message_proto::{key_event::Union, ControlKey};
        use rdev::Key;
        let key = match event.union.as_ref() {
            Some(Union::Chr(code)) => rdev::win_key_from_scancode(*code),
            Some(Union::Win2winHotkey(code)) => rdev::win_key_from_keycode(*code >> 16),
            Some(Union::ControlKey(key)) => match key.enum_value().unwrap() {
                ControlKey::Alt => Key::Alt,
                ControlKey::RAlt => Key::AltGr,
                ControlKey::Control => Key::ControlLeft,
                _ => panic!("unexpected modifier: {event:?}"),
            },
            _ => panic!("unexpected shortcut output: {event:?}"),
        };
        (key, event.down)
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn shortcut_cleanup_does_not_tap_alt() {
        use base::message_proto::KeyboardMode;
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        for peer in ["windows", "linux", "macos"] {
            let chord = enable_defaults_and_hold_chord();
            let alt = super::super::event_to_key_events(
                peer.into(), &make_press(Key::Alt), KeyboardMode::Map, Some(0),
            );
            assert_eq!(alt.len(), 1);
            let sent = std::cell::RefCell::new(Vec::new());
            let consumed = try_dispatch(
                Some(&SID_A), &make_press(Key::KeyS), "map", || peer.into(),
                |event| {
                    if event.chr() == alt[0].chr() { sent.borrow_mut().push(event.down); }
                },
            );
            release_chord(chord);
            reset_fired_keys();
            clear_session_state(&SID_A);

            assert!(consumed);
            assert_eq!(*sent.borrow(), vec![false], "shortcut cleanup must only release Alt on {peer}");
        }
    }

    #[cfg(feature = "flutter")]
    fn shortcut_followed_by_c(release_primary: bool) -> (rdev::Key, Vec<(rdev::Key, bool)>) {
        use base::message_proto::KeyboardMode;
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        reset_fired_keys();
        *CACHE.write().unwrap() = Arc::new(Bindings {
            enabled: true,
            pass_through: false,
            bindings: vec![Binding {
                action: action_id::SCREENSHOT.into(),
                mods: vec![Modifier::Primary],
                key: "p".into(),
            }],
        });
        let primary = if cfg!(any(target_os = "macos", target_os = "ios")) {
            Key::MetaLeft
        } else {
            Key::ControlLeft
        };
        let sent = std::cell::RefCell::new(Vec::new());
        let send = |event: &base::message_proto::KeyEvent| {
            sent.borrow_mut().push((rdev::win_key_from_scancode(event.chr()), event.down));
        };
        let handle = |event: &rdev::Event| {
            if !try_dispatch(Some(&SID_A), event, "map", || "windows".into(), &send) {
                for key_event in super::super::event_to_key_events(
                    "windows".into(), event, KeyboardMode::Map, Some(0)
                ) {
                    send(&key_event);
                }
            }
        };
        handle(&make_press(primary));
        handle(&make_press(Key::KeyP));
        handle(&make_release(Key::KeyP));
        if release_primary {
            handle(&make_release(primary));
        }
        sent.borrow_mut().clear();
        handle(&make_press(Key::KeyC));
        let result = sent.borrow().clone();
        handle(&make_release(Key::KeyC));
        handle(&make_release(primary));
        reset_fired_keys();
        (primary, result)
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn unbound_key_restores_modifiers_held_after_shortcut() {
        let (primary, sent) = shortcut_followed_by_c(false);
        assert_eq!(sent, vec![(primary, true), (rdev::Key::KeyC, true)]);
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn unbound_key_does_not_restore_released_modifiers() {
        let (_, sent) = shortcut_followed_by_c(true);
        assert_eq!(sent, vec![(rdev::Key::KeyC, true)]);
    }

    #[cfg(all(feature = "flutter", not(any(target_os = "android", target_os = "ios"))))]
    #[test]
    fn view_only_preserves_rdev_shortcut_keys() {
        use rdev::Key;
        use std::sync::atomic::Ordering;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let previous = super::super::IS_RDEV_ENABLED.swap(true, Ordering::SeqCst);
        let chord = enable_defaults_and_hold_chord();
        assert!(try_dispatch(
            Some(&SID_A), &make_press(Key::KeyP), "map", || "windows".into(), |_| {}
        ));
        enter_view_only(&SID_A);
        let action = match_event(&make_press(Key::KeyC));
        let fired = fired_keys().contains(&Key::KeyP);
        super::super::IS_RDEV_ENABLED.store(previous, Ordering::SeqCst);
        release_chord(chord);
        clear_session_state(&SID_A);
        assert_eq!(action.as_deref(), Some(action_id::TOGGLE_CHAT));
        assert!(fired, "rdev still receives the held shortcut key's release");
    }

    #[cfg(all(feature = "flutter", not(any(target_os = "android", target_os = "ios"))))]
    #[test]
    fn view_only_clears_flutter_shortcut_keys_and_modifiers() {
        use rdev::Key;
        use std::sync::atomic::Ordering;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let previous = super::super::IS_RDEV_ENABLED.swap(false, Ordering::SeqCst);
        let chord = enable_defaults_and_hold_chord();
        assert!(try_dispatch(
            Some(&SID_A), &make_press(Key::KeyP), "map", || "windows".into(), |_| {}
        ));
        clear_session_state(&SID_B);
        assert_eq!(match_event(&make_press(Key::KeyC)).as_deref(), Some(action_id::TOGGLE_CHAT));
        enter_view_only(&SID_A);
        super::super::IS_RDEV_ENABLED.store(previous, Ordering::SeqCst);
        assert!(fired_keys().is_empty());
        assert_eq!(
            super::super::client::get_modifiers_state(false, false, false, false),
            (false, false, false, false)
        );
        assert!(!try_dispatch(
            Some(&SID_A), &make_press(Key::KeyP), "map", || "windows".into(),
            |_| panic!("view-only reset must not replay old modifiers")
        ));
        release_chord(chord);
    }

    /// The Dart matcher keeps the same list (`kShortcutActionsRunOnKeyUp`);
    /// the fixture is the shared source of truth.
    #[test]
    fn key_up_actions_match_fixture() {
        use std::collections::BTreeSet;

        let fixture: Vec<String> = serde_json::from_str(include_str!(
            "../../flutter/test/fixtures/key_up_shortcut_actions.json"
        ))
        .expect("parse fixture");
        let expected: BTreeSet<&str> = fixture.iter().map(String::as_str).collect();
        let actual: BTreeSet<&str> = RELEASE_ACTION_IDS.iter().copied().collect();
        assert_eq!(
            actual, expected,
            "runs_on_release drifted from key_up_shortcut_actions.json — update \
             shortcuts.rs, the fixture, and Dart kShortcutActionsRunOnKeyUp together"
        );
        for id in &fixture {
            assert!(runs_on_release(id));
        }
        assert!(!runs_on_release(action_id::SCREENSHOT));
    }

    /// Close tab and tab switching move focus away before the key is
    /// released; they run on the release so the same matcher sees the whole
    /// press.
    #[cfg(feature = "flutter")]
    #[test]
    fn focus_changing_actions_run_on_release() {
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let chord = enable_defaults_and_hold_chord();
        let prefix = || vec![Modifier::Primary, Modifier::Alt, Modifier::Shift];
        *CACHE.write().unwrap() = Arc::new(Bindings {
            enabled: true,
            pass_through: false,
            bindings: vec![
                Binding { action: action_id::CLOSE_TAB.into(), mods: prefix(), key: "w".into() },
                Binding { action: action_id::SCREENSHOT.into(), mods: prefix(), key: "p".into() },
            ],
        });
        let dispatch = |sid: &hbb_common::SessionID, e: &rdev::Event| {
            try_dispatch(Some(sid), e, "map", || "windows".into(), |_| {})
        };
        let pending_for = |k: Key| RELEASE_ACTIONS.lock().unwrap().get(&k).cloned();

        assert!(dispatch(&SID_A, &make_press(Key::KeyW)));
        assert_eq!(pending_for(Key::KeyW), Some((SID_A, action_id::CLOSE_TAB.to_owned())));
        assert!(dispatch(&SID_A, &make_press(Key::KeyW)), "repeat is consumed");
        assert_eq!(pending_for(Key::KeyW), Some((SID_A, action_id::CLOSE_TAB.to_owned())));
        assert!(dispatch(&SID_B, &make_release(Key::KeyW)), "release is consumed wherever it lands");
        assert_eq!(pending_for(Key::KeyW), None, "the action ran on the release");

        assert!(dispatch(&SID_A, &make_press(Key::KeyP)));
        assert_eq!(pending_for(Key::KeyP), None, "other actions still run on the press");
        assert!(dispatch(&SID_A, &make_release(Key::KeyP)));

        assert!(dispatch(&SID_A, &make_press(Key::KeyW)));
        clear_session_state(&SID_A);
        assert_eq!(pending_for(Key::KeyW), None, "a closed session owes nothing");
        assert!(dispatch(&SID_A, &make_release(Key::KeyW)), "but its key stays owned");
        release_chord(chord);
    }

    #[cfg(feature = "flutter")]
    #[test]
    fn clipboard_prompt_waits_for_release_before_taking_focus() {
        use rdev::Key;

        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let chord = enable_defaults_and_hold_chord();
        *CACHE.write().unwrap() = Arc::new(Bindings {
            enabled: true,
            pass_through: false,
            bindings: vec![Binding {
                action: action_id::SEND_CLIPBOARD_KEYSTROKES.into(),
                mods: vec![Modifier::Primary, Modifier::Alt, Modifier::Shift],
                key: "v".into(),
            }],
        });
        let dispatch = |event: &rdev::Event| {
            try_dispatch(Some(&SID_A), event, "map", || "linux".into(), |_| {})
        };
        for _ in 0..2 {
            assert!(dispatch(&make_press(Key::KeyV)));
            assert_eq!(
                RELEASE_ACTIONS.lock().unwrap().get(&Key::KeyV).cloned(),
                Some((SID_A, action_id::SEND_CLIPBOARD_KEYSTROKES.to_owned())),
                "the prompt must not take focus before the trigger release"
            );
            assert!(dispatch(&make_release(Key::KeyV)));
            assert!(!fired_keys().contains(&Key::KeyV));
            assert!(!RELEASE_ACTIONS.lock().unwrap().contains_key(&Key::KeyV));
        }
        release_chord(chord);
    }

    #[cfg(feature = "flutter")]
    const SID_A: hbb_common::SessionID = hbb_common::SessionID::from_u128(0xA);
    #[cfg(feature = "flutter")]
    const SID_B: hbb_common::SessionID = hbb_common::SessionID::from_u128(0xB);

    #[cfg(feature = "flutter")]
    fn fired_keys() -> std::collections::HashSet<rdev::Key> {
        FIRED_KEYS.lock().unwrap().clone()
    }

    #[cfg(feature = "flutter")]
    fn reset_fired_keys() {
        FIRED_KEYS.lock().unwrap().clear();
        RELEASE_ACTIONS.lock().unwrap().clear();
    }

    #[cfg(feature = "flutter")]
    fn enable_defaults_and_hold_chord() -> [rdev::Key; 3] {
        use base::message_proto::KeyboardMode;
        use rdev::Key;

        *CACHE.write().unwrap() = Arc::new(Bindings {
            enabled: true,
            pass_through: false,
            bindings: default_bindings(),
        });
        reset_fired_keys();
        clear_session_state(&SID_A);
        clear_session_state(&SID_B);
        let primary = if cfg!(any(target_os = "macos", target_os = "ios")) {
            Key::MetaLeft
        } else {
            Key::ControlLeft
        };
        let chord = [primary, Key::Alt, Key::ShiftLeft];
        for k in chord {
            super::super::event_to_key_events("windows".into(), &make_press(k), KeyboardMode::Map, None);
        }
        chord
    }

    #[cfg(feature = "flutter")]
    fn release_chord(chord: [rdev::Key; 3]) {
        use base::message_proto::KeyboardMode;
        for k in chord {
            super::super::event_to_key_events("windows".into(), &make_release(k), KeyboardMode::Map, None);
        }
    }

    #[test]
    fn vibe_default_hotkeys_match_orb_and_pip_strictly() {
        let hotkeys = VibeControlHotkeys::default();
        assert_eq!(
            match_vibe_control_normalized("g", true, true, false, false, &hotkeys),
            Some(action_id::VIBE_TOGGLE_ORB)
        );
        assert_eq!(
            match_vibe_control_normalized("g", true, false, false, false, &hotkeys),
            Some(action_id::VIBE_TOGGLE_PIP)
        );
        // Extra modifiers must not match either binding.
        assert_eq!(
            match_vibe_control_normalized("g", true, true, true, false, &hotkeys),
            None
        );
        assert_eq!(
            match_vibe_control_normalized("g", true, false, false, true, &hotkeys),
            None
        );
        // Verify macOS extended key mapping without altering `event_to_key_name`.
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::KeyG)).as_deref(), Some("g"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::Escape)).as_deref(), Some("escape"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::Minus)).as_deref(), Some("minus"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::Equal)).as_deref(), Some("equal"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::LeftBracket)).as_deref(), Some("bracket_left"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::RightBracket)).as_deref(), Some("bracket_right"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::SemiColon)).as_deref(), Some("semicolon"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::Quote)).as_deref(), Some("quote"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::Comma)).as_deref(), Some("comma"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::Dot)).as_deref(), Some("period"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::Slash)).as_deref(), Some("slash"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::BackSlash)).as_deref(), Some("backslash"));
        assert_eq!(vibe_event_to_key_name(&make_press(rdev::Key::BackQuote)).as_deref(), Some("backquote"));
        let mut release = make_press(rdev::Key::KeyG);
        release.event_type = rdev::EventType::KeyRelease(rdev::Key::KeyG);
        assert_eq!(vibe_event_to_key_name(&release), None);
    }

    #[test]
    fn vibe_hotkeys_parse_json_with_rust_key_and_label_fallback() {
        let with_rust_key = r#"{
            "toggleOrb": {
                "keyId": 91,
                "keyLabel": "[",
                "rustKey": "bracket_left",
                "control": true,
                "alt": false,
                "meta": true,
                "shift": false
            },
            "togglePip": {
                "keyId": 107,
                "keyLabel": "K",
                "rustKey": "k",
                "control": false,
                "alt": true,
                "meta": false,
                "shift": true
            }
        }"#;
        let parsed = parse_vibe_control_hotkeys(with_rust_key);
        assert_eq!(
            match_vibe_control_normalized("bracket_left", false, true, false, true, &parsed),
            Some(action_id::VIBE_TOGGLE_ORB)
        );
        assert_eq!(
            match_vibe_control_normalized("k", true, false, true, false, &parsed),
            Some(action_id::VIBE_TOGGLE_PIP)
        );

        let label_fallback_cases = [
            ("G", "g"),
            ("9", "digit9"),
            ("F10", "f10"),
            ("Space", "space"),
            ("Esc", "escape"),
            ("Tab", "tab"),
            ("←", "arrow_left"),
            ("→", "arrow_right"),
            ("↑", "arrow_up"),
            ("↓", "arrow_down"),
        ];
        for (label, expected_key) in label_fallback_cases {
            let raw = format!(
                r#"{{"toggleOrb":{{"keyId":1,"keyLabel":"{}","control":true,"alt":false,"meta":false,"shift":false}},"togglePip":{{"keyId":2,"keyLabel":"P","rustKey":"","control":false,"alt":true,"meta":false,"shift":false}}}}"#,
                label
            );
            let hotkeys = parse_vibe_control_hotkeys(&raw);
            assert_eq!(
                match_vibe_control_normalized(expected_key, false, true, false, false, &hotkeys),
                Some(action_id::VIBE_TOGGLE_ORB),
                "label fallback failed for {label}"
            );
            assert_eq!(
                match_vibe_control_normalized("p", true, false, false, false, &hotkeys),
                Some(action_id::VIBE_TOGGLE_PIP)
            );
        }
    }

    #[test]
    fn vibe_hotkeys_reject_bindings_without_primary_modifier() {
        let raw = r#"{
            "toggleOrb": { "rustKey": "g", "control": false, "alt": false, "meta": false, "shift": true },
            "togglePip": { "rustKey": "p", "control": false, "alt": false, "meta": false, "shift": false }
        }"#;
        let hotkeys = parse_vibe_control_hotkeys(raw);
        assert_eq!(hotkeys.toggle_orb, None);
        assert_eq!(hotkeys.toggle_pip, None);
        assert_eq!(match_vibe_control_normalized("g", false, false, true, false, &hotkeys), None);
        assert_eq!(match_vibe_control_normalized("p", false, false, false, false, &hotkeys), None);

        // Defense-in-depth directly on matcher.
        let manual = VibeControlHotkeys {
            toggle_orb: Some(VibeHotkeyBinding {
                key: "g".into(),
                control: false,
                alt: false,
                meta: false,
                shift: true,
            }),
            toggle_pip: Some(VibeHotkeyBinding {
                key: "p".into(),
                control: false,
                alt: false,
                meta: false,
                shift: false,
            }),
            escape_grab: Some(VibeHotkeyBinding {
                key: "escape".into(),
                control: false,
                alt: false,
                meta: false,
                shift: false,
            }),
            switch_display_prev: None,
            switch_display_next: None,
            open_file_transfer: None,
            toggle_hud: None,
        };
        assert_eq!(match_vibe_control_normalized("g", false, false, true, false, &manual), None);
        assert_eq!(match_vibe_control_normalized("p", false, false, false, false, &manual), None);
        assert_eq!(
            match_vibe_control_normalized("escape", false, false, false, false, &manual),
            None
        );
    }

    #[test]
    fn vibe_hotkeys_invalid_json_and_conflict_fall_back_to_defaults() {
        let defaults = VibeControlHotkeys::default();
        assert_eq!(parse_vibe_control_hotkeys(""), defaults);
        assert_eq!(parse_vibe_control_hotkeys("{not valid json"), defaults);
        assert_eq!(parse_vibe_control_hotkeys("[]"), defaults);

        let conflict_orb_pip = r#"{
            "toggleOrb": { "rustKey": "k", "control": false, "alt": true, "meta": false, "shift": false },
            "togglePip": { "rustKey": "k", "control": false, "alt": true, "meta": false, "shift": false }
        }"#;
        assert_eq!(parse_vibe_control_hotkeys(conflict_orb_pip), defaults);

        let conflict_escape_display = r#"{
            "escapeGrab": { "rustKey": "n", "control": false, "alt": true, "meta": true, "shift": false },
            "switchDisplayNext": { "rustKey": "n", "control": false, "alt": true, "meta": true, "shift": false }
        }"#;
        assert_eq!(parse_vibe_control_hotkeys(conflict_escape_display), defaults);

        let conflict_escape_mandatory_default = r#"{
            "escapeGrab": { "rustKey": "g", "control": true, "alt": true, "meta": false, "shift": false }
        }"#;
        assert_eq!(parse_vibe_control_hotkeys(conflict_escape_mandatory_default), defaults);

        let conflict_prev_next = r#"{
            "switchDisplayPrev": { "rustKey": "bracket_left", "control": false, "alt": true, "meta": true, "shift": false },
            "switchDisplayNext": { "rustKey": "bracket_left", "control": false, "alt": true, "meta": true, "shift": false }
        }"#;
        assert_eq!(parse_vibe_control_hotkeys(conflict_prev_next), defaults);

        let conflict_file_hud = r#"{
            "openFileTransfer": { "rustKey": "f", "control": true, "alt": true, "meta": false, "shift": false },
            "toggleHud": { "rustKey": "f", "control": true, "alt": true, "meta": false, "shift": false }
        }"#;
        assert_eq!(parse_vibe_control_hotkeys(conflict_file_hud), defaults);
    }

    #[test]
    fn vibe_five_hotkey_defaults_backward_compat_and_precedence() {
        let defaults = VibeControlHotkeys::default();
        assert_eq!(
            match_vibe_control_normalized("escape", true, true, false, false, &defaults),
            Some(action_id::VIBE_ESCAPE_GRAB)
        );
        assert_eq!(
            match_vibe_control_normalized("g", true, true, false, false, &defaults),
            Some(action_id::VIBE_TOGGLE_ORB)
        );
        assert_eq!(
            match_vibe_control_normalized("g", true, false, false, false, &defaults),
            Some(action_id::VIBE_TOGGLE_PIP)
        );
        assert_eq!(
            match_vibe_control_normalized("b", true, false, false, true, &defaults),
            Some(action_id::SWITCH_DISPLAY_PREV)
        );
        assert_eq!(
            match_vibe_control_normalized("n", true, false, false, true, &defaults),
            Some(action_id::SWITCH_DISPLAY_NEXT)
        );

        // Legacy JSON containing only toggleOrb & togglePip keeps defaults for the 3 new bindings.
        let legacy_json = r#"{
            "toggleOrb": { "rustKey": "k", "control": true, "alt": true, "meta": false, "shift": false },
            "togglePip": { "rustKey": "j", "control": false, "alt": true, "meta": false, "shift": false },
            "escapeGrab": null
        }"#;
        let parsed = parse_vibe_control_hotkeys(legacy_json);
        assert_eq!(
            match_vibe_control_normalized("k", true, true, false, false, &parsed),
            Some(action_id::VIBE_TOGGLE_ORB)
        );
        assert_eq!(
            match_vibe_control_normalized("j", true, false, false, false, &parsed),
            Some(action_id::VIBE_TOGGLE_PIP)
        );
        assert_eq!(parsed.escape_grab, Some(VibeHotkeyBinding::default_escape_grab()));
        assert_eq!(
            parsed.switch_display_prev,
            Some(VibeHotkeyBinding::default_switch_display_prev())
        );
        assert_eq!(
            parsed.switch_display_next,
            Some(VibeHotkeyBinding::default_switch_display_next())
        );

        // Precedence order when manually constructed with duplicate bindings:
        // escape_grab > toggle_orb > toggle_pip > switch_display_prev > switch_display_next.
        let shared = VibeHotkeyBinding::default_escape_grab();
        let all_same = VibeControlHotkeys {
            toggle_orb: Some(shared.clone()),
            toggle_pip: Some(shared.clone()),
            escape_grab: Some(shared.clone()),
            switch_display_prev: Some(shared.clone()),
            switch_display_next: Some(shared.clone()),
            open_file_transfer: Some(shared.clone()),
            toggle_hud: Some(shared),
        };
        assert_eq!(
            match_vibe_control_normalized("escape", true, true, false, false, &all_same),
            Some(action_id::VIBE_ESCAPE_GRAB)
        );
    }

    #[test]
    fn vibe_system_shortcut_passthrough_parser_and_chord_matcher() {
        for truthy in ["", "   ", "Y", "y", "true", "TRUE", "1", "yes", "anything"] {
            assert!(
                parse_system_shortcut_passthrough(truthy),
                "expected passthrough true for {truthy:?}"
            );
        }
        for falsy in ["N", "n", " n ", "false", "FALSE", " False ", "0", " 0 "] {
            assert!(
                !parse_system_shortcut_passthrough(falsy),
                "expected passthrough false for {falsy:?}"
            );
        }

        use rdev::Key;
        // Positive: Cmd+Tab, Cmd+Shift+Tab
        assert!(is_macos_system_shortcut_chord(Key::Tab, false, false, false, true));
        assert!(is_macos_system_shortcut_chord(Key::Tab, false, false, true, true));
        // Positive: Cmd+Space, Cmd+Opt+Space
        assert!(is_macos_system_shortcut_chord(Key::Space, false, false, false, true));
        assert!(is_macos_system_shortcut_chord(Key::Space, true, false, false, true));
        // Positive: Cmd+~, Cmd+Shift+~
        assert!(is_macos_system_shortcut_chord(Key::BackQuote, false, false, false, true));
        assert!(is_macos_system_shortcut_chord(Key::BackQuote, false, false, true, true));
        // Positive: Ctrl+Arrow (all 4 directions)
        for arrow in [Key::LeftArrow, Key::RightArrow, Key::UpArrow, Key::DownArrow] {
            assert!(is_macos_system_shortcut_chord(arrow, false, true, false, false));
        }

        // Negative: Ctrl+Space (IDE autocomplete), Cmd+C/V/Q, extra modifiers, plain keys
        assert!(!is_macos_system_shortcut_chord(Key::Space, false, true, false, false));
        assert!(!is_macos_system_shortcut_chord(Key::Space, false, false, true, true));
        assert!(!is_macos_system_shortcut_chord(Key::Tab, true, false, false, true));
        assert!(!is_macos_system_shortcut_chord(Key::Tab, false, true, false, true));
        assert!(!is_macos_system_shortcut_chord(Key::BackQuote, true, false, false, true));
        assert!(!is_macos_system_shortcut_chord(Key::LeftArrow, false, false, false, true));
        assert!(!is_macos_system_shortcut_chord(Key::LeftArrow, false, true, true, false));
        assert!(!is_macos_system_shortcut_chord(Key::LeftArrow, true, true, false, false));
        assert!(!is_macos_system_shortcut_chord(Key::KeyC, false, false, false, true));
        assert!(!is_macos_system_shortcut_chord(Key::KeyV, false, false, false, true));
        assert!(!is_macos_system_shortcut_chord(Key::KeyQ, false, false, false, true));
        assert!(!is_macos_system_shortcut_chord(Key::Escape, true, true, false, false));
    }

    #[test]
    fn vibe_hotkeys_cache_and_macos_match_event_work_when_upstream_disabled() {
        let _guard = CACHE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let prev_vibe = current_vibe_hotkeys();
        update_vibe_hotkeys_cache("");
        assert_eq!(*current_vibe_hotkeys(), VibeControlHotkeys::default());

        #[cfg(target_os = "macos")]
        {
            use base::message_proto::KeyboardMode;
            use rdev::Key;

            let prev_bindings = current();
            *CACHE.write().unwrap_or_else(|e| e.into_inner()) = Arc::new(Bindings {
                enabled: false,
                pass_through: true,
                bindings: vec![],
            });
            let mut rel_ctrl = make_press(Key::ControlLeft);
            rel_ctrl.event_type = rdev::EventType::KeyRelease(Key::ControlLeft);
            let mut rel_alt = make_press(Key::Alt);
            rel_alt.event_type = rdev::EventType::KeyRelease(Key::Alt);
            let mut rel_meta = make_press(Key::MetaLeft);
            rel_meta.event_type = rdev::EventType::KeyRelease(Key::MetaLeft);

            super::super::event_to_key_events(
                "macos".into(), &make_press(Key::ControlLeft), KeyboardMode::Map, None,
            );
            super::super::event_to_key_events(
                "macos".into(), &make_press(Key::Alt), KeyboardMode::Map, None,
            );
            let escape_hit = match_event(&make_press(Key::Escape));
            let orb_hit = match_event(&make_press(Key::KeyG));
            let file_hit = match_event(&make_press(Key::KeyF));
            let hud_hit = match_event(&make_press(Key::KeyN));
            super::super::event_to_key_events(
                "macos".into(), &rel_ctrl, KeyboardMode::Map, None,
            );
            let pip_hit = match_event(&make_press(Key::KeyG));
            super::super::event_to_key_events(
                "macos".into(), &make_press(Key::MetaLeft), KeyboardMode::Map, None,
            );
            let disp_prev_hit = match_event(&make_press(Key::KeyB));
            let disp_next_hit = match_event(&make_press(Key::KeyN));
            super::super::event_to_key_events(
                "macos".into(), &rel_meta, KeyboardMode::Map, None,
            );
            super::super::event_to_key_events(
                "macos".into(), &rel_alt, KeyboardMode::Map, None,
            );
            *CACHE.write().unwrap_or_else(|e| e.into_inner()) = prev_bindings;

            assert_eq!(escape_hit.as_deref(), Some(action_id::VIBE_ESCAPE_GRAB));
            assert_eq!(orb_hit.as_deref(), Some(action_id::VIBE_TOGGLE_ORB));
            assert_eq!(file_hit.as_deref(), Some(action_id::VIBE_OPEN_FILE_TRANSFER));
            assert_eq!(hud_hit.as_deref(), Some(action_id::TOGGLE_QUALITY_MONITOR));
            assert_eq!(pip_hit.as_deref(), Some(action_id::VIBE_TOGGLE_PIP));
            assert_eq!(disp_prev_hit.as_deref(), Some(action_id::SWITCH_DISPLAY_PREV));
            assert_eq!(disp_next_hit.as_deref(), Some(action_id::SWITCH_DISPLAY_NEXT));
        }

        *VIBE_HOTKEYS_CACHE.write().unwrap_or_else(|e| e.into_inner()) = prev_vibe;
    }

    #[test]
    fn vibe_toggle_pip_and_escape_grab_run_on_release_without_drifting_shared_fixture() {
        assert!(runs_on_release(action_id::VIBE_TOGGLE_PIP));
        assert!(runs_on_release(action_id::VIBE_ESCAPE_GRAB));
        assert!(!runs_on_release(action_id::VIBE_TOGGLE_ORB));
        assert!(!runs_on_release(action_id::SWITCH_DISPLAY_PREV));
        assert!(!runs_on_release(action_id::SWITCH_DISPLAY_NEXT));
    }

    #[test]
    fn vibe_display_switch_hotkeys_support_explicit_null_clear_and_macos_single_source_of_truth() {
        // Explicit `null` clears display-switch hotkeys (so Cmd+Opt+B can be freed for
        // Cursor/VS Code) while keeping `escapeGrab` mandatory even if `null`.
        let cleared_json = r#"{
            "escapeGrab": null,
            "switchDisplayPrev": null,
            "switchDisplayNext": null
        }"#;
        let parsed = parse_vibe_control_hotkeys(cleared_json);
        assert_eq!(parsed.escape_grab, Some(VibeHotkeyBinding::default_escape_grab()));
        assert_eq!(parsed.switch_display_prev, None);
        assert_eq!(parsed.switch_display_next, None);
        assert_eq!(
            match_vibe_control_normalized("b", true, false, false, true, &parsed),
            None
        );
        assert_eq!(
            match_vibe_control_normalized("n", true, false, false, true, &parsed),
            None
        );

        // Upstream `keyboard-shortcuts` hides macOS `switch_display_prev/next` so
        // `vibe-control-hotkeys` is the single source of truth on macOS.
        assert!(!action_available_on_platform(action_id::SWITCH_DISPLAY_PREV, "macos", false));
        assert!(!action_available_on_platform(action_id::SWITCH_DISPLAY_NEXT, "macos", false));
        assert!(action_available_on_platform(action_id::SWITCH_DISPLAY_PREV, "windows", false));
        assert!(action_available_on_platform(action_id::SWITCH_DISPLAY_NEXT, "linux", false));
    }

    #[test]
    fn vibe_seven_hotkeys_file_transfer_and_hud_defaults_clear_release_and_platform_scope() {
        let defaults = VibeControlHotkeys::default();
        assert_eq!(
            match_vibe_control_normalized("f", true, true, false, false, &defaults),
            Some(action_id::VIBE_OPEN_FILE_TRANSFER)
        );
        assert_eq!(
            match_vibe_control_normalized("n", true, true, false, false, &defaults),
            Some(action_id::TOGGLE_QUALITY_MONITOR)
        );
        // Cmd+Opt+N still routes to switch_display_next (distinct from Ctrl+Opt+N).
        assert_eq!(
            match_vibe_control_normalized("n", true, false, false, true, &defaults),
            Some(action_id::SWITCH_DISPLAY_NEXT)
        );

        let custom_seven = r#"{
            "toggleOrb": { "rustKey": "g", "control": true, "alt": true, "meta": false, "shift": false },
            "togglePip": { "rustKey": "g", "control": false, "alt": true, "meta": false, "shift": false },
            "escapeGrab": { "rustKey": "escape", "control": true, "alt": true, "meta": false, "shift": false },
            "switchDisplayPrev": { "rustKey": "b", "control": false, "alt": true, "meta": true, "shift": false },
            "switchDisplayNext": { "rustKey": "n", "control": false, "alt": true, "meta": true, "shift": false },
            "openFileTransfer": { "rustKey": "t", "control": true, "alt": true, "meta": false, "shift": false },
            "toggleHud": { "rustKey": "h", "control": true, "alt": true, "meta": false, "shift": false }
        }"#;
        let parsed = parse_vibe_control_hotkeys(custom_seven);
        assert_eq!(
            match_vibe_control_normalized("t", true, true, false, false, &parsed),
            Some(action_id::VIBE_OPEN_FILE_TRANSFER)
        );
        assert_eq!(
            match_vibe_control_normalized("h", true, true, false, false, &parsed),
            Some(action_id::TOGGLE_QUALITY_MONITOR)
        );

        // Explicit `null` clears `openFileTransfer` and `toggleHud`.
        let cleared = r#"{
            "openFileTransfer": null,
            "toggleHud": null
        }"#;
        let parsed_cleared = parse_vibe_control_hotkeys(cleared);
        assert_eq!(parsed_cleared.open_file_transfer, None);
        assert_eq!(parsed_cleared.toggle_hud, None);
        assert_eq!(
            match_vibe_control_normalized("f", true, true, false, false, &parsed_cleared),
            None
        );
        assert_eq!(
            match_vibe_control_normalized("n", true, true, false, false, &parsed_cleared),
            None
        );

        // `VIBE_OPEN_FILE_TRANSFER` opens a separate window and must run on release;
        // `TOGGLE_QUALITY_MONITOR` toggles the overlay in place.
        assert!(runs_on_release(action_id::VIBE_OPEN_FILE_TRANSFER));
        assert!(!runs_on_release(action_id::TOGGLE_QUALITY_MONITOR));

        // Upstream `keyboard-shortcuts` excludes `toggle_quality_monitor` on macOS.
        assert!(!action_available_on_platform(action_id::TOGGLE_QUALITY_MONITOR, "macos", false));
        assert!(action_available_on_platform(action_id::TOGGLE_QUALITY_MONITOR, "windows", false));
        assert!(action_available_on_platform(action_id::TOGGLE_QUALITY_MONITOR, "linux", false));
    }

    #[test]
    fn vibe_five_key_legacy_json_defaults_and_preserves_custom_on_optional_collision() {
        // Non-colliding 5-key JSON receives defaults for omitted `openFileTransfer` and `toggleHud`.
        let legacy_five = r#"{
            "toggleOrb": { "rustKey": "k", "control": true, "alt": true, "meta": false, "shift": false },
            "togglePip": { "rustKey": "j", "control": false, "alt": true, "meta": false, "shift": false },
            "escapeGrab": { "rustKey": "escape", "control": true, "alt": true, "meta": false, "shift": false },
            "switchDisplayPrev": { "rustKey": "bracket_left", "control": false, "alt": true, "meta": true, "shift": false },
            "switchDisplayNext": { "rustKey": "bracket_right", "control": false, "alt": true, "meta": true, "shift": false }
        }"#;
        let parsed = parse_vibe_control_hotkeys(legacy_five);
        assert_eq!(
            parsed.open_file_transfer,
            Some(VibeHotkeyBinding::default_open_file_transfer())
        );
        assert_eq!(parsed.toggle_hud, Some(VibeHotkeyBinding::default_toggle_hud()));
        assert_eq!(
            match_vibe_control_normalized("f", true, true, false, false, &parsed),
            Some(action_id::VIBE_OPEN_FILE_TRANSFER)
        );
        assert_eq!(
            match_vibe_control_normalized("n", true, true, false, false, &parsed),
            Some(action_id::TOGGLE_QUALITY_MONITOR)
        );

        // Older 5-key JSON where `toggleOrb` was customized to `Ctrl+Opt+F` (colliding
        // with omitted `openFileTransfer` default) keeps all 5 user bindings and drops
        // only `open_file_transfer` to `None`.
        let legacy_colliding_file = r#"{
            "toggleOrb": { "rustKey": "f", "control": true, "alt": true, "meta": false, "shift": false },
            "togglePip": { "rustKey": "j", "control": false, "alt": true, "meta": false, "shift": false },
            "escapeGrab": { "rustKey": "escape", "control": true, "alt": true, "meta": false, "shift": false },
            "switchDisplayPrev": { "rustKey": "b", "control": false, "alt": true, "meta": true, "shift": false },
            "switchDisplayNext": { "rustKey": "n", "control": false, "alt": true, "meta": true, "shift": false }
        }"#;
        let preserved = parse_vibe_control_hotkeys(legacy_colliding_file);
        assert_eq!(
            match_vibe_control_normalized("f", true, true, false, false, &preserved),
            Some(action_id::VIBE_TOGGLE_ORB)
        );
        assert_eq!(
            match_vibe_control_normalized("j", true, false, false, false, &preserved),
            Some(action_id::VIBE_TOGGLE_PIP)
        );
        assert_eq!(preserved.open_file_transfer, None);
        assert_eq!(preserved.toggle_hud, Some(VibeHotkeyBinding::default_toggle_hud()));
        assert_eq!(
            match_vibe_control_normalized("n", true, true, false, false, &preserved),
            Some(action_id::TOGGLE_QUALITY_MONITOR)
        );

        // Same preservation when an omitted optional display-switch key collides with an explicit binding.
        let legacy_two_colliding_display = r#"{
            "toggleOrb": { "rustKey": "b", "control": false, "alt": true, "meta": true, "shift": false },
            "togglePip": { "rustKey": "n", "control": true, "alt": true, "meta": false, "shift": false }
        }"#;
        let preserved_two = parse_vibe_control_hotkeys(legacy_two_colliding_display);
        assert_eq!(
            match_vibe_control_normalized("b", true, false, false, true, &preserved_two),
            Some(action_id::VIBE_TOGGLE_ORB)
        );
        assert_eq!(
            match_vibe_control_normalized("n", true, true, false, false, &preserved_two),
            Some(action_id::VIBE_TOGGLE_PIP)
        );
        assert_eq!(preserved_two.switch_display_prev, None);
        assert_eq!(preserved_two.toggle_hud, None);
        assert_eq!(
            preserved_two.switch_display_next,
            Some(VibeHotkeyBinding::default_switch_display_next())
        );
        assert_eq!(
            preserved_two.open_file_transfer,
            Some(VibeHotkeyBinding::default_open_file_transfer())
        );
    }
}

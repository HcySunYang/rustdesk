use crate::vibe_kvm::engine::{
    CG_FLAG_ALTERNATE, CG_FLAG_COMMAND, CG_FLAG_CONTROL, CG_FLAG_SHIFT, VK_ESCAPE,
};
use base::config::keys;
use hbb_common::config::LocalConfig;
use serde::{Deserialize, Serialize};
use std::time::{SystemTime, UNIX_EPOCH};

pub const VK_ANSI_Q: u16 = 12;
pub const VK_ANSI_L: u16 = 37;
pub const VK_ANSI_M: u16 = 46;

pub const DEFAULT_KEEP_AWAKE_LOCK_MINS: u32 = 30;
pub const DEFAULT_KEEP_AWAKE_LUNCH_MINS: u32 = 120;
pub const MAX_KEEP_AWAKE_MINS: u32 = 480;
pub const MAX_MEETING_MINS: u32 = 480;

pub const DESK_SYNC_EVENT_NAME: &str = "desk_sync_state";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeskSyncDirection {
    Bidirectional,
    SendOnly,
    ReceiveOnly,
    Off,
}

impl Default for DeskSyncDirection {
    fn default() -> Self {
        Self::Bidirectional
    }
}

impl DeskSyncDirection {
    #[inline]
    pub fn can_send(self) -> bool {
        matches!(self, Self::Bidirectional | Self::SendOnly)
    }

    #[inline]
    pub fn can_receive(self) -> bool {
        matches!(self, Self::Bidirectional | Self::ReceiveOnly)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeskSyncHotkeyConfig {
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

impl DeskSyncHotkeyConfig {
    pub fn default_lock_desk() -> Self {
        Self {
            keycode: VK_ANSI_L,
            control: true,
            option: true,
            command: false,
            shift: false,
        }
    }

    pub fn default_meeting_mode() -> Self {
        Self {
            keycode: VK_ANSI_M,
            control: true,
            option: true,
            command: false,
            shift: false,
        }
    }

    /// Rejects `⌃⌥⌘Esc`, bare `Esc`, `⌃⌘Q` (macOS native lock shortcut), and unmodified keys
    /// (must include at least one of Control / Option / Command).
    #[inline]
    pub fn is_forbidden(&self) -> bool {
        if self.keycode == VK_ESCAPE {
            let is_hard_escape = self.control && self.option && self.command;
            let is_bare_esc = !self.control && !self.option && !self.command && !self.shift;
            if is_hard_escape || is_bare_esc {
                return true;
            }
        }
        if !self.control && !self.option && !self.command {
            return true;
        }
        if self.keycode == VK_ANSI_Q
            && self.control
            && self.command
            && !self.option
            && !self.shift
        {
            return true;
        }
        false
    }

    pub fn validate(&self) -> Result<(), &'static str> {
        if self.keycode == VK_ESCAPE {
            let is_hard_escape = self.control && self.option && self.command;
            let is_bare_esc = !self.control && !self.option && !self.command && !self.shift;
            if is_hard_escape || is_bare_esc {
                return Err("hotkey_reserved_for_hard_escape");
            }
        }
        if self.keycode == VK_ANSI_Q
            && self.control
            && self.command
            && !self.option
            && !self.shift
        {
            return Err("hotkey_reserved_for_system_lock");
        }
        if !self.control && !self.option && !self.command {
            return Err("hotkey_requires_modifier");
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

fn default_true() -> bool {
    true
}
fn default_keep_awake_lock_mins() -> u32 {
    DEFAULT_KEEP_AWAKE_LOCK_MINS
}
fn default_keep_awake_lunch_mins() -> u32 {
    DEFAULT_KEEP_AWAKE_LUNCH_MINS
}
fn default_hotkey_lock_desk() -> Option<DeskSyncHotkeyConfig> {
    Some(DeskSyncHotkeyConfig::default_lock_desk())
}
fn default_hotkey_meeting_mode() -> Option<DeskSyncHotkeyConfig> {
    Some(DeskSyncHotkeyConfig::default_meeting_mode())
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeskSyncConfig {
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default)]
    pub direction: DeskSyncDirection,
    #[serde(default = "default_true")]
    pub sync_lock: bool,
    #[serde(default = "default_true")]
    pub mute_on_lock: bool,
    #[serde(default = "default_true")]
    pub turn_off_privacy_on_lock: bool,
    #[serde(default = "default_true")]
    pub sync_wake_on_unlock: bool,
    #[serde(default = "default_keep_awake_lock_mins")]
    pub keep_awake_lock_mins: u32,
    #[serde(default = "default_keep_awake_lunch_mins")]
    pub keep_awake_lunch_mins: u32,
    #[serde(default)]
    pub meeting_default_mins: u32,
    #[serde(default = "default_true")]
    pub follow_system_dnd: bool,
    #[serde(default = "default_hotkey_lock_desk")]
    pub hotkey_lock_desk: Option<DeskSyncHotkeyConfig>,
    #[serde(default = "default_hotkey_meeting_mode")]
    pub hotkey_meeting_mode: Option<DeskSyncHotkeyConfig>,
    #[serde(default)]
    pub wol_enabled: bool,
}

impl Default for DeskSyncConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            direction: DeskSyncDirection::Bidirectional,
            sync_lock: true,
            mute_on_lock: true,
            turn_off_privacy_on_lock: true,
            sync_wake_on_unlock: true,
            keep_awake_lock_mins: DEFAULT_KEEP_AWAKE_LOCK_MINS,
            keep_awake_lunch_mins: DEFAULT_KEEP_AWAKE_LUNCH_MINS,
            meeting_default_mins: 0,
            follow_system_dnd: true,
            hotkey_lock_desk: default_hotkey_lock_desk(),
            hotkey_meeting_mode: default_hotkey_meeting_mode(),
            wol_enabled: false,
        }
    }
}

impl DeskSyncConfig {
    pub fn sanitized(mut self) -> Self {
        self.keep_awake_lock_mins = self.keep_awake_lock_mins.min(MAX_KEEP_AWAKE_MINS);
        self.keep_awake_lunch_mins = self.keep_awake_lunch_mins.min(MAX_KEEP_AWAKE_MINS);
        self.meeting_default_mins = self.meeting_default_mins.min(MAX_MEETING_MINS);
        if self
            .hotkey_lock_desk
            .as_ref()
            .is_some_and(DeskSyncHotkeyConfig::is_forbidden)
        {
            self.hotkey_lock_desk = None;
        }
        if self
            .hotkey_meeting_mode
            .as_ref()
            .is_some_and(DeskSyncHotkeyConfig::is_forbidden)
        {
            self.hotkey_meeting_mode = None;
        }
        if self.hotkey_lock_desk.is_some() && self.hotkey_lock_desk == self.hotkey_meeting_mode {
            self.hotkey_meeting_mode = None;
        }
        self
    }

    pub fn load_from_local_config() -> Self {
        let raw = LocalConfig::get_option(keys::OPTION_VIBE_DESK_SYNC_CONFIG_JSON);
        if raw.trim().is_empty() {
            return Self::default();
        }
        serde_json::from_str::<Self>(&raw)
            .map(Self::sanitized)
            .unwrap_or_default()
    }

    pub fn save_to_local_config(&self) {
        let clean = self.clone().sanitized();
        if let Ok(json) = serde_json::to_string(&clean) {
            LocalConfig::set_option(keys::OPTION_VIBE_DESK_SYNC_CONFIG_JSON.to_owned(), json);
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeskSyncEventSummary {
    pub code: String,
    pub timestamp_ms: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub peer_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub result_code: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_secs: Option<u32>,
}

impl DeskSyncEventSummary {
    pub fn now(
        code: impl Into<String>,
        peer_name: Option<String>,
        result_code: Option<String>,
        duration_secs: Option<u32>,
    ) -> Self {
        let timestamp_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0);
        Self {
            code: code.into(),
            timestamp_ms,
            peer_name: peer_name.filter(|s| !s.is_empty()),
            result_code: result_code.filter(|s| !s.is_empty()),
            duration_secs: duration_secs.filter(|&d| d > 0),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeskSyncStateSnapshot {
    pub name: String,
    pub enabled: bool,
    pub direction: DeskSyncDirection,
    pub config: DeskSyncConfig,
    pub peer_connected: bool,
    pub peer_name: String,
    pub peer_supports_desk_sync: bool,
    pub peer_dnd_ready: bool,
    pub peer_capability_flags: u32,
    pub peer_meeting_active: bool,
    pub peer_dnd_active: bool,
    pub local_shortcuts_on_ready: bool,
    pub local_shortcuts_off_ready: bool,
    pub local_screen_locked: bool,
    pub meeting_active: bool,
    pub meeting_remaining_secs: u32,
    pub dnd_active: bool,
    pub audio_muted_owners: u8,
    pub keep_awake_active: bool,
    pub keep_awake_remaining_secs: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_event_summary: Option<DeskSyncEventSummary>,
}

impl DeskSyncStateSnapshot {
    pub fn to_json_string(&self) -> String {
        serde_json::to_string(self).unwrap_or_else(|_| {
            r#"{"name":"desk_sync_state","enabled":false,"direction":"off"}"#.to_owned()
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeskSyncTriggerAction {
    LockDesk,
    LunchBreak,
    WakeReady,
    MeetingToggle,
    MeetingOn,
    MeetingOff,
    FocusOn,
    FocusOff,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeskSyncTriggerRequest {
    pub action: DeskSyncTriggerAction,
    #[serde(default)]
    pub auto_end_secs: u32,
    #[serde(default)]
    pub auto_end_override: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeskSyncServerIpcState {
    pub has_host_peer: bool,
    pub snapshot: DeskSyncStateSnapshot,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "op", content = "data", rename_all = "snake_case")]
pub enum DeskSyncIpcEnvelope {
    Subscribe,
    QueryState,
    Trigger(DeskSyncTriggerRequest),
    UpdateConfig(DeskSyncConfig),
    CheckShortcuts,
    ReleaseIdleMeeting,
    ServerState(DeskSyncServerIpcState),
}

impl DeskSyncIpcEnvelope {
    pub fn to_json(&self) -> Option<String> {
        serde_json::to_string(self).ok()
    }

    pub fn from_json(raw: &str) -> Option<Self> {
        serde_json::from_str(raw).ok()
    }
}

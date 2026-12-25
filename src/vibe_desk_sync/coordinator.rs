use super::{
    audio_arbiter::MUTE_OWNER_LOCK_SYNC,
    config::{
        DeskSyncConfig, DeskSyncEventSummary, DeskSyncStateSnapshot, DeskSyncTriggerAction,
        DeskSyncTriggerRequest, DESK_SYNC_EVENT_NAME, MAX_MEETING_MINS,
    },
    native::DeskSyncOsEvent,
    wol::{WolMac, WOL_RECONNECT_WAKE_WINDOW},
};
use base::message_proto::{
    kvm_control, DeskSyncAction, DeskSyncPayload, KvmControl, Message, Misc,
};
use std::{
    collections::VecDeque,
    fmt,
    sync::atomic::{AtomicU64, Ordering},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

pub const CAP_LOCK_SCREEN: u32 = 1 << 0;
pub const CAP_WAKE_DISPLAY: u32 = 1 << 1;
pub const CAP_AUDIO_MUTE: u32 = 1 << 2;
pub const CAP_SHORTCUTS_DND_READY: u32 = 1 << 3;
pub const CAP_ETHERNET_WOL_AVAILABLE: u32 = 1 << 4;

pub const SEEN_EVENT_ID_CAPACITY: usize = 64;
pub const SUPPRESS_LOCK_WINDOW: Duration = Duration::from_secs(4);
pub const SUPPRESS_UNLOCK_WINDOW: Duration = Duration::from_secs(2);
pub const SUPPRESS_FOCUS_WINDOW: Duration = Duration::from_secs(3);
pub const LOCK_ACK_TIMEOUT: Duration = Duration::from_millis(180);
pub const MEETING_RECEIVER_GRACE_SECS: u64 = 15;
pub const IDLE_AUTO_LOCK_THRESHOLD_SECS: f64 = 45.0;

/// Snapshot of local activity captured when macOS emits a passive `com.apple.screenIsLocked`
/// distributed notification, used to separate intentional local locks from passive idle locks.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct ScreenLockContext {
    pub hid_idle_secs: Option<f64>,
    pub display_asleep: bool,
    pub kvm_remote_focus_active: bool,
}

impl ScreenLockContext {
    /// Returns `true` when a passive `com.apple.screenIsLocked` was likely caused by macOS idle
    /// display-sleep / screen-saver / hardware-only `screenLock` rather than an explicit local
    /// user lock action. Explicit triggers (`trigger_local` via `⌃⌥L` / menu bar) bypass this.
    pub fn is_likely_idle_auto_lock(&self) -> bool {
        self.display_asleep
            || self.kvm_remote_focus_active
            || self
                .hid_idle_secs
                .is_some_and(|secs| secs.is_finite() && secs >= IDLE_AUTO_LOCK_THRESHOLD_SECS)
    }
}

pub const RESULT_OK: &str = "ok";
pub const RESULT_DND_SHORTCUT_MISSING: &str = "dnd_shortcut_missing";
pub const RESULT_DISABLED: &str = "disabled";
pub const RESULT_SUPPRESSED: &str = "suppressed";

/// Extension hook for Task D3 (`Shortcuts` Focus executor + auto-end timers).
/// D2 installs `StubFocusDndHook` so meeting-mode audio mute & protocol closure work end-to-end
/// without blocking on Shortcuts availability.
pub trait FocusDndHook: Send + Sync {
    fn check_shortcuts_ready(&self) -> (bool, bool);
    fn set_dnd(&self, enabled: bool) -> Result<(), &'static str>;
}

#[derive(Debug, Default)]
pub struct StubFocusDndHook;

impl FocusDndHook for StubFocusDndHook {
    fn check_shortcuts_ready(&self) -> (bool, bool) {
        (false, false)
    }

    fn set_dnd(&self, _enabled: bool) -> Result<(), &'static str> {
        Err(RESULT_DND_SHORTCUT_MISSING)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocalActionRoute {
    ExecuteInProcess,
    ForwardToSeparateServer,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct ProcessOwnershipContext {
    pub is_server_running_in_process: bool,
    pub has_controller_peer: bool,
    pub has_reconnecting_controller_peer: bool,
    pub has_in_process_host_peer: bool,
    pub separate_server_has_host_peer: bool,
    pub separate_server_ipc_connected: bool,
}

impl ProcessOwnershipContext {
    /// Single-sender rule for OS distributed notifications (`ScreenLocked`, `ScreenUnlocked`,
    /// `DndEnabled`, `DndDisabled`):
    /// - If this process owns an outbound controller peer (connected or auto-reconnecting so
    ///   unlock can dispatch WoL fallback) or an in-process host peer, it sends.
    /// - When a standalone `--server` is connected over IPC while this GUI has no outbound
    ///   controller peer, `--server` is the sole sender so peers never receive duplicates.
    pub fn should_send_on_os_event(&self) -> bool {
        self.has_controller_peer
            || self.has_reconnecting_controller_peer
            || self.has_in_process_host_peer
    }

    /// Whether this GUI process should mirror standalone `--server`'s snapshot as the sole local
    /// Desk Sync authority regardless of whether `--server` currently holds an active host peer.
    pub fn should_mirror_separate_server(&self) -> bool {
        !self.is_server_running_in_process
            && !self.has_controller_peer
            && !self.has_reconnecting_controller_peer
            && self.separate_server_ipc_connected
    }

    /// Single-sender rule for user-initiated menu/hotkey actions:
    /// - Whenever GUI has no outbound controller peer (nor an auto-reconnecting controller peer)
    ///   and is connected over IPC to standalone `--server`, forward all triggers over
    ///   `ipc::Data::DeskSync` regardless of `has_host_peer` so `--server` remains the sole owner
    ///   of `meeting_active`, `AudioMuteArbiter`, and suppression windows across host-peer
    ///   connect/disconnect transitions.
    pub fn route_user_trigger(&self) -> LocalActionRoute {
        if self.has_controller_peer
            || self.has_reconnecting_controller_peer
            || self.has_in_process_host_peer
            || self.is_server_running_in_process
        {
            LocalActionRoute::ExecuteInProcess
        } else if self.separate_server_ipc_connected {
            LocalActionRoute::ForwardToSeparateServer
        } else {
            LocalActionRoute::ExecuteInProcess
        }
    }
}

/// Hard `hops >= 1` relay gate: only locally originated payloads (`hops == 0`) may ever be
/// transmitted outbound; any payload with `hops >= 1` is strictly prohibited from forwarding.
#[inline]
pub fn can_forward_payload(payload: &DeskSyncPayload) -> bool {
    payload.hops == 0
}

pub fn make_desk_sync_kvm_message(payload: DeskSyncPayload) -> Message {
    let mut ctrl = KvmControl::new();
    ctrl.union = Some(kvm_control::Union::DeskSync(payload));
    let mut misc = Misc::new();
    misc.set_kvm_control(ctrl);
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

static NEXT_EVENT_ID: AtomicU64 = AtomicU64::new(0);

pub fn allocate_event_id() -> u64 {
    loop {
        let cur = NEXT_EVENT_ID.load(Ordering::Relaxed);
        let next = if cur == 0 {
            let seed = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| (d.as_nanos() as u64) & 0x00FF_FFFF_FFFF_FFFF)
                .unwrap_or(1);
            seed.max(1)
        } else {
            cur.wrapping_add(1).max(1)
        };
        if NEXT_EVENT_ID
            .compare_exchange(cur, next, Ordering::AcqRel, Ordering::Relaxed)
            .is_ok()
        {
            return next;
        }
    }
}

#[derive(Clone, PartialEq)]
pub enum CoordinatorEffect {
    SendPayload(DeskSyncPayload),
    SendAck {
        ack_event_id: u64,
        result_code: &'static str,
        reply_conn_id: Option<i32>,
    },
    ExecuteLocalLock {
        mute_audio: bool,
        turn_off_privacy: bool,
        sleep_display: bool,
        keep_awake_grace_secs: u32,
    },
    ExecuteWakeDisplay,
    SetMeetingMute(bool),
    ReleaseLockSyncMute,
    SetFocusDnd {
        enabled: bool,
        ack_target: Option<(u64, Option<i32>)>,
    },
    ArmKeepAwake {
        grace_secs: u32,
    },
    CancelKeepAwake,
    StorePeerWolMac {
        peer_id: String,
        mac: Option<WolMac>,
    },
    SendWolFallback {
        peer_id: String,
    },
    PublishState,
}

impl fmt::Debug for CoordinatorEffect {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::SendPayload(p) => f
                .debug_struct("SendPayload")
                .field("event_id", &p.event_id)
                .field("action", &p.action)
                .field("hops", &p.hops)
                .finish(),
            Self::SendAck {
                ack_event_id,
                result_code,
                reply_conn_id,
            } => f
                .debug_struct("SendAck")
                .field("ack_event_id", ack_event_id)
                .field("result_code", result_code)
                .field("reply_conn_id", reply_conn_id)
                .finish(),
            Self::ExecuteLocalLock {
                mute_audio,
                turn_off_privacy,
                sleep_display,
                keep_awake_grace_secs,
            } => f
                .debug_struct("ExecuteLocalLock")
                .field("mute_audio", mute_audio)
                .field("turn_off_privacy", turn_off_privacy)
                .field("sleep_display", sleep_display)
                .field("keep_awake_grace_secs", keep_awake_grace_secs)
                .finish(),
            Self::ExecuteWakeDisplay => f.write_str("ExecuteWakeDisplay"),
            Self::SetMeetingMute(v) => f.debug_tuple("SetMeetingMute").field(v).finish(),
            Self::ReleaseLockSyncMute => f.write_str("ReleaseLockSyncMute"),
            Self::SetFocusDnd {
                enabled,
                ack_target,
            } => f
                .debug_struct("SetFocusDnd")
                .field("enabled", enabled)
                .field("ack_target", ack_target)
                .finish(),
            Self::ArmKeepAwake { grace_secs } => f
                .debug_struct("ArmKeepAwake")
                .field("grace_secs", grace_secs)
                .finish(),
            Self::CancelKeepAwake => f.write_str("CancelKeepAwake"),
            Self::StorePeerWolMac { mac, .. } => f
                .debug_struct("StorePeerWolMac")
                .field("peer_id", &"[REDACTED]")
                .field("has_mac", &mac.is_some())
                .finish(),
            Self::SendWolFallback { .. } => f
                .debug_struct("SendWolFallback")
                .field("peer_id", &"[REDACTED]")
                .finish(),
            Self::PublishState => f.write_str("PublishState"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct PendingLock {
    event_id: u64,
    deadline: Instant,
    mute_audio: bool,
    turn_off_privacy: bool,
    sleep_display: bool,
    keep_awake_grace_secs: u32,
    is_lunch: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum MeetingTimerRole {
    /// Local machine initiated the timed meeting: expires at `auto_end_secs` and exits both peers.
    Initiator,
    /// Remote peer initiated the timed meeting: local safety net fires at `auto_end_secs + 15s`
    /// if the initiator disconnects or fails to deliver `MEETING_MODE(enabled=false)`.
    ReceiverSafetyNet,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct ActiveMeetingTimer {
    role: MeetingTimerRole,
    display_deadline: Instant,
    fire_deadline: Instant,
    next_ui_tick: Instant,
}

impl ActiveMeetingTimer {
    fn new(role: MeetingTimerRole, now: Instant, auto_end_secs: u32) -> Option<Self> {
        let clamped = auto_end_secs.min(MAX_MEETING_MINS.saturating_mul(60));
        if clamped == 0 {
            return None;
        }
        let display_deadline = now + Duration::from_secs(clamped as u64);
        let fire_deadline = match role {
            MeetingTimerRole::Initiator => display_deadline,
            MeetingTimerRole::ReceiverSafetyNet => {
                display_deadline + Duration::from_secs(MEETING_RECEIVER_GRACE_SECS)
            }
        };
        let next_ui_tick = Self::compute_next_ui_tick(now, display_deadline, fire_deadline);
        Some(Self {
            role,
            display_deadline,
            fire_deadline,
            next_ui_tick,
        })
    }

    fn compute_next_ui_tick(
        now: Instant,
        display_deadline: Instant,
        fire_deadline: Instant,
    ) -> Instant {
        let rem = display_deadline.saturating_duration_since(now);
        if rem.is_zero() {
            return fire_deadline;
        }
        let step = if rem > Duration::from_secs(60) {
            Duration::from_secs(30)
        } else {
            Duration::from_secs(5)
        };
        (now + step).min(display_deadline).min(fire_deadline)
    }

    fn remaining_secs(&self, now: Instant) -> u32 {
        let rem_ms = self.display_deadline.saturating_duration_since(now).as_millis();
        ((rem_ms + 999) / 1000).min(u32::MAX as u128) as u32
    }

    fn next_wakeup(&self) -> Instant {
        self.fire_deadline.min(self.next_ui_tick)
    }
}

#[derive(Clone)]
pub struct DeskSyncCoordinator {
    config: DeskSyncConfig,
    local_peer_id: String,
    local_wol_mac: Option<WolMac>,
    last_peer_id: String,
    last_peer_name: String,
    peer_connected: bool,
    peer_reconnecting: bool,
    peer_name: String,
    peer_supports_desk_sync: bool,
    peer_dnd_ready: bool,
    peer_capability_flags: u32,
    peer_meeting_active: bool,
    peer_dnd_active: bool,
    local_shortcuts_on_ready: bool,
    local_shortcuts_off_ready: bool,
    local_screen_locked: bool,
    meeting_active: bool,
    meeting_remaining_secs: u32,
    dnd_active: bool,
    audio_muted_owners: u8,
    keep_awake_active: bool,
    keep_awake_remaining_secs: u32,
    last_event_summary: Option<DeskSyncEventSummary>,

    // Triple anti-echo loop state:
    seen_event_ids: VecDeque<u64>,
    suppress_lock_until: Option<Instant>,
    suppress_unlock_until: Option<Instant>,
    suppress_focus_until: Option<Instant>,
    // Async ShortcutsFocusExecutor in-flight tracking (`completed < latest` => in flight):
    latest_focus_gen: u64,
    completed_focus_gen: u64,

    // Active Lock Desk / Lunch Break 180ms ACK wait state:
    pending_lock: Option<PendingLock>,

    // Anti-forget auto-end timer for Meeting Mode (initiator countdown / receiver +15s safety net):
    meeting_timer: Option<ActiveMeetingTimer>,

    // Post-WoL reconnect window during which reconnecting auto-emits DESK_SYNC_WAKE_READY:
    pending_wake_on_reconnect_until: Option<Instant>,
}

impl fmt::Debug for DeskSyncCoordinator {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DeskSyncCoordinator")
            .field("enabled", &self.config.enabled)
            .field("direction", &self.config.direction)
            .field("peer_connected", &self.peer_connected)
            .field("peer_reconnecting", &self.peer_reconnecting)
            .field("has_local_wol_mac", &self.local_wol_mac.is_some())
            .field("meeting_active", &self.meeting_active)
            .field("keep_awake_active", &self.keep_awake_active)
            .finish()
    }
}

impl DeskSyncCoordinator {
    pub fn new(config: DeskSyncConfig, local_peer_id: String, initial_screen_locked: bool) -> Self {
        Self {
            config: config.sanitized(),
            local_peer_id,
            local_wol_mac: None,
            last_peer_id: String::new(),
            last_peer_name: String::new(),
            peer_connected: false,
            peer_reconnecting: false,
            peer_name: String::new(),
            peer_supports_desk_sync: false,
            peer_dnd_ready: false,
            peer_capability_flags: 0,
            peer_meeting_active: false,
            peer_dnd_active: false,
            local_shortcuts_on_ready: false,
            local_shortcuts_off_ready: false,
            local_screen_locked: initial_screen_locked,
            meeting_active: false,
            meeting_remaining_secs: 0,
            dnd_active: false,
            audio_muted_owners: 0,
            keep_awake_active: false,
            keep_awake_remaining_secs: 0,
            last_event_summary: None,
            seen_event_ids: VecDeque::with_capacity(SEEN_EVENT_ID_CAPACITY),
            suppress_lock_until: None,
            suppress_unlock_until: None,
            suppress_focus_until: None,
            latest_focus_gen: 0,
            completed_focus_gen: 0,
            pending_lock: None,
            meeting_timer: None,
            pending_wake_on_reconnect_until: None,
        }
    }

    pub fn config(&self) -> &DeskSyncConfig {
        &self.config
    }

    pub fn set_local_wol_mac_silent(&mut self, mac: Option<WolMac>) {
        self.local_wol_mac = mac;
    }

    pub fn set_local_wol_mac(&mut self, mac: Option<WolMac>) -> Vec<CoordinatorEffect> {
        if self.local_wol_mac == mac {
            return Vec::new();
        }
        self.local_wol_mac = mac;
        if self.peer_connected && self.config.wol_enabled {
            vec![
                CoordinatorEffect::SendPayload(self.build_capabilities_payload()),
                CoordinatorEffect::PublishState,
            ]
        } else {
            Vec::new()
        }
    }

    pub fn set_keep_awake_status(&mut self, active: bool, remaining_secs: u32) -> bool {
        if self.keep_awake_active == active && self.keep_awake_remaining_secs == remaining_secs {
            return false;
        }
        self.keep_awake_active = active;
        self.keep_awake_remaining_secs = remaining_secs;
        true
    }

    /// Records that a WoL Magic Packet burst was actually dispatched on a matching local LAN
    /// subnet, arming the post-WoL reconnect `WAKE_READY` window and surfacing `"wol_sent"` with
    /// the remembered peer name.
    pub fn on_wol_dispatched(&mut self, now: Instant) {
        self.pending_wake_on_reconnect_until = Some(now + WOL_RECONNECT_WAKE_WINDOW);
        let peer_name = if !self.peer_name.is_empty() {
            Some(self.peer_name.clone())
        } else if !self.last_peer_name.is_empty() {
            Some(self.last_peer_name.clone())
        } else {
            None
        };
        self.last_event_summary = Some(DeskSyncEventSummary::now("wol_sent", peer_name, None, None));
    }

    pub fn clear_pending_wol_wake(&mut self) {
        self.pending_wake_on_reconnect_until = None;
    }

    pub fn update_config(&mut self, config: DeskSyncConfig) -> Vec<CoordinatorEffect> {
        let clean = config.sanitized();
        let wol_changed = self.config.wol_enabled != clean.wol_enabled;
        let disabled_now = !clean.enabled;
        self.config = clean;

        let mut effects = Vec::new();
        if disabled_now {
            self.keep_awake_active = false;
            self.keep_awake_remaining_secs = 0;
            self.pending_wake_on_reconnect_until = None;
            effects.push(CoordinatorEffect::CancelKeepAwake);
        } else if !self.config.wol_enabled {
            self.pending_wake_on_reconnect_until = None;
        }
        if wol_changed && self.peer_connected {
            effects.push(CoordinatorEffect::SendPayload(
                self.build_capabilities_payload(),
            ));
        }
        effects.push(CoordinatorEffect::PublishState);
        effects
    }

    pub fn set_audio_muted_owners(&mut self, owners: u8) {
        self.audio_muted_owners = owners;
    }

    pub fn set_local_shortcuts_ready(&mut self, on_ready: bool, off_ready: bool) -> Vec<CoordinatorEffect> {
        let changed = self.local_shortcuts_on_ready != on_ready
            || self.local_shortcuts_off_ready != off_ready;
        self.local_shortcuts_on_ready = on_ready;
        self.local_shortcuts_off_ready = off_ready;
        let mut effects = Vec::new();
        if changed && self.peer_connected {
            effects.push(CoordinatorEffect::SendPayload(self.build_capabilities_payload()));
        }
        effects.push(CoordinatorEffect::PublishState);
        effects
    }

    pub fn set_dnd_active_after_hook(&mut self, enabled: bool, result_code: &str) {
        if result_code == RESULT_OK {
            self.dnd_active = enabled;
        } else if result_code == RESULT_DND_SHORTCUT_MISSING {
            if let Some(summary) = self.last_event_summary.as_mut() {
                if summary.result_code.is_none() {
                    summary.result_code = Some(RESULT_DND_SHORTCUT_MISSING.to_owned());
                }
            }
        }
    }

    #[inline]
    pub fn is_focus_in_flight(&self) -> bool {
        self.completed_focus_gen < self.latest_focus_gen
    }

    /// Records that an async Focus DND shortcut invocation with monotonic `generation` has been
    /// dispatched to `ShortcutsFocusExecutor`, arming echo suppression while it is in flight.
    pub fn on_focus_dispatched(&mut self, generation: u64, now: Instant) {
        if generation > self.latest_focus_gen {
            self.latest_focus_gen = generation;
        }
        self.suppress_focus_until = Some(now + SUPPRESS_FOCUS_WINDOW);
    }

    /// Handles completion of an async Focus DND shortcut invocation.
    /// - Re-anchors `suppress_focus_until = now + SUPPRESS_FOCUS_WINDOW` whenever `run_shortcut`
    ///   actually executed, covering macOS `NSDistributedNotificationCenter` delivery latency even
    ///   when cold-start `shortcuts run` exceeds the initial 3s enqueue window.
    /// - Updates `dnd_active` ONLY if `generation == latest_focus_gen` (never letting a superseded
    ///   in-flight job clobber a newer desired state).
    pub fn on_focus_completed(
        &mut self,
        generation: u64,
        enabled: bool,
        result_code: &str,
        executed_shortcut: bool,
        now: Instant,
    ) {
        if generation > self.completed_focus_gen {
            self.completed_focus_gen = generation;
        }
        if executed_shortcut {
            self.suppress_focus_until = Some(now + SUPPRESS_FOCUS_WINDOW);
        }
        if generation == self.latest_focus_gen {
            self.set_dnd_active_after_hook(enabled, result_code);
        }
    }

    /// Clears local meeting state during a dual-process ownership handoff (`--server` -> GUI)
    /// without sending peer payloads or toggling Focus DND (the adopting process keeps it active).
    /// Returns `true` if meeting state was active.
    pub fn clear_local_meeting_for_handoff(&mut self) -> bool {
        if !self.meeting_active && self.meeting_remaining_secs == 0 && self.meeting_timer.is_none()
        {
            return false;
        }
        self.meeting_active = false;
        self.meeting_remaining_secs = 0;
        self.meeting_timer = None;
        true
    }

    /// Tears down an active GUI-owned meeting when controller disconnects and authority returns
    /// to standalone `--server` (which never entered meeting mode). Atomically clears the timer,
    /// releases `MUTE_OWNER_MEETING`, and turns off macOS Focus DND so Focus never gets stuck on.
    pub fn exit_local_meeting_on_authority_return(
        &mut self,
        now: Instant,
    ) -> Vec<CoordinatorEffect> {
        if !self.clear_local_meeting_for_handoff() {
            return Vec::new();
        }
        self.suppress_focus_until = Some(now + SUPPRESS_FOCUS_WINDOW);
        vec![
            CoordinatorEffect::SetMeetingMute(false),
            CoordinatorEffect::SetFocusDnd {
                enabled: false,
                ack_target: None,
            },
        ]
    }

    /// Adopts an active idle meeting handed off from standalone `--server` once `--server`
    /// confirms release of `MUTE_OWNER_MEETING`, preserving single-writer audio mute ownership.
    pub fn adopt_handed_off_meeting(
        &mut self,
        remaining_secs: u32,
        now: Instant,
    ) -> Vec<CoordinatorEffect> {
        let clamped = remaining_secs.min(MAX_MEETING_MINS.saturating_mul(60));
        self.meeting_active = true;
        self.meeting_remaining_secs = clamped;
        self.meeting_timer = ActiveMeetingTimer::new(MeetingTimerRole::Initiator, now, clamped);
        let mut effects = vec![CoordinatorEffect::SetMeetingMute(true)];
        if self.peer_connected {
            effects.push(CoordinatorEffect::SendPayload(
                self.build_capabilities_payload(),
            ));
        }
        effects.push(CoordinatorEffect::PublishState);
        effects
    }

    pub fn local_capability_flags(&self) -> u32 {
        let mut flags = CAP_LOCK_SCREEN | CAP_WAKE_DISPLAY | CAP_AUDIO_MUTE;
        if self.local_shortcuts_on_ready && self.local_shortcuts_off_ready {
            flags |= CAP_SHORTCUTS_DND_READY;
        }
        if self.config.wol_enabled && self.local_wol_mac.is_some() {
            flags |= CAP_ETHERNET_WOL_AVAILABLE;
        }
        flags
    }

    pub fn build_capabilities_payload(&self) -> DeskSyncPayload {
        let mut payload = DeskSyncPayload::new();
        payload.event_id = allocate_event_id();
        payload.origin_peer_id = self.local_peer_id.clone();
        payload.action = DeskSyncAction::DESK_SYNC_CAPABILITIES.into();
        payload.hops = 0;
        payload.capability_flags = self.local_capability_flags();
        if self.config.wol_enabled {
            if let Some(mac) = self.local_wol_mac {
                payload.wol_mac_bytes = mac.as_bytes().to_vec().into();
            }
        }
        payload.current_meeting_active = self.meeting_active;
        payload.current_dnd_active = self.dnd_active;
        payload
    }

    pub fn build_ack_payload(&self, ack_event_id: u64, result_code: &str) -> DeskSyncPayload {
        let mut payload = DeskSyncPayload::new();
        payload.event_id = allocate_event_id();
        payload.origin_peer_id = self.local_peer_id.clone();
        payload.action = DeskSyncAction::DESK_SYNC_ACK.into();
        payload.hops = 0;
        payload.ack_event_id = ack_event_id;
        payload.result_code = result_code.to_owned();
        payload
    }

    pub fn on_peer_connected(
        &mut self,
        peer_id: String,
        peer_name: String,
        now: Instant,
    ) -> Vec<CoordinatorEffect> {
        self.peer_connected = true;
        self.peer_reconnecting = false;
        let trimmed_id = peer_id.trim();
        if !trimmed_id.is_empty() {
            if !self.last_peer_id.is_empty() && trimmed_id != self.last_peer_id {
                self.pending_wake_on_reconnect_until = None;
            }
            self.last_peer_id = trimmed_id.to_owned();
        }
        if self
            .pending_wake_on_reconnect_until
            .is_some_and(|dl| now > dl)
        {
            self.pending_wake_on_reconnect_until = None;
        }
        if !peer_name.is_empty() {
            self.last_peer_name = peer_name.clone();
            self.peer_name = peer_name;
        }
        self.peer_supports_desk_sync = false;
        self.peer_dnd_ready = false;
        self.peer_capability_flags = 0;
        self.peer_meeting_active = false;
        self.peer_dnd_active = false;

        // Defer any post-WoL `DESK_SYNC_WAKE_READY` until the peer completes the
        // `DESK_SYNC_CAPABILITIES` handshake (`peer_supports_desk_sync == true`) so Flutter
        // never misclassifies the wake toast as a legacy peer.
        vec![
            CoordinatorEffect::SendPayload(self.build_capabilities_payload()),
            CoordinatorEffect::PublishState,
        ]
    }

    pub fn set_peer_name(&mut self, peer_name: String) -> bool {
        if peer_name.is_empty() || self.peer_name == peer_name {
            return false;
        }
        self.last_peer_name = peer_name.clone();
        self.peer_name = peer_name;
        true
    }

    pub fn on_peer_disconnected(
        &mut self,
        now: Instant,
        reconnecting: bool,
    ) -> Vec<CoordinatorEffect> {
        self.peer_connected = false;
        self.peer_reconnecting = reconnecting;
        if !reconnecting {
            self.pending_wake_on_reconnect_until = None;
            self.last_peer_id.clear();
            self.last_peer_name.clear();
        }
        self.peer_name.clear();
        self.peer_supports_desk_sync = false;
        self.peer_dnd_ready = false;
        self.peer_capability_flags = 0;
        self.peer_meeting_active = false;
        self.peer_dnd_active = false;

        let mut effects = Vec::new();
        // If we were waiting on an ACK for an active local lock, release it immediately so a
        // sudden disconnect never delays locking the local Mac.
        if let Some(pending) = self.pending_lock.take() {
            effects.extend(self.finalize_pending_lock(pending, now, Some("disconnected")));
        }
        effects.push(CoordinatorEffect::PublishState);
        effects
    }

    pub fn next_deadline(&self) -> Option<Instant> {
        let lock_dl = self.pending_lock.as_ref().map(|p| p.deadline);
        let meeting_dl = self.meeting_timer.as_ref().map(|t| t.next_wakeup());
        match (lock_dl, meeting_dl) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        }
    }

    pub fn has_pending_lock(&self) -> bool {
        self.pending_lock.is_some()
    }

    /// LRU check & insert for `seen_event_ids` (64 slots).
    /// Returns `true` if `event_id` was already seen (caller must drop duplicate).
    fn check_and_record_event_id(&mut self, event_id: u64) -> bool {
        if event_id == 0 {
            return false;
        }
        if let Some(pos) = self.seen_event_ids.iter().position(|&id| id == event_id) {
            self.seen_event_ids.remove(pos);
            self.seen_event_ids.push_back(event_id);
            return true;
        }
        if self.seen_event_ids.len() >= SEEN_EVENT_ID_CAPACITY {
            self.seen_event_ids.pop_front();
        }
        self.seen_event_ids.push_back(event_id);
        false
    }

    fn is_lock_suppressed(&self, now: Instant) -> bool {
        self.suppress_lock_until.is_some_and(|until| now < until)
    }

    fn is_unlock_suppressed(&self, now: Instant) -> bool {
        self.suppress_unlock_until.is_some_and(|until| now < until)
    }

    fn is_focus_suppressed(&self, now: Instant) -> bool {
        self.suppress_focus_until.is_some_and(|until| now < until)
    }

    fn can_send_to_peer(&self) -> bool {
        self.config.enabled && self.config.direction.can_send() && self.peer_connected
    }

    fn can_receive_from_peer(&self) -> bool {
        self.config.enabled && self.config.direction.can_receive()
    }

    fn set_last_event(
        &mut self,
        code: &str,
        result_code: Option<&str>,
        duration_secs: Option<u32>,
    ) {
        let peer_name = if self.peer_name.is_empty() {
            None
        } else {
            Some(self.peer_name.clone())
        };
        self.last_event_summary = Some(DeskSyncEventSummary::now(
            code,
            peer_name,
            result_code.map(str::to_owned),
            duration_secs,
        ));
    }

    fn finalize_pending_lock(
        &mut self,
        pending: PendingLock,
        now: Instant,
        ack_result: Option<&str>,
    ) -> Vec<CoordinatorEffect> {
        self.suppress_lock_until = Some(now + SUPPRESS_LOCK_WINDOW);
        let code = if pending.is_lunch {
            "lunch_break_synced"
        } else {
            "lock_desk_synced"
        };
        self.set_last_event(code, ack_result, None);
        vec![
            CoordinatorEffect::ExecuteLocalLock {
                mute_audio: pending.mute_audio,
                turn_off_privacy: pending.turn_off_privacy,
                sleep_display: pending.sleep_display,
                keep_awake_grace_secs: pending.keep_awake_grace_secs,
            },
            CoordinatorEffect::PublishState,
        ]
    }

    /// Periodic tick driven by `next_deadline()`.
    /// 1. Releases pending Lock Desk / Lunch Break once the 180ms ACK wait window elapses.
    /// 2. Drives Meeting Mode anti-forget countdowns:
    ///    - Initiator: auto-exits locally and broadcasts `MEETING_MODE(enabled=false)` at `auto_end_secs`.
    ///    - Receiver: local offline safety net auto-exits at `auto_end_secs + 15s` if initiator never turned it off.
    pub fn on_tick(&mut self, now: Instant) -> Vec<CoordinatorEffect> {
        let mut effects = Vec::new();
        if let Some(pending) = &self.pending_lock {
            if now >= pending.deadline {
                if let Some(pending) = self.pending_lock.take() {
                    effects.extend(self.finalize_pending_lock(pending, now, Some("ack_timeout")));
                }
            }
        }

        if let Some(timer) = self.meeting_timer {
            if now >= timer.fire_deadline {
                self.meeting_timer = None;
                self.meeting_active = false;
                self.meeting_remaining_secs = 0;
                self.suppress_focus_until = Some(now + SUPPRESS_FOCUS_WINDOW);

                effects.push(CoordinatorEffect::SetMeetingMute(false));
                effects.push(CoordinatorEffect::SetFocusDnd {
                    enabled: false,
                    ack_target: None,
                });

                let event_code = match timer.role {
                    MeetingTimerRole::Initiator => {
                        if self.can_send_to_peer() {
                            let mut payload = DeskSyncPayload::new();
                            payload.event_id = allocate_event_id();
                            payload.origin_peer_id = self.local_peer_id.clone();
                            payload.action = DeskSyncAction::DESK_SYNC_MEETING_MODE.into();
                            payload.enabled = false;
                            payload.auto_end_secs = 0;
                            payload.hops = 0;
                            effects.push(CoordinatorEffect::SendPayload(payload));
                            "meeting_auto_ended_synced"
                        } else {
                            "meeting_auto_ended_local"
                        }
                    }
                    MeetingTimerRole::ReceiverSafetyNet => "meeting_auto_ended_safety_net",
                };
                self.set_last_event(event_code, None, None);
                effects.push(CoordinatorEffect::PublishState);
            } else if now >= timer.next_ui_tick {
                let new_rem = timer.remaining_secs(now);
                let mut updated = timer;
                updated.next_ui_tick = ActiveMeetingTimer::compute_next_ui_tick(
                    now,
                    updated.display_deadline,
                    updated.fire_deadline,
                );
                self.meeting_timer = Some(updated);
                if self.meeting_remaining_secs != new_rem {
                    self.meeting_remaining_secs = new_rem;
                    effects.push(CoordinatorEffect::PublishState);
                }
            }
        }

        effects
    }

    /// Handles a user-initiated action (menu bar, hotkey, or `desk_sync_trigger`).
    pub fn trigger_local(
        &mut self,
        req: DeskSyncTriggerRequest,
        now: Instant,
    ) -> Vec<CoordinatorEffect> {
        match req.action {
            DeskSyncTriggerAction::LockDesk | DeskSyncTriggerAction::LunchBreak => {
                let is_lunch = req.action == DeskSyncTriggerAction::LunchBreak;
                let mute_audio = if is_lunch {
                    true
                } else {
                    self.config.mute_on_lock
                };
                let turn_off_privacy = self.config.turn_off_privacy_on_lock;
                let sleep_display = is_lunch;
                let keep_awake_grace_secs = if is_lunch {
                    self.config.keep_awake_lunch_mins.saturating_mul(60)
                } else {
                    self.config.keep_awake_lock_mins.saturating_mul(60)
                };

                self.suppress_lock_until = Some(now + SUPPRESS_LOCK_WINDOW);

                if self.can_send_to_peer() && (is_lunch || self.config.sync_lock) {
                    let event_id = allocate_event_id();
                    let mut payload = DeskSyncPayload::new();
                    payload.event_id = event_id;
                    payload.origin_peer_id = self.local_peer_id.clone();
                    payload.action = if is_lunch {
                        DeskSyncAction::DESK_SYNC_LUNCH_BREAK.into()
                    } else {
                        DeskSyncAction::DESK_SYNC_LOCK_DESK.into()
                    };
                    payload.mute_audio = mute_audio;
                    payload.turn_off_privacy = turn_off_privacy;
                    payload.sleep_display = sleep_display;
                    payload.keep_awake_grace_secs = keep_awake_grace_secs;
                    payload.hops = 0;

                    self.pending_lock = Some(PendingLock {
                        event_id,
                        deadline: now + LOCK_ACK_TIMEOUT,
                        mute_audio,
                        turn_off_privacy,
                        sleep_display,
                        keep_awake_grace_secs,
                        is_lunch,
                    });
                    self.set_last_event(
                        if is_lunch {
                            "lunch_break_sending"
                        } else {
                            "lock_desk_sending"
                        },
                        None,
                        None,
                    );
                    vec![
                        CoordinatorEffect::SendPayload(payload),
                        CoordinatorEffect::PublishState,
                    ]
                } else {
                    self.set_last_event(
                        if is_lunch {
                            "lunch_break_local"
                        } else {
                            "lock_desk_local"
                        },
                        None,
                        None,
                    );
                    vec![
                        CoordinatorEffect::ExecuteLocalLock {
                            mute_audio,
                            turn_off_privacy,
                            sleep_display,
                            keep_awake_grace_secs,
                        },
                        CoordinatorEffect::PublishState,
                    ]
                }
            }
            DeskSyncTriggerAction::WakeReady => {
                if self.can_send_to_peer() {
                    let mut payload = DeskSyncPayload::new();
                    payload.event_id = allocate_event_id();
                    payload.origin_peer_id = self.local_peer_id.clone();
                    payload.action = DeskSyncAction::DESK_SYNC_WAKE_READY.into();
                    payload.hops = 0;
                    self.set_last_event("wake_ready_sent", None, None);
                    vec![
                        CoordinatorEffect::SendPayload(payload),
                        CoordinatorEffect::PublishState,
                    ]
                } else if !self.peer_connected
                    && self.peer_reconnecting
                    && self.config.enabled
                    && self.config.direction.can_send()
                    && self.config.wol_enabled
                    && !self.last_peer_id.is_empty()
                {
                    self.pending_wake_on_reconnect_until = Some(now + WOL_RECONNECT_WAKE_WINDOW);
                    vec![
                        CoordinatorEffect::SendWolFallback {
                            peer_id: self.last_peer_id.clone(),
                        },
                        CoordinatorEffect::PublishState,
                    ]
                } else {
                    vec![CoordinatorEffect::PublishState]
                }
            }
            DeskSyncTriggerAction::MeetingToggle
            | DeskSyncTriggerAction::MeetingOn
            | DeskSyncTriggerAction::MeetingOff => {
                let target_enabled = match req.action {
                    DeskSyncTriggerAction::MeetingToggle => !self.meeting_active,
                    DeskSyncTriggerAction::MeetingOn => true,
                    DeskSyncTriggerAction::MeetingOff => false,
                    _ => unreachable!(),
                };
                let auto_end_secs = if target_enabled {
                    let raw = if req.auto_end_override || req.auto_end_secs > 0 {
                        req.auto_end_secs
                    } else {
                        self.config.meeting_default_mins.saturating_mul(60)
                    };
                    raw.min(MAX_MEETING_MINS.saturating_mul(60))
                } else {
                    0
                };

                self.suppress_focus_until = Some(now + SUPPRESS_FOCUS_WINDOW);
                self.meeting_active = target_enabled;
                self.meeting_remaining_secs = auto_end_secs;
                self.meeting_timer = if target_enabled {
                    ActiveMeetingTimer::new(MeetingTimerRole::Initiator, now, auto_end_secs)
                } else {
                    None
                };

                let mut effects = vec![
                    CoordinatorEffect::SetMeetingMute(target_enabled),
                    CoordinatorEffect::SetFocusDnd {
                        enabled: target_enabled,
                        ack_target: None,
                    },
                ];

                let synced = self.can_send_to_peer();
                if synced {
                    let mut payload = DeskSyncPayload::new();
                    payload.event_id = allocate_event_id();
                    payload.origin_peer_id = self.local_peer_id.clone();
                    payload.action = DeskSyncAction::DESK_SYNC_MEETING_MODE.into();
                    payload.enabled = target_enabled;
                    payload.auto_end_secs = auto_end_secs;
                    payload.hops = 0;
                    effects.push(CoordinatorEffect::SendPayload(payload));
                }

                let code = match (target_enabled, synced) {
                    (true, true) => "meeting_on_synced",
                    (true, false) => "meeting_on_local",
                    (false, true) => "meeting_off_synced",
                    (false, false) => "meeting_off_local",
                };
                self.set_last_event(code, None, Some(auto_end_secs));
                effects.push(CoordinatorEffect::PublishState);
                effects
            }
            DeskSyncTriggerAction::FocusOn | DeskSyncTriggerAction::FocusOff => {
                let target_enabled = req.action == DeskSyncTriggerAction::FocusOn;
                self.suppress_focus_until = Some(now + SUPPRESS_FOCUS_WINDOW);

                let mut effects = vec![CoordinatorEffect::SetFocusDnd {
                    enabled: target_enabled,
                    ack_target: None,
                }];

                let synced = self.can_send_to_peer();
                if synced {
                    let mut payload = DeskSyncPayload::new();
                    payload.event_id = allocate_event_id();
                    payload.origin_peer_id = self.local_peer_id.clone();
                    payload.action = DeskSyncAction::DESK_SYNC_FOCUS_DND.into();
                    payload.enabled = target_enabled;
                    payload.hops = 0;
                    effects.push(CoordinatorEffect::SendPayload(payload));
                }
                let code = if target_enabled {
                    "focus_on_triggered"
                } else {
                    "focus_off_triggered"
                };
                self.set_last_event(code, None, None);
                effects.push(CoordinatorEffect::PublishState);
                effects
            }
        }
    }

    /// Handles a macOS `NSDistributedNotificationCenter` event.
    /// `allow_outbound` is supplied by `ProcessOwnershipContext::should_send_on_os_event()`.
    pub fn handle_os_event(
        &mut self,
        event: DeskSyncOsEvent,
        now: Instant,
        allow_outbound: bool,
    ) -> Vec<CoordinatorEffect> {
        self.handle_os_event_with_lock_context(
            event,
            now,
            allow_outbound,
            ScreenLockContext::default(),
        )
    }

    /// Handles a macOS `NSDistributedNotificationCenter` event with local idle/display/KVM
    /// context so passive idle auto-locks on an unattended Mac never lock the actively used peer.
    pub fn handle_os_event_with_lock_context(
        &mut self,
        event: DeskSyncOsEvent,
        now: Instant,
        allow_outbound: bool,
        lock_ctx: ScreenLockContext,
    ) -> Vec<CoordinatorEffect> {
        match event {
            DeskSyncOsEvent::ScreenLocked => {
                self.local_screen_locked = true;
                let mut effects = Vec::new();
                if !self.is_lock_suppressed(now) && !lock_ctx.is_likely_idle_auto_lock() {
                    if allow_outbound && self.can_send_to_peer() && self.config.sync_lock {
                        let mut payload = DeskSyncPayload::new();
                        payload.event_id = allocate_event_id();
                        payload.origin_peer_id = self.local_peer_id.clone();
                        payload.action = DeskSyncAction::DESK_SYNC_LOCK_DESK.into();
                        payload.mute_audio = self.config.mute_on_lock;
                        payload.turn_off_privacy = self.config.turn_off_privacy_on_lock;
                        payload.sleep_display = false;
                        payload.keep_awake_grace_secs =
                            self.config.keep_awake_lock_mins.saturating_mul(60);
                        payload.hops = 0;
                        self.set_last_event("lock_desk_synced", None, None);
                        effects.push(CoordinatorEffect::SendPayload(payload));
                    }
                    if self.peer_connected
                        && self.config.enabled
                        && self.config.sync_lock
                        && self.config.keep_awake_lock_mins > 0
                    {
                        effects.push(CoordinatorEffect::ArmKeepAwake {
                            grace_secs: self.config.keep_awake_lock_mins.saturating_mul(60),
                        });
                    }
                }
                effects.push(CoordinatorEffect::PublishState);
                effects
            }
            DeskSyncOsEvent::ScreenUnlocked => {
                self.local_screen_locked = false;
                // Unconditionally release MUTE_OWNER_LOCK_SYNC and cancel keep-awake on local
                // unlock regardless of enabled / direction / suppression so speakers and power
                // assertions can NEVER be left stuck active.
                self.audio_muted_owners &= !MUTE_OWNER_LOCK_SYNC;
                self.keep_awake_active = false;
                self.keep_awake_remaining_secs = 0;
                let mut effects = vec![
                    CoordinatorEffect::ReleaseLockSyncMute,
                    CoordinatorEffect::CancelKeepAwake,
                ];

                if !self.is_unlock_suppressed(now)
                    && allow_outbound
                    && self.config.enabled
                    && self.config.direction.can_send()
                    && self.config.sync_wake_on_unlock
                {
                    if self.peer_connected {
                        let mut payload = DeskSyncPayload::new();
                        payload.event_id = allocate_event_id();
                        payload.origin_peer_id = self.local_peer_id.clone();
                        payload.action = DeskSyncAction::DESK_SYNC_WAKE_READY.into();
                        payload.hops = 0;
                        self.set_last_event("wake_ready_sent", None, None);
                        effects.push(CoordinatorEffect::SendPayload(payload));
                    } else if self.peer_reconnecting
                        && self.config.wol_enabled
                        && !self.last_peer_id.is_empty()
                    {
                        self.pending_wake_on_reconnect_until =
                            Some(now + WOL_RECONNECT_WAKE_WINDOW);
                        effects.push(CoordinatorEffect::SendWolFallback {
                            peer_id: self.last_peer_id.clone(),
                        });
                    }
                }
                effects.push(CoordinatorEffect::PublishState);
                effects
            }
            DeskSyncOsEvent::DndEnabled | DeskSyncOsEvent::DndDisabled => {
                // While an async `ShortcutsFocusExecutor` invocation is in flight, ignore
                // intermediate/superseded macOS DND notifications so they neither clobber
                // `dnd_active` nor echo stale state back to the peer.
                if self.is_focus_in_flight() {
                    return Vec::new();
                }
                let enabled = event == DeskSyncOsEvent::DndEnabled;
                self.dnd_active = enabled;
                let mut effects = Vec::new();
                if !self.is_focus_suppressed(now)
                    && allow_outbound
                    && self.can_send_to_peer()
                    && self.config.follow_system_dnd
                {
                    let mut payload = DeskSyncPayload::new();
                    payload.event_id = allocate_event_id();
                    payload.origin_peer_id = self.local_peer_id.clone();
                    payload.action = DeskSyncAction::DESK_SYNC_FOCUS_DND.into();
                    payload.enabled = enabled;
                    payload.hops = 0;
                    self.set_last_event(
                        if enabled {
                            "focus_on_synced"
                        } else {
                            "focus_off_synced"
                        },
                        None,
                        None,
                    );
                    effects.push(CoordinatorEffect::SendPayload(payload));
                }
                effects.push(CoordinatorEffect::PublishState);
                effects
            }
        }
    }

    /// Handles an incoming `DeskSyncPayload` from a remote peer (controller or host).
    /// Strictly enforces triple anti-echo loop prevention and NEVER emits outbound action relays.
    pub fn handle_remote_payload(
        &mut self,
        payload: DeskSyncPayload,
        reply_conn_id: Option<i32>,
        now: Instant,
    ) -> Vec<CoordinatorEffect> {
        let Ok(action) = payload.action.enum_value() else {
            return Vec::new();
        };

        // Mark peer Desk Sync support whenever any valid DeskSyncPayload arrives.
        self.peer_supports_desk_sync = true;

        match action {
            DeskSyncAction::DESK_SYNC_ACTION_UNSPECIFIED => Vec::new(),

            DeskSyncAction::DESK_SYNC_CAPABILITIES => {
                self.peer_capability_flags = payload.capability_flags;
                self.peer_dnd_ready = (payload.capability_flags & CAP_SHORTCUTS_DND_READY) != 0;
                self.peer_meeting_active = payload.current_meeting_active;
                self.peer_dnd_active = payload.current_dnd_active;
                let origin = payload.origin_peer_id.trim();
                if !origin.is_empty() {
                    if !self.last_peer_id.is_empty() && origin != self.last_peer_id {
                        self.pending_wake_on_reconnect_until = None;
                    }
                    self.last_peer_id = origin.to_owned();
                }
                let mut effects = Vec::new();
                if self.config.wol_enabled {
                    let target_peer_id = if !origin.is_empty() {
                        origin.to_owned()
                    } else {
                        self.last_peer_id.clone()
                    };
                    if !target_peer_id.is_empty() {
                        let mac = if (payload.capability_flags & CAP_ETHERNET_WOL_AVAILABLE) != 0 {
                            WolMac::from_bytes(payload.wol_mac_bytes.as_ref())
                        } else {
                            None
                        };
                        effects.push(CoordinatorEffect::StorePeerWolMac {
                            peer_id: target_peer_id,
                            mac,
                        });
                    }
                }
                if self
                    .pending_wake_on_reconnect_until
                    .take()
                    .is_some_and(|dl| now <= dl)
                    && self.can_send_to_peer()
                    && self.config.sync_wake_on_unlock
                {
                    let mut wake = DeskSyncPayload::new();
                    wake.event_id = allocate_event_id();
                    wake.origin_peer_id = self.local_peer_id.clone();
                    wake.action = DeskSyncAction::DESK_SYNC_WAKE_READY.into();
                    wake.hops = 0;
                    self.set_last_event("wake_ready_sent", None, None);
                    effects.push(CoordinatorEffect::SendPayload(wake));
                }
                // Deliberately do NOT overwrite local meeting_active / dnd_active / audio mute.
                effects.push(CoordinatorEffect::PublishState);
                effects
            }

            DeskSyncAction::DESK_SYNC_ACK => {
                let mut effects = Vec::new();
                if let Some(pending) = &self.pending_lock {
                    if pending.event_id == payload.ack_event_id {
                        if let Some(pending) = self.pending_lock.take() {
                            let res = if payload.result_code.is_empty() {
                                None
                            } else {
                                Some(payload.result_code.as_str())
                            };
                            effects.extend(self.finalize_pending_lock(pending, now, res));
                        }
                    }
                } else if !payload.result_code.is_empty()
                    && payload.result_code == RESULT_DND_SHORTCUT_MISSING
                {
                    self.set_last_event(
                        "peer_dnd_shortcut_missing",
                        Some(RESULT_DND_SHORTCUT_MISSING),
                        None,
                    );
                    effects.push(CoordinatorEffect::PublishState);
                }
                effects
            }

            DeskSyncAction::DESK_SYNC_LOCK_DESK | DeskSyncAction::DESK_SYNC_LUNCH_BREAK => {
                if self.check_and_record_event_id(payload.event_id) {
                    return Vec::new();
                }
                let is_lunch = action == DeskSyncAction::DESK_SYNC_LUNCH_BREAK;
                if !self.can_receive_from_peer() || (!is_lunch && !self.config.sync_lock) {
                    return vec![CoordinatorEffect::SendAck {
                        ack_event_id: payload.event_id,
                        result_code: RESULT_DISABLED,
                        reply_conn_id,
                    }];
                }

                // Arm suppression window BEFORE locking local screen so com.apple.screenIsLocked
                // never echoes back to the peer.
                self.suppress_lock_until = Some(now + SUPPRESS_LOCK_WINDOW);
                self.set_last_event(
                    if is_lunch {
                        "remote_lunch_break_received"
                    } else {
                        "remote_lock_desk_received"
                    },
                    Some(RESULT_OK),
                    None,
                );

                let local_grace = if is_lunch {
                    self.config.keep_awake_lunch_mins.saturating_mul(60)
                } else {
                    self.config.keep_awake_lock_mins.saturating_mul(60)
                };
                let keep_awake_grace_secs = if local_grace == 0 {
                    0
                } else {
                    payload.keep_awake_grace_secs.min(local_grace)
                };

                // Send ACK BEFORE executing local lock so initiator unblocks in < 5ms.
                // Never forward/broadcast to any peer (hops >= 1 terminal rule).
                vec![
                    CoordinatorEffect::SendAck {
                        ack_event_id: payload.event_id,
                        result_code: RESULT_OK,
                        reply_conn_id,
                    },
                    CoordinatorEffect::ExecuteLocalLock {
                        mute_audio: payload.mute_audio && (is_lunch || self.config.mute_on_lock),
                        turn_off_privacy: payload.turn_off_privacy
                            && self.config.turn_off_privacy_on_lock,
                        sleep_display: payload.sleep_display || is_lunch,
                        keep_awake_grace_secs,
                    },
                    CoordinatorEffect::PublishState,
                ]
            }

            DeskSyncAction::DESK_SYNC_WAKE_READY => {
                if self.check_and_record_event_id(payload.event_id) {
                    return Vec::new();
                }
                if !self.can_receive_from_peer() || !self.config.sync_wake_on_unlock {
                    return vec![CoordinatorEffect::SendAck {
                        ack_event_id: payload.event_id,
                        result_code: RESULT_DISABLED,
                        reply_conn_id,
                    }];
                }

                self.suppress_unlock_until = Some(now + SUPPRESS_UNLOCK_WINDOW);
                self.set_last_event("remote_wake_ready_received", Some(RESULT_OK), None);
                vec![
                    CoordinatorEffect::ExecuteWakeDisplay,
                    CoordinatorEffect::SendAck {
                        ack_event_id: payload.event_id,
                        result_code: RESULT_OK,
                        reply_conn_id,
                    },
                    CoordinatorEffect::PublishState,
                ]
            }

            DeskSyncAction::DESK_SYNC_MEETING_MODE => {
                if self.check_and_record_event_id(payload.event_id) {
                    return Vec::new();
                }
                if !self.can_receive_from_peer() {
                    return vec![CoordinatorEffect::SendAck {
                        ack_event_id: payload.event_id,
                        result_code: RESULT_DISABLED,
                        reply_conn_id,
                    }];
                }

                self.suppress_focus_until = Some(now + SUPPRESS_FOCUS_WINDOW);
                let clamped_auto_end = if payload.enabled {
                    payload
                        .auto_end_secs
                        .min(MAX_MEETING_MINS.saturating_mul(60))
                } else {
                    0
                };
                self.meeting_active = payload.enabled;
                self.meeting_remaining_secs = clamped_auto_end;
                self.meeting_timer = if payload.enabled {
                    ActiveMeetingTimer::new(
                        MeetingTimerRole::ReceiverSafetyNet,
                        now,
                        clamped_auto_end,
                    )
                } else {
                    None
                };
                self.peer_meeting_active = payload.enabled;
                self.set_last_event(
                    if payload.enabled {
                        "remote_meeting_on_received"
                    } else {
                        "remote_meeting_off_received"
                    },
                    None,
                    Some(self.meeting_remaining_secs),
                );
                // Audio mute runs unconditionally and is never blocked by DND shortcut status;
                // runtime invokes FocusDndHook and replies ACK with "ok" or "dnd_shortcut_missing".
                vec![
                    CoordinatorEffect::SetMeetingMute(payload.enabled),
                    CoordinatorEffect::SetFocusDnd {
                        enabled: payload.enabled,
                        ack_target: Some((payload.event_id, reply_conn_id)),
                    },
                    CoordinatorEffect::PublishState,
                ]
            }

            DeskSyncAction::DESK_SYNC_FOCUS_DND => {
                if self.check_and_record_event_id(payload.event_id) {
                    return Vec::new();
                }
                if !self.can_receive_from_peer() {
                    return vec![CoordinatorEffect::SendAck {
                        ack_event_id: payload.event_id,
                        result_code: RESULT_DISABLED,
                        reply_conn_id,
                    }];
                }

                self.suppress_focus_until = Some(now + SUPPRESS_FOCUS_WINDOW);
                self.peer_dnd_active = payload.enabled;
                self.set_last_event(
                    if payload.enabled {
                        "remote_focus_on_received"
                    } else {
                        "remote_focus_off_received"
                    },
                    None,
                    None,
                );
                vec![
                    CoordinatorEffect::SetFocusDnd {
                        enabled: payload.enabled,
                        ack_target: Some((payload.event_id, reply_conn_id)),
                    },
                    CoordinatorEffect::PublishState,
                ]
            }
        }
    }

    pub fn snapshot(&self) -> DeskSyncStateSnapshot {
        DeskSyncStateSnapshot {
            name: DESK_SYNC_EVENT_NAME.to_owned(),
            enabled: self.config.enabled,
            direction: self.config.direction,
            config: self.config.clone(),
            peer_connected: self.peer_connected,
            peer_name: self.peer_name.clone(),
            peer_supports_desk_sync: self.peer_supports_desk_sync,
            peer_dnd_ready: self.peer_dnd_ready,
            peer_capability_flags: self.peer_capability_flags,
            peer_meeting_active: self.peer_meeting_active,
            peer_dnd_active: self.peer_dnd_active,
            local_shortcuts_on_ready: self.local_shortcuts_on_ready,
            local_shortcuts_off_ready: self.local_shortcuts_off_ready,
            local_screen_locked: self.local_screen_locked,
            meeting_active: self.meeting_active,
            meeting_remaining_secs: self.meeting_remaining_secs,
            dnd_active: self.dnd_active,
            audio_muted_owners: self.audio_muted_owners,
            keep_awake_active: self.keep_awake_active,
            keep_awake_remaining_secs: self.keep_awake_remaining_secs,
            last_event_summary: self.last_event_summary.clone(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vibe_desk_sync::config::{
        DeskSyncDirection, DeskSyncHotkeyConfig, DeskSyncIpcEnvelope, DeskSyncServerIpcState,
        VK_ANSI_L, VK_ANSI_Q,
    };
    use crate::vibe_kvm::engine::VK_ESCAPE;

    fn test_coordinator() -> DeskSyncCoordinator {
        let mut c = DeskSyncCoordinator::new(DeskSyncConfig::default(), "local-id".to_owned(), false);
        let _ = c.on_peer_connected("remote-id".to_owned(), "Studio Mac".to_owned(), Instant::now());
        c
    }

    fn make_remote_payload(action: DeskSyncAction, event_id: u64, hops: u32) -> DeskSyncPayload {
        let mut p = DeskSyncPayload::new();
        p.event_id = event_id;
        p.origin_peer_id = "remote-id".to_owned();
        p.action = action.into();
        p.hops = hops;
        p.mute_audio = true;
        p.turn_off_privacy = true;
        p
    }

    #[test]
    fn triple_loop_lru_dedup_and_eviction() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        // First delivery of event_id = 1 executes wake & ACKs.
        let fx1 = c.handle_remote_payload(
            make_remote_payload(DeskSyncAction::DESK_SYNC_WAKE_READY, 1, 0),
            Some(7),
            t0,
        );
        assert!(fx1.iter().any(|e| matches!(e, CoordinatorEffect::ExecuteWakeDisplay)));
        assert!(fx1.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendAck {
                ack_event_id: 1,
                result_code: RESULT_OK,
                reply_conn_id: Some(7),
            }
        )));

        // Duplicate delivery of event_id = 1 is dropped completely.
        let fx_dup = c.handle_remote_payload(
            make_remote_payload(DeskSyncAction::DESK_SYNC_WAKE_READY, 1, 0),
            Some(7),
            t0 + Duration::from_millis(10),
        );
        assert!(fx_dup.is_empty());

        // Fill 64 distinct IDs (2..=65) so ID 1 is evicted from 64-slot LRU.
        for id in 2..=(SEEN_EVENT_ID_CAPACITY as u64 + 1) {
            let fx = c.handle_remote_payload(
                make_remote_payload(DeskSyncAction::DESK_SYNC_WAKE_READY, id, 0),
                Some(7),
                t0 + Duration::from_millis(id),
            );
            assert!(fx.iter().any(|e| matches!(e, CoordinatorEffect::ExecuteWakeDisplay)));
        }

        // ID 65 is still in LRU (dropped), while ID 1 was evicted (accepted again).
        assert!(c
            .handle_remote_payload(
                make_remote_payload(DeskSyncAction::DESK_SYNC_WAKE_READY, 65, 0),
                Some(7),
                t0 + Duration::from_secs(5),
            )
            .is_empty());
        let fx_evicted = c.handle_remote_payload(
            make_remote_payload(DeskSyncAction::DESK_SYNC_WAKE_READY, 1, 0),
            Some(7),
            t0 + Duration::from_secs(5),
        );
        assert!(fx_evicted
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::ExecuteWakeDisplay)));
    }

    #[test]
    fn triple_loop_hops_gate_never_relays_remote_payloads() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        let p0 = make_remote_payload(DeskSyncAction::DESK_SYNC_LOCK_DESK, 100, 0);
        assert!(can_forward_payload(&p0));
        let fx0 = c.handle_remote_payload(p0, Some(1), t0);
        assert!(!fx0
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));
        assert!(fx0
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::ExecuteLocalLock { .. })));

        let p1 = make_remote_payload(DeskSyncAction::DESK_SYNC_WAKE_READY, 101, 1);
        assert!(!can_forward_payload(&p1));
        let fx1 = c.handle_remote_payload(p1, Some(1), t0 + Duration::from_millis(50));
        assert!(!fx1
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));
        assert!(fx1
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::ExecuteWakeDisplay)));
    }

    #[test]
    fn triple_loop_per_action_suppression_windows_block_echo_and_expire() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        // 1. Lock suppression window: 4 seconds.
        let _ = c.handle_remote_payload(
            make_remote_payload(DeskSyncAction::DESK_SYNC_LOCK_DESK, 200, 0),
            None,
            t0,
        );
        let inside_lock = c.handle_os_event(
            DeskSyncOsEvent::ScreenLocked,
            t0 + Duration::from_millis(3999),
            true,
        );
        assert!(c.snapshot().local_screen_locked);
        assert!(
            !inside_lock
                .iter()
                .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))),
            "ScreenLocked within 4s suppression window must not echo outbound"
        );

        let after_lock = c.handle_os_event(
            DeskSyncOsEvent::ScreenLocked,
            t0 + SUPPRESS_LOCK_WINDOW,
            true,
        );
        assert!(
            after_lock
                .iter()
                .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))),
            "ScreenLocked after 4s suppression window must send outbound"
        );

        // 2. Unlock suppression window: 2 seconds (still releases lock-sync mute!).
        let _ = c.handle_remote_payload(
            make_remote_payload(DeskSyncAction::DESK_SYNC_WAKE_READY, 201, 0),
            None,
            t0 + Duration::from_secs(10),
        );
        let inside_unlock = c.handle_os_event(
            DeskSyncOsEvent::ScreenUnlocked,
            t0 + Duration::from_secs(10) + Duration::from_millis(1999),
            true,
        );
        assert!(inside_unlock
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::ReleaseLockSyncMute)));
        assert!(!inside_unlock
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));

        let after_unlock = c.handle_os_event(
            DeskSyncOsEvent::ScreenUnlocked,
            t0 + Duration::from_secs(10) + SUPPRESS_UNLOCK_WINDOW,
            true,
        );
        assert!(after_unlock.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendPayload(p)
                if p.action.enum_value() == Ok(DeskSyncAction::DESK_SYNC_WAKE_READY)
        )));

        // 3. Focus suppression window: 3 seconds.
        let mut focus_p = make_remote_payload(DeskSyncAction::DESK_SYNC_FOCUS_DND, 202, 0);
        focus_p.enabled = true;
        let _ = c.handle_remote_payload(focus_p, None, t0 + Duration::from_secs(20));
        let inside_focus = c.handle_os_event(
            DeskSyncOsEvent::DndEnabled,
            t0 + Duration::from_secs(20) + Duration::from_millis(2999),
            true,
        );
        assert!(c.snapshot().dnd_active);
        assert!(!inside_focus
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));

        let after_focus = c.handle_os_event(
            DeskSyncOsEvent::DndDisabled,
            t0 + Duration::from_secs(20) + SUPPRESS_FOCUS_WINDOW,
            true,
        );
        assert!(after_focus.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendPayload(p)
                if p.action.enum_value() == Ok(DeskSyncAction::DESK_SYNC_FOCUS_DND) && !p.enabled
        )));
    }

    #[test]
    fn active_lock_desk_waits_for_ack_and_releases_immediately_on_ack() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        let fx = c.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::LockDesk,
                auto_end_secs: 0,
                auto_end_override: false,
            },
            t0,
        );
        assert!(c.has_pending_lock());
        assert_eq!(c.next_deadline(), Some(t0 + LOCK_ACK_TIMEOUT));
        assert!(
            !fx.iter()
                .any(|e| matches!(e, CoordinatorEffect::ExecuteLocalLock { .. })),
            "must send payload and wait for ACK before locking local Mac"
        );
        let sent = fx
            .iter()
            .find_map(|e| match e {
                CoordinatorEffect::SendPayload(p) => Some(p.clone()),
                _ => None,
            })
            .expect("expected outbound LOCK_DESK payload");
        assert_eq!(sent.hops, 0);
        assert_eq!(sent.action.enum_value(), Ok(DeskSyncAction::DESK_SYNC_LOCK_DESK));

        // Unrelated ACK does not unlock the waiter.
        let wrong_ack = c.build_ack_payload(sent.event_id + 1, RESULT_OK);
        let fx_wrong = c.handle_remote_payload(wrong_ack, None, t0 + Duration::from_millis(5));
        assert!(c.has_pending_lock());
        assert!(fx_wrong.is_empty());

        // Matching ACK immediately releases local lock execution well before 180ms.
        let matching_ack = c.build_ack_payload(sent.event_id, RESULT_OK);
        let fx_ack = c.handle_remote_payload(matching_ack, None, t0 + Duration::from_millis(12));
        assert!(!c.has_pending_lock());
        assert!(fx_ack.iter().any(|e| matches!(
            e,
            CoordinatorEffect::ExecuteLocalLock {
                mute_audio: true,
                turn_off_privacy: true,
                sleep_display: false,
                ..
            }
        )));
    }

    #[test]
    fn active_lock_desk_releases_at_180ms_timeout_when_peer_does_not_ack() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        let _ = c.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::LunchBreak,
                auto_end_secs: 0,
                auto_end_override: false,
            },
            t0,
        );
        assert!(c.has_pending_lock());

        // Before 180ms: still waiting.
        assert!(c.on_tick(t0 + Duration::from_millis(179)).is_empty());
        assert!(c.has_pending_lock());

        // At 180ms hard cap: releases local lock immediately so local Mac never stalls.
        let fx = c.on_tick(t0 + LOCK_ACK_TIMEOUT);
        assert!(!c.has_pending_lock());
        assert!(fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::ExecuteLocalLock {
                mute_audio: true,
                turn_off_privacy: true,
                sleep_display: true,
                ..
            }
        )));
    }

    #[test]
    fn direction_and_enabled_gates_control_send_and_receive() {
        let t0 = Instant::now();

        // 1. enabled = false blocks both send and receive, but unlock still releases lock mute.
        let mut disabled_cfg = DeskSyncConfig::default();
        disabled_cfg.enabled = false;
        let mut c = DeskSyncCoordinator::new(disabled_cfg, "local".to_owned(), false);
        let _ = c.on_peer_connected("peer-1".to_owned(), "Peer".to_owned(), t0);

        let os_lock = c.handle_os_event(DeskSyncOsEvent::ScreenLocked, t0, true);
        assert!(!os_lock
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));

        let remote_lock = c.handle_remote_payload(
            make_remote_payload(DeskSyncAction::DESK_SYNC_LOCK_DESK, 300, 0),
            Some(9),
            t0,
        );
        assert!(!remote_lock
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::ExecuteLocalLock { .. })));
        assert!(remote_lock.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendAck {
                ack_event_id: 300,
                result_code: RESULT_DISABLED,
                reply_conn_id: Some(9),
            }
        )));

        let os_unlock = c.handle_os_event(DeskSyncOsEvent::ScreenUnlocked, t0, true);
        assert!(
            os_unlock
                .iter()
                .any(|e| matches!(e, CoordinatorEffect::ReleaseLockSyncMute)),
            "ScreenUnlocked must ALWAYS release MUTE_OWNER_LOCK_SYNC even when disabled"
        );

        // 2. send_only sends outbound, rejects inbound with "disabled".
        let mut send_only = DeskSyncConfig::default();
        send_only.direction = DeskSyncDirection::SendOnly;
        let _ = c.update_config(send_only);
        let os_lock2 = c.handle_os_event(DeskSyncOsEvent::ScreenLocked, t0, true);
        assert!(os_lock2
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));
        let remote_wake = c.handle_remote_payload(
            make_remote_payload(DeskSyncAction::DESK_SYNC_WAKE_READY, 301, 0),
            None,
            t0,
        );
        assert!(remote_wake.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendAck {
                result_code: RESULT_DISABLED,
                ..
            }
        )));

        // 3. receive_only executes inbound, suppresses outbound.
        let mut recv_only = DeskSyncConfig::default();
        recv_only.direction = DeskSyncDirection::ReceiveOnly;
        let _ = c.update_config(recv_only);
        let os_lock3 = c.handle_os_event(
            DeskSyncOsEvent::ScreenLocked,
            t0 + Duration::from_secs(10),
            true,
        );
        assert!(!os_lock3
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));
        let remote_wake2 = c.handle_remote_payload(
            make_remote_payload(DeskSyncAction::DESK_SYNC_WAKE_READY, 302, 0),
            None,
            t0 + Duration::from_secs(10),
        );
        assert!(remote_wake2
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::ExecuteWakeDisplay)));

        // 4. off blocks both send and receive.
        let mut off_cfg = DeskSyncConfig::default();
        off_cfg.direction = DeskSyncDirection::Off;
        let _ = c.update_config(off_cfg);
        assert!(!c
            .handle_os_event(
                DeskSyncOsEvent::ScreenLocked,
                t0 + Duration::from_secs(20),
                true,
            )
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));
        assert!(c
            .handle_remote_payload(
                make_remote_payload(DeskSyncAction::DESK_SYNC_WAKE_READY, 303, 0),
                None,
                t0 + Duration::from_secs(20),
            )
            .iter()
            .any(|e| matches!(
                e,
                CoordinatorEffect::SendAck {
                    result_code: RESULT_DISABLED,
                    ..
                }
            )));
    }

    #[test]
    fn capabilities_handshake_updates_peer_state_without_overwriting_local_state() {
        let mut c = DeskSyncCoordinator::new(DeskSyncConfig::default(), "local".to_owned(), false);
        let t0 = Instant::now();

        // Turn local meeting mode ON before peer connects.
        let _ = c.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::MeetingOn,
                auto_end_secs: 1800,
                auto_end_override: false,
            },
            t0,
        );
        assert!(c.snapshot().meeting_active);

        // Connecting sends CAPABILITIES advertising our current meeting_active=true.
        let connect_fx = c.on_peer_connected("peer-office".to_owned(), "Office Mac".to_owned(), t0);
        let cap_out = connect_fx
            .iter()
            .find_map(|e| match e {
                CoordinatorEffect::SendPayload(p) => Some(p),
                _ => None,
            })
            .expect("expected outbound DESK_SYNC_CAPABILITIES");
        assert_eq!(
            cap_out.action.enum_value(),
            Ok(DeskSyncAction::DESK_SYNC_CAPABILITIES)
        );
        assert!(cap_out.current_meeting_active);

        // Peer responds with CAPABILITIES advertising meeting=false, dnd=true, shortcuts ready.
        let mut peer_cap = DeskSyncPayload::new();
        peer_cap.event_id = 400;
        peer_cap.action = DeskSyncAction::DESK_SYNC_CAPABILITIES.into();
        peer_cap.capability_flags =
            CAP_LOCK_SCREEN | CAP_WAKE_DISPLAY | CAP_AUDIO_MUTE | CAP_SHORTCUTS_DND_READY;
        peer_cap.current_meeting_active = false;
        peer_cap.current_dnd_active = true;
        let rx_fx = c.handle_remote_payload(peer_cap, None, t0);
        assert!(!rx_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SetMeetingMute(_))));
        assert!(!rx_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SetFocusDnd { .. })));

        let snap = c.snapshot();
        assert!(snap.peer_supports_desk_sync);
        assert!(snap.peer_dnd_ready);
        assert!(!snap.peer_meeting_active);
        assert!(snap.peer_dnd_active);
        // Local state MUST remain untouched!
        assert!(snap.meeting_active);
        assert!(!snap.dnd_active);
    }

    #[test]
    fn single_sender_ownership_and_ipc_envelope_roundtrip() {
        // Dual-process GUI connected over IPC to standalone --server:
        // whether `separate_server_has_host_peer` is true OR false, routing & mirror authority
        // stay pinned to `--server` so meeting/mute ownership never splits across connect/disconnect.
        for has_host_peer in [true, false] {
            let gui_with_separate_server = ProcessOwnershipContext {
                is_server_running_in_process: false,
                has_controller_peer: false,
                has_reconnecting_controller_peer: false,
                has_in_process_host_peer: false,
                separate_server_has_host_peer: has_host_peer,
                separate_server_ipc_connected: true,
            };
            assert!(!gui_with_separate_server.should_send_on_os_event());
            assert!(gui_with_separate_server.should_mirror_separate_server());
            assert_eq!(
                gui_with_separate_server.route_user_trigger(),
                LocalActionRoute::ForwardToSeparateServer
            );
        }

        // Standalone --server holding host peer: sole OS sender & in-process executor.
        let standalone_server = ProcessOwnershipContext {
            is_server_running_in_process: true,
            has_controller_peer: false,
            has_reconnecting_controller_peer: false,
            has_in_process_host_peer: true,
            separate_server_has_host_peer: false,
            separate_server_ipc_connected: false,
        };
        assert!(standalone_server.should_send_on_os_event());
        assert!(!standalone_server.should_mirror_separate_server());
        assert_eq!(
            standalone_server.route_user_trigger(),
            LocalActionRoute::ExecuteInProcess
        );

        // Controller Mac GUI holding outbound KVM session (even with --server IPC connected):
        // GUI owns execution and OS outbound sending in-process.
        let controller_gui = ProcessOwnershipContext {
            is_server_running_in_process: false,
            has_controller_peer: true,
            has_reconnecting_controller_peer: false,
            has_in_process_host_peer: false,
            separate_server_has_host_peer: false,
            separate_server_ipc_connected: true,
        };
        assert!(controller_gui.should_send_on_os_event());
        assert!(!controller_gui.should_mirror_separate_server());
        assert_eq!(
            controller_gui.route_user_trigger(),
            LocalActionRoute::ExecuteInProcess
        );

        // Controller Mac GUI while auto-reconnecting to a sleeping wired peer:
        // GUI must keep OS unlock & manual wake authority so WoL fallback can fire.
        let reconnecting_controller_gui = ProcessOwnershipContext {
            is_server_running_in_process: false,
            has_controller_peer: false,
            has_reconnecting_controller_peer: true,
            has_in_process_host_peer: false,
            separate_server_has_host_peer: false,
            separate_server_ipc_connected: true,
        };
        assert!(reconnecting_controller_gui.should_send_on_os_event());
        assert!(!reconnecting_controller_gui.should_mirror_separate_server());
        assert_eq!(
            reconnecting_controller_gui.route_user_trigger(),
            LocalActionRoute::ExecuteInProcess
        );

        // IPC disconnected (or standalone single Mac with no --server): falls back to in-process.
        let ipc_disconnected = ProcessOwnershipContext {
            is_server_running_in_process: false,
            has_controller_peer: false,
            has_reconnecting_controller_peer: false,
            has_in_process_host_peer: false,
            separate_server_has_host_peer: false,
            separate_server_ipc_connected: false,
        };
        assert!(!ipc_disconnected.should_send_on_os_event());
        assert!(!ipc_disconnected.should_mirror_separate_server());
        assert_eq!(
            ipc_disconnected.route_user_trigger(),
            LocalActionRoute::ExecuteInProcess
        );

        // Verify IPC envelope serde roundtrip (including ReleaseIdleMeeting).
        let c = test_coordinator();
        let env = DeskSyncIpcEnvelope::ServerState(DeskSyncServerIpcState {
            has_host_peer: true,
            snapshot: c.snapshot(),
        });
        let raw = env.to_json().unwrap();
        assert_eq!(DeskSyncIpcEnvelope::from_json(&raw), Some(env));

        let release_raw = DeskSyncIpcEnvelope::ReleaseIdleMeeting.to_json().unwrap();
        assert_eq!(
            DeskSyncIpcEnvelope::from_json(&release_raw),
            Some(DeskSyncIpcEnvelope::ReleaseIdleMeeting)
        );
    }

    #[test]
    fn meeting_handoff_clear_and_adopt_preserves_single_writer_state() {
        let mut server = DeskSyncCoordinator::new(DeskSyncConfig::default(), "local".to_owned(), false);
        let t0 = Instant::now();
        let _ = server.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::MeetingOn,
                auto_end_secs: 1800,
                auto_end_override: false,
            },
            t0,
        );
        assert!(server.snapshot().meeting_active);
        assert_eq!(server.snapshot().meeting_remaining_secs, 1800);

        // Step 1: standalone `--server` clears idle meeting without sending peer payloads or DND.
        assert!(server.clear_local_meeting_for_handoff());
        assert!(!server.snapshot().meeting_active);
        assert_eq!(server.snapshot().meeting_remaining_secs, 0);
        assert!(!server.clear_local_meeting_for_handoff());

        // Step 2: controller GUI adopts the handed-off meeting after `--server` confirms release.
        let mut gui = test_coordinator();
        let fx = gui.adopt_handed_off_meeting(1800, t0);
        assert!(gui.snapshot().meeting_active);
        assert_eq!(gui.snapshot().meeting_remaining_secs, 1800);
        assert!(fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SetMeetingMute(true))));
        assert!(fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendPayload(p)
                if p.action.enum_value() == Ok(DeskSyncAction::DESK_SYNC_CAPABILITIES)
                    && p.current_meeting_active
        )));
        assert!(!fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SetFocusDnd { .. })));

        // Handed-off timer remains armed on GUI and auto-ends at t0 + 1800s.
        let end_fx = gui.on_tick(t0 + Duration::from_secs(1800));
        assert!(!gui.snapshot().meeting_active);
        assert!(end_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SetMeetingMute(false))));
        assert!(end_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SetFocusDnd { enabled: false, .. })));
    }

    #[test]
    fn hotkey_validation_hard_rejects_escape_and_ctrl_cmd_q() {
        let hard_esc = DeskSyncHotkeyConfig {
            keycode: VK_ESCAPE,
            control: true,
            option: true,
            command: true,
            shift: false,
        };
        assert!(hard_esc.is_forbidden());
        assert_eq!(hard_esc.validate(), Err("hotkey_reserved_for_hard_escape"));

        let bare_esc = DeskSyncHotkeyConfig {
            keycode: VK_ESCAPE,
            control: false,
            option: false,
            command: false,
            shift: false,
        };
        assert!(bare_esc.is_forbidden());

        let ctrl_cmd_q = DeskSyncHotkeyConfig {
            keycode: VK_ANSI_Q,
            control: true,
            option: false,
            command: true,
            shift: false,
        };
        assert!(ctrl_cmd_q.is_forbidden());
        assert_eq!(ctrl_cmd_q.validate(), Err("hotkey_reserved_for_system_lock"));

        let bare_l = DeskSyncHotkeyConfig {
            keycode: VK_ANSI_L,
            control: false,
            option: false,
            command: false,
            shift: false,
        };
        assert!(bare_l.is_forbidden());

        assert!(DeskSyncHotkeyConfig::default_lock_desk().validate().is_ok());
        assert!(DeskSyncHotkeyConfig::default_meeting_mode().validate().is_ok());

        // Sanitizer clears forbidden hotkeys and duplicate bindings.
        let mut cfg = DeskSyncConfig::default();
        cfg.hotkey_lock_desk = Some(ctrl_cmd_q);
        cfg.hotkey_meeting_mode = Some(hard_esc);
        let clean = cfg.sanitized();
        assert!(clean.hotkey_lock_desk.is_none());
        assert!(clean.hotkey_meeting_mode.is_none());
    }

    #[test]
    fn meeting_mode_and_focus_dnd_do_not_block_audio_mute_when_shortcuts_missing() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        // Remote MEETING_MODE(enabled=true) must emit SetMeetingMute(true) AND SetFocusDnd with ACK target.
        let mut meet = make_remote_payload(DeskSyncAction::DESK_SYNC_MEETING_MODE, 500, 0);
        meet.enabled = true;
        meet.auto_end_secs = 1800;
        let fx = c.handle_remote_payload(meet, Some(42), t0);
        assert!(fx.iter().any(|e| matches!(e, CoordinatorEffect::SetMeetingMute(true))));
        assert!(fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SetFocusDnd {
                enabled: true,
                ack_target: Some((500, Some(42))),
            }
        )));
        assert!(c.snapshot().meeting_active);
        assert_eq!(c.snapshot().meeting_remaining_secs, 1800);

        // StubFocusDndHook cleanly returns RESULT_DND_SHORTCUT_MISSING without affecting meeting state.
        let hook = StubFocusDndHook;
        assert_eq!(hook.check_shortcuts_ready(), (false, false));
        let err = hook.set_dnd(true).unwrap_err();
        assert_eq!(err, RESULT_DND_SHORTCUT_MISSING);
        c.set_dnd_active_after_hook(true, err);
        assert!(!c.snapshot().dnd_active);
        assert!(c.snapshot().meeting_active);

        // Remote FOCUS_DND(enabled=false) arms focus suppression and requests DND + ACK.
        let mut dnd = make_remote_payload(DeskSyncAction::DESK_SYNC_FOCUS_DND, 501, 0);
        dnd.enabled = false;
        let fx_dnd = c.handle_remote_payload(dnd, Some(42), t0 + Duration::from_secs(5));
        assert!(fx_dnd.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SetFocusDnd {
                enabled: false,
                ack_target: Some((501, Some(42))),
            }
        )));
    }

    #[test]
    fn meeting_initiator_auto_end_countdown_exits_both_peers_and_suppresses_echo() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        let _ = c.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::MeetingOn,
                auto_end_secs: 90,
                auto_end_override: false,
            },
            t0,
        );
        assert!(c.snapshot().meeting_active);
        assert_eq!(c.snapshot().meeting_remaining_secs, 90);
        assert_eq!(c.next_deadline(), Some(t0 + Duration::from_secs(30)));

        // Mid-countdown tick refreshes remaining_secs for UI without ending meeting.
        let mid_fx = c.on_tick(t0 + Duration::from_secs(30));
        assert!(c.snapshot().meeting_active);
        assert_eq!(c.snapshot().meeting_remaining_secs, 60);
        assert!(mid_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::PublishState)));
        assert!(!mid_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SetMeetingMute(false))));

        // At t0 + 90s: initiator exits locally AND broadcasts MEETING_MODE(enabled=false).
        let end_fx = c.on_tick(t0 + Duration::from_secs(90));
        assert!(!c.snapshot().meeting_active);
        assert_eq!(c.snapshot().meeting_remaining_secs, 0);
        assert!(c.next_deadline().is_none());
        assert!(end_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SetMeetingMute(false))));
        assert!(end_fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SetFocusDnd {
                enabled: false,
                ack_target: None,
            }
        )));
        assert!(end_fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendPayload(p)
                if p.action.enum_value() == Ok(DeskSyncAction::DESK_SYNC_MEETING_MODE)
                    && !p.enabled
                    && p.hops == 0
        )));

        // OS DND Disabled right after auto-end must be suppressed (no duplicate FOCUS_DND echo).
        let echo_fx =
            c.handle_os_event(DeskSyncOsEvent::DndDisabled, t0 + Duration::from_secs(91), true);
        assert!(!echo_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));
    }

    #[test]
    fn meeting_receiver_offline_safety_net_exits_locally_at_auto_end_plus_15s() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        let mut meet = make_remote_payload(DeskSyncAction::DESK_SYNC_MEETING_MODE, 600, 0);
        meet.enabled = true;
        meet.auto_end_secs = 60;
        let _ = c.handle_remote_payload(meet, Some(7), t0);
        assert!(c.snapshot().meeting_active);
        assert_eq!(c.snapshot().meeting_remaining_secs, 60);

        // Simulate mid-meeting network disconnect: receiver safety net MUST stay armed!
        let _ = c.on_peer_disconnected(t0 + Duration::from_secs(10), false);
        assert!(c.snapshot().meeting_active);
        assert!(c.next_deadline().is_some());

        // At t0 + 60s (nominal end): remaining hits 0, still waiting 15s grace for initiator packet.
        let _ = c.on_tick(t0 + Duration::from_secs(60));
        assert!(c.snapshot().meeting_active);
        assert_eq!(c.snapshot().meeting_remaining_secs, 0);

        // At t0 + 74s: still inside +15s grace window.
        let _ = c.on_tick(t0 + Duration::from_secs(74));
        assert!(c.snapshot().meeting_active);

        // At t0 + 75s (auto_end_secs + 15s): offline safety net exits locally WITHOUT sending peer payload.
        let safety_fx = c.on_tick(t0 + Duration::from_secs(60 + MEETING_RECEIVER_GRACE_SECS));
        assert!(!c.snapshot().meeting_active);
        assert_eq!(c.snapshot().meeting_remaining_secs, 0);
        assert!(c.next_deadline().is_none());
        assert!(safety_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SetMeetingMute(false))));
        assert!(safety_fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SetFocusDnd {
                enabled: false,
                ack_target: None,
            }
        )));
        assert!(!safety_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));
        assert_eq!(
            c.snapshot()
                .last_event_summary
                .as_ref()
                .map(|s| s.code.as_str()),
            Some("meeting_auto_ended_safety_net")
        );
    }

    #[test]
    fn meeting_receiver_normal_remote_off_cancels_safety_net_timer() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        let mut on = make_remote_payload(DeskSyncAction::DESK_SYNC_MEETING_MODE, 610, 0);
        on.enabled = true;
        on.auto_end_secs = 60;
        let _ = c.handle_remote_payload(on, Some(7), t0);
        assert!(c.next_deadline().is_some());

        // Initiator cleanly turns meeting off at t0 + 60s.
        let mut off = make_remote_payload(DeskSyncAction::DESK_SYNC_MEETING_MODE, 611, 0);
        off.enabled = false;
        let _ = c.handle_remote_payload(off, Some(7), t0 + Duration::from_secs(60));
        assert!(!c.snapshot().meeting_active);
        assert!(c.next_deadline().is_none());

        // At t0 + 75s: no stray safety net effects fire.
        assert!(c
            .on_tick(t0 + Duration::from_secs(60 + MEETING_RECEIVER_GRACE_SECS))
            .is_empty());
    }

    #[test]
    fn async_focus_in_flight_and_completion_reanchor_prevent_late_echo_and_inversion() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        // Scenario A: slow cold-start `shortcuts run` takes 3.5s (> 3s initial SUPPRESS_FOCUS_WINDOW).
        let _ = c.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::MeetingOn,
                auto_end_secs: 0,
                auto_end_override: false,
            },
            t0,
        );
        c.on_focus_dispatched(1, t0);
        assert!(c.is_focus_in_flight());

        // OS notification arriving at t0 + 3.4s while gen 1 is STILL in flight is ignored.
        let mid_os =
            c.handle_os_event(DeskSyncOsEvent::DndEnabled, t0 + Duration::from_millis(3400), true);
        assert!(mid_os.is_empty());

        // Gen 1 completes at t0 + 3.5s -> re-anchors suppression window to t0 + 6.5s.
        c.on_focus_completed(1, true, RESULT_OK, true, t0 + Duration::from_millis(3500));
        assert!(!c.is_focus_in_flight());
        assert!(c.snapshot().dnd_active);

        // Async OS DND notification delivered 300ms after completion (t0 + 3.8s) MUST NOT echo.
        let post_os =
            c.handle_os_event(DeskSyncOsEvent::DndEnabled, t0 + Duration::from_millis(3800), true);
        assert!(!post_os
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));

        // Scenario B: rapid double-toggle (Off gen 2 dispatched while gen 1 was superseded -> gen 3).
        let t1 = t0 + Duration::from_secs(10);
        c.on_focus_dispatched(2, t1);
        c.on_focus_dispatched(3, t1 + Duration::from_millis(400));
        assert!(c.is_focus_in_flight());

        // Superseded gen 2 finishes at t1 + 3.6s while gen 3 is still in flight:
        // must NOT clear in-flight, must NOT overwrite dnd_active, and OS callback must NOT echo.
        c.on_focus_completed(2, true, RESULT_OK, true, t1 + Duration::from_millis(3600));
        assert!(c.is_focus_in_flight());
        let stale_os = c.handle_os_event(
            DeskSyncOsEvent::DndEnabled,
            t1 + Duration::from_millis(3700),
            true,
        );
        assert!(stale_os.is_empty());

        // Final gen 3 (Off) finishes -> clears in-flight, sets dnd_active = false, re-anchors window.
        c.on_focus_completed(3, false, RESULT_OK, true, t1 + Duration::from_millis(4100));
        assert!(!c.is_focus_in_flight());
        assert!(!c.snapshot().dnd_active);
        let final_os = c.handle_os_event(
            DeskSyncOsEvent::DndDisabled,
            t1 + Duration::from_millis(4300),
            true,
        );
        assert!(!final_os
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_))));

        // After the re-anchored 3s window expires, a real manual toggle in Control Center syncs normally.
        let manual_os = c.handle_os_event(
            DeskSyncOsEvent::DndEnabled,
            t1 + Duration::from_millis(7200),
            true,
        );
        assert!(manual_os.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendPayload(p)
                if p.action.enum_value() == Ok(DeskSyncAction::DESK_SYNC_FOCUS_DND) && p.enabled
        )));
    }

    #[test]
    fn authority_return_tears_down_gui_meeting_mute_timer_and_focus_dnd_atomically() {
        let mut gui = test_coordinator();
        let t0 = Instant::now();

        let _ = gui.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::MeetingOn,
                auto_end_secs: 1800,
                auto_end_override: false,
            },
            t0,
        );
        assert!(gui.snapshot().meeting_active);
        assert!(gui.next_deadline().is_some());

        // Controller disconnects while standalone `--server` IPC is connected:
        // authority returns to `--server` (which never started meeting mode), so GUI must
        // atomically clear timer, unmute, AND turn off macOS Focus DND.
        let cleanup_fx = gui.exit_local_meeting_on_authority_return(t0 + Duration::from_secs(10));
        assert!(!gui.snapshot().meeting_active);
        assert_eq!(gui.snapshot().meeting_remaining_secs, 0);
        assert!(gui.next_deadline().is_none());
        assert!(cleanup_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SetMeetingMute(false))));
        assert!(cleanup_fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SetFocusDnd {
                enabled: false,
                ack_target: None,
            }
        )));

        // Calling again when inactive is a clean no-op.
        assert!(gui
            .exit_local_meeting_on_authority_return(t0 + Duration::from_secs(11))
            .is_empty());
    }

    #[test]
    fn meeting_on_explicit_manual_override_bypasses_meeting_default_mins() {
        let mut cfg = DeskSyncConfig::default();
        cfg.meeting_default_mins = 30;
        let mut c = DeskSyncCoordinator::new(cfg, "local".to_owned(), false);
        let t0 = Instant::now();
        let _ = c.on_peer_connected("peer-mac".to_owned(), "Peer Mac".to_owned(), t0);

        // 1. Default toggle (auto_end_override = false) honors meeting_default_mins (30m = 1800s).
        let _ = c.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::MeetingToggle,
                auto_end_secs: 0,
                auto_end_override: false,
            },
            t0,
        );
        assert!(c.snapshot().meeting_active);
        assert_eq!(c.snapshot().meeting_remaining_secs, 1800);
        assert!(c.next_deadline().is_some());

        // 2. Explicit menu "Until Turned Off" (auto_end_secs = 0, auto_end_override = true)
        // stays untimed and broadcasts auto_end_secs = 0 even when meeting_default_mins = 30.
        let fx = c.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::MeetingOn,
                auto_end_secs: 0,
                auto_end_override: true,
            },
            t0 + Duration::from_secs(1),
        );
        assert!(c.snapshot().meeting_active);
        assert_eq!(c.snapshot().meeting_remaining_secs, 0);
        assert!(c.next_deadline().is_none());
        assert!(fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendPayload(p)
                if p.action.enum_value() == Ok(DeskSyncAction::DESK_SYNC_MEETING_MODE)
                    && p.enabled
                    && p.auto_end_secs == 0
        )));

        // Legacy JSON without `auto_end_override` deserializes with `auto_end_override == false`.
        let parsed: DeskSyncTriggerRequest =
            serde_json::from_str(r#"{"action":"meeting_toggle","auto_end_secs":0}"#).unwrap();
        assert!(!parsed.auto_end_override);
    }

    #[test]
    fn remote_lunch_break_enforces_local_keep_awake_opt_out_and_ceiling() {
        let t0 = Instant::now();

        // 1) Local user opted out (keep_awake_lunch_mins = 0) -> effective grace MUST be 0,
        // while sleep_display remains true for lunch break.
        let mut opt_out_cfg = DeskSyncConfig::default();
        opt_out_cfg.keep_awake_lunch_mins = 0;
        let mut c1 = DeskSyncCoordinator::new(opt_out_cfg, "local".to_owned(), false);
        let _ = c1.on_peer_connected("peer-1".to_owned(), "Studio".to_owned(), t0);

        let mut lunch = make_remote_payload(DeskSyncAction::DESK_SYNC_LUNCH_BREAK, 900, 0);
        lunch.sleep_display = true;
        lunch.keep_awake_grace_secs = 7200;
        let fx1 = c1.handle_remote_payload(lunch, Some(3), t0);
        assert!(fx1.iter().any(|e| matches!(
            e,
            CoordinatorEffect::ExecuteLocalLock {
                sleep_display: true,
                keep_awake_grace_secs: 0,
                ..
            }
        )));

        // 2) Local ceiling is 45 mins (2700s), remote asks 7200s -> capped to 2700s.
        let mut cap_cfg = DeskSyncConfig::default();
        cap_cfg.keep_awake_lunch_mins = 45;
        let mut c2 = DeskSyncCoordinator::new(cap_cfg, "local".to_owned(), false);
        let _ = c2.on_peer_connected("peer-1".to_owned(), "Studio".to_owned(), t0);

        let mut lunch2 = make_remote_payload(DeskSyncAction::DESK_SYNC_LUNCH_BREAK, 901, 0);
        lunch2.sleep_display = true;
        lunch2.keep_awake_grace_secs = 7200;
        let fx2 = c2.handle_remote_payload(lunch2, Some(3), t0);
        assert!(fx2.iter().any(|e| matches!(
            e,
            CoordinatorEffect::ExecuteLocalLock {
                sleep_display: true,
                keep_awake_grace_secs: 2700,
                ..
            }
        )));
    }

    #[test]
    fn native_screen_lock_arms_keep_awake_and_unlock_always_cancels() {
        let mut c = test_coordinator();
        let t0 = Instant::now();

        let lock_fx = c.handle_os_event(DeskSyncOsEvent::ScreenLocked, t0, true);
        assert!(lock_fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::ArmKeepAwake { grace_secs: 1800 }
        )));

        let unlock_fx = c.handle_os_event(DeskSyncOsEvent::ScreenUnlocked, t0 + Duration::from_secs(5), true);
        assert!(unlock_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::CancelKeepAwake)));
        assert!(unlock_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::ReleaseLockSyncMute)));

        // Disabling Desk Sync also cancels keep-awake cleanly.
        let mut disabled = c.config().clone();
        disabled.enabled = false;
        let disable_fx = c.update_config(disabled);
        assert!(disable_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::CancelKeepAwake)));
    }

    #[test]
    fn wol_fallback_triggers_only_when_reconnecting_and_enabled_and_auto_wakes_within_45s() {
        let t0 = Instant::now();
        let mut cfg = DeskSyncConfig::default();
        cfg.wol_enabled = true;
        let mut c = DeskSyncCoordinator::new(cfg, "local-id".to_owned(), false);
        let _ = c.on_peer_connected("peer-wired".to_owned(), "Mac mini".to_owned(), t0);

        // Transient disconnect -> reconnecting = true preserves last_peer_id.
        let _ = c.on_peer_disconnected(t0 + Duration::from_secs(5), true);

        // Local unlock while reconnecting triggers SendWolFallback without prematurely flashing
        // `"wol_sent"` until the runtime confirms a real LAN burst was dispatched.
        let unlock_fx =
            c.handle_os_event(DeskSyncOsEvent::ScreenUnlocked, t0 + Duration::from_secs(10), true);
        assert!(unlock_fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendWolFallback { peer_id } if peer_id == "peer-wired"
        )));
        assert_ne!(
            c.snapshot()
                .last_event_summary
                .as_ref()
                .map(|s| s.code.as_str()),
            Some("wol_sent")
        );

        // Once runtime dispatches the burst, `on_wol_dispatched` records `"wol_sent"` with the
        // remembered peer name (`"Mac mini"`).
        c.on_wol_dispatched(t0 + Duration::from_secs(10));
        let wol_summary = c.snapshot().last_event_summary.expect("wol_sent summary");
        assert_eq!(wol_summary.code, "wol_sent");
        assert_eq!(wol_summary.peer_name.as_deref(), Some("Mac mini"));

        // Reconnect within 45s window (at +40s after unlock):
        // Step 1: `on_peer_connected` sends CAPABILITIES only and MUST NOT prematurely emit
        // `wake_ready_sent` while `peer_supports_desk_sync == false`.
        let reconn_fx = c.on_peer_connected(
            "peer-wired".to_owned(),
            "Mac mini".to_owned(),
            t0 + Duration::from_secs(50),
        );
        let actions: Vec<_> = reconn_fx
            .iter()
            .filter_map(|e| match e {
                CoordinatorEffect::SendPayload(p) => p.action.enum_value().ok(),
                _ => None,
            })
            .collect();
        assert_eq!(actions, vec![DeskSyncAction::DESK_SYNC_CAPABILITIES]);
        assert!(!c.snapshot().peer_supports_desk_sync);
        assert_eq!(
            c.snapshot()
                .last_event_summary
                .as_ref()
                .map(|s| s.code.as_str()),
            Some("wol_sent")
        );

        // Step 2: Once peer completes `DESK_SYNC_CAPABILITIES`, `peer_supports_desk_sync` is
        // `true`, `DESK_SYNC_WAKE_READY` is sent, and `wake_ready_sent` is published cleanly.
        let mut peer_caps = DeskSyncPayload::new();
        peer_caps.event_id = 7001;
        peer_caps.origin_peer_id = "peer-wired".to_owned();
        peer_caps.action = DeskSyncAction::DESK_SYNC_CAPABILITIES.into();
        peer_caps.capability_flags = CAP_LOCK_SCREEN | CAP_WAKE_DISPLAY | CAP_AUDIO_MUTE;
        let caps_fx = c.handle_remote_payload(peer_caps.clone(), None, t0 + Duration::from_secs(50));
        let caps_actions: Vec<_> = caps_fx
            .iter()
            .filter_map(|e| match e {
                CoordinatorEffect::SendPayload(p) => p.action.enum_value().ok(),
                _ => None,
            })
            .collect();
        assert_eq!(caps_actions, vec![DeskSyncAction::DESK_SYNC_WAKE_READY]);
        let post_caps_snap = c.snapshot();
        assert!(post_caps_snap.peer_connected);
        assert!(post_caps_snap.peer_supports_desk_sync);
        let wake_summary = post_caps_snap
            .last_event_summary
            .expect("wake_ready_sent summary");
        assert_eq!(wake_summary.code, "wake_ready_sent");
        assert_eq!(wake_summary.peer_name.as_deref(), Some("Mac mini"));

        // Reconnecting to a DIFFERENT peer_id during the 45s WoL window must clear the pending
        // wake so we never accidentally wake an unrelated Mac.
        let _ = c.on_peer_disconnected(t0 + Duration::from_secs(52), true);
        let _ = c.handle_os_event(DeskSyncOsEvent::ScreenUnlocked, t0 + Duration::from_secs(53), true);
        let _ = c.on_peer_connected(
            "peer-other".to_owned(),
            "Other Mac".to_owned(),
            t0 + Duration::from_secs(55),
        );
        let mut other_caps = peer_caps.clone();
        other_caps.event_id = 7002;
        other_caps.origin_peer_id = "peer-other".to_owned();
        let other_caps_fx = c.handle_remote_payload(other_caps, None, t0 + Duration::from_secs(55));
        assert!(
            !other_caps_fx.iter().any(|e| matches!(
                e,
                CoordinatorEffect::SendPayload(p)
                    if p.action.enum_value() == Ok(DeskSyncAction::DESK_SYNC_WAKE_READY)
            )),
            "switching to another peer_id must clear pending WoL wake"
        );

        // Trigger WoL again, then reconnect AFTER 45s window -> only CAPABILITIES, NO WAKE_READY.
        let _ = c.on_peer_connected("peer-wired".to_owned(), "Mac mini".to_owned(), t0 + Duration::from_secs(58));
        let _ = c.on_peer_disconnected(t0 + Duration::from_secs(60), true);
        let trig_fx = c.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::WakeReady,
                auto_end_secs: 0,
                auto_end_override: false,
            },
            t0 + Duration::from_secs(65),
        );
        assert!(trig_fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendWolFallback { peer_id } if peer_id == "peer-wired"
        )));
        let late_reconn_fx = c.on_peer_connected(
            "peer-wired".to_owned(),
            "Mac mini".to_owned(),
            t0 + Duration::from_secs(65 + 46),
        );
        let late_actions: Vec<_> = late_reconn_fx
            .iter()
            .filter_map(|e| match e {
                CoordinatorEffect::SendPayload(p) => p.action.enum_value().ok(),
                _ => None,
            })
            .collect();
        assert_eq!(late_actions, vec![DeskSyncAction::DESK_SYNC_CAPABILITIES]);
        let mut late_caps = peer_caps;
        late_caps.event_id = 7003;
        let late_caps_fx = c.handle_remote_payload(late_caps, None, t0 + Duration::from_secs(65 + 46));
        assert!(
            !late_caps_fx.iter().any(|e| matches!(
                e,
                CoordinatorEffect::SendPayload(p)
                    if p.action.enum_value() == Ok(DeskSyncAction::DESK_SYNC_WAKE_READY)
            )),
            "expired >45s WoL window must not emit WAKE_READY after CAPABILITIES"
        );

        // Explicit disconnect (reconnecting = false) clears last_peer_id -> unlock does NOT send WoL.
        let _ = c.on_peer_disconnected(t0 + Duration::from_secs(120), false);
        let no_wol_fx = c.handle_os_event(
            DeskSyncOsEvent::ScreenUnlocked,
            t0 + Duration::from_secs(125),
            true,
        );
        assert!(!no_wol_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendWolFallback { .. })));

        // Reconnecting with wol_enabled = false MUST NOT emit SendWolFallback.
        let mut no_wol_cfg = DeskSyncConfig::default();
        no_wol_cfg.wol_enabled = false;
        let mut c_off = DeskSyncCoordinator::new(no_wol_cfg, "local-id".to_owned(), false);
        let _ = c_off.on_peer_connected("peer-wired".to_owned(), "Mac mini".to_owned(), t0);
        let _ = c_off.on_peer_disconnected(t0 + Duration::from_secs(1), true);
        let off_fx = c_off.handle_os_event(
            DeskSyncOsEvent::ScreenUnlocked,
            t0 + Duration::from_secs(2),
            true,
        );
        assert!(!off_fx
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendWolFallback { .. })));
    }

    #[test]
    fn capabilities_attaches_wol_mac_only_when_enabled_and_stores_remote_mac() {
        let t0 = Instant::now();
        let local_mac = WolMac::from_bytes(&[0x02, 0x10, 0x20, 0x30, 0x40, 0x50]).unwrap();
        let remote_mac = WolMac::from_bytes(&[0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE]).unwrap();

        let mut c = DeskSyncCoordinator::new(DeskSyncConfig::default(), "local-id".to_owned(), false);
        c.set_local_wol_mac_silent(Some(local_mac));

        // wol_enabled = false by default -> NO bit 4 and empty wol_mac_bytes.
        let cap_off = c.build_capabilities_payload();
        assert_eq!(cap_off.capability_flags & CAP_ETHERNET_WOL_AVAILABLE, 0);
        assert!(cap_off.wol_mac_bytes.is_empty());

        // Enable wol_enabled while connected -> emits CAPABILITIES with bit 4 & 6B MAC.
        let _ = c.on_peer_connected("peer-2".to_owned(), "Mac Studio".to_owned(), t0);
        let mut cfg_on = c.config().clone();
        cfg_on.wol_enabled = true;
        let up_fx = c.update_config(cfg_on);
        let cap_on = up_fx
            .iter()
            .find_map(|e| match e {
                CoordinatorEffect::SendPayload(p) => Some(p),
                _ => None,
            })
            .expect("expected updated CAPABILITIES on wol_enabled toggle");
        assert_ne!(cap_on.capability_flags & CAP_ETHERNET_WOL_AVAILABLE, 0);
        assert_eq!(cap_on.wol_mac_bytes.as_ref(), local_mac.as_bytes());

        // Remote CAPABILITIES with bit 4 + valid 6B MAC -> emits StorePeerWolMac(Some).
        let mut peer_cap = DeskSyncPayload::new();
        peer_cap.event_id = 777;
        peer_cap.origin_peer_id = "peer-2".to_owned();
        peer_cap.action = DeskSyncAction::DESK_SYNC_CAPABILITIES.into();
        peer_cap.capability_flags = CAP_LOCK_SCREEN | CAP_ETHERNET_WOL_AVAILABLE;
        peer_cap.wol_mac_bytes = remote_mac.as_bytes().to_vec().into();
        let store_fx = c.handle_remote_payload(peer_cap, None, t0);
        assert!(store_fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::StorePeerWolMac {
                peer_id,
                mac: Some(m),
            } if peer_id == "peer-2" && *m == remote_mac
        )));

        // Remote CAPABILITIES without bit 4 -> emits StorePeerWolMac(None) to evict stale entry.
        let mut peer_cap_off = DeskSyncPayload::new();
        peer_cap_off.event_id = 778;
        peer_cap_off.origin_peer_id = "peer-2".to_owned();
        peer_cap_off.action = DeskSyncAction::DESK_SYNC_CAPABILITIES.into();
        peer_cap_off.capability_flags = CAP_LOCK_SCREEN;
        let evict_fx = c.handle_remote_payload(peer_cap_off, None, t0);
        assert!(evict_fx.iter().any(|e| matches!(
            e,
            CoordinatorEffect::StorePeerWolMac {
                peer_id,
                mac: None,
            } if peer_id == "peer-2"
        )));
    }

    #[test]
    fn passive_screen_locked_suppresses_outbound_sync_for_idle_auto_lock_and_allows_manual() {
        let t0 = Instant::now();

        // 1) Display already asleep when OS locked -> suppress outbound lock & keep-awake.
        let mut c1 = test_coordinator();
        let fx_asleep = c1.handle_os_event_with_lock_context(
            DeskSyncOsEvent::ScreenLocked,
            t0,
            true,
            ScreenLockContext {
                hid_idle_secs: Some(5.0),
                display_asleep: true,
                kvm_remote_focus_active: false,
            },
        );
        assert!(c1.snapshot().local_screen_locked);
        assert!(!fx_asleep
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_) | CoordinatorEffect::ArmKeepAwake { .. })));

        // 2) Prolonged HID idle (>= 45s) -> suppress outbound lock & keep-awake.
        let mut c2 = test_coordinator();
        let fx_idle = c2.handle_os_event_with_lock_context(
            DeskSyncOsEvent::ScreenLocked,
            t0,
            true,
            ScreenLockContext {
                hid_idle_secs: Some(IDLE_AUTO_LOCK_THRESHOLD_SECS),
                display_asleep: false,
                kvm_remote_focus_active: false,
            },
        );
        assert!(c2.snapshot().local_screen_locked);
        assert!(!fx_idle
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_) | CoordinatorEffect::ArmKeepAwake { .. })));

        // 3) KVM host actively controlled (`ActiveRemote`) when hardware-only screenLock fires -> suppress.
        let mut c3 = test_coordinator();
        let fx_kvm = c3.handle_os_event_with_lock_context(
            DeskSyncOsEvent::ScreenLocked,
            t0,
            true,
            ScreenLockContext {
                hid_idle_secs: Some(0.1),
                display_asleep: false,
                kvm_remote_focus_active: true,
            },
        );
        assert!(c3.snapshot().local_screen_locked);
        assert!(!fx_kvm
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::SendPayload(_) | CoordinatorEffect::ArmKeepAwake { .. })));

        // 4) Manual local lock on awake Mac (low HID idle, not under remote KVM) -> syncs & arms keep-awake.
        let mut c4 = test_coordinator();
        let fx_manual = c4.handle_os_event_with_lock_context(
            DeskSyncOsEvent::ScreenLocked,
            t0,
            true,
            ScreenLockContext {
                hid_idle_secs: Some(0.25),
                display_asleep: false,
                kvm_remote_focus_active: false,
            },
        );
        assert!(fx_manual.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendPayload(p)
                if p.action.enum_value() == Ok(DeskSyncAction::DESK_SYNC_LOCK_DESK)
        )));
        assert!(fx_manual
            .iter()
            .any(|e| matches!(e, CoordinatorEffect::ArmKeepAwake { .. })));

        // 5) Explicit trigger_local (hotkey / menu bar) always syncs regardless of idle state.
        let mut c5 = test_coordinator();
        let fx_explicit = c5.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::LockDesk,
                auto_end_secs: 0,
                auto_end_override: false,
            },
            t0,
        );
        assert!(fx_explicit.iter().any(|e| matches!(
            e,
            CoordinatorEffect::SendPayload(p)
                if p.action.enum_value() == Ok(DeskSyncAction::DESK_SYNC_LOCK_DESK)
        )));
    }
}

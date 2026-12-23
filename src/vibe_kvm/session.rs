use super::{
    drag::{
        default_drop_cache_root, is_drag_drop_enabled_in_config, make_drag_cancel_msg,
        make_drag_ready_msg, make_drag_start_msg, notify_drag_tx_cancelled,
        register_drag_tx_window, scan_source_paths, stream_outgoing_plan_with_window,
        sweep_expired_drop_dirs, IncomingDragSession, KvmDragProgressJson, OutgoingDragPlan,
        DROP_RETENTION_DURATION, MAX_INFLIGHT_DRAG_CHUNKS,
    },
    engine::{
        is_fatal_kvm_session_error, load_layout_for_peer, opposite_edge, save_layout_for_peer,
        FocusTarget, KvmAction, KvmDisplayJson, KvmLayoutConfig, KvmReconnectBackoff,
        KvmStateMachine, KvmStatus, VK_ESCAPE,
    },
    geometry::DisplayRect,
    host::query_logical_displays,
};
use crate::{
    client::{Data, Interface, QualityStatus},
    ui_session_interface::{io_loop, InvokeUiSession, Session},
};
use base::{
    config::keys,
    message_proto::{
        kvm_control, message, CursorData, CursorPosition, DisplayInfo, FileEntry, KvmControl,
        Message, PeerInfo, SwitchDisplay, TerminalResponse, WindowsSession,
    },
};
use hbb_common::{config::LocalConfig, log, rendezvous_proto::ConnType};
use serde::Deserialize;
use std::{
    sync::{
        atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicUsize, Ordering},
        mpsc::{self, RecvTimeoutError, SyncSender, TrySendError},
        Arc, Mutex, OnceLock, RwLock,
    },
    time::{Duration, Instant, SystemTime},
};

const MANAGER_CHANNEL_CAP: usize = 2048;
const MAX_PENDING_CTRL_DRAG_CHUNKS: usize = 1024;
const ACTIVE_REMOTE_TICK_POLL: Duration = Duration::from_millis(50);
const IDLE_TICK_POLL: Duration = Duration::from_millis(250);

static SESSION_GEN_COUNTER: AtomicU64 = AtomicU64::new(1);
static ACTIVE_SESSION_GEN: AtomicU64 = AtomicU64::new(0);
static CTRL_DRAG_ENABLED: AtomicBool = AtomicBool::new(true);
static PENDING_CTRL_DRAG_CHUNKS: AtomicUsize = AtomicUsize::new(0);
static MANAGER_TX: OnceLock<SyncSender<ManagerMsg>> = OnceLock::new();
static CTRL_DRAG_IO_TX: OnceLock<mpsc::Sender<CtrlDragIoCmd>> = OnceLock::new();

// Lock-free fallback flags so critical native notifications are never lost even if the
// bounded channel is momentarily saturated with mouse-move deltas.
static PENDING_HARD_ESCAPE: AtomicBool = AtomicBool::new(false);
static PENDING_TAP_FALLBACK: AtomicBool = AtomicBool::new(false);
static PENDING_TOGGLE_HOTKEY: AtomicBool = AtomicBool::new(false);
static PENDING_DISPLAY_RECONFIG: AtomicBool = AtomicBool::new(false);
#[cfg(target_os = "macos")]
static PENDING_DESK_SYNC_HOTKEY_MASK: AtomicU32 = AtomicU32::new(0);
#[cfg(target_os = "macos")]
static PENDING_FORCE_LOCAL: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone)]
struct CtrlIncomingTrack {
    drag_id: String,
    eager_transfer: bool,
    completed: bool,
    delivered: bool,
    native_started: bool,
    launch_pos: Option<(f64, f64)>,
}

enum CtrlDragIoCmd {
    ReturnReady {
        gen: u64,
        pos: (f64, f64),
    },
    Start {
        gen: u64,
        start: base::message_proto::KvmDragStart,
    },
    Chunk {
        gen: u64,
        chunk: base::message_proto::KvmDragChunk,
    },
    Cancel {
        gen: u64,
        drag_id: Option<String>,
        reason: String,
        send_peer_cancel: bool,
        emit_progress: bool,
    },
    #[cfg(any(target_os = "macos", test))]
    PromiseRequested {
        drag_id: String,
    },
    #[cfg(any(target_os = "macos", test))]
    DragEnded {
        drag_id: String,
        delivered: bool,
    },
}

lazy_static::lazy_static! {
    static ref ACTIVE_SESSION: RwLock<Option<(u64, Arc<Session<KvmUiHandler>>)>> = RwLock::new(None);
    static ref LATEST_STATE_JSON: RwLock<String> = RwLock::new(
        KvmStateMachine::new(Vec::new()).snapshot().to_json_string()
    );
    static ref CTRL_INCOMING_TRACK: Mutex<Option<CtrlIncomingTrack>> = Mutex::new(None);
}

#[cfg(target_os = "macos")]
extern "C" fn kvm_shutdown_hook() {
    crate::platform::macos::kvm_emergency_restore_silent();
}

#[cfg(target_os = "macos")]
fn ensure_shutdown_hook_registered() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        shutdown_hooks::add_shutdown_hook(kvm_shutdown_hook);
    });
}

#[cfg(target_os = "macos")]
extern "C" fn on_native_kvm_event(
    event_ptr: *const crate::platform::macos::MacKvmEvent,
    _user_ctx: *mut std::ffi::c_void,
) {
    if event_ptr.is_null() {
        return;
    }
    let ev = unsafe { *event_ptr };
    if let Some(tx) = MANAGER_TX.get() {
        if let Err(TrySendError::Full(_)) = tx.try_send(ManagerMsg::Native(ev)) {
            match ev.kind {
                crate::platform::macos::MAC_KVM_EVENT_HARD_ESCAPE => {
                    PENDING_HARD_ESCAPE.store(true, Ordering::Release);
                }
                crate::platform::macos::MAC_KVM_EVENT_TAP_DISABLED_FALLBACK => {
                    PENDING_TAP_FALLBACK.store(true, Ordering::Release);
                }
                crate::platform::macos::MAC_KVM_EVENT_TOGGLE_HOTKEY => {
                    PENDING_TOGGLE_HOTKEY.store(true, Ordering::Release);
                }
                crate::platform::macos::MAC_KVM_EVENT_DISPLAYS_RECONFIGURED => {
                    PENDING_DISPLAY_RECONFIG.store(true, Ordering::Release);
                }
                crate::platform::macos::MAC_KVM_EVENT_DESK_SYNC_HOTKEY => {
                    let slot = ev.button_number as u32;
                    if slot < 32 {
                        PENDING_DESK_SYNC_HOTKEY_MASK.fetch_or(1u32 << slot, Ordering::Release);
                    }
                }
                _ => {}
            }
        }
    }
}

#[cfg(target_os = "macos")]
extern "C" fn on_native_display_reconfig(_user_ctx: *mut std::ffi::c_void) {
    if let Some(tx) = MANAGER_TX.get() {
        let ev = crate::platform::macos::MacKvmEvent {
            kind: crate::platform::macos::MAC_KVM_EVENT_DISPLAYS_RECONFIGURED,
            ..Default::default()
        };
        if tx.try_send(ManagerMsg::Native(ev)).is_err() {
            PENDING_DISPLAY_RECONFIG.store(true, Ordering::Release);
        }
    } else {
        PENDING_DISPLAY_RECONFIG.store(true, Ordering::Release);
    }
}

#[cfg(target_os = "macos")]
extern "C" fn on_controller_promise_requested(
    drag_id_ptr: *const std::os::raw::c_char,
    _user_ctx: *mut std::ffi::c_void,
) {
    if drag_id_ptr.is_null() {
        return;
    }
    let drag_id = unsafe { std::ffi::CStr::from_ptr(drag_id_ptr) }
        .to_string_lossy()
        .into_owned();
    let _ = ensure_ctrl_drag_io_worker().send(CtrlDragIoCmd::PromiseRequested { drag_id });
}

#[cfg(target_os = "macos")]
extern "C" fn on_controller_drag_ended(
    drag_id_ptr: *const std::os::raw::c_char,
    delivered: bool,
    _user_ctx: *mut std::ffi::c_void,
) {
    if drag_id_ptr.is_null() {
        return;
    }
    let drag_id = unsafe { std::ffi::CStr::from_ptr(drag_id_ptr) }
        .to_string_lossy()
        .into_owned();
    let _ = ensure_ctrl_drag_io_worker().send(CtrlDragIoCmd::DragEnded { drag_id, delivered });
}

#[derive(Debug, Clone)]
enum SessionEvent {
    PeerConnected {
        gen: u64,
        peer_name: String,
        remote_displays: Vec<DisplayRect>,
    },
    RemoteDisplaysUpdated {
        gen: u64,
        remote_displays: Vec<DisplayRect>,
    },
    KvmControl {
        gen: u64,
        ctrl: KvmControl,
    },
    HeartbeatReply {
        gen: u64,
        probe_id: i64,
    },
    RouteUpdated {
        gen: u64,
        route: String,
    },
    RttUpdated {
        gen: u64,
        rtt_ms: u32,
    },
    PasswordRequired {
        gen: u64,
    },
    SessionError {
        gen: u64,
        message: String,
    },
    PeerUnsupported {
        gen: u64,
        peer_version: String,
    },
    Disconnected {
        gen: u64,
    },
}

#[derive(Debug)]
enum ManagerMsg {
    #[cfg(target_os = "macos")]
    Native(crate::platform::macos::MacKvmEvent),
    Session(SessionEvent),
    Start(StartRequest),
    Stop(Option<mpsc::SyncSender<()>>),
    Pause,
    Resume,
    SwitchFocus(FocusTarget),
    UpdateLayout {
        peer_id: Option<String>,
        layout: KvmLayoutConfig,
    },
    LoginPassword {
        password: String,
        remember: bool,
    },
    CancelDrag(String),
    SetDragDropEnabled(bool),
    DragProgress {
        gen: u64,
        progress: KvmDragProgressJson,
    },
    OutgoingDragDone {
        gen: u64,
        drag_id: String,
        ok: bool,
        error_code: Option<String>,
    },
    RefreshPasteboardBaseline,
    NetworkOrWakeChanged,
    #[cfg(target_os = "macos")]
    ForceLocalFocusForLock(SyncSender<()>),
}

/// Non-blocking wake / network-path change notification hook invoked by `vibe_p2p::upgrade`.
/// Safe to call before the KVM engine has started (no-op when `MANAGER_TX` is uninitialized).
pub fn notify_network_or_wake_changed() {
    if let Some(tx) = MANAGER_TX.get() {
        let _ = tx.try_send(ManagerMsg::NetworkOrWakeChanged);
    }
}

#[derive(Debug, Clone, Deserialize)]
struct StartRequest {
    peer_id: String,
    #[serde(default)]
    peer_name: String,
    #[serde(default)]
    password: String,
    #[serde(default)]
    force_relay: bool,
    #[serde(default)]
    layout: Option<KvmLayoutConfig>,
}

#[derive(Debug, Clone, Deserialize)]
struct UpdateLayoutPayload {
    #[serde(default)]
    peer_id: Option<String>,
    #[serde(flatten)]
    layout: KvmLayoutConfig,
}

#[derive(Debug, Clone, Deserialize)]
struct LoginPasswordPayload {
    password: String,
    #[serde(default = "default_remember")]
    remember: bool,
}

fn default_remember() -> bool {
    true
}

#[derive(Clone, Default)]
pub struct KvmUiHandler {
    session_gen: u64,
    peer_info: Arc<RwLock<PeerInfo>>,
}

impl KvmUiHandler {
    fn new(session_gen: u64) -> Self {
        Self {
            session_gen,
            peer_info: Arc::new(RwLock::new(PeerInfo::default())),
        }
    }

    fn emit(&self, ev: SessionEvent) {
        if let Some(tx) = MANAGER_TX.get() {
            let _ = tx.send(ManagerMsg::Session(ev));
        }
    }
}

fn display_infos_to_rects(displays: &[DisplayInfo], primary_idx: usize) -> Vec<DisplayRect> {
    displays
        .iter()
        .enumerate()
        .filter(|(_, d)| d.width > 0 && d.height > 0)
        .map(|(idx, d)| DisplayRect {
            display_id: d
                .name
                .parse::<u32>()
                .unwrap_or_else(|_| (idx as u32).saturating_add(1)),
            x: d.x,
            y: d.y,
            width: d.width as u32,
            height: d.height as u32,
            is_primary: idx == primary_idx,
        })
        .collect()
}

fn classify_route(direct: bool, stream_type: &str) -> String {
    if !direct || stream_type == "TS/DERP" {
        "relay".to_owned()
    } else if stream_type.contains("TB")
        || stream_type.to_ascii_lowercase().contains("thunderbolt")
    {
        "thunderbolt".to_owned()
    } else if stream_type.contains("LAN") {
        "lan".to_owned()
    } else {
        "p2p".to_owned()
    }
}

pub(crate) fn is_peer_version_kvm_supported(peer_version: &str) -> bool {
    let trimmed = peer_version.trim();
    if trimmed.is_empty() {
        return true;
    }
    hbb_common::get_version_number(trimmed) >= hbb_common::get_version_number("1.5.29")
}

fn classify_msgbox_event(
    session_gen: u64,
    msgtype: &str,
    title: &str,
    text: &str,
) -> Option<SessionEvent> {
    if matches!(msgtype, "input-password" | "re-input-password") {
        Some(SessionEvent::PasswordRequired { gen: session_gen })
    } else if msgtype == "error" {
        let msg = if text.is_empty() {
            title.to_owned()
        } else if title.is_empty() {
            text.to_owned()
        } else {
            format!("{title}: {text}")
        };
        Some(SessionEvent::SessionError {
            gen: session_gen,
            message: msg,
        })
    } else {
        if msgtype.contains("error") {
            log::warn!(
                "KVM non-fatal msgbox ignored (type={}): title={} text={}",
                msgtype,
                title,
                text
            );
        }
        None
    }
}

impl InvokeUiSession for KvmUiHandler {
    fn set_cursor_data(&self, _cd: CursorData) {}
    fn set_cursor_id(&self, _id: String) {}
    fn set_cursor_position(&self, _cp: CursorPosition) {}
    fn set_display(
        &self,
        _x: i32,
        _y: i32,
        _w: i32,
        _h: i32,
        _cursor_embedded: bool,
        _scale: f64,
    ) {
    }
    fn switch_display(&self, _display: &SwitchDisplay) {}

    fn set_peer_info(&self, peer_info: &PeerInfo) {
        *self.peer_info.write().unwrap_or_else(|e| e.into_inner()) = peer_info.clone();
        if !is_peer_version_kvm_supported(&peer_info.version) {
            self.emit(SessionEvent::PeerUnsupported {
                gen: self.session_gen,
                peer_version: peer_info.version.clone(),
            });
            return;
        }
        let peer_name = if !peer_info.hostname.is_empty() {
            peer_info.hostname.clone()
        } else {
            peer_info.username.clone()
        };
        let primary_idx = (peer_info.current_display.max(0)) as usize;
        let remote_displays = display_infos_to_rects(&peer_info.displays, primary_idx);
        self.emit(SessionEvent::PeerConnected {
            gen: self.session_gen,
            peer_name,
            remote_displays,
        });
    }

    fn set_displays(&self, displays: &Vec<DisplayInfo>) {
        let remote_displays = display_infos_to_rects(displays, 0);
        self.emit(SessionEvent::RemoteDisplaysUpdated {
            gen: self.session_gen,
            remote_displays,
        });
    }

    fn set_platform_additions(&self, _data: &str) {}
    fn on_connected(&self, _conn_type: ConnType) {}
    fn update_privacy_mode(&self) {}
    fn set_permission(&self, _name: &str, _value: bool) {}
    fn close_success(&self) {}

    fn update_quality_status(&self, qs: QualityStatus) {
        if let Some(delay) = qs.delay {
            if delay >= 0 {
                self.emit(SessionEvent::RttUpdated {
                    gen: self.session_gen,
                    rtt_ms: delay as u32,
                });
            }
        }
        if let Some(direct) = qs.transport_direct {
            self.emit(SessionEvent::RouteUpdated {
                gen: self.session_gen,
                route: classify_route(
                    direct,
                    qs.transport_stream_type.as_deref().unwrap_or(""),
                ),
            });
        }
    }

    fn set_connection_type(&self, _is_secured: bool, direct: bool, stream_type: &str) {
        self.emit(SessionEvent::RouteUpdated {
            gen: self.session_gen,
            route: classify_route(direct, stream_type),
        });
    }

    fn set_fingerprint(&self, _fingerprint: String) {}
    fn job_error(&self, _id: i32, _err: String, _file_num: i32) {}
    fn job_done(&self, _id: i32, _file_num: i32) {}
    fn clear_all_jobs(&self) {}
    fn new_message(&self, _msg: String) {}
    fn update_transfer_list(&self) {}
    fn load_last_job(&self, _cnt: i32, _job_json: &str, _auto_start: bool) {}
    fn update_folder_files(
        &self,
        _id: i32,
        _entries: &Vec<FileEntry>,
        _path: String,
        _is_local: bool,
        _only_count: bool,
    ) {
    }
    fn confirm_delete_files(&self, _id: i32, _i: i32, _name: String) {}
    fn override_file_confirm(
        &self,
        _id: i32,
        _file_num: i32,
        _to: String,
        _is_upload: bool,
        _is_identical: bool,
    ) {
    }
    fn update_block_input_state(&self, _on: bool) {}
    fn job_progress(&self, _id: i32, _file_num: i32, _speed: f64, _finished_size: f64) {}
    fn adapt_size(&self) {}
    fn on_rgba(&self, _display: usize, _rgba: &mut scrap::ImageRgb) {}

    fn msgbox(&self, msgtype: &str, title: &str, text: &str, _link: &str, _retry: bool) {
        if let Some(ev) = classify_msgbox_event(self.session_gen, msgtype, title, text) {
            self.emit(ev);
        }
    }

    #[cfg(any(target_os = "android", target_os = "ios"))]
    fn clipboard(&self, _content: String) {}
    fn cancel_msgbox(&self, _tag: &str) {}
    fn switch_back(&self, _id: &str) {}
    fn portable_service_running(&self, _running: bool) {}
    fn on_voice_call_started(&self) {}
    fn on_voice_call_closed(&self, _reason: &str) {}
    fn on_voice_call_waiting(&self) {}
    fn on_voice_call_incoming(&self) {}
    fn get_rgba(&self, _display: usize) -> *const u8 {
        std::ptr::null()
    }
    fn next_rgba(&self, _display: usize) {}
    #[cfg(all(any(feature = "vram", target_os = "macos"), feature = "flutter"))]
    fn on_texture(&self, _display: usize, _texture: *mut std::ffi::c_void) {}
    fn set_multiple_windows_session(&self, _sessions: Vec<WindowsSession>) {}
    fn set_current_display(&self, _disp_idx: i32) {}
    #[cfg(feature = "flutter")]
    fn is_multi_ui_session(&self) -> bool {
        false
    }
    fn update_record_status(&self, _start: bool) {}
    fn printer_request(&self, _id: i32, _path: String) {}
    fn handle_screenshot_resp(&self, _sid: String, _msg: String) {}
    fn handle_terminal_response(&self, _response: TerminalResponse) {}

    fn on_kvm_control(&self, ctrl: KvmControl) {
        match ctrl.union {
            Some(kvm_control::Union::DragStart(start)) => {
                enqueue_ctrl_drag_start(self.session_gen, start);
            }
            Some(kvm_control::Union::DragChunk(chunk)) => {
                enqueue_ctrl_drag_chunk(self.session_gen, chunk);
            }
            Some(kvm_control::Union::DragCancel(cancel)) => {
                let reason = if cancel.reason.is_empty() {
                    "drag_cancelled".to_owned()
                } else {
                    cancel.reason.clone()
                };
                let target_id = if cancel.drag_id.is_empty() {
                    None
                } else {
                    Some(cancel.drag_id.clone())
                };
                enqueue_ctrl_drag_cancel(self.session_gen, target_id, &reason, false, true);
                // Also notify vibe-kvm-engine (non-blocking) to cancel any matching outgoing drag
                // or surface Direction-2 scan errors reported with empty drag_id.
                if let Some(tx) = MANAGER_TX.get() {
                    let mut fwd = KvmControl::new();
                    fwd.union = Some(kvm_control::Union::DragCancel(cancel));
                    let _ = tx.try_send(ManagerMsg::Session(SessionEvent::KvmControl {
                        gen: self.session_gen,
                        ctrl: fwd,
                    }));
                }
            }
            Some(kvm_control::Union::DeskSync(payload)) => {
                #[cfg(target_os = "macos")]
                if is_session_gen_active(self.session_gen) {
                    crate::vibe_desk_sync::on_controller_desk_sync_payload(payload);
                }
                #[cfg(not(target_os = "macos"))]
                let _ = payload;
            }
            _ => {
                self.emit(SessionEvent::KvmControl {
                    gen: self.session_gen,
                    ctrl,
                });
            }
        }
    }

    fn on_kvm_heartbeat_reply(&self, probe_id: i64) {
        self.emit(SessionEvent::HeartbeatReply {
            gen: self.session_gen,
            probe_id,
        });
    }

    fn on_kvm_peer_unsupported(&self) {
        let peer_version = self
            .peer_info
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .version
            .clone();
        self.emit(SessionEvent::PeerUnsupported {
            gen: self.session_gen,
            peer_version,
        });
    }

    fn on_disconnected(&self) {
        self.emit(SessionEvent::Disconnected {
            gen: self.session_gen,
        });
    }
}

/// RAII guard for the native macOS `CGEventTap` lifecycle (P0 Layer 4).
struct NativeTapGuard {
    active: bool,
}

impl NativeTapGuard {
    fn new() -> Self {
        Self { active: false }
    }

    fn start(&mut self) -> bool {
        #[cfg(target_os = "macos")]
        {
            if self.active {
                return true;
            }
            ensure_shutdown_hook_registered();
            let ok = crate::platform::macos::kvm_tap_start(
                on_native_kvm_event,
                Some(on_native_display_reconfig),
                std::ptr::null_mut(),
            );
            if ok {
                crate::vibe_desk_sync::apply_kvm_tap_hotkeys();
            }
            self.active = ok;
            ok
        }
        #[cfg(not(target_os = "macos"))]
        {
            false
        }
    }

    fn stop(&mut self) {
        #[cfg(target_os = "macos")]
        {
            if self.active {
                crate::platform::macos::kvm_tap_stop();
                self.active = false;
            } else {
                crate::platform::macos::kvm_tap_set_mode_local(0.0, 0.0, false);
            }
        }
    }
}

impl Drop for NativeTapGuard {
    fn drop(&mut self) {
        self.stop();
        if let Some((_, sess)) = ACTIVE_SESSION
            .write()
            .unwrap_or_else(|e| e.into_inner())
            .take()
        {
            sess.send(Data::Message(super::engine::make_leave_remote_msg()));
            sess.close();
        }
    }
}

fn ensure_manager() -> &'static SyncSender<ManagerMsg> {
    MANAGER_TX.get_or_init(|| {
        let (tx, rx) = mpsc::sync_channel::<ManagerMsg>(MANAGER_CHANNEL_CAP);
        let spawn_res = std::thread::Builder::new()
            .name("vibe-kvm-engine".to_owned())
            .spawn(move || run_manager_loop(rx));
        if let Err(err) = spawn_res {
            log::error!("Failed to spawn vibe-kvm-engine thread: {err}");
        }
        tx
    })
}

fn publish_state(sm: &KvmStateMachine) {
    let json = sm.snapshot().to_json_string();
    *LATEST_STATE_JSON
        .write()
        .unwrap_or_else(|e| e.into_inner()) = json.clone();
    #[cfg(feature = "flutter")]
    {
        let _ = crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, json);
    }
}

fn try_send_to_active_session(active_gen: u64, msg: Message) -> bool {
    let guard = ACTIVE_SESSION.read().unwrap_or_else(|e| e.into_inner());
    if let Some((gen, sess)) = guard.as_ref() {
        if *gen == active_gen {
            sess.send(Data::Message(msg));
            return true;
        }
    }
    false
}

fn send_to_active_session(active_gen: u64, msg: Message) {
    let _ = try_send_to_active_session(active_gen, msg);
}

#[cfg(target_os = "macos")]
fn controller_pasteboard_change_count() -> i64 {
    crate::platform::macos::kvm_drag_get_pasteboard_change_count()
}

#[cfg(not(target_os = "macos"))]
fn controller_pasteboard_change_count() -> i64 {
    0
}

struct ControllerOutgoingDrag {
    drag_id: String,
    plan: Option<OutgoingDragPlan>,
    cancel_flag: Arc<AtomicBool>,
    eager_transfer: bool,
    peer_ready: bool,
    file_count: u32,
    primary_file_name: String,
    total_bytes: u64,
}

struct ControllerIncomingDrag {
    session: IncomingDragSession,
    delivered: bool,
    last_progress_emit: Instant,
    return_pos: Option<(f64, f64)>,
    return_ready_at: Option<Instant>,
    native_started: bool,
    pending_top_paths: Option<Vec<std::path::PathBuf>>,
}

struct ControllerDragState {
    enabled: bool,
    baseline_change_count: i64,
    outgoing: Option<ControllerOutgoingDrag>,
}

impl ControllerDragState {
    fn new() -> Self {
        let enabled = is_drag_drop_enabled_in_config();
        CTRL_DRAG_ENABLED.store(enabled, Ordering::Release);
        Self {
            enabled,
            baseline_change_count: controller_pasteboard_change_count(),
            outgoing: None,
        }
    }

    fn refresh_baseline(&mut self) {
        self.baseline_change_count = controller_pasteboard_change_count();
    }
}

fn set_active_gen(active_gen: &mut u64, next: u64) {
    *active_gen = next;
    ACTIVE_SESSION_GEN.store(next, Ordering::Release);
}

#[cfg(any(target_os = "macos", test))]
#[inline]
fn is_session_gen_active(session_gen: u64) -> bool {
    session_gen != 0 && session_gen == ACTIVE_SESSION_GEN.load(Ordering::Acquire)
}

fn notify_manager_drag_progress(gen: u64, progress: KvmDragProgressJson) {
    if let Some(tx) = MANAGER_TX.get() {
        let _ = tx.try_send(ManagerMsg::DragProgress { gen, progress });
    }
}

fn notify_manager_refresh_baseline() {
    if let Some(tx) = MANAGER_TX.get() {
        let _ = tx.try_send(ManagerMsg::RefreshPasteboardBaseline);
    }
}

fn clear_ctrl_incoming_track(expected_id: Option<&str>) {
    let mut track = CTRL_INCOMING_TRACK
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let should_clear = match expected_id {
        Some(exp) => track.as_ref().is_some_and(|t| t.drag_id == exp),
        None => true,
    };
    if should_clear {
        *track = None;
    }
}

fn ensure_ctrl_drag_io_worker() -> &'static mpsc::Sender<CtrlDragIoCmd> {
    CTRL_DRAG_IO_TX.get_or_init(|| {
        let (tx, rx) = mpsc::channel::<CtrlDragIoCmd>();
        let spawn_res = std::thread::Builder::new()
            .name("vibe-kvm-ctrl-drag-io".to_owned())
            .spawn(move || run_ctrl_drag_io_loop(rx));
        if let Err(err) = spawn_res {
            log::error!("Failed to spawn vibe-kvm-ctrl-drag-io thread: {err}");
        }
        tx
    })
}

fn enqueue_ctrl_drag_start(gen: u64, start: base::message_proto::KvmDragStart) {
    let _ = ensure_ctrl_drag_io_worker().send(CtrlDragIoCmd::Start { gen, start });
}

fn enqueue_ctrl_drag_chunk(gen: u64, chunk: base::message_proto::KvmDragChunk) {
    let prev = PENDING_CTRL_DRAG_CHUNKS.fetch_add(1, Ordering::AcqRel);
    if prev >= MAX_PENDING_CTRL_DRAG_CHUNKS {
        PENDING_CTRL_DRAG_CHUNKS.fetch_sub(1, Ordering::AcqRel);
        let drag_id = chunk.drag_id.clone();
        clear_ctrl_incoming_track(Some(&drag_id));
        let _ = ensure_ctrl_drag_io_worker().send(CtrlDragIoCmd::Cancel {
            gen,
            drag_id: Some(drag_id),
            reason: "drag_failed".to_owned(),
            send_peer_cancel: true,
            emit_progress: true,
        });
        return;
    }
    if ensure_ctrl_drag_io_worker()
        .send(CtrlDragIoCmd::Chunk { gen, chunk })
        .is_err()
    {
        PENDING_CTRL_DRAG_CHUNKS.fetch_sub(1, Ordering::AcqRel);
    }
}

fn enqueue_ctrl_drag_cancel(
    gen: u64,
    drag_id: Option<String>,
    reason: &str,
    send_peer_cancel: bool,
    emit_progress: bool,
) {
    clear_ctrl_incoming_track(drag_id.as_deref());
    if let Some(tx) = CTRL_DRAG_IO_TX.get() {
        let _ = tx.send(CtrlDragIoCmd::Cancel {
            gen,
            drag_id,
            reason: reason.to_owned(),
            send_peer_cancel,
            emit_progress,
        });
    }
}

fn try_launch_controller_incoming_native(
    active: &mut Option<(u64, ControllerIncomingDrag)>,
    prefer_exact_return_pos: bool,
) {
    let Some((gen, ref mut inc)) = active.as_mut() else {
        return;
    };
    if inc.native_started {
        return;
    }
    // Wait until vibe-kvm-engine confirms EdgeReturn completed MacKvmTapSetModeLocal
    // (g_mode = 0, mouse re-associated, cursor warped to exact edge coordinate) so
    // NSDraggingSession never anchors at the hidden remote-mode park point.
    let Some(return_pos) = inc.return_pos else {
        return;
    };
    let gen = *gen;
    let drag_id = inc.session.drag_id().to_owned();
    let eager = inc.session.eager_transfer();

    if !eager {
        let promise_metas = inc.session.promise_metas_json();
        let prog = inc.session.progress("dragging", None);
        inc.native_started = true;
        {
            let mut track = CTRL_INCOMING_TRACK
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if let Some(ref mut t) = *track {
                if t.drag_id == drag_id {
                    t.native_started = true;
                    t.launch_pos = Some(return_pos);
                }
            }
        }
        notify_manager_drag_progress(gen, prog);
        notify_manager_refresh_baseline();
        #[cfg(target_os = "macos")]
        {
            let started = crate::platform::macos::kvm_drag_start_promise_session(
                &drag_id,
                return_pos.0,
                return_pos.1,
                &promise_metas,
                false,
                Some(on_controller_promise_requested),
                Some(on_controller_drag_ended),
                std::ptr::null_mut(),
            );
            if !started {
                if let Some((_, failed)) = active.take() {
                    clear_ctrl_incoming_track(Some(&drag_id));
                    let prog = failed.session.progress("error", Some("drag_failed"));
                    cleanup_controller_incoming(failed, false, "drag_failed");
                    send_to_active_session(gen, make_drag_cancel_msg(&drag_id, "drag_failed"));
                    notify_manager_drag_progress(gen, prog);
                }
            }
        }
        #[cfg(not(target_os = "macos"))]
        let _ = promise_metas;
        return;
    }

    let Some(top_paths) = inc.pending_top_paths.take() else {
        return;
    };
    let use_live_cursor = !prefer_exact_return_pos
        && inc
            .return_ready_at
            .is_some_and(|at| at.elapsed() >= Duration::from_millis(50));
    let pos = if use_live_cursor {
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        {
            crate::get_cursor_pos()
                .map(|(x, y)| (x as f64, y as f64))
                .unwrap_or(return_pos)
        }
        #[cfg(any(target_os = "android", target_os = "ios"))]
        {
            return_pos
        }
    } else {
        return_pos
    };

    let prog = inc.session.progress("dragging", None);
    inc.native_started = true;
    {
        let mut track = CTRL_INCOMING_TRACK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if let Some(ref mut t) = *track {
            if t.drag_id == drag_id {
                t.native_started = true;
                t.launch_pos = Some(pos);
            }
        }
    }
    notify_manager_drag_progress(gen, prog);
    notify_manager_refresh_baseline();
    send_to_active_session(gen, make_drag_ready_msg(&drag_id));
    #[cfg(target_os = "macos")]
    {
        let started = crate::platform::macos::kvm_drag_start_session(
            &drag_id,
            pos.0,
            pos.1,
            &top_paths,
            false,
            Some(on_controller_drag_ended),
            std::ptr::null_mut(),
        );
        if !started {
            if let Some((_, failed)) = active.take() {
                clear_ctrl_incoming_track(Some(&drag_id));
                let prog = failed.session.progress("error", Some("drag_failed"));
                cleanup_controller_incoming(failed, false, "drag_failed");
                send_to_active_session(gen, make_drag_cancel_msg(&drag_id, "drag_failed"));
                notify_manager_drag_progress(gen, prog);
            }
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (pos, top_paths);
}

fn run_ctrl_drag_io_loop(rx: mpsc::Receiver<CtrlDragIoCmd>) {
    let mut active: Option<(u64, ControllerIncomingDrag)> = None;
    let mut pending_return_ready: Option<(u64, (f64, f64), Instant)> = None;

    while let Ok(cmd) = rx.recv() {
        match cmd {
            CtrlDragIoCmd::ReturnReady { gen, pos } => {
                if gen != ACTIVE_SESSION_GEN.load(Ordering::Acquire) {
                    continue;
                }
                let now = Instant::now();
                if let Some((g, ref mut inc)) = active.as_mut() {
                    if *g == gen {
                        inc.return_pos = Some(pos);
                        inc.return_ready_at = Some(now);
                        try_launch_controller_incoming_native(&mut active, true);
                        continue;
                    }
                }
                pending_return_ready = Some((gen, pos, now));
            }
            CtrlDragIoCmd::Start { gen, start } => {
                if gen != ACTIVE_SESSION_GEN.load(Ordering::Acquire) {
                    continue;
                }
                let (return_pos, return_ready_at) = match pending_return_ready.take() {
                    Some((g, pos, at)) if g == gen => (Some(pos), Some(at)),
                    _ => (None, None),
                };

                let cache_root = default_drop_cache_root();
                let _ = sweep_expired_drop_dirs(
                    &cache_root,
                    DROP_RETENTION_DURATION,
                    SystemTime::now(),
                );

                if !CTRL_DRAG_ENABLED.load(Ordering::Acquire) {
                    send_to_active_session(
                        gen,
                        make_drag_cancel_msg(&start.drag_id, "drag_permission_denied"),
                    );
                    continue;
                }

                if let Some((_, prev)) = active.take() {
                    cleanup_controller_incoming(prev, true, "drag_cancelled");
                    notify_manager_refresh_baseline();
                }

                let incoming = match IncomingDragSession::new(&cache_root, &start) {
                    Ok(s) => s,
                    Err(err) => {
                        log::trace!(
                            "KVM controller DragStart rejected err={}",
                            err.error_code()
                        );
                        clear_ctrl_incoming_track(Some(&start.drag_id));
                        send_to_active_session(
                            gen,
                            make_drag_cancel_msg(&start.drag_id, err.error_code()),
                        );
                        notify_manager_drag_progress(
                            gen,
                            KvmDragProgressJson {
                                drag_id: start.drag_id,
                                direction: "incoming".to_owned(),
                                phase: "error".to_owned(),
                                file_count: start.files.len() as u32,
                                primary_file_name: String::new(),
                                bytes_transferred: 0,
                                total_bytes: 0,
                                speed_bps: 0,
                                eager_transfer: start.eager_transfer,
                                error_code: Some(err.error_code().to_owned()),
                            },
                        );
                        continue;
                    }
                };

                let drag_id = incoming.drag_id().to_owned();
                let eager = incoming.eager_transfer();
                let already_done = incoming.is_completed();
                let init_phase = if eager && !already_done {
                    "transferring"
                } else {
                    "preparing"
                };
                let init_progress = incoming.progress(init_phase, None);
                let pending_top_paths = if eager && already_done {
                    Some(incoming.top_level_paths().to_vec())
                } else {
                    None
                };

                *CTRL_INCOMING_TRACK
                    .lock()
                    .unwrap_or_else(|e| e.into_inner()) = Some(CtrlIncomingTrack {
                    drag_id: drag_id.clone(),
                    eager_transfer: eager,
                    completed: already_done,
                    delivered: false,
                    native_started: false,
                    launch_pos: None,
                });
                active = Some((
                    gen,
                    ControllerIncomingDrag {
                        session: incoming,
                        delivered: false,
                        last_progress_emit: Instant::now(),
                        return_pos,
                        return_ready_at,
                        native_started: false,
                        pending_top_paths,
                    },
                ));
                notify_manager_drag_progress(gen, init_progress);
                try_launch_controller_incoming_native(&mut active, true);
            }
            CtrlDragIoCmd::Chunk { gen, chunk } => {
                PENDING_CTRL_DRAG_CHUNKS.fetch_sub(1, Ordering::AcqRel);
                if gen != ACTIVE_SESSION_GEN.load(Ordering::Acquire) {
                    continue;
                }
                let matches = active
                    .as_ref()
                    .is_some_and(|(g, inc)| *g == gen && inc.session.drag_id() == chunk.drag_id);
                if !matches {
                    continue;
                }
                let Some((_, ref mut inc)) = active else {
                    continue;
                };
                let drag_id = inc.session.drag_id().to_owned();
                let eager = inc.session.eager_transfer();
                let now = Instant::now();

                match inc.session.apply_chunk(&chunk) {
                    Err(err) => {
                        log::trace!(
                            "KVM controller DragChunk failed err={}",
                            err.error_code()
                        );
                        if let Some((_, failed)) = active.take() {
                            clear_ctrl_incoming_track(Some(&drag_id));
                            let prog = failed.session.progress("error", Some(err.error_code()));
                            cleanup_controller_incoming(failed, true, err.error_code());
                            notify_manager_refresh_baseline();
                            send_to_active_session(
                                gen,
                                make_drag_cancel_msg(&drag_id, err.error_code()),
                            );
                            notify_manager_drag_progress(gen, prog);
                        }
                    }
                    Ok(res) => {
                        if !eager {
                            if let Some((file_index, path)) = res.completed_file {
                                #[cfg(target_os = "macos")]
                                crate::platform::macos::kvm_drag_fulfill_promise_file(
                                    &drag_id,
                                    file_index,
                                    Some(&path),
                                    true,
                                    "",
                                );
                                #[cfg(not(target_os = "macos"))]
                                let _ = (file_index, path);
                            }
                        }

                        if let Some(top_paths) = res.all_completed {
                            {
                                let mut track = CTRL_INCOMING_TRACK
                                    .lock()
                                    .unwrap_or_else(|e| e.into_inner());
                                if let Some(ref mut t) = *track {
                                    if t.drag_id == drag_id {
                                        t.completed = true;
                                    }
                                }
                            }
                            if eager {
                                inc.pending_top_paths = Some(top_paths);
                                try_launch_controller_incoming_native(&mut active, false);
                            } else if inc.delivered {
                                if let Some((_, mut done_inc)) = active.take() {
                                    clear_ctrl_incoming_track(Some(&drag_id));
                                    let prog = done_inc.session.progress("completed", None);
                                    done_inc.session.finish_and_schedule_cleanup(true);
                                    notify_manager_drag_progress(gen, prog);
                                }
                            } else {
                                let prog = inc.session.progress("dragging", None);
                                notify_manager_drag_progress(gen, prog);
                            }
                        } else if now.saturating_duration_since(inc.last_progress_emit)
                            >= Duration::from_millis(100)
                        {
                            inc.last_progress_emit = now;
                            let prog = inc.session.progress("transferring", None);
                            notify_manager_drag_progress(gen, prog);
                        }
                    }
                }
            }
            CtrlDragIoCmd::Cancel {
                gen,
                drag_id,
                reason,
                send_peer_cancel,
                emit_progress,
            } => {
                if drag_id.is_none()
                    && pending_return_ready
                        .as_ref()
                        .is_some_and(|(g, _, _)| gen == 0 || *g == gen)
                {
                    pending_return_ready = None;
                }
                let matches = active.as_ref().is_some_and(|(g, inc)| {
                    (gen == 0 || *g == gen)
                        && drag_id
                            .as_deref()
                            .map_or(true, |id| inc.session.drag_id() == id)
                });
                if matches {
                    if let Some((g, inc)) = active.take() {
                        let id = inc.session.drag_id().to_owned();
                        clear_ctrl_incoming_track(Some(&id));
                        if emit_progress {
                            let phase = if reason == "drag_cancelled" {
                                "cancelled"
                            } else {
                                "error"
                            };
                            notify_manager_drag_progress(
                                g,
                                inc.session.progress(phase, Some(&reason)),
                            );
                        }
                        cleanup_controller_incoming(inc, true, &reason);
                        notify_manager_refresh_baseline();
                        if send_peer_cancel {
                            send_to_active_session(g, make_drag_cancel_msg(&id, &reason));
                        }
                    }
                }
            }
            #[cfg(any(target_os = "macos", test))]
            CtrlDragIoCmd::PromiseRequested { drag_id } => {
                if let Some((g, ref inc)) = active {
                    if g == ACTIVE_SESSION_GEN.load(Ordering::Acquire)
                        && inc.session.drag_id() == drag_id
                    {
                        send_to_active_session(g, make_drag_ready_msg(&drag_id));
                        let prog = inc.session.progress("transferring", None);
                        notify_manager_drag_progress(g, prog);
                    }
                }
            }
            #[cfg(any(target_os = "macos", test))]
            CtrlDragIoCmd::DragEnded { drag_id, delivered } => {
                notify_manager_refresh_baseline();
                let matches = active
                    .as_ref()
                    .is_some_and(|(_, inc)| inc.session.drag_id() == drag_id);
                if !matches {
                    continue;
                }
                if !delivered {
                    if let Some((g, inc)) = active.take() {
                        clear_ctrl_incoming_track(Some(&drag_id));
                        let already_done = inc.session.is_completed();
                        let prog = inc
                            .session
                            .progress("cancelled", Some("drag_cancelled"));
                        cleanup_controller_incoming(inc, false, "drag_cancelled");
                        if !already_done {
                            send_to_active_session(
                                g,
                                make_drag_cancel_msg(&drag_id, "drag_cancelled"),
                            );
                        }
                        notify_manager_drag_progress(g, prog);
                    }
                } else if active
                    .as_ref()
                    .is_some_and(|(_, inc)| inc.session.is_completed())
                {
                    if let Some((g, mut inc)) = active.take() {
                        clear_ctrl_incoming_track(Some(&drag_id));
                        let prog = inc.session.progress("completed", None);
                        inc.session.finish_and_schedule_cleanup(true);
                        notify_manager_drag_progress(g, prog);
                    }
                } else if let Some((_, ref mut inc)) = active {
                    inc.delivered = true;
                    let mut track = CTRL_INCOMING_TRACK
                        .lock()
                        .unwrap_or_else(|e| e.into_inner());
                    if let Some(ref mut t) = *track {
                        if t.drag_id == drag_id {
                            t.delivered = true;
                        }
                    }
                }
            }
        }
    }
}

fn emit_drag_progress(
    sm: &mut KvmStateMachine,
    active_gen: u64,
    progress: Option<KvmDragProgressJson>,
) {
    let actions = sm.set_drag_progress(progress);
    execute_actions(actions, active_gen, sm);
}

fn spawn_controller_outgoing_sender(
    active_gen: u64,
    plan: OutgoingDragPlan,
    cancel_flag: Arc<AtomicBool>,
) {
    let drag_id = plan.drag_id.clone();
    let _ = std::thread::Builder::new()
        .name("vibe-kvm-drag-tx".to_owned())
        .spawn(move || {
            let (tx_window, _tx_guard) =
                register_drag_tx_window(&plan.drag_id, MAX_INFLIGHT_DRAG_CHUNKS);
            let res = stream_outgoing_plan_with_window(
                &plan,
                &cancel_flag,
                Some(&tx_window),
                |msg| try_send_to_active_session(active_gen, msg),
                |progress| {
                    if let Some(tx) = MANAGER_TX.get() {
                        let _ = tx.try_send(ManagerMsg::DragProgress {
                            gen: active_gen,
                            progress,
                        });
                    }
                },
            );
            let (ok, error_code) = match res {
                Ok(()) => (true, None),
                Err(err) => (false, Some(err.error_code().to_owned())),
            };
            if let Some(tx) = MANAGER_TX.get() {
                let _ = tx.send(ManagerMsg::OutgoingDragDone {
                    gen: active_gen,
                    drag_id,
                    ok,
                    error_code,
                });
            }
        });
}

fn cleanup_controller_incoming(
    mut inc: ControllerIncomingDrag,
    cancel_native: bool,
    error_msg: &str,
) {
    let drag_id = inc.session.drag_id().to_owned();
    let indices = if !inc.session.eager_transfer() {
        inc.session.file_indices()
    } else {
        Vec::new()
    };
    inc.session.cancel_and_cleanup();
    #[cfg(target_os = "macos")]
    {
        for idx in indices {
            crate::platform::macos::kvm_drag_fulfill_promise_file(
                &drag_id,
                idx,
                None,
                false,
                error_msg,
            );
        }
        if cancel_native {
            crate::platform::macos::kvm_drag_cancel_session(&drag_id);
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (drag_id, indices, cancel_native, error_msg);
}

fn cancel_all_drags(
    drag_state: &mut ControllerDragState,
    sm: &mut KvmStateMachine,
    active_gen: u64,
    send_peer_cancel: bool,
    target_drag_id: Option<&str>,
    reason: &str,
    emit_progress_status: bool,
) {
    let mut cancelled_progress: Option<KvmDragProgressJson> = None;

    if let Some(ref out) = drag_state.outgoing {
        if target_drag_id.map_or(true, |id| id == out.drag_id) {
            if let Some(out) = drag_state.outgoing.take() {
                out.cancel_flag.store(true, Ordering::Release);
                notify_drag_tx_cancelled(&out.drag_id);
                if send_peer_cancel {
                    send_to_active_session(active_gen, make_drag_cancel_msg(&out.drag_id, reason));
                }
                if emit_progress_status {
                    let phase = if reason == "drag_cancelled" {
                        "cancelled"
                    } else {
                        "error"
                    };
                    cancelled_progress = Some(KvmDragProgressJson {
                        drag_id: out.drag_id,
                        direction: "outgoing".to_owned(),
                        phase: phase.to_owned(),
                        file_count: out.file_count,
                        primary_file_name: out.primary_file_name,
                        bytes_transferred: 0,
                        total_bytes: out.total_bytes,
                        speed_bps: 0,
                        eager_transfer: out.eager_transfer,
                        error_code: Some(reason.to_owned()),
                    });
                }
            }
        }
    }

    enqueue_ctrl_drag_cancel(
        active_gen,
        target_drag_id.map(str::to_owned),
        reason,
        send_peer_cancel,
        emit_progress_status,
    );

    if let Some(prog) = cancelled_progress {
        emit_drag_progress(sm, active_gen, Some(prog));
    }
}

/// Handles `KvmControl::EdgeReturn` on `vibe-kvm-engine` (P1-1 & P1-2):
/// - Cancels any in-progress pre-drop outgoing drag (e.g. Direction-1 eager retreat before peer
///   launches `NSDraggingSession`), while preserving already-dropped background Promise uploads;
/// - Executes `on_peer_edge_return` (`MacKvmTapSetModeLocal` -> `g_mode = 0` + cursor warp) FIRST;
/// - Only after local mode & warp complete, notifies `vibe-kvm-ctrl-drag-io` via `ReturnReady`
///   with the exact warped edge coordinate so Direction-2 `NSDraggingSession` never races ahead.
fn handle_controller_peer_edge_return(
    ret: &base::message_proto::KvmEdgeReturn,
    sm: &mut KvmStateMachine,
    drag_state: &mut ControllerDragState,
    active_gen: u64,
) {
    if sm.status() == KvmStatus::ActiveRemote {
        cancel_outgoing_drag_on_focus_leave(drag_state, sm, active_gen);
    }
    let return_warp = if ret.dragging_files {
        sm.compute_return_warp_for_peer_edge(ret)
    } else {
        None
    };
    let actions = sm.on_peer_edge_return(ret);
    execute_actions(actions, active_gen, sm);
    if ret.dragging_files {
        let pos = return_warp
            .or_else(|| {
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                {
                    crate::get_cursor_pos().map(|(x, y)| (x as f64, y as f64))
                }
                #[cfg(any(target_os = "android", target_os = "ios"))]
                {
                    None
                }
            })
            .unwrap_or((0.0, 0.0));
        let _ = ensure_ctrl_drag_io_worker().send(CtrlDragIoCmd::ReturnReady {
            gen: active_gen,
            pos,
        });
    }
}

/// Handles local physical LeftMouseUp in `ActiveLocal` (P1-2):
/// Resets pointer/baseline and immediately cancels any incomplete Direction-2 eager incoming drag
/// so releasing the mouse before transfer finishes never launches a ghost `NSDraggingSession`.
fn handle_controller_local_left_mouse_up(
    sm: &mut KvmStateMachine,
    drag_state: &mut ControllerDragState,
    active_gen: u64,
) {
    #[cfg(target_os = "macos")]
    crate::platform::macos::kvm_drag_notify_left_up();
    sm.on_local_pointer_reset();
    drag_state.refresh_baseline();

    let incomplete_eager_id = {
        let mut track = CTRL_INCOMING_TRACK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if track
            .as_ref()
            .is_some_and(|t| t.eager_transfer && !t.completed)
        {
            track.take().map(|t| t.drag_id)
        } else {
            None
        }
    };
    if let Some(drag_id) = incomplete_eager_id {
        enqueue_ctrl_drag_cancel(
            active_gen,
            Some(drag_id.clone()),
            "drag_cancelled",
            true,
            true,
        );
        emit_drag_progress(
            sm,
            active_gen,
            Some(KvmDragProgressJson {
                drag_id,
                direction: "incoming".to_owned(),
                phase: "cancelled".to_owned(),
                file_count: 0,
                primary_file_name: String::new(),
                bytes_transferred: 0,
                total_bytes: 0,
                speed_bps: 0,
                eager_transfer: true,
                error_code: Some("drag_cancelled".to_owned()),
            }),
        );
    }
}

/// Handles LeftMouseUp while `ActiveRemote` for Direction-1 eager outgoing drags (P1-3):
/// - If peer already acknowledged `DragReadyId` (`peer_ready == true`): marks completed & clears state.
/// - If peer is NOT yet ready (user released before remote drag launched): cancels immediately so
///   the remote host never synthesizes a dangling LeftMouseDown.
fn handle_controller_remote_left_mouse_up(
    drag_state: &mut ControllerDragState,
    sm: &mut KvmStateMachine,
    active_gen: u64,
) {
    if !drag_state
        .outgoing
        .as_ref()
        .is_some_and(|o| o.eager_transfer)
    {
        return;
    }
    let Some(out) = drag_state.outgoing.take() else {
        return;
    };
    if out.peer_ready {
        emit_drag_progress(
            sm,
            active_gen,
            Some(KvmDragProgressJson {
                drag_id: out.drag_id,
                direction: "outgoing".to_owned(),
                phase: "completed".to_owned(),
                file_count: out.file_count,
                primary_file_name: out.primary_file_name,
                bytes_transferred: out.total_bytes,
                total_bytes: out.total_bytes,
                speed_bps: 0,
                eager_transfer: true,
                error_code: None,
            }),
        );
    } else {
        out.cancel_flag.store(true, Ordering::Release);
        notify_drag_tx_cancelled(&out.drag_id);
        send_to_active_session(
            active_gen,
            make_drag_cancel_msg(&out.drag_id, "drag_cancelled"),
        );
        emit_drag_progress(
            sm,
            active_gen,
            Some(KvmDragProgressJson {
                drag_id: out.drag_id,
                direction: "outgoing".to_owned(),
                phase: "cancelled".to_owned(),
                file_count: out.file_count,
                primary_file_name: out.primary_file_name,
                bytes_transferred: 0,
                total_bytes: out.total_bytes,
                speed_bps: 0,
                eager_transfer: true,
                error_code: Some("drag_cancelled".to_owned()),
            }),
        );
    }
}

/// Cancels any active outgoing eager drag (or un-dropped promise drag) when focus leaves remote
/// via toggle hotkey, manual focus switch, or layout update — or when `Esc` is pressed in remote.
/// Never aborts an already-dropped streaming Promise background transfer (`!eager && plan.is_none()`).
fn cancel_outgoing_drag_on_focus_leave(
    drag_state: &mut ControllerDragState,
    sm: &mut KvmStateMachine,
    active_gen: u64,
) {
    let target_id = drag_state
        .outgoing
        .as_ref()
        .filter(|o| o.eager_transfer || o.plan.is_some())
        .map(|o| o.drag_id.clone());
    if let Some(drag_id) = target_id {
        cancel_all_drags(
            drag_state,
            sm,
            active_gen,
            true,
            Some(&drag_id),
            "drag_cancelled",
            true,
        );
    }
}

fn handle_controller_remote_escape_key(
    drag_state: &mut ControllerDragState,
    sm: &mut KvmStateMachine,
    active_gen: u64,
) {
    cancel_outgoing_drag_on_focus_leave(drag_state, sm, active_gen);
}

#[cfg(target_os = "macos")]
fn handle_controller_local_left_drag(
    ev: crate::platform::macos::MacKvmEvent,
    now: Instant,
    sm: &mut KvmStateMachine,
    drag_state: &mut ControllerDragState,
    active_gen: u64,
) {
    // P1-2: Never re-enter remote or probe KvmDrop paths while an undelivered incoming drag is active.
    let has_undelivered_incoming = CTRL_INCOMING_TRACK
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_ref()
        .is_some_and(|t| !t.delivered);
    if !drag_state.enabled || has_undelivered_incoming {
        return;
    }
    let Some(axis_ratio) = sm.on_local_mouse_drag(ev.x, ev.y, ev.dx, ev.dy, now) else {
        return;
    };
    let cur_cc = crate::platform::macos::kvm_drag_get_pasteboard_change_count();
    if cur_cc == drag_state.baseline_change_count {
        // Local window drag / text selection: leave 100% undisturbed.
        return;
    }
    let drop_root = default_drop_cache_root();
    let paths: Vec<std::path::PathBuf> = crate::platform::macos::kvm_drag_probe_file_urls()
        .into_iter()
        .filter(|p| !p.starts_with(&drop_root))
        .collect();
    if paths.is_empty() {
        return;
    }
    drag_state.baseline_change_count = cur_cc;
    crate::platform::macos::kvm_drag_send_cancel_esc();

    cancel_all_drags(
        drag_state,
        sm,
        active_gen,
        true,
        None,
        "drag_cancelled",
        false,
    );

    let plan = match scan_source_paths(&paths) {
        Ok(p) => p,
        Err(err) => {
            log::trace!(
                "KVM Direction-1 drag scan rejected err={}",
                err.error_code()
            );
            emit_drag_progress(
                sm,
                active_gen,
                Some(KvmDragProgressJson {
                    drag_id: String::new(),
                    direction: "outgoing".to_owned(),
                    phase: "error".to_owned(),
                    file_count: paths.len() as u32,
                    primary_file_name: String::new(),
                    bytes_transferred: 0,
                    total_bytes: 0,
                    speed_bps: 0,
                    eager_transfer: false,
                    error_code: Some(err.error_code().to_owned()),
                }),
            );
            return;
        }
    };

    let enter_actions = sm.enter_remote_with_drag(axis_ratio, now);
    execute_actions(enter_actions, active_gen, sm);
    if sm.status() != KvmStatus::ActiveRemote {
        return;
    }

    let remote_entry = opposite_edge(sm.layout().edge);
    send_to_active_session(
        active_gen,
        make_drag_start_msg(&plan, remote_entry, axis_ratio),
    );

    let initial_phase = if plan.eager_transfer {
        "transferring"
    } else {
        "dragging"
    };
    emit_drag_progress(
        sm,
        active_gen,
        Some(plan.progress(initial_phase, 0, 0, None)),
    );

    let cancel_flag = Arc::new(AtomicBool::new(false));
    let eager = plan.eager_transfer;
    let out = ControllerOutgoingDrag {
        drag_id: plan.drag_id.clone(),
        plan: if eager { None } else { Some(plan.clone()) },
        cancel_flag: cancel_flag.clone(),
        eager_transfer: eager,
        peer_ready: false,
        file_count: plan.top_level_count,
        primary_file_name: plan.primary_file_name.clone(),
        total_bytes: plan.total_bytes,
    };
    drag_state.outgoing = Some(out);

    if eager {
        spawn_controller_outgoing_sender(active_gen, plan, cancel_flag);
    }
}

fn execute_actions(actions: Vec<KvmAction>, active_gen: u64, sm: &mut KvmStateMachine) {
    let mut should_emit = false;
    let mut remote_mode_failed = false;
    for action in actions {
        match action {
            KvmAction::SetNativeModeRemote { park_x, park_y } => {
                #[cfg(target_os = "macos")]
                {
                    if !crate::platform::macos::kvm_tap_set_mode_remote(park_x, park_y) {
                        log::warn!("MacKvmTapSetModeRemote returned false; rolling back to local");
                        remote_mode_failed = true;
                    }
                }
                #[cfg(not(target_os = "macos"))]
                let _ = (park_x, park_y);
            }
            KvmAction::SetNativeModeLocal {
                warp_x,
                warp_y,
                do_warp,
            } => {
                #[cfg(target_os = "macos")]
                crate::platform::macos::kvm_tap_set_mode_local(warp_x, warp_y, do_warp);
                #[cfg(not(target_os = "macos"))]
                let _ = (warp_x, warp_y, do_warp);
            }
            KvmAction::SetNativeToggleHotkey(hk) => {
                #[cfg(target_os = "macos")]
                match hk {
                    Some(cfg) if !cfg.is_forbidden_escape() => {
                        crate::platform::macos::kvm_tap_set_toggle_hotkey(
                            true,
                            cfg.keycode,
                            cfg.cg_flags_mask(),
                        );
                    }
                    _ => crate::platform::macos::kvm_tap_set_toggle_hotkey(false, 0, 0),
                }
                #[cfg(not(target_os = "macos"))]
                let _ = hk;
            }
            KvmAction::SendPeerMessage(msg) => {
                send_to_active_session(active_gen, msg);
            }
            KvmAction::EmitState => {
                should_emit = true;
            }
        }
    }
    if remote_mode_failed {
        let rollback = sm.on_tap_disabled_fallback();
        execute_actions(rollback, active_gen, sm);
        return;
    }
    if should_emit {
        publish_state(sm);
    }
}

fn close_active_session(expected_gen: Option<u64>) {
    let old = {
        let mut guard = ACTIVE_SESSION.write().unwrap_or_else(|e| e.into_inner());
        let matches = match (guard.as_ref(), expected_gen) {
            (Some((g, _)), Some(exp)) => *g == exp,
            (Some(_), None) => true,
            (None, _) => false,
        };
        if matches {
            guard.take()
        } else {
            None
        }
    };
    if let Some((_, sess)) = old {
        sess.close();
        #[cfg(all(feature = "flutter", not(target_os = "ios")))]
        {
            crate::flutter::update_text_clipboard_required();
            #[cfg(feature = "unix-file-copy-paste")]
            crate::flutter::update_file_clipboard_required();
        }
    }
}

fn spawn_headless_kvm_session(req: &StartRequest, session_gen: u64) {
    let session: Session<KvmUiHandler> = Session {
        password: req.password.clone(),
        ui_handler: KvmUiHandler::new(session_gen),
        server_keyboard_enabled: Arc::new(RwLock::new(true)),
        server_file_transfer_enabled: Arc::new(RwLock::new(true)),
        server_clipboard_enabled: Arc::new(RwLock::new(true)),
        ..Default::default()
    };

    {
        let mut lc = session.lc.write().unwrap_or_else(|e| e.into_inner());
        lc.initialize(
            req.peer_id.clone(),
            ConnType::DEFAULT_CONN,
            None,
            req.force_relay,
            None,
            None,
            None,
            "",
        );
        lc.enable_kvm_headless_mode();
    }

    let session_arc = Arc::new(session.clone());
    *ACTIVE_SESSION.write().unwrap_or_else(|e| e.into_inner()) =
        Some((session_gen, session_arc));

    let round = session
        .connection_round_state
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .new_round();

    let spawn_res = std::thread::Builder::new()
        .name("vibe-kvm-io".to_owned())
        .spawn(move || {
            io_loop(session, round);
        });
    if let Err(err) = spawn_res {
        log::error!("Failed to spawn vibe-kvm-io thread: {err}");
        close_active_session(Some(session_gen));
        if let Some(tx) = MANAGER_TX.get() {
            let _ = tx.send(ManagerMsg::Session(SessionEvent::SessionError {
                gen: session_gen,
                message: format!("Failed to start KVM session thread: {err}"),
            }));
        }
    }
}

fn drain_critical_native_flags(
    sm: &mut KvmStateMachine,
    drag_state: &mut ControllerDragState,
    active_gen: u64,
) {
    if PENDING_HARD_ESCAPE.swap(false, Ordering::AcqRel) {
        cancel_all_drags(
            drag_state,
            sm,
            active_gen,
            true,
            None,
            "drag_cancelled",
            true,
        );
        let actions = sm.on_hard_escape();
        execute_actions(actions, active_gen, sm);
    }
    if PENDING_TAP_FALLBACK.swap(false, Ordering::AcqRel) {
        cancel_all_drags(
            drag_state,
            sm,
            active_gen,
            true,
            None,
            "drag_cancelled",
            true,
        );
        let actions = sm.on_tap_disabled_fallback();
        execute_actions(actions, active_gen, sm);
    }
    if PENDING_TOGGLE_HOTKEY.swap(false, Ordering::AcqRel) {
        let was_remote = sm.status() == KvmStatus::ActiveRemote;
        if was_remote {
            cancel_outgoing_drag_on_focus_leave(drag_state, sm, active_gen);
        }
        let actions = sm.on_toggle_hotkey(Instant::now());
        execute_actions(actions, active_gen, sm);
    }
    if PENDING_DISPLAY_RECONFIG.swap(false, Ordering::AcqRel) {
        let displays = query_logical_displays();
        let actions = sm.set_local_displays(displays);
        execute_actions(actions, active_gen, sm);
    }
    #[cfg(target_os = "macos")]
    {
        if PENDING_FORCE_LOCAL.swap(false, Ordering::AcqRel)
            && sm.status() == KvmStatus::ActiveRemote
        {
            cancel_outgoing_drag_on_focus_leave(drag_state, sm, active_gen);
            let actions = sm.switch_focus(FocusTarget::Local, Instant::now());
            execute_actions(actions, active_gen, sm);
        }
        let mask = PENDING_DESK_SYNC_HOTKEY_MASK.swap(0, Ordering::AcqRel);
        if mask != 0 {
            for slot in 0..2u32 {
                if (mask & (1u32 << slot)) != 0 {
                    crate::vibe_desk_sync::on_kvm_desk_sync_hotkey(slot);
                }
            }
        }
    }
}

fn run_manager_loop(rx: mpsc::Receiver<ManagerMsg>) {
    let _ = sweep_expired_drop_dirs(
        &default_drop_cache_root(),
        DROP_RETENTION_DURATION,
        SystemTime::now(),
    );
    crate::vibe_p2p::upgrade::ensure_network_change_monitor_started();
    let mut net_rx = crate::vibe_p2p::upgrade::subscribe_network_changes();
    let _ = net_rx.borrow_and_update();

    let mut sm = KvmStateMachine::new(query_logical_displays());
    let mut tap = NativeTapGuard::new();
    let mut drag_state = ControllerDragState::new();
    let mut saved_req: Option<StartRequest> = None;
    let mut reconnect = KvmReconnectBackoff::new();
    let mut active_gen: u64 = 0;
    ACTIVE_SESSION_GEN.store(0, Ordering::Release);
    publish_state(&sm);

    loop {
        drain_critical_native_flags(&mut sm, &mut drag_state, active_gen);

        if net_rx.has_changed().unwrap_or(false) {
            let _ = net_rx.borrow_and_update();
            let now = Instant::now();
            if reconnect.on_wake_or_network_change(now) {
                log::debug!("vibe_kvm: wake/network change detected; accelerating reconnect");
            } else if sm.status() == KvmStatus::ActiveRemote {
                let actions = sm.trigger_proactive_heartbeat(now);
                execute_actions(actions, active_gen, &mut sm);
            }
        }

        let poll = if sm.status() == KvmStatus::ActiveRemote {
            ACTIVE_REMOTE_TICK_POLL
        } else if let Some(rem) = reconnect.remaining(Instant::now()) {
            rem.min(IDLE_TICK_POLL)
        } else {
            IDLE_TICK_POLL
        };

        let msg = match rx.recv_timeout(poll) {
            Ok(m) => Some(m),
            Err(RecvTimeoutError::Timeout) => None,
            Err(RecvTimeoutError::Disconnected) => break,
        };

        let now = Instant::now();
        if let Some(m) = msg {
            match m {
                #[cfg(target_os = "macos")]
                ManagerMsg::Native(ev) => {
                    match ev.kind {
                        crate::platform::macos::MAC_KVM_EVENT_LOCAL_LEFT_DOWN => {
                            sm.on_local_pointer_reset();
                            drag_state.refresh_baseline();
                        }
                        crate::platform::macos::MAC_KVM_EVENT_LOCAL_LEFT_UP => {
                            handle_controller_local_left_mouse_up(
                                &mut sm,
                                &mut drag_state,
                                active_gen,
                            );
                        }
                        crate::platform::macos::MAC_KVM_EVENT_LOCAL_LEFT_DRAG => {
                            handle_controller_local_left_drag(
                                ev,
                                now,
                                &mut sm,
                                &mut drag_state,
                                active_gen,
                            );
                        }
                        crate::platform::macos::MAC_KVM_EVENT_DESK_SYNC_HOTKEY => {
                            crate::vibe_desk_sync::on_kvm_desk_sync_hotkey(ev.button_number as u32);
                        }
                        _ => {
                            if ev.kind == crate::platform::macos::MAC_KVM_EVENT_KEY_DOWN
                                && ev.keycode == VK_ESCAPE
                            {
                                handle_controller_remote_escape_key(
                                    &mut drag_state,
                                    &mut sm,
                                    active_gen,
                                );
                            } else if matches!(
                                ev.kind,
                                crate::platform::macos::MAC_KVM_EVENT_HARD_ESCAPE
                                    | crate::platform::macos::MAC_KVM_EVENT_TAP_DISABLED_FALLBACK
                            ) {
                                cancel_all_drags(
                                    &mut drag_state,
                                    &mut sm,
                                    active_gen,
                                    true,
                                    None,
                                    "drag_cancelled",
                                    true,
                                );
                            }
                            let was_remote = sm.status() == KvmStatus::ActiveRemote;
                            if ev.kind == crate::platform::macos::MAC_KVM_EVENT_TOGGLE_HOTKEY
                                && was_remote
                            {
                                cancel_outgoing_drag_on_focus_leave(
                                    &mut drag_state,
                                    &mut sm,
                                    active_gen,
                                );
                            }
                            let actions = match ev.kind {
                                crate::platform::macos::MAC_KVM_EVENT_MOUSE_MOVE => {
                                    if sm.status() == KvmStatus::ActiveRemote {
                                        sm.on_remote_mouse_move(ev.dx, ev.dy)
                                    } else {
                                        sm.on_local_mouse_move(ev.x, ev.y, ev.dx, ev.dy, now)
                                    }
                                }
                                crate::platform::macos::MAC_KVM_EVENT_MOUSE_DOWN => {
                                    sm.on_remote_mouse_button(ev.button_number, true, ev.flags)
                                }
                                crate::platform::macos::MAC_KVM_EVENT_MOUSE_UP => {
                                    sm.on_remote_mouse_button(ev.button_number, false, ev.flags)
                                }
                                crate::platform::macos::MAC_KVM_EVENT_SCROLL_WHEEL => {
                                    sm.on_remote_scroll(super::scroll::RawMacScrollEvent {
                                        point_delta_x: ev.scroll_delta_x,
                                        point_delta_y: ev.scroll_delta_y,
                                        is_continuous: ev.scroll_is_continuous != 0,
                                        scroll_phase: ev.scroll_phase,
                                        momentum_phase: ev.momentum_phase,
                                        is_direction_inverted: ev.scroll_direction_inverted != 0,
                                    })
                                }
                                crate::platform::macos::MAC_KVM_EVENT_DOCK_SWIPE => {
                                    sm.on_remote_dock_swipe(
                                        super::scroll::RawMacDockSwipeEvent {
                                            motion: ev.gesture_motion,
                                            phase: ev.gesture_phase,
                                            progress: ev.gesture_progress,
                                            velocity_x: ev.gesture_velocity_x,
                                            velocity_y: ev.gesture_velocity_y,
                                            inverted_from_device: ev.gesture_inverted,
                                        },
                                        crate::platform::macos::kvm_os_major_version(),
                                        crate::platform::macos::kvm_is_natural_scrolling_enabled(),
                                    )
                                }
                                crate::platform::macos::MAC_KVM_EVENT_KEY_DOWN => {
                                    sm.on_remote_key_down(ev.keycode)
                                }
                                crate::platform::macos::MAC_KVM_EVENT_KEY_UP => {
                                    sm.on_remote_key_up(ev.keycode)
                                }
                                crate::platform::macos::MAC_KVM_EVENT_FLAGS_CHANGED => {
                                    sm.on_remote_flags_changed(ev.keycode, ev.flags, now)
                                }
                                crate::platform::macos::MAC_KVM_EVENT_HARD_ESCAPE => {
                                    sm.on_hard_escape()
                                }
                                crate::platform::macos::MAC_KVM_EVENT_TOGGLE_HOTKEY => {
                                    sm.on_toggle_hotkey(now)
                                }
                                crate::platform::macos::MAC_KVM_EVENT_TAP_DISABLED_FALLBACK => {
                                    sm.on_tap_disabled_fallback()
                                }
                                crate::platform::macos::MAC_KVM_EVENT_DISPLAYS_RECONFIGURED => {
                                    sm.set_local_displays(query_logical_displays())
                                }
                                _ => Vec::new(),
                            };
                            execute_actions(actions, active_gen, &mut sm);
                            if ev.kind == crate::platform::macos::MAC_KVM_EVENT_MOUSE_UP
                                && ev.button_number == 0
                                && was_remote
                            {
                                handle_controller_remote_left_mouse_up(
                                    &mut drag_state,
                                    &mut sm,
                                    active_gen,
                                );
                            }
                        }
                    }
                }
                ManagerMsg::Session(sev) => match sev {
                    SessionEvent::PeerConnected {
                        gen,
                        peer_name,
                        remote_displays,
                    } if gen == active_gen => {
                        reconnect.mark_connected();
                        drag_state.refresh_baseline();
                        #[cfg(target_os = "macos")]
                        let ds_peer_id = saved_req
                            .as_ref()
                            .map(|r| r.peer_id.clone())
                            .unwrap_or_default();
                        #[cfg(target_os = "macos")]
                        let ds_peer_name = peer_name.clone();
                        let actions = sm.on_connected(peer_name, remote_displays);
                        execute_actions(actions, active_gen, &mut sm);
                        #[cfg(target_os = "macos")]
                        crate::vibe_desk_sync::on_controller_peer_connected(
                            ds_peer_id,
                            ds_peer_name,
                        );
                    }
                    SessionEvent::RemoteDisplaysUpdated {
                        gen,
                        remote_displays,
                    } if gen == active_gen => {
                        let actions = sm.set_remote_displays(remote_displays, now);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                    SessionEvent::KvmControl { gen, ctrl } if gen == active_gen => {
                        match ctrl.union {
                            Some(kvm_control::Union::EdgeReturn(ref ret)) => {
                                handle_controller_peer_edge_return(
                                    ret,
                                    &mut sm,
                                    &mut drag_state,
                                    active_gen,
                                );
                            }
                            Some(kvm_control::Union::DisplaysSnapshot(ref snap)) => {
                                let rects: Vec<DisplayRect> =
                                    snap.displays.iter().map(DisplayRect::from).collect();
                                let actions = sm.set_remote_displays(rects, now);
                                execute_actions(actions, active_gen, &mut sm);
                            }
                            Some(kvm_control::Union::DragCancel(cancel)) => {
                                let reason = if cancel.reason.is_empty() {
                                    "drag_cancelled"
                                } else {
                                    cancel.reason.as_str()
                                };
                                if cancel.drag_id.is_empty() && reason != "drag_cancelled" {
                                    emit_drag_progress(
                                        &mut sm,
                                        active_gen,
                                        Some(KvmDragProgressJson {
                                            drag_id: String::new(),
                                            direction: "incoming".to_owned(),
                                            phase: "error".to_owned(),
                                            file_count: 0,
                                            primary_file_name: String::new(),
                                            bytes_transferred: 0,
                                            total_bytes: 0,
                                            speed_bps: 0,
                                            eager_transfer: false,
                                            error_code: Some(reason.to_owned()),
                                        }),
                                    );
                                } else {
                                    let target = if cancel.drag_id.is_empty() {
                                        None
                                    } else {
                                        Some(cancel.drag_id.as_str())
                                    };
                                    cancel_all_drags(
                                        &mut drag_state,
                                        &mut sm,
                                        active_gen,
                                        false,
                                        target,
                                        reason,
                                        true,
                                    );
                                }
                            }
                            Some(kvm_control::Union::DragReadyId(drag_id)) => {
                                let ready_plan = drag_state
                                    .outgoing
                                    .as_mut()
                                    .filter(|o| o.drag_id == drag_id)
                                    .map(|o| {
                                        if o.eager_transfer {
                                            o.peer_ready = true;
                                        }
                                        (
                                            o.plan.take(),
                                            o.cancel_flag.clone(),
                                            o.eager_transfer,
                                            o.file_count,
                                            o.primary_file_name.clone(),
                                            o.total_bytes,
                                        )
                                    });
                                if let Some((
                                    pending_plan,
                                    cancel_flag,
                                    eager,
                                    file_count,
                                    primary_file_name,
                                    total_bytes,
                                )) = ready_plan
                                {
                                    if let Some(plan) = pending_plan {
                                        emit_drag_progress(
                                            &mut sm,
                                            active_gen,
                                            Some(plan.progress("transferring", 0, 0, None)),
                                        );
                                        spawn_controller_outgoing_sender(
                                            active_gen,
                                            plan,
                                            cancel_flag,
                                        );
                                    } else if eager {
                                        emit_drag_progress(
                                            &mut sm,
                                            active_gen,
                                            Some(KvmDragProgressJson {
                                                drag_id,
                                                direction: "outgoing".to_owned(),
                                                phase: "dragging".to_owned(),
                                                file_count,
                                                primary_file_name,
                                                bytes_transferred: total_bytes,
                                                total_bytes,
                                                speed_bps: 0,
                                                eager_transfer: true,
                                                error_code: None,
                                            }),
                                        );
                                    }
                                }
                            }
                            _ => {}
                        }
                    }
                    SessionEvent::HeartbeatReply { gen, probe_id } if gen == active_gen => {
                        let actions = sm.on_heartbeat_reply(probe_id, now);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                    SessionEvent::RouteUpdated { gen, route } if gen == active_gen => {
                        let actions = sm.set_route(route);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                    SessionEvent::RttUpdated { gen, rtt_ms } if gen == active_gen => {
                        let actions = sm.set_rtt_ms(rtt_ms);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                    SessionEvent::PasswordRequired { gen } if gen == active_gen => {
                        #[cfg(target_os = "macos")]
                        crate::vibe_desk_sync::on_controller_peer_disconnected(false);
                        reconnect.reset();
                        let actions = sm.set_needs_password(true);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                    SessionEvent::SessionError { gen, message } if gen == active_gen => {
                        let will_reconnect = reconnect.should_auto_reconnect()
                            && saved_req.is_some()
                            && !is_fatal_kvm_session_error(&message);
                        #[cfg(target_os = "macos")]
                        crate::vibe_desk_sync::on_controller_peer_disconnected(will_reconnect);
                        cancel_all_drags(
                            &mut drag_state,
                            &mut sm,
                            active_gen,
                            false,
                            None,
                            "drag_cancelled",
                            false,
                        );
                        tap.stop();
                        close_active_session(Some(active_gen));
                        set_active_gen(
                            &mut active_gen,
                            SESSION_GEN_COUNTER.fetch_add(1, Ordering::Relaxed),
                        );
                        if will_reconnect {
                            let delay = reconnect.schedule_next(now);
                            log::info!(
                                "vibe_kvm: transient session error; scheduling auto-reconnect in {}s",
                                delay.as_secs()
                            );
                            let actions = sm.on_reconnecting(Some(message));
                            execute_actions(actions, active_gen, &mut sm);
                        } else {
                            reconnect.reset();
                            saved_req = None;
                            let actions = sm.on_error("session_error", message);
                            execute_actions(actions, active_gen, &mut sm);
                        }
                    }
                    SessionEvent::PeerUnsupported { gen, peer_version } if gen == active_gen => {
                        #[cfg(target_os = "macos")]
                        crate::vibe_desk_sync::on_controller_peer_disconnected(false);
                        cancel_all_drags(
                            &mut drag_state,
                            &mut sm,
                            active_gen,
                            false,
                            None,
                            "drag_cancelled",
                            false,
                        );
                        tap.stop();
                        close_active_session(Some(active_gen));
                        set_active_gen(
                            &mut active_gen,
                            SESSION_GEN_COUNTER.fetch_add(1, Ordering::Relaxed),
                        );
                        reconnect.reset();
                        saved_req = None;
                        let version_trimmed = peer_version.trim();
                        let diag = if version_trimmed.is_empty() {
                            "Peer does not support Input Share (requires VibeRemote >= 1.5.29)"
                                .to_owned()
                        } else {
                            format!(
                                "Peer version {version_trimmed} does not support Input Share (requires VibeRemote >= 1.5.29)"
                            )
                        };
                        log::warn!("vibe_kvm: {diag}");
                        let actions = sm.on_error("peer_unsupported", diag);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                    SessionEvent::Disconnected { gen } if gen == active_gen => {
                        let will_reconnect =
                            reconnect.should_auto_reconnect() && saved_req.is_some();
                        #[cfg(target_os = "macos")]
                        crate::vibe_desk_sync::on_controller_peer_disconnected(will_reconnect);
                        cancel_all_drags(
                            &mut drag_state,
                            &mut sm,
                            active_gen,
                            false,
                            None,
                            "drag_cancelled",
                            false,
                        );
                        tap.stop();
                        close_active_session(Some(active_gen));
                        set_active_gen(
                            &mut active_gen,
                            SESSION_GEN_COUNTER.fetch_add(1, Ordering::Relaxed),
                        );
                        if will_reconnect {
                            let delay = reconnect.schedule_next(now);
                            log::info!(
                                "vibe_kvm: peer disconnected unexpectedly; scheduling auto-reconnect in {}s",
                                delay.as_secs()
                            );
                            let actions = sm.on_reconnecting(None);
                            execute_actions(actions, active_gen, &mut sm);
                        } else {
                            reconnect.reset();
                            saved_req = None;
                            let actions = sm.on_disconnected(None);
                            execute_actions(actions, active_gen, &mut sm);
                        }
                    }
                    _ => {}
                },
                ManagerMsg::Start(req) => {
                    reconnect.reset();
                    saved_req = None;
                    let peer_id = req.peer_id.trim().to_owned();
                    if peer_id.is_empty() {
                        let actions = sm.on_error("invalid_peer_id", "Peer ID is empty".to_owned());
                        execute_actions(actions, active_gen, &mut sm);
                        continue;
                    }

                    cancel_all_drags(
                        &mut drag_state,
                        &mut sm,
                        active_gen,
                        true,
                        None,
                        "drag_cancelled",
                        false,
                    );
                    close_active_session(None);

                    #[cfg(target_os = "macos")]
                    if !crate::platform::macos::kvm_has_accessibility_permission() {
                        tap.stop();
                        let actions = sm.on_error(
                            "accessibility_permission_required",
                            "Accessibility permission is required for Input Share".to_owned(),
                        );
                        execute_actions(actions, active_gen, &mut sm);
                        continue;
                    }

                    if !tap.start() {
                        let actions = sm.on_error(
                            "event_tap_failed",
                            "Failed to start macOS CGEventTap".to_owned(),
                        );
                        execute_actions(actions, active_gen, &mut sm);
                        continue;
                    }

                    drag_state.enabled = is_drag_drop_enabled_in_config();
                    CTRL_DRAG_ENABLED.store(drag_state.enabled, Ordering::Release);
                    #[cfg(target_os = "macos")]
                    crate::platform::macos::kvm_tap_set_drag_drop_enabled(drag_state.enabled);
                    drag_state.refresh_baseline();
                    let _ = sweep_expired_drop_dirs(
                        &default_drop_cache_root(),
                        DROP_RETENTION_DURATION,
                        SystemTime::now(),
                    );

                    let layout = match req.layout.clone() {
                        Some(l) => {
                            let s = l.sanitized();
                            save_layout_for_peer(&peer_id, &s);
                            s
                        }
                        None => load_layout_for_peer(&peer_id),
                    };
                    let local_displays = query_logical_displays();
                    set_active_gen(
                        &mut active_gen,
                        SESSION_GEN_COUNTER.fetch_add(1, Ordering::Relaxed),
                    );
                    let actions = sm.start_connecting(
                        peer_id.clone(),
                        req.peer_name.clone(),
                        layout,
                        local_displays,
                    );
                    execute_actions(actions, active_gen, &mut sm);

                    let clean_req = StartRequest { peer_id, ..req };
                    saved_req = Some(clean_req.clone());
                    reconnect.mark_dialing();
                    spawn_headless_kvm_session(&clean_req, active_gen);
                }
                ManagerMsg::Stop(ack) => {
                    #[cfg(target_os = "macos")]
                    crate::vibe_desk_sync::on_controller_peer_disconnected(false);
                    reconnect.reset();
                    saved_req = None;
                    cancel_all_drags(
                        &mut drag_state,
                        &mut sm,
                        active_gen,
                        true,
                        None,
                        "drag_cancelled",
                        false,
                    );
                    let actions = sm.stop();
                    execute_actions(actions, active_gen, &mut sm);
                    set_active_gen(
                        &mut active_gen,
                        SESSION_GEN_COUNTER.fetch_add(1, Ordering::Relaxed),
                    );
                    tap.stop();
                    close_active_session(None);
                    if let Some(ack) = ack {
                        let _ = ack.try_send(());
                    }
                }
                ManagerMsg::Pause => {
                    cancel_all_drags(
                        &mut drag_state,
                        &mut sm,
                        active_gen,
                        true,
                        None,
                        "drag_cancelled",
                        true,
                    );
                    let actions = sm.pause();
                    execute_actions(actions, active_gen, &mut sm);
                }
                ManagerMsg::Resume => {
                    drag_state.refresh_baseline();
                    let actions = sm.resume();
                    execute_actions(actions, active_gen, &mut sm);
                }
                ManagerMsg::SwitchFocus(target) => {
                    let was_remote = sm.status() == KvmStatus::ActiveRemote;
                    if was_remote && matches!(target, FocusTarget::Toggle | FocusTarget::Local) {
                        cancel_outgoing_drag_on_focus_leave(&mut drag_state, &mut sm, active_gen);
                    }
                    let actions = sm.switch_focus(target, now);
                    execute_actions(actions, active_gen, &mut sm);
                }
                ManagerMsg::UpdateLayout { peer_id, layout } => {
                    let sanitized = layout.sanitized();
                    let target_peer = peer_id
                        .filter(|p| !p.trim().is_empty())
                        .unwrap_or_else(|| sm.peer_id().to_owned());
                    if !target_peer.is_empty() {
                        save_layout_for_peer(&target_peer, &sanitized);
                    }
                    if target_peer.is_empty() || target_peer == sm.peer_id() {
                        let was_remote = sm.status() == KvmStatus::ActiveRemote;
                        let actions = sm.update_layout(sanitized);
                        if was_remote && sm.status() != KvmStatus::ActiveRemote {
                            cancel_outgoing_drag_on_focus_leave(
                                &mut drag_state,
                                &mut sm,
                                active_gen,
                            );
                        }
                        execute_actions(actions, active_gen, &mut sm);
                    }
                }
                ManagerMsg::LoginPassword { password, remember } => {
                    if remember {
                        if let Some(ref mut req) = saved_req {
                            req.password = password.clone();
                        }
                    }
                    let sess_opt = {
                        let guard = ACTIVE_SESSION.read().unwrap_or_else(|e| e.into_inner());
                        guard
                            .as_ref()
                            .filter(|(gen, _)| *gen == active_gen)
                            .map(|(_, s)| s.clone())
                    };
                    if let Some(sess) = sess_opt {
                        sess.login(String::new(), String::new(), password, remember);
                        let actions = sm.set_needs_password(false);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                }
                ManagerMsg::CancelDrag(raw_id) => {
                    let trimmed = raw_id.trim();
                    let target = if trimmed.is_empty() {
                        None
                    } else {
                        Some(trimmed)
                    };
                    cancel_all_drags(
                        &mut drag_state,
                        &mut sm,
                        active_gen,
                        true,
                        target,
                        "drag_cancelled",
                        true,
                    );
                }
                ManagerMsg::SetDragDropEnabled(enabled) => {
                    drag_state.enabled = enabled;
                    CTRL_DRAG_ENABLED.store(enabled, Ordering::Release);
                    #[cfg(target_os = "macos")]
                    crate::platform::macos::kvm_tap_set_drag_drop_enabled(enabled);
                    if !enabled {
                        cancel_all_drags(
                            &mut drag_state,
                            &mut sm,
                            active_gen,
                            true,
                            None,
                            "drag_cancelled",
                            true,
                        );
                    }
                }
                ManagerMsg::DragProgress { gen, progress } if gen == active_gen => {
                    if progress.direction == "incoming"
                        || drag_state
                            .outgoing
                            .as_ref()
                            .is_some_and(|o| o.drag_id == progress.drag_id)
                    {
                        emit_drag_progress(&mut sm, active_gen, Some(progress));
                    }
                }
                ManagerMsg::RefreshPasteboardBaseline => {
                    drag_state.refresh_baseline();
                }
                ManagerMsg::NetworkOrWakeChanged => {
                    let _ = net_rx.borrow_and_update();
                    if reconnect.on_wake_or_network_change(now) {
                        log::debug!(
                            "vibe_kvm: wake/network change accelerated background reconnect"
                        );
                    } else if sm.status() == KvmStatus::ActiveRemote {
                        let actions = sm.trigger_proactive_heartbeat(now);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                }
                #[cfg(target_os = "macos")]
                ManagerMsg::ForceLocalFocusForLock(reply_tx) => {
                    if sm.status() == KvmStatus::ActiveRemote {
                        cancel_outgoing_drag_on_focus_leave(&mut drag_state, &mut sm, active_gen);
                        let actions = sm.switch_focus(FocusTarget::Local, now);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                    let _ = reply_tx.send(());
                }
                ManagerMsg::OutgoingDragDone {
                    gen,
                    drag_id,
                    ok,
                    error_code,
                } if gen == active_gen => {
                    let matches = drag_state
                        .outgoing
                        .as_ref()
                        .is_some_and(|o| o.drag_id == drag_id);
                    if matches {
                        if let Some(out) = drag_state.outgoing.take() {
                            if !ok {
                                let code = error_code.unwrap_or_else(|| "drag_failed".to_owned());
                                let phase = if code == "drag_cancelled" {
                                    "cancelled"
                                } else {
                                    "error"
                                };
                                emit_drag_progress(
                                    &mut sm,
                                    active_gen,
                                    Some(KvmDragProgressJson {
                                        drag_id: out.drag_id,
                                        direction: "outgoing".to_owned(),
                                        phase: phase.to_owned(),
                                        file_count: out.file_count,
                                        primary_file_name: out.primary_file_name,
                                        bytes_transferred: 0,
                                        total_bytes: out.total_bytes,
                                        speed_bps: 0,
                                        eager_transfer: out.eager_transfer,
                                        error_code: Some(code),
                                    }),
                                );
                            } else if !out.eager_transfer {
                                emit_drag_progress(
                                    &mut sm,
                                    active_gen,
                                    Some(KvmDragProgressJson {
                                        drag_id: out.drag_id,
                                        direction: "outgoing".to_owned(),
                                        phase: "completed".to_owned(),
                                        file_count: out.file_count,
                                        primary_file_name: out.primary_file_name,
                                        bytes_transferred: out.total_bytes,
                                        total_bytes: out.total_bytes,
                                        speed_bps: 0,
                                        eager_transfer: false,
                                        error_code: None,
                                    }),
                                );
                            } else {
                                // Keep outgoing record alive until DragReadyId or next drag/cancel
                                // so `Esc` / `kvm_cancel_drag` can still cancel the active drag on peer.
                                drag_state.outgoing = Some(out);
                            }
                        }
                    }
                }
                _ => {}
            }
        }

        drain_critical_native_flags(&mut sm, &mut drag_state, active_gen);
        let tick_now = Instant::now();
        if reconnect.take_due(tick_now) {
            if let Some(req) = saved_req.clone() {
                #[cfg(target_os = "macos")]
                let perm_ok = crate::platform::macos::kvm_has_accessibility_permission();
                #[cfg(not(target_os = "macos"))]
                let perm_ok = true;

                if !perm_ok {
                    #[cfg(target_os = "macos")]
                    crate::vibe_desk_sync::on_controller_peer_disconnected(false);
                    reconnect.reset();
                    saved_req = None;
                    tap.stop();
                    let actions = sm.on_error(
                        "accessibility_permission_required",
                        "Accessibility permission is required for Input Share".to_owned(),
                    );
                    execute_actions(actions, active_gen, &mut sm);
                } else if !tap.start() {
                    #[cfg(target_os = "macos")]
                    crate::vibe_desk_sync::on_controller_peer_disconnected(false);
                    reconnect.reset();
                    saved_req = None;
                    let actions = sm.on_error(
                        "event_tap_failed",
                        "Failed to start macOS CGEventTap".to_owned(),
                    );
                    execute_actions(actions, active_gen, &mut sm);
                } else {
                    drag_state.enabled = is_drag_drop_enabled_in_config();
                    CTRL_DRAG_ENABLED.store(drag_state.enabled, Ordering::Release);
                    #[cfg(target_os = "macos")]
                    crate::platform::macos::kvm_tap_set_drag_drop_enabled(drag_state.enabled);
                    drag_state.refresh_baseline();
                    let local_displays = query_logical_displays();
                    let disp_actions = sm.set_local_displays(local_displays);
                    execute_actions(disp_actions, active_gen, &mut sm);

                    close_active_session(None);
                    set_active_gen(
                        &mut active_gen,
                        SESSION_GEN_COUNTER.fetch_add(1, Ordering::Relaxed),
                    );
                    log::info!("vibe_kvm: executing scheduled background auto-reconnect");
                    spawn_headless_kvm_session(&req, active_gen);
                }
            } else {
                reconnect.reset();
            }
        }
        let was_remote = sm.status() == KvmStatus::ActiveRemote;
        let tick_actions = sm.on_tick(Instant::now());
        if !tick_actions.is_empty() {
            execute_actions(tick_actions, active_gen, &mut sm);
            if was_remote && sm.status() != KvmStatus::ActiveRemote {
                cancel_all_drags(
                    &mut drag_state,
                    &mut sm,
                    active_gen,
                    false,
                    None,
                    "drag_cancelled",
                    true,
                );
            }
        }
    }
}

pub fn get_state_json() -> String {
    if MANAGER_TX.get().is_none() {
        let sm = KvmStateMachine::new(query_logical_displays());
        return sm.snapshot().to_json_string();
    }
    LATEST_STATE_JSON
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone()
}

pub fn get_local_displays_json() -> String {
    let displays: Vec<KvmDisplayJson> = query_logical_displays()
        .iter()
        .map(KvmDisplayJson::from)
        .collect();
    serde_json::to_string(&displays).unwrap_or_else(|_| "[]".to_owned())
}

pub fn cmd_start(raw: &str) {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return;
    }
    let req = serde_json::from_str::<StartRequest>(trimmed).unwrap_or_else(|_| StartRequest {
        peer_id: trimmed.to_owned(),
        peer_name: String::new(),
        password: String::new(),
        force_relay: false,
        layout: None,
    });
    let _ = ensure_manager().send(ManagerMsg::Start(req));
}

pub fn cmd_stop() {
    if let Some(tx) = MANAGER_TX.get() {
        let _ = tx.send(ManagerMsg::Stop(None));
    }
}

pub fn cmd_stop_blocking(timeout: Duration) {
    let Some(tx) = MANAGER_TX.get() else {
        return;
    };
    let (ack_tx, ack_rx) = mpsc::sync_channel::<()>(1);
    if tx.try_send(ManagerMsg::Stop(Some(ack_tx))).is_ok() && ack_rx.recv_timeout(timeout).is_ok() {
        return;
    }
    #[cfg(target_os = "macos")]
    crate::platform::macos::kvm_tap_stop();
}

pub fn cmd_pause() {
    if let Some(tx) = MANAGER_TX.get() {
        let _ = tx.send(ManagerMsg::Pause);
    }
}

pub fn cmd_resume() {
    if let Some(tx) = MANAGER_TX.get() {
        let _ = tx.send(ManagerMsg::Resume);
    }
}

pub fn cmd_switch_focus(raw: &str) {
    let target = match raw.trim().to_ascii_lowercase().as_str() {
        "local" => FocusTarget::Local,
        "remote" => FocusTarget::Remote,
        _ => FocusTarget::Toggle,
    };
    if let Some(tx) = MANAGER_TX.get() {
        let _ = tx.send(ManagerMsg::SwitchFocus(target));
    }
}

pub fn cmd_update_layout(raw: &str) {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return;
    }
    match serde_json::from_str::<UpdateLayoutPayload>(trimmed) {
        Ok(payload) => {
            if let Some(tx) = MANAGER_TX.get() {
                let _ = tx.send(ManagerMsg::UpdateLayout {
                    peer_id: payload.peer_id,
                    layout: payload.layout,
                });
            } else if let Some(peer_id) = payload.peer_id {
                save_layout_for_peer(&peer_id, &payload.layout.sanitized());
            }
        }
        Err(err) => {
            log::warn!("Invalid kvm_update_layout payload: {err}");
        }
    }
}

pub fn cmd_login_password(raw: &str) {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return;
    }
    let payload = serde_json::from_str::<LoginPasswordPayload>(trimmed).unwrap_or_else(|_| {
        LoginPasswordPayload {
            password: trimmed.to_owned(),
            remember: true,
        }
    });
    if let Some(tx) = MANAGER_TX.get() {
        let _ = tx.send(ManagerMsg::LoginPassword {
            password: payload.password,
            remember: payload.remember,
        });
    }
}

pub fn cmd_cancel_drag(raw: &str) {
    if let Some(tx) = MANAGER_TX.get() {
        let _ = tx.send(ManagerMsg::CancelDrag(raw.trim().to_owned()));
    } else {
        #[cfg(target_os = "macos")]
        crate::platform::macos::kvm_drag_cancel_session(raw.trim());
    }
}

pub fn cmd_set_drag_drop(raw: &str) {
    let enabled = raw.trim() != "N";
    CTRL_DRAG_ENABLED.store(enabled, Ordering::Release);
    LocalConfig::set_option(
        keys::OPTION_VIBE_KVM_DRAG_DROP.to_owned(),
        if enabled { "Y" } else { "N" }.to_owned(),
    );
    #[cfg(target_os = "macos")]
    crate::platform::macos::kvm_tap_set_drag_drop_enabled(enabled);
    if let Some(tx) = MANAGER_TX.get() {
        let _ = tx.send(ManagerMsg::SetDragDropEnabled(enabled));
    }
}

#[cfg(target_os = "macos")]
pub fn send_desk_sync_message(msg: Message) -> bool {
    let active_gen = ACTIVE_SESSION_GEN.load(Ordering::Acquire);
    if active_gen == 0 {
        return false;
    }
    try_send_to_active_session(active_gen, msg)
}

/// Deterministically forces `ActiveRemote -> ActiveLocal` (restoring cursor association, stopping
/// `CGEventTap` swallowing, and sending `LeaveRemote`) before executing a local lock screen.
#[cfg(target_os = "macos")]
pub fn ensure_local_focus_for_desk_sync() {
    let Some(tx) = MANAGER_TX.get() else {
        return;
    };
    let (reply_tx, reply_rx) = mpsc::sync_channel::<()>(1);
    if tx
        .try_send(ManagerMsg::ForceLocalFocusForLock(reply_tx))
        .is_ok()
    {
        if reply_rx
            .recv_timeout(Duration::from_millis(120))
            .is_ok()
        {
            return;
        }
    } else {
        PENDING_FORCE_LOCAL.store(true, Ordering::Release);
    }
    // Safety fallback: never allow lock screen to proceed while cursor is hidden or input swallowed.
    crate::platform::macos::kvm_tap_set_mode_local(0.0, 0.0, false);
}

#[cfg(not(target_os = "ios"))]
pub fn has_connected_session() -> bool {
    let guard = ACTIVE_SESSION.read().unwrap_or_else(|e| e.into_inner());
    match guard.as_ref() {
        Some((_, s)) => {
            s.connection_round_state
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .is_connected()
                && s.is_default()
        }
        None => false,
    }
}

#[cfg(not(target_os = "ios"))]
pub fn is_text_clipboard_required() -> bool {
    let guard = ACTIVE_SESSION.read().unwrap_or_else(|e| e.into_inner());
    match guard.as_ref() {
        Some((_, s)) => {
            s.connection_round_state
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .is_connected()
                && s.is_default()
                && s.is_text_clipboard_required()
        }
        None => false,
    }
}

#[cfg(feature = "unix-file-copy-paste")]
pub fn is_file_clipboard_required() -> bool {
    let guard = ACTIVE_SESSION.read().unwrap_or_else(|e| e.into_inner());
    match guard.as_ref() {
        Some((_, s)) => {
            s.connection_round_state
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .is_connected()
                && s.is_default()
                && s.is_file_clipboard_required()
        }
        None => false,
    }
}

#[cfg(not(target_os = "ios"))]
pub fn forward_clipboard_msg(msg: &Message, is_file: bool, except_session_id: Option<u64>) {
    let sess = {
        let guard = ACTIVE_SESSION.read().unwrap_or_else(|e| e.into_inner());
        guard.as_ref().map(|(_, s)| s.clone())
    };
    let Some(s) = sess else {
        return;
    };
    if !s
        .connection_round_state
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .is_connected()
    {
        return;
    }
    if let Some(except_id) = except_session_id {
        if s.lc.read().unwrap_or_else(|e| e.into_inner()).session_id == except_id {
            return;
        }
    }
    #[cfg(feature = "unix-file-copy-paste")]
    if is_file {
        let ver = s.lc.read().unwrap_or_else(|e| e.into_inner()).version;
        if crate::is_support_file_copy_paste_num(ver) && s.is_file_clipboard_required() {
            s.send(Data::Message(msg.clone()));
        }
        return;
    }
    #[cfg(not(feature = "unix-file-copy-paste"))]
    let _ = is_file;

    if s.is_text_clipboard_required() {
        if let Some(message::Union::MultiClipboards(multi_clipboards)) = &msg.union {
            let pi = s
                .ui_handler
                .peer_info
                .read()
                .unwrap_or_else(|e| e.into_inner());
            if let Some(msg_out) = crate::clipboard::get_msg_if_not_support_multi_clip(
                &pi.version,
                &pi.platform,
                multi_clipboards,
            ) {
                s.send(Data::Message(msg_out));
                return;
            }
        }
        s.send(Data::Message(msg.clone()));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classify_route_and_stage2_hot_swap_route_update_emits_state() {
        assert_eq!(classify_route(false, "Relay"), "relay");
        assert_eq!(classify_route(true, "LAN/UDP"), "lan");
        assert_eq!(classify_route(true, "P2P/UDP"), "p2p");
        assert_eq!(classify_route(true, ""), "p2p");

        let mut sm = KvmStateMachine::new(Vec::new());
        let initial = sm.set_route(classify_route(false, "Relay"));
        assert_eq!(initial.len(), 1);
        assert!(matches!(initial[0], KvmAction::EmitState));
        assert_eq!(sm.snapshot().route, "relay");

        // Stage 2 P2P hot-swap arrives via QualityStatus(transport_direct=Some(true), ...).
        let qs = QualityStatus {
            transport_direct: Some(true),
            transport_stream_type: Some("P2P/UDP".to_owned()),
            ..Default::default()
        };
        let upgraded_route = classify_route(
            qs.transport_direct.unwrap(),
            qs.transport_stream_type.as_deref().unwrap_or(""),
        );
        let actions = sm.set_route(upgraded_route);
        assert_eq!(actions.len(), 1);
        assert!(matches!(actions[0], KvmAction::EmitState));
        assert_eq!(sm.snapshot().route, "p2p");
        assert!(sm.snapshot().to_json_string().contains("\"route\":\"p2p\""));

        // Duplicate route update does not emit redundant state.
        assert!(sm.set_route("p2p".to_owned()).is_empty());
    }

    #[test]
    fn msgbox_ignores_non_fatal_error_toasts_and_only_emits_for_fatal_error() {
        assert!(classify_msgbox_event(
            7,
            "vibe-clip-file-toast-error",
            "",
            "vibe_clip_file_paste_failed"
        )
        .is_none());
        assert!(classify_msgbox_event(7, "custom-error", "Privacy mode", "Unsupported").is_none());
        assert!(classify_msgbox_event(7, "elevation-error", "Elevation Error", "Denied").is_none());

        assert!(matches!(
            classify_msgbox_event(7, "input-password", "Password Required", ""),
            Some(SessionEvent::PasswordRequired { gen: 7 })
        ));
        assert!(matches!(
            classify_msgbox_event(7, "re-input-password", "Wrong password", "Retry?"),
            Some(SessionEvent::PasswordRequired { gen: 7 })
        ));
        match classify_msgbox_event(7, "error", "Connection Error", "Reset by the peer") {
            Some(SessionEvent::SessionError { gen: 7, message }) => {
                assert_eq!(message, "Connection Error: Reset by the peer");
            }
            other => panic!("expected fatal SessionError, got {other:?}"),
        }
    }

    #[test]
    fn eager_outgoing_drag_completes_on_left_mouse_up_and_cancels_on_early_release() {
        let mut sm = KvmStateMachine::new(Vec::new());
        let mut drag_state = ControllerDragState::new();

        // Case 1: peer_ready == true + LeftMouseUp => completed & cleared so later Esc does not misfire.
        let cancel_ok = Arc::new(AtomicBool::new(false));
        drag_state.outgoing = Some(ControllerOutgoingDrag {
            drag_id: "eager_ready_0001".to_owned(),
            plan: None,
            cancel_flag: cancel_ok.clone(),
            eager_transfer: true,
            peer_ready: true,
            file_count: 1,
            primary_file_name: "shot.png".to_owned(),
            total_bytes: 2048,
        });
        handle_controller_remote_left_mouse_up(&mut drag_state, &mut sm, 0);
        assert!(drag_state.outgoing.is_none());
        assert!(!cancel_ok.load(Ordering::Acquire));
        let prog = sm.snapshot().drag_progress.expect("expected completed progress");
        assert_eq!(prog.phase, "completed");
        assert_eq!(prog.bytes_transferred, 2048);
        assert!(prog.error_code.is_none());

        // Case 2: peer_ready == false + early LeftMouseUp => cancelled immediately + cancel_flag set.
        let cancel_early = Arc::new(AtomicBool::new(false));
        drag_state.outgoing = Some(ControllerOutgoingDrag {
            drag_id: "eager_early_0002".to_owned(),
            plan: None,
            cancel_flag: cancel_early.clone(),
            eager_transfer: true,
            peer_ready: false,
            file_count: 1,
            primary_file_name: "big40mb.zip".to_owned(),
            total_bytes: 40 * 1024 * 1024,
        });
        handle_controller_remote_left_mouse_up(&mut drag_state, &mut sm, 0);
        assert!(drag_state.outgoing.is_none());
        assert!(cancel_early.load(Ordering::Acquire));
        let prog2 = sm.snapshot().drag_progress.expect("expected cancelled progress");
        assert_eq!(prog2.phase, "cancelled");
        assert_eq!(prog2.error_code.as_deref(), Some("drag_cancelled"));

        // Case 3: Focus leave while eager drag active cancels & clears outgoing drag.
        let cancel_leave = Arc::new(AtomicBool::new(false));
        drag_state.outgoing = Some(ControllerOutgoingDrag {
            drag_id: "eager_leave_0003".to_owned(),
            plan: None,
            cancel_flag: cancel_leave.clone(),
            eager_transfer: true,
            peer_ready: true,
            file_count: 1,
            primary_file_name: "doc.pdf".to_owned(),
            total_bytes: 1024,
        });
        cancel_outgoing_drag_on_focus_leave(&mut drag_state, &mut sm, 0);
        assert!(drag_state.outgoing.is_none());
        assert!(cancel_leave.load(Ordering::Acquire));
    }

    lazy_static::lazy_static! {
        static ref CTRL_DRAG_TEST_LOCK: Mutex<()> = Mutex::new(());
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn controller_local_drag_ignored_while_incoming_drag_active() {
        let _guard = CTRL_DRAG_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let displays = vec![DisplayRect {
            display_id: 1,
            x: 0,
            y: 0,
            width: 1920,
            height: 1080,
            is_primary: true,
        }];
        let mut sm = KvmStateMachine::new(displays.clone());
        let _ = sm.start_connecting(
            "peer1".to_owned(),
            "MBP".to_owned(),
            KvmLayoutConfig::default(),
            displays,
        );
        let _ = sm.on_connected("MBP".to_owned(), Vec::new());
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);

        *CTRL_INCOMING_TRACK.lock().unwrap() = Some(CtrlIncomingTrack {
            drag_id: "ctrl_in_guard_01".to_owned(),
            eager_transfer: true,
            completed: false,
            delivered: false,
            native_started: false,
            launch_pos: None,
        });

        let mut drag_state = ControllerDragState::new();
        drag_state.enabled = true;
        drag_state.baseline_change_count = -1;

        let ev = crate::platform::macos::MacKvmEvent {
            kind: crate::platform::macos::MAC_KVM_EVENT_LOCAL_LEFT_DRAG,
            x: 1919,
            y: 540,
            dx: 25,
            dy: 0,
            ..Default::default()
        };
        handle_controller_local_left_drag(ev, Instant::now(), &mut sm, &mut drag_state, 0);

        // Must stay ActiveLocal and preserve the active incoming drag without self-interception.
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        assert!(CTRL_INCOMING_TRACK.lock().unwrap().is_some());
        assert!(drag_state.outgoing.is_none());

        *CTRL_INCOMING_TRACK.lock().unwrap() = None;
    }

    #[test]
    fn ctrl_drag_io_worker_offloads_start_and_chunks_fifo_and_enforces_overflow_cap() {
        let _guard = CTRL_DRAG_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let test_gen = 880_001u64;
        ACTIVE_SESSION_GEN.store(test_gen, Ordering::Release);
        CTRL_DRAG_ENABLED.store(true, Ordering::Release);
        *CTRL_INCOMING_TRACK.lock().unwrap() = None;

        // 1) Route DragStart + 2 FIFO DragChunks via KvmUiHandler::on_kvm_control (never touches MANAGER_TX).
        let drag_id = format!("ctrl_io_{}", uuid::Uuid::new_v4().simple());
        let drop_dir = default_drop_cache_root().join(&drag_id);
        let handler = KvmUiHandler::new(test_gen);

        let mut start_ctrl = KvmControl::new();
        start_ctrl.union = Some(kvm_control::Union::DragStart(
            base::message_proto::KvmDragStart {
                drag_id: drag_id.clone(),
                files: vec![base::message_proto::KvmDragFileMeta {
                    file_index: 0,
                    sanitized_name: "streamed.txt".to_owned(),
                    size_bytes: 11,
                    is_dir: false,
                    ..Default::default()
                }],
                eager_transfer: true,
                ..Default::default()
            },
        ));
        handler.on_kvm_control(start_ctrl);

        let mut ch1_ctrl = KvmControl::new();
        ch1_ctrl.union = Some(kvm_control::Union::DragChunk(
            base::message_proto::KvmDragChunk {
                drag_id: drag_id.clone(),
                file_index: 0,
                offset: 0,
                data: b"hello ".to_vec().into(),
                eof: false,
                ..Default::default()
            },
        ));
        handler.on_kvm_control(ch1_ctrl);

        let mut ch2_ctrl = KvmControl::new();
        ch2_ctrl.union = Some(kvm_control::Union::DragChunk(
            base::message_proto::KvmDragChunk {
                drag_id: drag_id.clone(),
                file_index: 0,
                offset: 6,
                data: b"world".to_vec().into(),
                eof: true,
                ..Default::default()
            },
        ));
        handler.on_kvm_control(ch2_ctrl);

        let staged = drop_dir.join("streamed.txt");
        for _ in 0..100 {
            let done = CTRL_INCOMING_TRACK
                .lock()
                .unwrap()
                .as_ref()
                .is_some_and(|t| t.drag_id == drag_id && t.completed);
            if done && staged.is_file() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(std::fs::read(&staged).unwrap(), b"hello world");
        assert!(CTRL_INCOMING_TRACK
            .lock()
            .unwrap()
            .as_ref()
            .is_some_and(|t| t.drag_id == drag_id && t.completed));

        // 2) Overflow cap MAX_PENDING_CTRL_DRAG_CHUNKS immediately cancels the drag without bloating queue.
        PENDING_CTRL_DRAG_CHUNKS.store(MAX_PENDING_CTRL_DRAG_CHUNKS, Ordering::Release);
        enqueue_ctrl_drag_chunk(
            test_gen,
            base::message_proto::KvmDragChunk {
                drag_id: drag_id.clone(),
                file_index: 0,
                offset: 0,
                data: b"x".to_vec().into(),
                eof: false,
                ..Default::default()
            },
        );
        // Reset synthetic pending counter before waiting for worker cleanup.
        PENDING_CTRL_DRAG_CHUNKS.store(0, Ordering::Release);
        for _ in 0..100 {
            if !drop_dir.exists() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(!drop_dir.exists(), "overflow cancel must delete staged dir");
        assert!(CTRL_INCOMING_TRACK.lock().unwrap().is_none());
    }

    #[test]
    fn local_left_mouse_up_cancels_incomplete_eager_incoming_only() {
        let _guard = CTRL_DRAG_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let mut sm = KvmStateMachine::new(Vec::new());
        let mut drag_state = ControllerDragState::new();

        // 1) Incomplete Direction-2 eager incoming drag => LOCAL_LEFT_UP cancels it immediately.
        *CTRL_INCOMING_TRACK.lock().unwrap() = Some(CtrlIncomingTrack {
            drag_id: "eager_in_early_01".to_owned(),
            eager_transfer: true,
            completed: false,
            delivered: false,
            native_started: false,
            launch_pos: None,
        });
        handle_controller_local_left_mouse_up(&mut sm, &mut drag_state, 0);
        assert!(CTRL_INCOMING_TRACK.lock().unwrap().is_none());
        let prog = sm.snapshot().drag_progress.expect("expected cancelled progress");
        assert_eq!(prog.drag_id, "eager_in_early_01");
        assert_eq!(prog.direction, "incoming");
        assert_eq!(prog.phase, "cancelled");
        assert_eq!(prog.error_code.as_deref(), Some("drag_cancelled"));

        // 2) Already-completed eager incoming drag (NSDraggingSession running) => MUST NOT cancel.
        *CTRL_INCOMING_TRACK.lock().unwrap() = Some(CtrlIncomingTrack {
            drag_id: "eager_in_done_02".to_owned(),
            eager_transfer: true,
            completed: true,
            delivered: false,
            native_started: true,
            launch_pos: Some((1917.0, 540.0)),
        });
        handle_controller_local_left_mouse_up(&mut sm, &mut drag_state, 0);
        assert!(CTRL_INCOMING_TRACK
            .lock()
            .unwrap()
            .as_ref()
            .is_some_and(|t| t.drag_id == "eager_in_done_02"));

        // 3) Promise incoming drag (eager_transfer == false) => MUST NOT cancel on LOCAL_LEFT_UP.
        *CTRL_INCOMING_TRACK.lock().unwrap() = Some(CtrlIncomingTrack {
            drag_id: "prom_in_active_03".to_owned(),
            eager_transfer: false,
            completed: false,
            delivered: false,
            native_started: true,
            launch_pos: Some((1917.0, 540.0)),
        });
        handle_controller_local_left_mouse_up(&mut sm, &mut drag_state, 0);
        assert!(CTRL_INCOMING_TRACK
            .lock()
            .unwrap()
            .as_ref()
            .is_some_and(|t| t.drag_id == "prom_in_active_03"));

        *CTRL_INCOMING_TRACK.lock().unwrap() = None;
    }

    #[test]
    fn remote_escape_preserves_already_dropped_promise_transfer_but_cancels_pre_drop_drags() {
        let mut sm = KvmStateMachine::new(Vec::new());
        let mut drag_state = ControllerDragState::new();

        // 1) Already-dropped streaming Promise outgoing drag (eager == false, plan == None):
        //    pressing Esc in remote Vim/Cursor must NOT kill the background upload.
        let promise_cancel = Arc::new(AtomicBool::new(false));
        drag_state.outgoing = Some(ControllerOutgoingDrag {
            drag_id: "promise_stream_01".to_owned(),
            plan: None,
            cancel_flag: promise_cancel.clone(),
            eager_transfer: false,
            peer_ready: false,
            file_count: 1,
            primary_file_name: "video.mov".to_owned(),
            total_bytes: 120 * 1024 * 1024,
        });
        handle_controller_remote_escape_key(&mut drag_state, &mut sm, 0);
        assert!(drag_state.outgoing.is_some());
        assert!(!promise_cancel.load(Ordering::Acquire));

        // Explicit kvm_cancel_drag MUST still cancel it immediately.
        cancel_all_drags(
            &mut drag_state,
            &mut sm,
            0,
            false,
            Some("promise_stream_01"),
            "drag_cancelled",
            true,
        );
        assert!(drag_state.outgoing.is_none());
        assert!(promise_cancel.load(Ordering::Acquire));

        // 2) Pre-drop Promise outgoing drag (plan == Some(_)): Esc MUST cancel it.
        let tmp = std::env::temp_dir().join(format!(
            "vibe_kvm_esc_promise_{}.bin",
            uuid::Uuid::new_v4()
        ));
        std::fs::write(&tmp, b"abc").unwrap();
        let plan = scan_source_paths(&[tmp.clone()]).unwrap();
        let pre_drop_cancel = Arc::new(AtomicBool::new(false));
        drag_state.outgoing = Some(ControllerOutgoingDrag {
            drag_id: plan.drag_id.clone(),
            plan: Some(plan),
            cancel_flag: pre_drop_cancel.clone(),
            eager_transfer: false,
            peer_ready: false,
            file_count: 1,
            primary_file_name: "a.bin".to_owned(),
            total_bytes: 3,
        });
        handle_controller_remote_escape_key(&mut drag_state, &mut sm, 0);
        assert!(drag_state.outgoing.is_none());
        assert!(pre_drop_cancel.load(Ordering::Acquire));

        // 3) Eager outgoing drag: Esc MUST cancel it.
        let eager_cancel = Arc::new(AtomicBool::new(false));
        drag_state.outgoing = Some(ControllerOutgoingDrag {
            drag_id: "eager_esc_00001".to_owned(),
            plan: None,
            cancel_flag: eager_cancel.clone(),
            eager_transfer: true,
            peer_ready: true,
            file_count: 1,
            primary_file_name: "pic.png".to_owned(),
            total_bytes: 4096,
        });
        handle_controller_remote_escape_key(&mut drag_state, &mut sm, 0);
        assert!(drag_state.outgoing.is_none());
        assert!(eager_cancel.load(Ordering::Acquire));

        let _ = std::fs::remove_file(&tmp);
    }

    #[test]
    fn ctrl_drag_io_holds_native_launch_until_return_ready_and_uses_exact_edge_pos() {
        let _guard = CTRL_DRAG_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let test_gen = 880_002u64;
        ACTIVE_SESSION_GEN.store(test_gen, Ordering::Release);
        CTRL_DRAG_ENABLED.store(true, Ordering::Release);
        *CTRL_INCOMING_TRACK.lock().unwrap() = None;

        // Case A: Eager Start + Chunk arrive BEFORE ReturnReady (cross-thread race).
        // Files stage in parallel, but native launch MUST stay gated until ReturnReady arrives.
        let drag_eager = format!("ctrl_rr_e_{}", uuid::Uuid::new_v4().simple());
        let drop_eager = default_drop_cache_root().join(&drag_eager);
        let handler = KvmUiHandler::new(test_gen);

        let mut start_ctrl = KvmControl::new();
        start_ctrl.union = Some(kvm_control::Union::DragStart(
            base::message_proto::KvmDragStart {
                drag_id: drag_eager.clone(),
                files: vec![base::message_proto::KvmDragFileMeta {
                    file_index: 0,
                    sanitized_name: "shot.png".to_owned(),
                    size_bytes: 5,
                    is_dir: false,
                    ..Default::default()
                }],
                eager_transfer: true,
                ..Default::default()
            },
        ));
        handler.on_kvm_control(start_ctrl);

        let mut ch_ctrl = KvmControl::new();
        ch_ctrl.union = Some(kvm_control::Union::DragChunk(
            base::message_proto::KvmDragChunk {
                drag_id: drag_eager.clone(),
                file_index: 0,
                offset: 0,
                data: b"12345".to_vec().into(),
                eof: true,
                ..Default::default()
            },
        ));
        handler.on_kvm_control(ch_ctrl);

        for _ in 0..100 {
            if CTRL_INCOMING_TRACK
                .lock()
                .unwrap()
                .as_ref()
                .is_some_and(|t| t.drag_id == drag_eager && t.completed)
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        {
            let track = CTRL_INCOMING_TRACK.lock().unwrap();
            let t = track.as_ref().expect("expected active track");
            assert!(t.completed);
            assert!(
                !t.native_started,
                "native NSDraggingSession must NOT launch before EdgeReturn ReturnReady"
            );
            assert!(t.launch_pos.is_none());
        }

        // Now vibe-kvm-engine finishes EdgeReturn + MacKvmTapSetModeLocal and sends ReturnReady.
        let _ = ensure_ctrl_drag_io_worker().send(CtrlDragIoCmd::ReturnReady {
            gen: test_gen,
            pos: (1917.0, 540.0),
        });
        for _ in 0..100 {
            if CTRL_INCOMING_TRACK
                .lock()
                .unwrap()
                .as_ref()
                .is_some_and(|t| t.drag_id == drag_eager && t.native_started)
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        {
            let track = CTRL_INCOMING_TRACK.lock().unwrap();
            let t = track.as_ref().expect("expected launched track");
            assert!(t.native_started);
            assert_eq!(t.launch_pos, Some((1917.0, 540.0)));
        }
        enqueue_ctrl_drag_cancel(test_gen, Some(drag_eager), "drag_cancelled", false, false);
        for _ in 0..100 {
            if !drop_eager.exists() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }

        // Case B: Promise Start arrives BEFORE ReturnReady => waits for ReturnReady, then launches at exact pos.
        let drag_prom = format!("ctrl_rr_p_{}", uuid::Uuid::new_v4().simple());
        let drop_prom = default_drop_cache_root().join(&drag_prom);
        let mut prom_start = KvmControl::new();
        prom_start.union = Some(kvm_control::Union::DragStart(
            base::message_proto::KvmDragStart {
                drag_id: drag_prom.clone(),
                files: vec![base::message_proto::KvmDragFileMeta {
                    file_index: 0,
                    sanitized_name: "movie.mov".to_owned(),
                    size_bytes: 80 * 1024 * 1024,
                    is_dir: false,
                    ..Default::default()
                }],
                eager_transfer: false,
                ..Default::default()
            },
        ));
        handler.on_kvm_control(prom_start);

        for _ in 0..100 {
            if CTRL_INCOMING_TRACK
                .lock()
                .unwrap()
                .as_ref()
                .is_some_and(|t| t.drag_id == drag_prom)
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(
            !CTRL_INCOMING_TRACK
                .lock()
                .unwrap()
                .as_ref()
                .unwrap()
                .native_started
        );
        let _ = ensure_ctrl_drag_io_worker().send(CtrlDragIoCmd::ReturnReady {
            gen: test_gen,
            pos: (2.0, 320.0),
        });
        for _ in 0..100 {
            if CTRL_INCOMING_TRACK
                .lock()
                .unwrap()
                .as_ref()
                .is_some_and(|t| t.drag_id == drag_prom && t.native_started)
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(
            CTRL_INCOMING_TRACK
                .lock()
                .unwrap()
                .as_ref()
                .unwrap()
                .launch_pos,
            Some((2.0, 320.0))
        );
        enqueue_ctrl_drag_cancel(test_gen, Some(drag_prom), "drag_cancelled", false, false);
        for _ in 0..100 {
            if !drop_prom.exists() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }

        // Case C: ReturnReady arrives BEFORE Promise Start => launches immediately upon Start with zero extra delay.
        let drag_fast = format!("ctrl_rr_f_{}", uuid::Uuid::new_v4().simple());
        let drop_fast = default_drop_cache_root().join(&drag_fast);
        let _ = ensure_ctrl_drag_io_worker().send(CtrlDragIoCmd::ReturnReady {
            gen: test_gen,
            pos: (1917.0, 410.0),
        });
        let mut fast_start = KvmControl::new();
        fast_start.union = Some(kvm_control::Union::DragStart(
            base::message_proto::KvmDragStart {
                drag_id: drag_fast.clone(),
                files: vec![base::message_proto::KvmDragFileMeta {
                    file_index: 0,
                    sanitized_name: "archive.dmg".to_owned(),
                    size_bytes: 90 * 1024 * 1024,
                    is_dir: false,
                    ..Default::default()
                }],
                eager_transfer: false,
                ..Default::default()
            },
        ));
        handler.on_kvm_control(fast_start);
        for _ in 0..100 {
            if CTRL_INCOMING_TRACK
                .lock()
                .unwrap()
                .as_ref()
                .is_some_and(|t| t.drag_id == drag_fast && t.native_started)
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(
            CTRL_INCOMING_TRACK
                .lock()
                .unwrap()
                .as_ref()
                .unwrap()
                .launch_pos,
            Some((1917.0, 410.0))
        );
        enqueue_ctrl_drag_cancel(test_gen, Some(drag_fast), "drag_cancelled", false, false);
        for _ in 0..100 {
            if !drop_fast.exists() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    #[test]
    fn edge_return_cancels_inflight_eager_outgoing_drag_but_preserves_dropped_promise() {
        let displays = vec![DisplayRect {
            display_id: 1,
            x: 0,
            y: 0,
            width: 1920,
            height: 1080,
            is_primary: true,
        }];
        let ret = base::message_proto::KvmEdgeReturn {
            return_edge: base::message_proto::KvmEdge::KVM_EDGE_LEFT.into(),
            axis_ratio: 0.5,
            dragging_files: false,
            ..Default::default()
        };

        // Case 1: In-flight Direction-1 eager drag when user retreats back across return edge =>
        // must cancel outgoing drag, set cancel_flag, clear drag_state.outgoing, and emit "cancelled".
        let mut sm = KvmStateMachine::new(displays.clone());
        let _ = sm.start_connecting(
            "peer1".to_owned(),
            "MBP".to_owned(),
            KvmLayoutConfig::default(),
            displays.clone(),
        );
        let _ = sm.on_connected("MBP".to_owned(), Vec::new());
        let _ = sm.enter_remote_with_drag(0.5, Instant::now());
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);

        let mut drag_state = ControllerDragState::new();
        let eager_cancel = Arc::new(AtomicBool::new(false));
        drag_state.outgoing = Some(ControllerOutgoingDrag {
            drag_id: "dir1_retreat_01".to_owned(),
            plan: None,
            cancel_flag: eager_cancel.clone(),
            eager_transfer: true,
            peer_ready: false,
            file_count: 1,
            primary_file_name: "deck.pdf".to_owned(),
            total_bytes: 25 * 1024 * 1024,
        });

        handle_controller_peer_edge_return(&ret, &mut sm, &mut drag_state, 0);
        assert_eq!(sm.status(), KvmStatus::ActiveLocal);
        assert!(drag_state.outgoing.is_none());
        assert!(eager_cancel.load(Ordering::Acquire));
        let prog = sm.snapshot().drag_progress.expect("expected cancelled progress");
        assert_eq!(prog.drag_id, "dir1_retreat_01");
        assert_eq!(prog.phase, "cancelled");
        assert_eq!(prog.error_code.as_deref(), Some("drag_cancelled"));

        // Case 2: Already-dropped >50 MiB Promise upload (eager == false, plan == None) =>
        // returning to local desktop via EdgeReturn MUST preserve the background upload.
        let mut sm2 = KvmStateMachine::new(displays.clone());
        let _ = sm2.start_connecting(
            "peer1".to_owned(),
            "MBP".to_owned(),
            KvmLayoutConfig::default(),
            displays,
        );
        let _ = sm2.on_connected("MBP".to_owned(), Vec::new());
        let _ = sm2.switch_focus(FocusTarget::Remote, Instant::now());
        assert_eq!(sm2.status(), KvmStatus::ActiveRemote);

        let mut drag_state2 = ControllerDragState::new();
        let prom_cancel = Arc::new(AtomicBool::new(false));
        drag_state2.outgoing = Some(ControllerOutgoingDrag {
            drag_id: "dir1_prom_bg_02".to_owned(),
            plan: None,
            cancel_flag: prom_cancel.clone(),
            eager_transfer: false,
            peer_ready: false,
            file_count: 1,
            primary_file_name: "iso.dmg".to_owned(),
            total_bytes: 180 * 1024 * 1024,
        });

        handle_controller_peer_edge_return(&ret, &mut sm2, &mut drag_state2, 0);
        assert_eq!(sm2.status(), KvmStatus::ActiveLocal);
        assert!(drag_state2.outgoing.is_some());
        assert!(!prom_cancel.load(Ordering::Acquire));
    }

    #[test]
    fn classify_route_identifies_thunderbolt_lan_p2p_and_relay() {
        assert_eq!(classify_route(false, "P2P/TB"), "relay");
        assert_eq!(classify_route(false, "Relay"), "relay");
        assert_eq!(classify_route(true, "P2P/TB"), "thunderbolt");
        assert_eq!(classify_route(true, "Thunderbolt"), "thunderbolt");
        assert_eq!(classify_route(true, "P2P/LAN"), "lan");
        assert_eq!(classify_route(true, "P2P/IPv6"), "p2p");
        assert_eq!(classify_route(true, "P2P/WebRTC"), "p2p");
        assert_eq!(classify_route(true, "P2P/TS"), "p2p");
        assert_eq!(classify_route(true, "P2P/TS-Relay"), "p2p");
        assert_eq!(classify_route(true, "TS/DERP"), "relay");
    }

    #[test]
    fn peer_version_kvm_support_and_fatal_unsupported_classification() {
        assert!(!is_peer_version_kvm_supported("1.5.28"));
        assert!(is_peer_version_kvm_supported("1.5.29"));
        assert!(is_peer_version_kvm_supported("1.5.30"));
        assert!(is_peer_version_kvm_supported(""));
        assert!(is_peer_version_kvm_supported("   "));
        assert!(is_fatal_kvm_session_error("peer_unsupported"));
        assert!(is_fatal_kvm_session_error(
            "Peer does not support Input Share (not supported)"
        ));
    }

    #[test]
    fn on_kvm_control_desk_sync_drops_stale_session_gen() {
        let _guard = CTRL_DRAG_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let active_gen = 880_010u64;
        let stale_gen = 880_009u64;
        ACTIVE_SESSION_GEN.store(active_gen, Ordering::Release);

        assert!(is_session_gen_active(active_gen));
        assert!(!is_session_gen_active(stale_gen));
        assert!(!is_session_gen_active(0));

        // Stale handler receives a DeskSync payload after target switch -> dropped at gen gate.
        let stale_handler = KvmUiHandler::new(stale_gen);
        let mut ctrl = KvmControl::new();
        let mut payload = base::message_proto::DeskSyncPayload::new();
        payload.event_id = 42;
        payload.action = base::message_proto::DeskSyncAction::DESK_SYNC_LOCK_DESK.into();
        ctrl.union = Some(kvm_control::Union::DeskSync(payload));
        stale_handler.on_kvm_control(ctrl.clone());

        // Session stopped (`ACTIVE_SESSION_GEN == 0`) -> previously active handler is also stale.
        ACTIVE_SESSION_GEN.store(0, Ordering::Release);
        assert!(!is_session_gen_active(active_gen));
        assert!(!is_session_gen_active(0));
        KvmUiHandler::new(active_gen).on_kvm_control(ctrl);
    }

    #[test]
    fn cmd_stop_blocking_completes_cleanly_before_and_after_manager_start() {
        let _guard = CTRL_DRAG_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());

        let start = Instant::now();
        cmd_stop_blocking(Duration::from_millis(500));
        assert!(start.elapsed() < Duration::from_millis(200));

        let _ = ensure_manager();
        let stop_start = Instant::now();
        cmd_stop_blocking(Duration::from_millis(500));
        assert!(stop_start.elapsed() < Duration::from_millis(400));

        #[cfg(target_os = "macos")]
        {
            crate::platform::macos::kvm_tap_stop();
            crate::platform::macos::kvm_tap_stop();
        }
    }
}

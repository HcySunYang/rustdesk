use super::{
    engine::{
        load_layout_for_peer, save_layout_for_peer, FocusTarget, KvmAction, KvmDisplayJson,
        KvmLayoutConfig, KvmStateMachine, KvmStatus,
    },
    geometry::DisplayRect,
    host::query_logical_displays,
};
use crate::{
    client::{Data, Interface, QualityStatus},
    ui_session_interface::{io_loop, InvokeUiSession, Session},
};
use base::message_proto::{
    kvm_control, message, CursorData, CursorPosition, DisplayInfo, FileEntry, KvmControl, Message,
    PeerInfo, SwitchDisplay, TerminalResponse, WindowsSession,
};
use hbb_common::{log, rendezvous_proto::ConnType};
use serde::Deserialize;
use std::{
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc::{self, RecvTimeoutError, SyncSender, TrySendError},
        Arc, OnceLock, RwLock,
    },
    time::{Duration, Instant},
};

const MANAGER_CHANNEL_CAP: usize = 2048;
const ACTIVE_REMOTE_TICK_POLL: Duration = Duration::from_millis(50);
const IDLE_TICK_POLL: Duration = Duration::from_millis(250);

static SESSION_GEN_COUNTER: AtomicU64 = AtomicU64::new(1);
static MANAGER_TX: OnceLock<SyncSender<ManagerMsg>> = OnceLock::new();

// Lock-free fallback flags so critical native notifications are never lost even if the
// bounded channel is momentarily saturated with mouse-move deltas.
static PENDING_HARD_ESCAPE: AtomicBool = AtomicBool::new(false);
static PENDING_TAP_FALLBACK: AtomicBool = AtomicBool::new(false);
static PENDING_TOGGLE_HOTKEY: AtomicBool = AtomicBool::new(false);
static PENDING_DISPLAY_RECONFIG: AtomicBool = AtomicBool::new(false);

lazy_static::lazy_static! {
    static ref ACTIVE_SESSION: RwLock<Option<(u64, Arc<Session<KvmUiHandler>>)>> = RwLock::new(None);
    static ref LATEST_STATE_JSON: RwLock<String> = RwLock::new(
        KvmStateMachine::new(Vec::new()).snapshot().to_json_string()
    );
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
    Stop,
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
    if !direct {
        "relay".to_owned()
    } else if stream_type.contains("LAN") {
        "lan".to_owned()
    } else {
        "p2p".to_owned()
    }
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
        self.emit(SessionEvent::KvmControl {
            gen: self.session_gen,
            ctrl,
        });
    }

    fn on_kvm_heartbeat_reply(&self, probe_id: i64) {
        self.emit(SessionEvent::HeartbeatReply {
            gen: self.session_gen,
            probe_id,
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

fn send_to_active_session(active_gen: u64, msg: Message) {
    let guard = ACTIVE_SESSION.read().unwrap_or_else(|e| e.into_inner());
    if let Some((gen, sess)) = guard.as_ref() {
        if *gen == active_gen {
            sess.send(Data::Message(msg));
        }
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

fn drain_critical_native_flags(sm: &mut KvmStateMachine, active_gen: u64) {
    if PENDING_HARD_ESCAPE.swap(false, Ordering::AcqRel) {
        let actions = sm.on_hard_escape();
        execute_actions(actions, active_gen, sm);
    }
    if PENDING_TAP_FALLBACK.swap(false, Ordering::AcqRel) {
        let actions = sm.on_tap_disabled_fallback();
        execute_actions(actions, active_gen, sm);
    }
    if PENDING_TOGGLE_HOTKEY.swap(false, Ordering::AcqRel) {
        let actions = sm.on_toggle_hotkey(Instant::now());
        execute_actions(actions, active_gen, sm);
    }
    if PENDING_DISPLAY_RECONFIG.swap(false, Ordering::AcqRel) {
        let displays = query_logical_displays();
        let actions = sm.set_local_displays(displays);
        execute_actions(actions, active_gen, sm);
    }
}

fn run_manager_loop(rx: mpsc::Receiver<ManagerMsg>) {
    let mut sm = KvmStateMachine::new(query_logical_displays());
    let mut tap = NativeTapGuard::new();
    let mut active_gen: u64 = 0;
    publish_state(&sm);

    loop {
        drain_critical_native_flags(&mut sm, active_gen);

        let poll = if sm.status() == KvmStatus::ActiveRemote {
            ACTIVE_REMOTE_TICK_POLL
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
                            })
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
                        crate::platform::macos::MAC_KVM_EVENT_HARD_ESCAPE => sm.on_hard_escape(),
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
                }
                ManagerMsg::Session(sev) => match sev {
                    SessionEvent::PeerConnected {
                        gen,
                        peer_name,
                        remote_displays,
                    } if gen == active_gen => {
                        let actions = sm.on_connected(peer_name, remote_displays);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                    SessionEvent::RemoteDisplaysUpdated {
                        gen,
                        remote_displays,
                    } if gen == active_gen => {
                        let actions = sm.set_remote_displays(remote_displays, now);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                    SessionEvent::KvmControl { gen, ctrl } if gen == active_gen => {
                        let actions = match ctrl.union {
                            Some(kvm_control::Union::EdgeReturn(ref ret)) => {
                                sm.on_peer_edge_return(ret)
                            }
                            Some(kvm_control::Union::DisplaysSnapshot(ref snap)) => {
                                let rects: Vec<DisplayRect> =
                                    snap.displays.iter().map(DisplayRect::from).collect();
                                sm.set_remote_displays(rects, now)
                            }
                            _ => Vec::new(),
                        };
                        execute_actions(actions, active_gen, &mut sm);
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
                        let actions = sm.set_needs_password(true);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                    SessionEvent::SessionError { gen, message } if gen == active_gen => {
                        let actions = sm.on_error("session_error", message);
                        execute_actions(actions, active_gen, &mut sm);
                        tap.stop();
                        close_active_session(Some(active_gen));
                        active_gen = SESSION_GEN_COUNTER.fetch_add(1, Ordering::Relaxed);
                    }
                    SessionEvent::Disconnected { gen } if gen == active_gen => {
                        let actions = sm.on_disconnected(None);
                        execute_actions(actions, active_gen, &mut sm);
                        tap.stop();
                        close_active_session(Some(active_gen));
                    }
                    _ => {}
                },
                ManagerMsg::Start(req) => {
                    let peer_id = req.peer_id.trim().to_owned();
                    if peer_id.is_empty() {
                        let actions = sm.on_error("invalid_peer_id", "Peer ID is empty".to_owned());
                        execute_actions(actions, active_gen, &mut sm);
                        continue;
                    }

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

                    let layout = match req.layout.clone() {
                        Some(l) => {
                            let s = l.sanitized();
                            save_layout_for_peer(&peer_id, &s);
                            s
                        }
                        None => load_layout_for_peer(&peer_id),
                    };
                    let local_displays = query_logical_displays();
                    active_gen = SESSION_GEN_COUNTER.fetch_add(1, Ordering::Relaxed);
                    let actions = sm.start_connecting(
                        peer_id.clone(),
                        req.peer_name.clone(),
                        layout,
                        local_displays,
                    );
                    execute_actions(actions, active_gen, &mut sm);

                    let clean_req = StartRequest { peer_id, ..req };
                    spawn_headless_kvm_session(&clean_req, active_gen);
                }
                ManagerMsg::Stop => {
                    let actions = sm.stop();
                    execute_actions(actions, active_gen, &mut sm);
                    active_gen = SESSION_GEN_COUNTER.fetch_add(1, Ordering::Relaxed);
                    tap.stop();
                    close_active_session(None);
                }
                ManagerMsg::Pause => {
                    let actions = sm.pause();
                    execute_actions(actions, active_gen, &mut sm);
                }
                ManagerMsg::Resume => {
                    let actions = sm.resume();
                    execute_actions(actions, active_gen, &mut sm);
                }
                ManagerMsg::SwitchFocus(target) => {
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
                        let actions = sm.update_layout(sanitized);
                        execute_actions(actions, active_gen, &mut sm);
                    }
                }
                ManagerMsg::LoginPassword { password, remember } => {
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
            }
        }

        drain_critical_native_flags(&mut sm, active_gen);
        let tick_actions = sm.on_tick(Instant::now());
        if !tick_actions.is_empty() {
            execute_actions(tick_actions, active_gen, &mut sm);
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
        let _ = tx.send(ManagerMsg::Stop);
    }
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
}

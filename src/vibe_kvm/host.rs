use super::{
    drag::{
        default_drop_cache_root, is_drag_drop_enabled_in_config, make_drag_cancel_msg,
        make_drag_ready_msg, make_drag_start_msg, notify_drag_tx_cancelled,
        register_drag_tx_window, scan_source_paths, stream_outgoing_plan_with_window,
        sweep_expired_drop_dirs, IncomingDragSession, OutgoingDragPlan, DROP_RETENTION_DURATION,
        MAX_INFLIGHT_DRAG_CHUNKS,
    },
    engine::opposite_edge,
    geometry::{
        ratio_to_entry_pos, DisplayRect, EdgeReturnTrigger, EdgeTriggerConfig, KvmPointerState,
        DEFAULT_CORNER_DEADZONE_PX, DEFAULT_EDGE_DWELL_MS, DEFAULT_EDGE_PUSH_THRESHOLD_PX,
    },
    scroll::{
        denormalize_dock_swipe_for_os, KVM_DOCK_SWIPE_PHASE_BEGAN, KVM_DOCK_SWIPE_PHASE_CANCELLED,
        KVM_DOCK_SWIPE_PHASE_CHANGED, KVM_DOCK_SWIPE_PHASE_ENDED,
    },
};
use crate::server::ConnInner;
use base::message_proto::{
    kvm_control, DisplayInfo, KvmControl, KvmDisplayRect, KvmDisplaysSnapshot, KvmDockSwipe,
    KvmDragChunk, KvmDragStart, KvmEdge, KvmEdgeReturn, KvmEnterRemote, Message, Misc,
};
use hbb_common::log;
use std::{
    collections::HashMap,
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        mpsc, Arc, Mutex, OnceLock,
    },
    time::{Duration, Instant, SystemTime},
};

/// Window during which an unchanged OS cursor coordinate after an async `CGEventPost`
/// (macOS WindowServer Mach IPC lag) continues accumulating relative deltas from the
/// last injected coordinate instead of dropping burst displacements.
const CURSOR_SHADOW_WINDOW: Duration = Duration::from_millis(30);
const MAX_PENDING_HOST_DRAG_CHUNKS: usize = 1024;

static ACTIVE_HOST_KVM_COUNT: AtomicUsize = AtomicUsize::new(0);
static PENDING_HOST_DRAG_CHUNKS: AtomicUsize = AtomicUsize::new(0);
static HOST_DRAG_IO_TX: OnceLock<mpsc::Sender<HostDragIoCmd>> = OnceLock::new();

#[derive(Clone, Copy, Debug)]
struct CursorShadow {
    last_os_x: i32,
    last_os_y: i32,
    last_injected_x: i32,
    last_injected_y: i32,
    last_at: Instant,
}

#[derive(Clone, Copy, Debug)]
pub struct HostDragReturnCandidate {
    pub trigger: EdgeReturnTrigger,
    pub pos: (i32, i32),
}

struct HostIncomingDrag {
    sender: ConnInner,
    session: IncomingDragSession,
    delivered: bool,
}

enum HostDragIoCmd {
    Start {
        conn_id: i32,
        sender: ConnInner,
        start: KvmDragStart,
    },
    Chunk {
        conn_id: i32,
        chunk: KvmDragChunk,
    },
    Cancel {
        conn_id: i32,
        drag_id: Option<String>,
        cancel_native: bool,
    },
    #[cfg(target_os = "macos")]
    PromiseRequested {
        conn_id: i32,
        drag_id: String,
    },
    #[cfg(any(target_os = "macos", test))]
    DragEnded {
        conn_id: i32,
        drag_id: String,
        delivered: bool,
    },
    Unregister {
        conn_id: i32,
    },
}

struct HostOutgoingDrag {
    drag_id: String,
    cancel_flag: Arc<AtomicBool>,
    pending_plan: Option<OutgoingDragPlan>,
}

struct HostKvmSession {
    sender: ConnInner,
    displays: Vec<DisplayRect>,
    active_return_edge: Option<EdgeTriggerConfig>,
    pointer: KvmPointerState,
    last_cursor: Option<CursorShadow>,
    file_transfer_allowed: bool,
    drag_pasteboard_baseline: i64,
    active_incoming_drag_id: Option<String>,
    outgoing_drag: Option<HostOutgoingDrag>,
    active_dock_swipe: bool,
}

lazy_static::lazy_static! {
    static ref HOST_SESSIONS: Mutex<HashMap<i32, HostKvmSession>> = Mutex::new(HashMap::new());
}

#[cfg(target_os = "macos")]
mod macos_cg {
    use super::DisplayRect;

    const MAX_DISPLAYS: usize = 32;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CGPoint {
        x: f64,
        y: f64,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CGSize {
        width: f64,
        height: f64,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CGRect {
        origin: CGPoint,
        size: CGSize,
    }

    #[link(name = "CoreGraphics", kind = "framework")]
    extern "C" {
        fn CGGetActiveDisplayList(
            max_displays: u32,
            active_displays: *mut u32,
            display_count: *mut u32,
        ) -> i32;
        fn CGGetOnlineDisplayList(
            max_displays: u32,
            online_displays: *mut u32,
            display_count: *mut u32,
        ) -> i32;
        fn CGDisplayBounds(display: u32) -> CGRect;
        fn CGMainDisplayID() -> u32;
    }

    /// Queries macOS displays in CoreGraphics logical point coordinates without requiring
    /// Screen Recording permission or Retina backing-pixel scaling.
    pub fn query_logical_displays() -> Vec<DisplayRect> {
        let mut ids = [0u32; MAX_DISPLAYS];
        let mut count: u32 = 0;
        let err = unsafe {
            CGGetActiveDisplayList(MAX_DISPLAYS as u32, ids.as_mut_ptr(), &mut count)
        };
        if err != 0 || count == 0 {
            count = 0;
            let online_err = unsafe {
                CGGetOnlineDisplayList(MAX_DISPLAYS as u32, ids.as_mut_ptr(), &mut count)
            };
            if online_err != 0 || count == 0 {
                return Vec::new();
            }
        }
        let main_id = unsafe { CGMainDisplayID() };
        let len = (count as usize).min(MAX_DISPLAYS);
        let mut out = Vec::with_capacity(len);
        for &display_id in &ids[..len] {
            let bounds = unsafe { CGDisplayBounds(display_id) };
            let width = bounds.size.width.max(0.0).round() as u32;
            let height = bounds.size.height.max(0.0).round() as u32;
            if width == 0 || height == 0 {
                continue;
            }
            out.push(DisplayRect {
                display_id,
                x: bounds.origin.x.round() as i32,
                y: bounds.origin.y.round() as i32,
                width,
                height,
                is_primary: display_id == main_id,
            });
        }
        out
    }
}

/// Queries active displays in exact logical coordinates matching cursor positioning APIs.
pub fn query_logical_displays() -> Vec<DisplayRect> {
    #[cfg(target_os = "macos")]
    {
        macos_cg::query_logical_displays()
    }
    #[cfg(not(target_os = "macos"))]
    {
        let synced = crate::server::display_service::get_sync_displays();
        synced
            .iter()
            .enumerate()
            .filter(|(_, d)| d.width > 0 && d.height > 0)
            .map(|(idx, d)| DisplayRect {
                display_id: (idx as u32).saturating_add(1),
                x: d.x,
                y: d.y,
                width: d.width as u32,
                height: d.height as u32,
                is_primary: idx == 0,
            })
            .collect()
    }
}

/// Converts logical `DisplayRect`s to `PeerInfo.displays` entries (scale 1.0) and primary index.
pub fn logical_displays_to_display_infos(displays: &[DisplayRect]) -> (Vec<DisplayInfo>, usize) {
    let primary_idx = displays.iter().position(|d| d.is_primary).unwrap_or(0);
    let infos = displays
        .iter()
        .map(|d| DisplayInfo {
            x: d.x,
            y: d.y,
            width: d.width as i32,
            height: d.height as i32,
            name: d.display_id.to_string(),
            online: true,
            scale: 1.0,
            ..Default::default()
        })
        .collect();
    (infos, primary_idx)
}

pub fn make_displays_snapshot_msg(displays: &[DisplayRect]) -> Message {
    let snapshot = KvmDisplaysSnapshot {
        displays: displays.iter().map(KvmDisplayRect::from).collect(),
        ..Default::default()
    };
    let mut ctrl = KvmControl::new();
    ctrl.union = Some(kvm_control::Union::DisplaysSnapshot(snapshot));
    let mut misc = Misc::new();
    misc.set_kvm_control(ctrl);
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

pub fn make_edge_return_msg(trigger: EdgeReturnTrigger, dragging_files: bool) -> Message {
    let ret = KvmEdgeReturn {
        return_edge: trigger.return_edge.into(),
        axis_ratio: trigger.axis_ratio,
        dragging_files,
        ..Default::default()
    };
    let mut ctrl = KvmControl::new();
    ctrl.union = Some(kvm_control::Union::EdgeReturn(ret));
    let mut misc = Misc::new();
    misc.set_kvm_control(ctrl);
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

#[cfg(target_os = "macos")]
fn host_pasteboard_change_count() -> i64 {
    crate::platform::macos::kvm_drag_get_pasteboard_change_count()
}

#[cfg(not(target_os = "macos"))]
fn host_pasteboard_change_count() -> i64 {
    0
}

fn cleanup_host_incoming_drag(incoming: Option<HostIncomingDrag>, cancel_native: bool) {
    let Some(mut inc) = incoming else {
        return;
    };
    let drag_id = inc.session.drag_id().to_owned();
    let eager = inc.session.eager_transfer();
    let indices = if !eager {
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
                "drag_cancelled",
            );
        }
        if cancel_native {
            crate::platform::macos::kvm_drag_cancel_session(&drag_id);
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (drag_id, indices, cancel_native);
}

fn clear_active_incoming_drag_id(conn_id: i32, expected_id: Option<&str>) {
    let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(session) = map.get_mut(&conn_id) {
        let should_clear = match expected_id {
            Some(exp) => session.active_incoming_drag_id.as_deref() == Some(exp),
            None => true,
        };
        if should_clear {
            session.active_incoming_drag_id = None;
        }
    }
}

fn snapshot_host_drag_pos(
    conn_id: i32,
    entry_edge: KvmEdge,
    axis_ratio: f32,
) -> Option<(f64, f64)> {
    let map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
    let session = map.get(&conn_id)?;
    let pos = session
        .last_cursor
        .map(|sh| (sh.last_injected_x, sh.last_injected_y))
        .or_else(|| {
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            {
                crate::get_cursor_pos()
            }
            #[cfg(any(target_os = "android", target_os = "ios"))]
            {
                None
            }
        })
        .or_else(|| {
            ratio_to_entry_pos(
                &session.displays,
                None,
                entry_edge,
                DEFAULT_CORNER_DEADZONE_PX,
                axis_ratio,
            )
        })
        .unwrap_or((0, 0));
    Some((pos.0 as f64, pos.1 as f64))
}

fn ensure_host_drag_io_worker() -> &'static mpsc::Sender<HostDragIoCmd> {
    HOST_DRAG_IO_TX.get_or_init(|| {
        let (tx, rx) = mpsc::channel::<HostDragIoCmd>();
        let spawn_res = std::thread::Builder::new()
            .name("vibe-kvm-host-drag-io".to_owned())
            .spawn(move || run_host_drag_io_loop(rx));
        if let Err(err) = spawn_res {
            log::error!("Failed to spawn vibe-kvm-host-drag-io thread: {err}");
        }
        tx
    })
}

fn run_host_drag_io_loop(rx: mpsc::Receiver<HostDragIoCmd>) {
    let mut active_drags: HashMap<i32, HostIncomingDrag> = HashMap::new();

    while let Ok(cmd) = rx.recv() {
        match cmd {
            HostDragIoCmd::Start {
                conn_id,
                sender,
                start,
            } => {
                let cache_root = default_drop_cache_root();
                let _ = sweep_expired_drop_dirs(
                    &cache_root,
                    DROP_RETENTION_DURATION,
                    SystemTime::now(),
                );

                if let Some(prev) = active_drags.remove(&conn_id) {
                    cleanup_host_incoming_drag(Some(prev), true);
                }

                // Abort if the connection was unregistered or superseded before Start ran.
                let still_expected = {
                    let map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
                    map.get(&conn_id)
                        .is_some_and(|s| s.active_incoming_drag_id.as_deref() == Some(start.drag_id.as_str()))
                };
                if !still_expected {
                    continue;
                }

                let incoming = match IncomingDragSession::new(&cache_root, &start) {
                    Ok(s) => s,
                    Err(err) => {
                        log::trace!(
                            "#{} KVM host DragStart rejected err={}",
                            conn_id,
                            err.error_code()
                        );
                        clear_active_incoming_drag_id(conn_id, Some(&start.drag_id));
                        let _ = sender
                            .send_msg(make_drag_cancel_msg(&start.drag_id, err.error_code()));
                        continue;
                    }
                };

                let drag_id = incoming.drag_id().to_owned();
                let eager = incoming.eager_transfer();
                let already_completed = incoming.is_completed();
                let promise_metas_json = if !eager {
                    Some(incoming.promise_metas_json())
                } else {
                    None
                };
                let top_paths: Vec<PathBuf> = if already_completed {
                    incoming.top_level_paths().to_vec()
                } else {
                    Vec::new()
                };
                let Some((cg_x, cg_y)) =
                    snapshot_host_drag_pos(conn_id, incoming.entry_edge(), incoming.axis_ratio())
                else {
                    let mut inc = incoming;
                    inc.cancel_and_cleanup();
                    continue;
                };

                active_drags.insert(
                    conn_id,
                    HostIncomingDrag {
                        sender: sender.clone(),
                        session: incoming,
                        delivered: false,
                    },
                );

                if !eager {
                    refresh_drag_pasteboard_baseline(conn_id);
                    #[cfg(target_os = "macos")]
                    {
                        let metas = promise_metas_json.as_deref().unwrap_or("[]");
                        let started = crate::platform::macos::kvm_drag_start_promise_session(
                            &drag_id,
                            cg_x,
                            cg_y,
                            metas,
                            true,
                            Some(on_host_promise_requested),
                            Some(on_host_drag_ended),
                            conn_id as isize as *mut std::ffi::c_void,
                        );
                        if !started {
                            let failed = active_drags.remove(&conn_id);
                            clear_active_incoming_drag_id(conn_id, Some(&drag_id));
                            cleanup_host_incoming_drag(failed, false);
                            let _ =
                                sender.send_msg(make_drag_cancel_msg(&drag_id, "drag_failed"));
                        }
                    }
                    #[cfg(not(target_os = "macos"))]
                    let _ = (promise_metas_json, cg_x, cg_y);
                } else if already_completed {
                    refresh_drag_pasteboard_baseline(conn_id);
                    let _ = sender.send_msg(make_drag_ready_msg(&drag_id));
                    #[cfg(target_os = "macos")]
                    {
                        let started = crate::platform::macos::kvm_drag_start_session(
                            &drag_id,
                            cg_x,
                            cg_y,
                            &top_paths,
                            true,
                            Some(on_host_drag_ended),
                            conn_id as isize as *mut std::ffi::c_void,
                        );
                        if !started {
                            let failed = active_drags.remove(&conn_id);
                            clear_active_incoming_drag_id(conn_id, Some(&drag_id));
                            cleanup_host_incoming_drag(failed, false);
                            let _ =
                                sender.send_msg(make_drag_cancel_msg(&drag_id, "drag_failed"));
                        }
                    }
                    #[cfg(not(target_os = "macos"))]
                    let _ = (top_paths, cg_x, cg_y);
                }
            }
            HostDragIoCmd::Chunk { conn_id, chunk } => {
                PENDING_HOST_DRAG_CHUNKS.fetch_sub(1, Ordering::AcqRel);
                let Some(inc) = active_drags.get_mut(&conn_id) else {
                    continue;
                };
                if inc.session.drag_id() != chunk.drag_id {
                    continue;
                }
                let drag_id = inc.session.drag_id().to_owned();
                let eager = inc.session.eager_transfer();
                match inc.session.apply_chunk(&chunk) {
                    Err(err) => {
                        log::trace!(
                            "#{} KVM host DragChunk failed err={}",
                            conn_id,
                            err.error_code()
                        );
                        let taken = active_drags.remove(&conn_id);
                        clear_active_incoming_drag_id(conn_id, Some(&drag_id));
                        if let Some(failed) = taken {
                            let sender = failed.sender.clone();
                            cleanup_host_incoming_drag(Some(failed), true);
                            let _ =
                                sender.send_msg(make_drag_cancel_msg(&drag_id, err.error_code()));
                        }
                    }
                    Ok(res) => {
                        if eager {
                            if let Some(paths) = res.all_completed {
                                let sender = inc.sender.clone();
                                let entry_edge = inc.session.entry_edge();
                                let axis_ratio = inc.session.axis_ratio();
                                let (cg_x, cg_y) =
                                    snapshot_host_drag_pos(conn_id, entry_edge, axis_ratio)
                                        .unwrap_or((0.0, 0.0));
                                refresh_drag_pasteboard_baseline(conn_id);
                                let _ = sender.send_msg(make_drag_ready_msg(&drag_id));
                                #[cfg(target_os = "macos")]
                                {
                                    let started = crate::platform::macos::kvm_drag_start_session(
                                        &drag_id,
                                        cg_x,
                                        cg_y,
                                        &paths,
                                        true,
                                        Some(on_host_drag_ended),
                                        conn_id as isize as *mut std::ffi::c_void,
                                    );
                                    if !started {
                                        let failed = active_drags.remove(&conn_id);
                                        clear_active_incoming_drag_id(conn_id, Some(&drag_id));
                                        cleanup_host_incoming_drag(failed, false);
                                        let _ = sender.send_msg(make_drag_cancel_msg(
                                            &drag_id,
                                            "drag_failed",
                                        ));
                                    }
                                }
                                #[cfg(not(target_os = "macos"))]
                                let _ = (paths, cg_x, cg_y);
                            }
                        } else if let Some((file_index, path)) = res.completed_file {
                            let should_cleanup = res.all_completed.is_some() && inc.delivered;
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
                            if should_cleanup {
                                if let Some(mut done) = active_drags.remove(&conn_id) {
                                    clear_active_incoming_drag_id(conn_id, Some(&drag_id));
                                    done.session.finish_and_schedule_cleanup(true);
                                }
                            }
                        }
                    }
                }
            }
            HostDragIoCmd::Cancel {
                conn_id,
                drag_id,
                cancel_native,
            } => {
                let matches = active_drags.get(&conn_id).is_some_and(|inc| {
                    drag_id
                        .as_deref()
                        .map_or(true, |id| inc.session.drag_id() == id)
                });
                if matches {
                    let taken = active_drags.remove(&conn_id);
                    cleanup_host_incoming_drag(taken, cancel_native);
                    refresh_drag_pasteboard_baseline(conn_id);
                }
            }
            #[cfg(target_os = "macos")]
            HostDragIoCmd::PromiseRequested { conn_id, drag_id } => {
                if let Some(inc) = active_drags.get(&conn_id) {
                    if inc.session.drag_id() == drag_id {
                        let _ = inc.sender.send_msg(make_drag_ready_msg(&drag_id));
                    }
                }
            }
            #[cfg(any(target_os = "macos", test))]
            HostDragIoCmd::DragEnded {
                conn_id,
                drag_id,
                delivered,
            } => {
                let matches = active_drags
                    .get(&conn_id)
                    .is_some_and(|inc| inc.session.drag_id() == drag_id);
                if !matches {
                    continue;
                }
                if !delivered {
                    if let Some(inc) = active_drags.remove(&conn_id) {
                        clear_active_incoming_drag_id(conn_id, Some(&drag_id));
                        let already_done = inc.session.is_completed();
                        let sender = inc.sender.clone();
                        cleanup_host_incoming_drag(Some(inc), false);
                        if !already_done {
                            let _ =
                                sender.send_msg(make_drag_cancel_msg(&drag_id, "drag_cancelled"));
                        }
                    }
                } else if active_drags
                    .get(&conn_id)
                    .is_some_and(|inc| inc.session.is_completed())
                {
                    if let Some(mut inc) = active_drags.remove(&conn_id) {
                        clear_active_incoming_drag_id(conn_id, Some(&drag_id));
                        inc.session.finish_and_schedule_cleanup(true);
                    }
                } else if let Some(inc) = active_drags.get_mut(&conn_id) {
                    inc.delivered = true;
                    clear_active_incoming_drag_id(conn_id, Some(&drag_id));
                }
                refresh_drag_pasteboard_baseline(conn_id);
            }
            HostDragIoCmd::Unregister { conn_id } => {
                if let Some(inc) = active_drags.remove(&conn_id) {
                    cleanup_host_incoming_drag(Some(inc), true);
                }
            }
        }
    }
}

#[cfg(target_os = "macos")]
extern "C" fn on_host_promise_requested(
    drag_id_ptr: *const std::os::raw::c_char,
    user_ctx: *mut std::ffi::c_void,
) {
    if drag_id_ptr.is_null() {
        return;
    }
    let conn_id = user_ctx as isize as i32;
    let drag_id = unsafe { std::ffi::CStr::from_ptr(drag_id_ptr) }
        .to_string_lossy()
        .into_owned();
    let _ = ensure_host_drag_io_worker().send(HostDragIoCmd::PromiseRequested { conn_id, drag_id });
}

#[cfg(target_os = "macos")]
extern "C" fn on_host_drag_ended(
    drag_id_ptr: *const std::os::raw::c_char,
    delivered: bool,
    user_ctx: *mut std::ffi::c_void,
) {
    if drag_id_ptr.is_null() {
        return;
    }
    let conn_id = user_ctx as isize as i32;
    let drag_id = unsafe { std::ffi::CStr::from_ptr(drag_id_ptr) }
        .to_string_lossy()
        .into_owned();
    refresh_drag_pasteboard_baseline(conn_id);
    let _ = ensure_host_drag_io_worker().send(HostDragIoCmd::DragEnded {
        conn_id,
        drag_id,
        delivered,
    });
}

pub fn set_file_transfer_allowed(conn_id: i32, allowed: bool) {
    let cancel_outgoing = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(session) = map.get_mut(&conn_id) {
            session.file_transfer_allowed = allowed;
            if !allowed {
                session.active_incoming_drag_id = None;
                session.outgoing_drag.take()
            } else {
                None
            }
        } else {
            None
        }
    };
    if let Some(out) = cancel_outgoing {
        out.cancel_flag.store(true, Ordering::Release);
        notify_drag_tx_cancelled(&out.drag_id);
    }
    if !allowed {
        // Always cancel any background post-drop Promise download on the IO worker too,
        // even though active_incoming_drag_id was cleared when the drag ended.
        if let Some(tx) = HOST_DRAG_IO_TX.get() {
            let _ = tx.send(HostDragIoCmd::Cancel {
                conn_id,
                drag_id: None,
                cancel_native: true,
            });
        }
    }
}

pub fn refresh_drag_pasteboard_baseline(conn_id: i32) {
    if ACTIVE_HOST_KVM_COUNT.load(Ordering::Relaxed) == 0 {
        return;
    }
    #[cfg(target_os = "macos")]
    {
        let exists = {
            let map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
            map.contains_key(&conn_id)
        };
        if !exists {
            return;
        }
        let cc = host_pasteboard_change_count();
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(session) = map.get_mut(&conn_id) {
            session.drag_pasteboard_baseline = cc;
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = conn_id;
}

pub fn register_connection(conn_id: i32, sender: ConnInner, displays: Vec<DisplayRect>) {
    let baseline = host_pasteboard_change_count();
    let old = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        let old = map.insert(
            conn_id,
            HostKvmSession {
                sender,
                displays,
                active_return_edge: None,
                pointer: KvmPointerState::default(),
                last_cursor: None,
                file_transfer_allowed: false,
                drag_pasteboard_baseline: baseline,
                active_incoming_drag_id: None,
                outgoing_drag: None,
                active_dock_swipe: false,
            },
        );
        ACTIVE_HOST_KVM_COUNT.store(map.len(), Ordering::Release);
        old
    };
    if let Some(prev) = old {
        if let Some(out) = prev.outgoing_drag {
            out.cancel_flag.store(true, Ordering::Release);
            notify_drag_tx_cancelled(&out.drag_id);
        }
        if let Some(tx) = HOST_DRAG_IO_TX.get() {
            let _ = tx.send(HostDragIoCmd::Unregister { conn_id });
        }
    }
}

/// Returns `true` if any inbound KVM host session currently has active remote focus
/// (`EnterRemote` received and not yet returned/left).
pub fn has_active_remote_focus() -> bool {
    if ACTIVE_HOST_KVM_COUNT.load(Ordering::Acquire) == 0 {
        return false;
    }
    let map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
    map.values().any(|s| s.active_return_edge.is_some())
}

/// Removes KVM host state for `conn_id`. Returns `true` if a remote KVM focus was active.
pub fn unregister_connection(conn_id: i32) -> bool {
    let removed = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        let removed = map.remove(&conn_id);
        ACTIVE_HOST_KVM_COUNT.store(map.len(), Ordering::Release);
        removed
    };
    if let Some(session) = removed {
        let was_active = session.active_return_edge.is_some();
        if session.active_dock_swipe {
            #[cfg(target_os = "macos")]
            crate::platform::macos::kvm_cancel_active_dock_swipe();
        }
        if let Some(out) = session.outgoing_drag {
            out.cancel_flag.store(true, Ordering::Release);
            notify_drag_tx_cancelled(&out.drag_id);
        }
        if let Some(tx) = HOST_DRAG_IO_TX.get() {
            let _ = tx.send(HostDragIoCmd::Unregister { conn_id });
        }
        was_active
    } else {
        false
    }
}

/// Refreshes logical displays for `conn_id` on hotplug and builds a `KvmDisplaysSnapshot` message.
pub fn on_displays_changed(conn_id: i32) -> Message {
    let displays = query_logical_displays();
    {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(session) = map.get_mut(&conn_id) {
            session.displays = displays.clone();
            session.pointer.reset();
            session.last_cursor = None;
        }
    }
    make_displays_snapshot_msg(&displays)
}

pub(crate) fn resolve_enter_remote_edge_params(
    corner_deadzone_px: u32,
    edge_push_threshold_px: u32,
) -> (u32, u32) {
    let deadzone = if corner_deadzone_px == 0 && edge_push_threshold_px == 0 {
        DEFAULT_CORNER_DEADZONE_PX
    } else {
        corner_deadzone_px.min(super::engine::MAX_CORNER_DEADZONE_PX)
    };
    let push_threshold = if edge_push_threshold_px == 0 {
        DEFAULT_EDGE_PUSH_THRESHOLD_PX
    } else {
        edge_push_threshold_px.clamp(
            super::engine::MIN_EDGE_PUSH_THRESHOLD_PX,
            super::engine::MAX_EDGE_PUSH_THRESHOLD_PX,
        )
    };
    (deadzone, push_threshold)
}

/// Activates controlled-side KVM focus for `conn_id`, computes the entry coordinate on the
/// mapped logical display edge, warps the cursor there, and arms return-edge detection.
pub fn handle_enter_remote(
    conn_id: i32,
    sender: ConnInner,
    enter: &KvmEnterRemote,
) -> Option<(i32, i32)> {
    // Wake sleeping displays unconditionally before querying geometry or computing entry_pos:
    // displays asleep on macOS may momentarily yield an empty active display list.
    #[cfg(all(target_os = "macos", not(test)))]
    {
        let _ = crate::vibe_desk_sync::native::wake_display();
    }

    let displays = query_logical_displays();
    let entry_edge = enter
        .entry_edge
        .enum_value()
        .unwrap_or(KvmEdge::KVM_EDGE_UNSPECIFIED);
    let return_edge = match enter
        .return_edge
        .enum_value()
        .unwrap_or(KvmEdge::KVM_EDGE_UNSPECIFIED)
    {
        KvmEdge::KVM_EDGE_UNSPECIFIED => entry_edge,
        edge => edge,
    };
    let (deadzone, push_threshold) = resolve_enter_remote_edge_params(
        enter.corner_deadzone_px,
        enter.edge_push_threshold_px,
    );

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    let pre_warp_pos = crate::get_cursor_pos();
    #[cfg(any(target_os = "android", target_os = "ios"))]
    let pre_warp_pos: Option<(i32, i32)> = None;

    let baseline = host_pasteboard_change_count();
    let entry_pos = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        let session = map.entry(conn_id).or_insert_with(|| HostKvmSession {
            sender: sender.clone(),
            displays: Vec::new(),
            active_return_edge: None,
            pointer: KvmPointerState::default(),
            last_cursor: None,
            file_transfer_allowed: false,
            drag_pasteboard_baseline: baseline,
            active_incoming_drag_id: None,
            outgoing_drag: None,
            active_dock_swipe: false,
        });
        session.sender = sender;
        if !displays.is_empty() {
            session.displays = displays;
        }
        let entry_pos =
            ratio_to_entry_pos(&session.displays, None, entry_edge, deadzone, enter.axis_ratio);
        session.drag_pasteboard_baseline = baseline;
        session.active_return_edge = Some(EdgeTriggerConfig {
            target_display_id: None,
            edge: return_edge,
            corner_deadzone_px: deadzone,
            edge_push_threshold_px: push_threshold,
            dwell_ms: DEFAULT_EDGE_DWELL_MS,
        });
        session.pointer.reset();
        session.last_cursor = entry_pos.map(|(ex, ey)| {
            let (ox, oy) = pre_warp_pos.unwrap_or((ex, ey));
            CursorShadow {
                last_os_x: ox,
                last_os_y: oy,
                last_injected_x: ex,
                last_injected_y: ey,
                last_at: Instant::now(),
            }
        });
        ACTIVE_HOST_KVM_COUNT.store(map.len(), Ordering::Release);
        entry_pos
    };

    if let Some((ex, ey)) = entry_pos {
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        {
            let _ = crate::set_cursor_pos(ex, ey);
        }
        log::trace!(
            "#{} KVM EnterRemote entry_edge={:?} return_edge={:?} warped=({}, {})",
            conn_id,
            entry_edge,
            return_edge,
            ex,
            ey
        );
    }

    entry_pos
}

pub fn handle_leave_remote(conn_id: i32) {
    // Only cancel an active incoming Direction-1 drag on LeaveRemote.
    // Direction-2 outgoing_drag MUST survive Controller's LeaveRemote(true) reply that arrives
    // 1 RTT after KvmEdgeReturn(dragging_files=true); it is cleaned up by handle_drag_cancel,
    // unregister_connection, completion, or replacement by a new drag.
    let (cancel_incoming_id, cancel_dock_swipe) = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(session) = map.get_mut(&conn_id) {
            session.active_return_edge = None;
            session.pointer.reset();
            session.last_cursor = None;
            let was_swiping = std::mem::replace(&mut session.active_dock_swipe, false);
            (session.active_incoming_drag_id.take(), was_swiping)
        } else {
            (None, false)
        }
    };
    if cancel_dock_swipe {
        #[cfg(target_os = "macos")]
        crate::platform::macos::kvm_cancel_active_dock_swipe();
    }
    if let Some(id) = cancel_incoming_id {
        if let Some(tx) = HOST_DRAG_IO_TX.get() {
            let _ = tx.send(HostDragIoCmd::Cancel {
                conn_id,
                drag_id: Some(id),
                cancel_native: true,
            });
        }
    }
    log::trace!("#{} KVM LeaveRemote", conn_id);
}

/// Injects a canonical `KvmDockSwipe` (Magic Mouse two-finger horizontal Space switch or
/// Trackpad vertical Mission Control / App Exposé gesture) on the controlled Mac.
pub fn handle_dock_swipe(conn_id: i32, swipe: &KvmDockSwipe) {
    let is_active = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(session) = map.get_mut(&conn_id) {
            if session.active_return_edge.is_none() {
                false
            } else {
                match swipe.phase {
                    KVM_DOCK_SWIPE_PHASE_BEGAN | KVM_DOCK_SWIPE_PHASE_CHANGED => {
                        session.active_dock_swipe = true;
                    }
                    KVM_DOCK_SWIPE_PHASE_ENDED | KVM_DOCK_SWIPE_PHASE_CANCELLED => {
                        session.active_dock_swipe = false;
                    }
                    _ => {}
                }
                true
            }
        } else {
            false
        }
    };
    if !is_active {
        return;
    }

    #[cfg(target_os = "macos")]
    {
        let os_major = crate::platform::macos::kvm_os_major_version();
        let nat = crate::platform::macos::kvm_is_natural_scrolling_enabled();
        if let Some(native) = denormalize_dock_swipe_for_os(swipe, os_major, nat) {
            crate::platform::macos::kvm_inject_dock_swipe(
                native.motion,
                native.phase,
                native.progress,
                native.velocity_x,
                native.velocity_y,
            );
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = denormalize_dock_swipe_for_os(swipe, 0, true);
}

fn spawn_host_outgoing_drag_sender(
    sender: ConnInner,
    plan: OutgoingDragPlan,
    cancel_flag: Arc<AtomicBool>,
) {
    let _ = std::thread::Builder::new()
        .name("vibe-kvm-host-drag-tx".to_owned())
        .spawn(move || {
            let (tx_window, _tx_guard) =
                register_drag_tx_window(&plan.drag_id, MAX_INFLIGHT_DRAG_CHUNKS);
            let _ = stream_outgoing_plan_with_window(
                &plan,
                &cancel_flag,
                Some(&tx_window),
                |msg| sender.send_msg(msg),
                |_| {},
            );
        });
}

pub fn handle_drag_start(conn_id: i32, sender: ConnInner, start: KvmDragStart) {
    if !is_drag_drop_enabled_in_config() {
        let _ = sender.send_msg(make_drag_cancel_msg(
            &start.drag_id,
            "drag_permission_denied",
        ));
        return;
    }

    let registered = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(session) = map.get_mut(&conn_id) {
            session.active_incoming_drag_id = Some(start.drag_id.clone());
            true
        } else {
            false
        }
    };
    if !registered {
        return;
    }

    let _ = ensure_host_drag_io_worker().send(HostDragIoCmd::Start {
        conn_id,
        sender,
        start,
    });
}

pub fn handle_drag_chunk(conn_id: i32, chunk: KvmDragChunk) {
    let prev = PENDING_HOST_DRAG_CHUNKS.fetch_add(1, Ordering::AcqRel);
    if prev >= MAX_PENDING_HOST_DRAG_CHUNKS {
        PENDING_HOST_DRAG_CHUNKS.fetch_sub(1, Ordering::AcqRel);
        let drag_id = chunk.drag_id.clone();
        handle_drag_cancel(conn_id, &drag_id, "drag_failed");
        let sender = {
            let map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
            map.get(&conn_id).map(|s| s.sender.clone())
        };
        if let Some(tx) = sender {
            let _ = tx.send_msg(make_drag_cancel_msg(&drag_id, "drag_failed"));
        }
        return;
    }
    if ensure_host_drag_io_worker()
        .send(HostDragIoCmd::Chunk { conn_id, chunk })
        .is_err()
    {
        PENDING_HOST_DRAG_CHUNKS.fetch_sub(1, Ordering::AcqRel);
    }
}

pub fn handle_drag_cancel(conn_id: i32, drag_id: &str, _reason: &str) {
    let cancel_outgoing = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(session) = map.get_mut(&conn_id) {
            if drag_id.is_empty()
                || session.active_incoming_drag_id.as_deref() == Some(drag_id)
            {
                session.active_incoming_drag_id = None;
            }
            if drag_id.is_empty()
                || session
                    .outgoing_drag
                    .as_ref()
                    .is_some_and(|o| o.drag_id == drag_id)
            {
                session.outgoing_drag.take()
            } else {
                None
            }
        } else {
            None
        }
    };
    if let Some(out) = cancel_outgoing {
        out.cancel_flag.store(true, Ordering::Release);
        notify_drag_tx_cancelled(&out.drag_id);
    }
    // Always forward explicit Cancel to the IO worker so already-dropped background
    // Promise downloads (whose active_incoming_drag_id was cleared on drop) are aborted.
    if let Some(tx) = HOST_DRAG_IO_TX.get() {
        let _ = tx.send(HostDragIoCmd::Cancel {
            conn_id,
            drag_id: if drag_id.is_empty() {
                None
            } else {
                Some(drag_id.to_owned())
            },
            cancel_native: true,
        });
    }
}

pub fn handle_drag_ready(conn_id: i32, drag_id: &str) {
    let to_stream = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(session) = map.get_mut(&conn_id) {
            if let Some(ref mut out) = session.outgoing_drag {
                if out.drag_id == drag_id {
                    out.pending_plan
                        .take()
                        .map(|plan| (session.sender.clone(), plan, out.cancel_flag.clone()))
                } else {
                    None
                }
            } else {
                None
            }
        } else {
            None
        }
    };
    if let Some((sender, plan, cancel_flag)) = to_stream {
        spawn_host_outgoing_drag_sender(sender, plan, cancel_flag);
    }
}

/// Direction-2 drag-aware relative move used by `input_service.rs`.
/// When left button is pressed and the return edge is reached, returns a candidate so the caller
/// can drop the `ENIGO` mutex and probe `NSPasteboardNameDrag` lock-free before deciding whether
/// to leave local window dragging undisturbed or initiate a reverse file drag.
pub fn step_relative_move_for_input(
    conn_id: i32,
    cur_x: i32,
    cur_y: i32,
    dx: i32,
    dy: i32,
    is_left_dragging: bool,
) -> (
    (i32, i32),
    Option<(ConnInner, Message)>,
    Option<HostDragReturnCandidate>,
) {
    if !is_left_dragging {
        let (pos, ret) = step_relative_move(conn_id, cur_x, cur_y, dx, dy, false);
        return (pos, ret, None);
    }
    let now = Instant::now();
    let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(session) = map.get_mut(&conn_id) {
        if session.displays.is_empty() {
            session.displays = query_logical_displays();
        }
        let (base_x, base_y) = match session.last_cursor {
            Some(sh)
                if now.saturating_duration_since(sh.last_at) <= CURSOR_SHADOW_WINDOW
                    && cur_x == sh.last_os_x
                    && cur_y == sh.last_os_y
                    && (cur_x != sh.last_injected_x || cur_y != sh.last_injected_y) =>
            {
                (sh.last_injected_x, sh.last_injected_y)
            }
            _ => (cur_x, cur_y),
        };
        let outcome = session.pointer.step_relative_move(
            base_x,
            base_y,
            dx,
            dy,
            &session.displays,
            session.active_return_edge.as_ref(),
            now,
        );
        session.last_cursor = Some(CursorShadow {
            last_os_x: cur_x,
            last_os_y: cur_y,
            last_injected_x: outcome.new_x,
            last_injected_y: outcome.new_y,
            last_at: now,
        });
        let cand = outcome.edge_trigger.map(|trigger| HostDragReturnCandidate {
            trigger,
            pos: (outcome.new_x, outcome.new_y),
        });
        return ((outcome.new_x, outcome.new_y), None, cand);
    }
    drop(map);
    let (pos, ret) = step_relative_move_at(conn_id, cur_x, cur_y, dx, dy, false, now);
    (pos, ret, None)
}

/// Runs AFTER `ENIGO` lock is dropped to handle edge hits during left-drag on the controlled Mac:
/// - If a Direction-1 incoming drag is active, treats hitting the return edge as a retreat cancel
///   (cancels native session & deletes temp files, sends `KvmDragCancel` + `KvmEdgeReturn(false)`).
/// - Otherwise checks `file_transfer_allowed` + `OPTION_VIBE_KVM_DRAG_DROP` + host `NSPasteboardNameDrag`,
///   and initiates a Direction-2 file drag (`Controlled -> Controller`) if confirmed.
pub fn try_complete_host_drag_return(conn_id: i32, cand: HostDragReturnCandidate) {
    #[cfg(target_os = "macos")]
    {
        try_complete_host_drag_return_with_probe(
            conn_id,
            cand,
            is_drag_drop_enabled_in_config(),
            || crate::platform::macos::kvm_drag_get_pasteboard_change_count(),
            || crate::platform::macos::kvm_drag_probe_file_urls(),
            |x, y| {
                crate::platform::macos::kvm_drag_send_cancel_esc();
                crate::platform::macos::kvm_drag_synthesize_left_mouse_button(x, y, false);
            },
        );
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (conn_id, cand);
}

#[cfg(any(target_os = "macos", test))]
fn try_complete_host_drag_return_with_probe<FCc, FPaths, FCancel>(
    conn_id: i32,
    cand: HostDragReturnCandidate,
    drag_drop_enabled: bool,
    get_change_count: FCc,
    probe_file_urls: FPaths,
    cancel_local_drag: FCancel,
) where
    FCc: FnOnce() -> i64,
    FPaths: FnOnce() -> Vec<PathBuf>,
    FCancel: FnOnce(f64, f64),
{
    enum Precheck {
        Skip,
        RetreatIncoming {
            drag_id: String,
            sender: ConnInner,
        },
        ProbeOutgoing {
            baseline: i64,
            sender: ConnInner,
        },
    }

    let precheck = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        let Some(session) = map.get_mut(&conn_id) else {
            return;
        };
        if session.active_return_edge.is_none() {
            Precheck::Skip
        } else if let Some(drag_id) = session.active_incoming_drag_id.take() {
            // P1-2: Retreat across the return edge while dragging an incoming Direction-1 session
            // cancels cleanly instead of reading our own KvmDrop pasteboard and looping back.
            session.active_return_edge = None;
            session.last_cursor = None;
            Precheck::RetreatIncoming {
                drag_id,
                sender: session.sender.clone(),
            }
        } else if !drag_drop_enabled || !session.file_transfer_allowed {
            // P0-1: Enforce file_transfer_enabled() gate before ever reading pasteboard URLs.
            Precheck::Skip
        } else {
            Precheck::ProbeOutgoing {
                baseline: session.drag_pasteboard_baseline,
                sender: session.sender.clone(),
            }
        }
    };

    let (baseline, sender) = match precheck {
        Precheck::Skip => return,
        Precheck::RetreatIncoming { drag_id, sender } => {
            if let Some(tx) = HOST_DRAG_IO_TX.get() {
                let _ = tx.send(HostDragIoCmd::Cancel {
                    conn_id,
                    drag_id: Some(drag_id.clone()),
                    cancel_native: true,
                });
            }
            let _ = sender.send_msg(make_drag_cancel_msg(&drag_id, "drag_cancelled"));
            let _ = sender.send_msg(make_edge_return_msg(cand.trigger, false));
            refresh_drag_pasteboard_baseline(conn_id);
            return;
        }
        Precheck::ProbeOutgoing { baseline, sender } => (baseline, sender),
    };

    let cur_cc = get_change_count();
    if cur_cc == baseline {
        // Normal window drag or text selection on Controlled Mac: do NOT return to Controller!
        return;
    }
    let drop_root = default_drop_cache_root();
    let paths: Vec<PathBuf> = probe_file_urls()
        .into_iter()
        .filter(|p| !p.starts_with(&drop_root))
        .collect();
    if paths.is_empty() {
        return;
    }
    {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(session) = map.get_mut(&conn_id) {
            session.drag_pasteboard_baseline = cur_cc;
        }
    }
    cancel_local_drag(cand.pos.0 as f64, cand.pos.1 as f64);

    let plan = match scan_source_paths(&paths) {
        Ok(p) => p,
        Err(err) => {
            log::trace!(
                "#{} KVM Direction-2 drag scan rejected err={}",
                conn_id,
                err.error_code()
            );
            let _ = sender.send_msg(make_drag_cancel_msg("", err.error_code()));
            return;
        }
    };

    let cancel_flag = Arc::new(AtomicBool::new(false));
    let prev_outgoing = {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        let Some(session) = map.get_mut(&conn_id) else {
            return;
        };
        if session.active_return_edge.is_none() || !session.file_transfer_allowed {
            return;
        }
        session.active_return_edge = None;
        session.last_cursor = None;
        session.outgoing_drag.replace(HostOutgoingDrag {
            drag_id: plan.drag_id.clone(),
            cancel_flag: cancel_flag.clone(),
            pending_plan: if !plan.eager_transfer {
                Some(plan.clone())
            } else {
                None
            },
        })
    };
    if let Some(prev) = prev_outgoing {
        prev.cancel_flag.store(true, Ordering::Release);
        notify_drag_tx_cancelled(&prev.drag_id);
    }

    let entry_edge = opposite_edge(cand.trigger.return_edge);
    let _ = sender.send_msg(make_edge_return_msg(cand.trigger, true));
    let _ = sender.send_msg(make_drag_start_msg(
        &plan,
        entry_edge,
        cand.trigger.axis_ratio,
    ));

    if plan.eager_transfer {
        spawn_host_outgoing_drag_sender(sender, plan, cancel_flag);
    }
}

/// Computes the next logical cursor coordinate for `MOUSE_TYPE_KVM_RELATIVE` and, if the
/// cursor triggers `KvmEdgeReturn`, returns the `(ConnInner, Message)` pair for the caller
/// to send AFTER releasing any input lock.
pub fn step_relative_move(
    conn_id: i32,
    cur_x: i32,
    cur_y: i32,
    dx: i32,
    dy: i32,
    dragging_files: bool,
) -> ((i32, i32), Option<(ConnInner, Message)>) {
    step_relative_move_at(conn_id, cur_x, cur_y, dx, dy, dragging_files, Instant::now())
}

fn step_relative_move_at(
    conn_id: i32,
    cur_x: i32,
    cur_y: i32,
    dx: i32,
    dy: i32,
    dragging_files: bool,
    now: Instant,
) -> ((i32, i32), Option<(ConnInner, Message)>) {
    let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(session) = map.get_mut(&conn_id) {
        if session.displays.is_empty() {
            session.displays = query_logical_displays();
        }
        let (base_x, base_y) = match session.last_cursor {
            Some(sh)
                if now.saturating_duration_since(sh.last_at) <= CURSOR_SHADOW_WINDOW
                    && cur_x == sh.last_os_x
                    && cur_y == sh.last_os_y
                    && (cur_x != sh.last_injected_x || cur_y != sh.last_injected_y) =>
            {
                (sh.last_injected_x, sh.last_injected_y)
            }
            _ => (cur_x, cur_y),
        };
        let outcome = session.pointer.step_relative_move(
            base_x,
            base_y,
            dx,
            dy,
            &session.displays,
            session.active_return_edge.as_ref(),
            now,
        );
        let return_msg = if let Some(trig) = outcome.edge_trigger {
            // Disarm immediately so in-flight UDP packets during the 1-RTT switch window
            // cannot enqueue duplicate KvmEdgeReturn messages on the reliable stream.
            session.active_return_edge = None;
            session.last_cursor = None;
            Some((
                session.sender.clone(),
                make_edge_return_msg(trig, dragging_files),
            ))
        } else {
            session.last_cursor = Some(CursorShadow {
                last_os_x: cur_x,
                last_os_y: cur_y,
                last_injected_x: outcome.new_x,
                last_injected_y: outcome.new_y,
                last_at: now,
            });
            None
        };
        return ((outcome.new_x, outcome.new_y), return_msg);
    }
    drop(map);

    let displays = query_logical_displays();
    let mut tmp = KvmPointerState::default();
    let outcome = tmp.step_relative_move(cur_x, cur_y, dx, dy, &displays, None, now);
    ((outcome.new_x, outcome.new_y), None)
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::message_proto::{message, misc, OptionMessage};
    use hbb_common::protobuf::Message as ProtoMessage;

    fn test_conn_inner(id: i32) -> ConnInner {
        let (tx, _rx) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        ConnInner::new(id, Some(tx), None)
    }

    #[test]
    fn host_relative_move_never_centers_and_emits_edge_return() {
        let conn_id = 910_001;
        let displays = vec![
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
        ];
        register_connection(conn_id, test_conn_inner(conn_id), displays);
        {
            let mut map = HOST_SESSIONS.lock().unwrap();
            let sess = map.get_mut(&conn_id).unwrap();
            sess.active_return_edge = Some(EdgeTriggerConfig {
                target_display_id: None,
                edge: KvmEdge::KVM_EDGE_LEFT,
                corner_deadzone_px: 60,
                edge_push_threshold_px: 12,
                dwell_ms: 70,
            });
        }

        let t0 = Instant::now();
        let ((nx, ny), ret) = step_relative_move_at(conn_id, 3835, 500, 20, 0, false, t0);
        assert_eq!((nx, ny), (3839, 500));
        assert!(ret.is_none());

        let ((nx, ny), ret) = step_relative_move_at(conn_id, 1922, 500, -25, 0, false, t0);
        assert_eq!((nx, ny), (1897, 500));
        assert!(ret.is_none());

        let ((nx, ny), ret) = step_relative_move_at(conn_id, 2, 540, -16, 0, true, t0);
        assert_eq!((nx, ny), (0, 540));
        let (_sender, msg) = ret.expect("expected KvmEdgeReturn");
        match msg.union {
            Some(message::Union::Misc(misc)) => match misc.union {
                Some(misc::Union::KvmControl(ctrl)) => match ctrl.union {
                    Some(kvm_control::Union::EdgeReturn(er)) => {
                        assert_eq!(er.return_edge.enum_value(), Ok(KvmEdge::KVM_EDGE_LEFT));
                        assert!((er.axis_ratio - 0.5).abs() < 0.01);
                        assert!(er.dragging_files);
                    }
                    other => panic!("unexpected kvm_control union: {other:?}"),
                },
                other => panic!("unexpected misc union: {other:?}"),
            },
            other => panic!("unexpected message union: {other:?}"),
        }

        // Verify P2-1: after firing KvmEdgeReturn, active_return_edge is disarmed so in-flight
        // UDP packets during the 1-RTT switch window do not emit duplicate EdgeReturn messages.
        let ((nx, ny), dup) = step_relative_move_at(conn_id, 0, 540, -25, 0, true, t0);
        assert_eq!((nx, ny), (0, 540));
        assert!(dup.is_none());

        handle_leave_remote(conn_id);
        assert!(!unregister_connection(conn_id));
    }

    #[test]
    fn burst_stale_os_cursor_accumulates_deltas_and_triggers_edge_return_once() {
        let conn_id = 910_002;
        let displays = vec![DisplayRect {
            display_id: 1,
            x: 0,
            y: 0,
            width: 1920,
            height: 1080,
            is_primary: true,
        }];
        register_connection(conn_id, test_conn_inner(conn_id), displays);
        {
            let mut map = HOST_SESSIONS.lock().unwrap();
            let sess = map.get_mut(&conn_id).unwrap();
            sess.active_return_edge = Some(EdgeTriggerConfig {
                target_display_id: None,
                edge: KvmEdge::KVM_EDGE_LEFT,
                corner_deadzone_px: 60,
                edge_push_threshold_px: 12,
                dwell_ms: 70,
            });
        }

        let t0 = Instant::now();
        // Three back-to-back burst packets arrive while macOS WindowServer still reports (10, 500).
        let ((x1, y1), r1) = step_relative_move_at(conn_id, 10, 500, -8, 0, false, t0);
        assert_eq!((x1, y1), (2, 500));
        assert!(r1.is_none());

        let ((x2, y2), r2) = step_relative_move_at(
            conn_id,
            10,
            500,
            -8,
            0,
            false,
            t0 + Duration::from_micros(50),
        );
        assert_eq!((x2, y2), (0, 500));
        assert!(r2.is_none());

        let ((x3, y3), r3) = step_relative_move_at(
            conn_id,
            10,
            500,
            -8,
            0,
            false,
            t0 + Duration::from_micros(100),
        );
        assert_eq!((x3, y3), (0, 500));
        assert!(r3.is_some(), "accumulated overflow 6+8=14 >= 12 must trigger EdgeReturn");

        // Fourth in-flight packet must NOT emit a duplicate EdgeReturn.
        let ((x4, y4), r4) = step_relative_move_at(
            conn_id,
            10,
            500,
            -20,
            0,
            false,
            t0 + Duration::from_micros(150),
        );
        assert_eq!((x4, y4), (0, 500));
        assert!(r4.is_none());

        assert!(!unregister_connection(conn_id));
    }

    #[test]
    fn cursor_shadow_resyncs_on_os_movement_or_window_expiry() {
        let conn_id = 910_003;
        let displays = vec![DisplayRect {
            display_id: 1,
            x: 0,
            y: 0,
            width: 1920,
            height: 1080,
            is_primary: true,
        }];
        register_connection(conn_id, test_conn_inner(conn_id), displays);

        let t0 = Instant::now();
        let ((x1, y1), _) = step_relative_move_at(conn_id, 100, 200, 15, 0, false, t0);
        assert_eq!((x1, y1), (115, 200));

        // Local trackpad moved OS cursor to (500, 600): must resync immediately.
        let ((x2, y2), _) = step_relative_move_at(
            conn_id,
            500,
            600,
            10,
            -5,
            false,
            t0 + Duration::from_millis(2),
        );
        assert_eq!((x2, y2), (510, 595));

        // After > 30ms window expires, even an identical OS coordinate resyncs to OS cursor.
        let ((x3, y3), _) = step_relative_move_at(
            conn_id,
            500,
            600,
            10,
            0,
            false,
            t0 + Duration::from_millis(50),
        );
        assert_eq!((x3, y3), (510, 600));

        assert!(!unregister_connection(conn_id));
    }

    #[test]
    fn logical_displays_to_display_infos_preserves_primary_and_scale() {
        let displays = vec![
            DisplayRect {
                display_id: 10,
                x: -1440,
                y: 0,
                width: 1440,
                height: 900,
                is_primary: false,
            },
            DisplayRect {
                display_id: 20,
                x: 0,
                y: 0,
                width: 2560,
                height: 1440,
                is_primary: true,
            },
        ];
        let (infos, primary_idx) = logical_displays_to_display_infos(&displays);
        assert_eq!(primary_idx, 1);
        assert_eq!(infos.len(), 2);
        assert_eq!(infos[0].x, -1440);
        assert_eq!(infos[0].width, 1440);
        assert_eq!(infos[0].scale, 1.0);
        assert_eq!(infos[1].name, "20");
    }

    #[test]
    fn kvm_control_and_disable_video_proto_roundtrip_and_unknown_compat() {
        let msg = make_displays_snapshot_msg(&[DisplayRect {
            display_id: 7,
            x: -1920,
            y: -100,
            width: 1920,
            height: 1080,
            is_primary: true,
        }]);
        let bytes = msg.write_to_bytes().unwrap();
        let decoded = Message::parse_from_bytes(&bytes).unwrap();
        match decoded.union {
            Some(message::Union::Misc(misc)) => match misc.union {
                Some(misc::Union::KvmControl(ctrl)) => match ctrl.union {
                    Some(kvm_control::Union::DisplaysSnapshot(snap)) => {
                        assert_eq!(snap.displays.len(), 1);
                        assert_eq!(snap.displays[0].display_id, 7);
                        assert_eq!(snap.displays[0].x, -1920);
                        assert_eq!(snap.displays[0].y, -100);
                    }
                    other => panic!("unexpected kvm_control: {other:?}"),
                },
                other => panic!("unexpected misc: {other:?}"),
            },
            other => panic!("unexpected msg: {other:?}"),
        }

        let empty_old = OptionMessage::new().write_to_bytes().unwrap();
        let parsed_new = OptionMessage::parse_from_bytes(&empty_old).unwrap();
        assert_eq!(
            parsed_new.disable_video.enum_value(),
            Ok(base::message_proto::option_message::BoolOption::NotSet)
        );
    }

    #[test]
    fn direction2_blocked_when_file_transfer_disallowed() {
        let conn_id = 910_010;
        let (tx, mut rx) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        let displays = vec![DisplayRect {
            display_id: 1,
            x: 0,
            y: 0,
            width: 1920,
            height: 1080,
            is_primary: true,
        }];
        register_connection(conn_id, ConnInner::new(conn_id, Some(tx), None), displays);
        {
            let mut map = HOST_SESSIONS.lock().unwrap();
            let sess = map.get_mut(&conn_id).unwrap();
            sess.active_return_edge = Some(EdgeTriggerConfig {
                target_display_id: None,
                edge: KvmEdge::KVM_EDGE_LEFT,
                corner_deadzone_px: 60,
                edge_push_threshold_px: 12,
                dwell_ms: 70,
            });
            sess.drag_pasteboard_baseline = 10;
            // Default fail-closed: file_transfer_allowed == false.
            assert!(!sess.file_transfer_allowed);
        }

        let tmp = std::env::temp_dir().join(format!(
            "vibe_kvm_host_p0_test_{}.txt",
            uuid::Uuid::new_v4()
        ));
        std::fs::write(&tmp, b"secret").unwrap();

        let cand = HostDragReturnCandidate {
            trigger: EdgeReturnTrigger {
                return_edge: KvmEdge::KVM_EDGE_LEFT,
                axis_ratio: 0.5,
            },
            pos: (0, 540),
        };
        let probed = Arc::new(AtomicBool::new(false));
        let probed_clone = probed.clone();
        let tmp_clone = tmp.clone();

        // With file_transfer_allowed == false, Direction 2 must NOT probe pasteboard or send messages.
        try_complete_host_drag_return_with_probe(
            conn_id,
            cand,
            true,
            || 11,
            move || {
                probed_clone.store(true, Ordering::Release);
                vec![tmp_clone]
            },
            |_, _| {},
        );
        assert!(!probed.load(Ordering::Acquire));
        assert!(rx.try_recv().is_err());

        // Enabling file_transfer_allowed allows Direction 2 to initiate cleanly.
        set_file_transfer_allowed(conn_id, true);
        let tmp_clone2 = tmp.clone();
        try_complete_host_drag_return_with_probe(
            conn_id,
            cand,
            true,
            || 11,
            move || vec![tmp_clone2],
            |_, _| {},
        );
        let (_, msg1) = rx.try_recv().expect("expected KvmEdgeReturn(dragging_files=true)");
        match &msg1.union {
            Some(message::Union::Misc(m)) => match &m.union {
                Some(misc::Union::KvmControl(c)) => match &c.union {
                    Some(kvm_control::Union::EdgeReturn(er)) => assert!(er.dragging_files),
                    other => panic!("expected EdgeReturn, got {other:?}"),
                },
                other => panic!("expected KvmControl, got {other:?}"),
            },
            other => panic!("expected Misc, got {other:?}"),
        }
        let (_, msg2) = rx.try_recv().expect("expected KvmDragStart");
        assert!(matches!(
            &msg2.union,
            Some(message::Union::Misc(m))
                if matches!(
                    &m.union,
                    Some(misc::Union::KvmControl(c))
                        if matches!(&c.union, Some(kvm_control::Union::DragStart(_)))
                )
        ));

        let _ = std::fs::remove_file(&tmp);
        let _ = unregister_connection(conn_id);
    }

    #[test]
    fn leave_remote_cancels_incoming_drag_but_preserves_direction2_outgoing_drag() {
        let conn_id = 910_011;
        let (tx, mut rx) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        register_connection(conn_id, ConnInner::new(conn_id, Some(tx), None), Vec::new());

        let tmp = std::env::temp_dir().join(format!(
            "vibe_kvm_host_p1_1_test_{}.bin",
            uuid::Uuid::new_v4()
        ));
        std::fs::write(&tmp, b"payload123").unwrap();
        let plan = scan_source_paths(&[tmp.clone()]).unwrap();
        let drag_id = plan.drag_id.clone();
        let cancel_flag = Arc::new(AtomicBool::new(false));

        {
            let mut map = HOST_SESSIONS.lock().unwrap();
            let sess = map.get_mut(&conn_id).unwrap();
            sess.active_incoming_drag_id = Some("incoming_dir1_01".to_owned());
            sess.outgoing_drag = Some(HostOutgoingDrag {
                drag_id: drag_id.clone(),
                cancel_flag: cancel_flag.clone(),
                pending_plan: Some(plan),
            });
        }

        // Controller sends LeaveRemote(true) 1 RTT after KvmEdgeReturn(dragging_files=true).
        handle_leave_remote(conn_id);

        {
            let map = HOST_SESSIONS.lock().unwrap();
            let sess = map.get(&conn_id).unwrap();
            // Incoming Direction-1 drag MUST be cleared, while Direction-2 outgoing_drag MUST survive.
            assert!(sess.active_incoming_drag_id.is_none());
            assert!(sess.outgoing_drag.is_some());
            assert!(sess.outgoing_drag.as_ref().unwrap().pending_plan.is_some());
        }
        assert!(
            !cancel_flag.load(Ordering::Acquire),
            "LeaveRemote must NOT cancel Direction-2 outgoing drag"
        );

        // Promise DragReadyId arriving AFTER LeaveRemote still streams chunks successfully.
        handle_drag_ready(conn_id, &drag_id);
        let mut saw_chunk = false;
        for _ in 0..50 {
            if let Ok((_, msg)) = rx.try_recv() {
                if matches!(
                    &msg.union,
                    Some(message::Union::Misc(m))
                        if matches!(
                            &m.union,
                            Some(misc::Union::KvmControl(c))
                                if matches!(&c.union, Some(kvm_control::Union::DragChunk(_)))
                        )
                ) {
                    saw_chunk = true;
                    break;
                }
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(saw_chunk, "expected Direction-2 chunks after LeaveRemote");

        let _ = std::fs::remove_file(&tmp);
        let _ = unregister_connection(conn_id);
    }

    #[test]
    fn retreat_edge_during_incoming_drag_cancels_cleanly_without_probing_pasteboard() {
        let conn_id = 910_012;
        let (tx, mut rx) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        register_connection(conn_id, ConnInner::new(conn_id, Some(tx), None), Vec::new());
        set_file_transfer_allowed(conn_id, true);
        {
            let mut map = HOST_SESSIONS.lock().unwrap();
            let sess = map.get_mut(&conn_id).unwrap();
            sess.active_return_edge = Some(EdgeTriggerConfig {
                target_display_id: None,
                edge: KvmEdge::KVM_EDGE_LEFT,
                corner_deadzone_px: 60,
                edge_push_threshold_px: 12,
                dwell_ms: 70,
            });
            sess.active_incoming_drag_id = Some("incoming_retreat1".to_owned());
        }

        let cand = HostDragReturnCandidate {
            trigger: EdgeReturnTrigger {
                return_edge: KvmEdge::KVM_EDGE_LEFT,
                axis_ratio: 0.5,
            },
            pos: (0, 540),
        };
        let probed = Arc::new(AtomicBool::new(false));
        let probed_clone = probed.clone();

        try_complete_host_drag_return_with_probe(
            conn_id,
            cand,
            true,
            || 999,
            move || {
                probed_clone.store(true, Ordering::Release);
                Vec::new()
            },
            |_, _| {},
        );

        assert!(
            !probed.load(Ordering::Acquire),
            "retreat during incoming drag must never probe pasteboard"
        );
        let (_, m1) = rx.try_recv().expect("expected KvmDragCancel");
        match &m1.union {
            Some(message::Union::Misc(m)) => match &m.union {
                Some(misc::Union::KvmControl(c)) => match &c.union {
                    Some(kvm_control::Union::DragCancel(cancel)) => {
                        assert_eq!(cancel.drag_id, "incoming_retreat1");
                        assert_eq!(cancel.reason, "drag_cancelled");
                    }
                    other => panic!("expected DragCancel, got {other:?}"),
                },
                other => panic!("expected KvmControl, got {other:?}"),
            },
            other => panic!("expected Misc, got {other:?}"),
        }
        let (_, m2) = rx.try_recv().expect("expected KvmEdgeReturn(false)");
        match &m2.union {
            Some(message::Union::Misc(m)) => match &m.union {
                Some(misc::Union::KvmControl(c)) => match &c.union {
                    Some(kvm_control::Union::EdgeReturn(er)) => {
                        assert!(!er.dragging_files);
                    }
                    other => panic!("expected EdgeReturn, got {other:?}"),
                },
                other => panic!("expected KvmControl, got {other:?}"),
            },
            other => panic!("expected Misc, got {other:?}"),
        }
        let _ = unregister_connection(conn_id);
    }

    #[test]
    fn host_drag_io_worker_rejects_bad_start_off_host_sessions_mutex() {
        let conn_id = 910_013;
        let (tx, mut rx) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        let inner = ConnInner::new(conn_id, Some(tx), None);
        register_connection(conn_id, inner.clone(), Vec::new());

        // Invalid drag_id should be rejected on the background worker without holding HOST_SESSIONS.
        let bad_start = KvmDragStart {
            drag_id: "../bad".to_owned(),
            files: Vec::new(),
            eager_transfer: true,
            ..Default::default()
        };
        handle_drag_start(conn_id, inner, bad_start);

        let mut got_cancel = false;
        for _ in 0..50 {
            if let Ok((_, msg)) = rx.try_recv() {
                if matches!(
                    &msg.union,
                    Some(message::Union::Misc(m))
                        if matches!(
                            &m.union,
                            Some(misc::Union::KvmControl(c))
                                if matches!(&c.union, Some(kvm_control::Union::DragCancel(_)))
                        )
                ) {
                    got_cancel = true;
                    break;
                }
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(got_cancel, "expected worker to emit KvmDragCancel");
        let _ = unregister_connection(conn_id);
    }

    #[test]
    fn promise_post_drop_survives_leave_remote_and_edge_hit_but_aborts_on_cancel_or_revoke() {
        let conn_id = 910_014;
        let (tx, mut rx) = hbb_common::tokio::sync::mpsc::unbounded_channel();
        let inner = ConnInner::new(conn_id, Some(tx), None);
        register_connection(conn_id, inner.clone(), Vec::new());
        set_file_transfer_allowed(conn_id, true);
        {
            let mut map = HOST_SESSIONS.lock().unwrap();
            let sess = map.get_mut(&conn_id).unwrap();
            sess.active_return_edge = Some(EdgeTriggerConfig {
                target_display_id: None,
                edge: KvmEdge::KVM_EDGE_LEFT,
                corner_deadzone_px: 60,
                edge_push_threshold_px: 12,
                dwell_ms: 70,
            });
            sess.drag_pasteboard_baseline = 42;
        }

        let drag_id = format!("prom_bg_{}", uuid::Uuid::new_v4().simple());
        let drop_dir = default_drop_cache_root().join(&drag_id);
        let start = KvmDragStart {
            drag_id: drag_id.clone(),
            files: vec![base::message_proto::KvmDragFileMeta {
                file_index: 0,
                sanitized_name: "archive.bin".to_owned(),
                size_bytes: 12,
                is_dir: false,
                ..Default::default()
            }],
            eager_transfer: false,
            ..Default::default()
        };
        handle_drag_start(conn_id, inner.clone(), start);

        // Wait until worker created the staging dir for this promise drag.
        for _ in 0..100 {
            if drop_dir.is_dir() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(drop_dir.is_dir(), "expected worker to create staging dir");

        // Simulate successful native drop (DragEnded { delivered: true }) while chunks are still pending.
        let _ = ensure_host_drag_io_worker().send(HostDragIoCmd::DragEnded {
            conn_id,
            drag_id: drag_id.clone(),
            delivered: true,
        });
        for _ in 0..100 {
            let cleared = {
                let map = HOST_SESSIONS.lock().unwrap();
                map.get(&conn_id)
                    .is_some_and(|s| s.active_incoming_drag_id.is_none())
            };
            if cleared {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(HOST_SESSIONS
            .lock()
            .unwrap()
            .get(&conn_id)
            .unwrap()
            .active_incoming_drag_id
            .is_none());

        // 1) Hitting the return edge with unchanged pasteboard must NOT retreat-cancel the background Promise.
        let cand = HostDragReturnCandidate {
            trigger: EdgeReturnTrigger {
                return_edge: KvmEdge::KVM_EDGE_LEFT,
                axis_ratio: 0.5,
            },
            pos: (0, 540),
        };
        try_complete_host_drag_return_with_probe(
            conn_id,
            cand,
            true,
            || 42,
            Vec::new,
            |_, _| {},
        );
        assert!(rx.try_recv().is_err());

        // 2) Controller's LeaveRemote(true) must NOT cancel the already-dropped Promise download.
        handle_leave_remote(conn_id);

        // 3) Subsequent KvmDragChunk still writes cleanly to the staged file!
        handle_drag_chunk(
            conn_id,
            KvmDragChunk {
                drag_id: drag_id.clone(),
                file_index: 0,
                offset: 0,
                data: b"part1_".to_vec().into(),
                eof: false,
                ..Default::default()
            },
        );
        let staged_file = drop_dir.join("archive.bin");
        for _ in 0..100 {
            if staged_file.is_file() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(staged_file.is_file(), "expected post-drop chunk to be written");

        // 4) Explicit handle_drag_cancel MUST still abort & remove the background Promise dir.
        handle_drag_cancel(conn_id, &drag_id, "drag_cancelled");
        for _ in 0..100 {
            if !drop_dir.exists() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(!drop_dir.exists(), "explicit cancel must delete background Promise dir");

        // 5) Permission revocation (set_file_transfer_allowed(false)) MUST also abort a post-drop Promise.
        let drag_id2 = format!("prom_rv_{}", uuid::Uuid::new_v4().simple());
        let drop_dir2 = default_drop_cache_root().join(&drag_id2);
        handle_drag_start(
            conn_id,
            inner,
            KvmDragStart {
                drag_id: drag_id2.clone(),
                files: vec![base::message_proto::KvmDragFileMeta {
                    file_index: 0,
                    sanitized_name: "revoked.bin".to_owned(),
                    size_bytes: 12,
                    is_dir: false,
                    ..Default::default()
                }],
                eager_transfer: false,
                ..Default::default()
            },
        );
        for _ in 0..100 {
            if drop_dir2.is_dir() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(drop_dir2.is_dir());
        let _ = ensure_host_drag_io_worker().send(HostDragIoCmd::DragEnded {
            conn_id,
            drag_id: drag_id2.clone(),
            delivered: true,
        });
        for _ in 0..100 {
            let cleared = {
                let map = HOST_SESSIONS.lock().unwrap();
                map.get(&conn_id)
                    .is_some_and(|s| s.active_incoming_drag_id.is_none())
            };
            if cleared {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        set_file_transfer_allowed(conn_id, false);
        for _ in 0..100 {
            if !drop_dir2.exists() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(
            !drop_dir2.exists(),
            "revoking file_transfer_allowed must delete background Promise dir"
        );

        let _ = unregister_connection(conn_id);
    }

    #[test]
    fn resolve_enter_remote_edge_params_supports_zero_deadzone_and_clamps() {
        assert_eq!(resolve_enter_remote_edge_params(0, 0), (60, 12));
        assert_eq!(resolve_enter_remote_edge_params(0, 12), (0, 12));
        assert_eq!(
            resolve_enter_remote_edge_params(999, 999),
            (
                super::super::engine::MAX_CORNER_DEADZONE_PX,
                super::super::engine::MAX_EDGE_PUSH_THRESHOLD_PX,
            )
        );
    }

    #[test]
    fn has_active_remote_focus_tracks_enter_and_leave_remote() {
        let conn_id = 910_015;
        let inner = test_conn_inner(conn_id);
        let displays = vec![DisplayRect {
            display_id: 1,
            x: 0,
            y: 0,
            width: 1920,
            height: 1080,
            is_primary: true,
        }];
        register_connection(conn_id, inner.clone(), displays);
        assert!(
            HOST_SESSIONS
                .lock()
                .unwrap()
                .get(&conn_id)
                .is_some_and(|s| s.active_return_edge.is_none()),
            "newly registered idle KVM connection must not report active remote focus"
        );

        let enter = KvmEnterRemote {
            entry_edge: KvmEdge::KVM_EDGE_LEFT.into(),
            return_edge: KvmEdge::KVM_EDGE_LEFT.into(),
            axis_ratio: 0.5,
            corner_deadzone_px: 60,
            edge_push_threshold_px: 12,
            ..Default::default()
        };
        let _ = handle_enter_remote(conn_id, inner, &enter);
        assert!(has_active_remote_focus());

        handle_leave_remote(conn_id);
        assert!(
            HOST_SESSIONS
                .lock()
                .unwrap()
                .get(&conn_id)
                .is_some_and(|s| s.active_return_edge.is_none()),
            "LeaveRemote must clear active remote focus"
        );
        assert!(!unregister_connection(conn_id));
    }
}

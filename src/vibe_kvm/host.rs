use super::geometry::{
    ratio_to_entry_pos, DisplayRect, EdgeReturnTrigger, EdgeTriggerConfig, KvmPointerState,
    DEFAULT_CORNER_DEADZONE_PX, DEFAULT_EDGE_DWELL_MS, DEFAULT_EDGE_PUSH_THRESHOLD_PX,
};
use crate::server::ConnInner;
use base::message_proto::{
    kvm_control, DisplayInfo, KvmControl, KvmDisplayRect, KvmDisplaysSnapshot, KvmEdge,
    KvmEdgeReturn, KvmEnterRemote, Message, Misc,
};
use hbb_common::log;
use std::{
    collections::HashMap,
    sync::Mutex,
    time::{Duration, Instant},
};

/// Window during which an unchanged OS cursor coordinate after an async `CGEventPost`
/// (macOS WindowServer Mach IPC lag) continues accumulating relative deltas from the
/// last injected coordinate instead of dropping burst displacements.
const CURSOR_SHADOW_WINDOW: Duration = Duration::from_millis(30);

#[derive(Clone, Copy, Debug)]
struct CursorShadow {
    last_os_x: i32,
    last_os_y: i32,
    last_injected_x: i32,
    last_injected_y: i32,
    last_at: Instant,
}

struct HostKvmSession {
    sender: ConnInner,
    displays: Vec<DisplayRect>,
    active_return_edge: Option<EdgeTriggerConfig>,
    pointer: KvmPointerState,
    last_cursor: Option<CursorShadow>,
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
            return Vec::new();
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

pub fn register_connection(conn_id: i32, sender: ConnInner, displays: Vec<DisplayRect>) {
    let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
    map.insert(
        conn_id,
        HostKvmSession {
            sender,
            displays,
            active_return_edge: None,
            pointer: KvmPointerState::default(),
            last_cursor: None,
        },
    );
}

/// Removes KVM host state for `conn_id`. Returns `true` if a remote KVM focus was active.
pub fn unregister_connection(conn_id: i32) -> bool {
    let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
    map.remove(&conn_id)
        .map(|s| s.active_return_edge.is_some())
        .unwrap_or(false)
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

/// Activates controlled-side KVM focus for `conn_id`, computes the entry coordinate on the
/// mapped logical display edge, warps the cursor there, and arms return-edge detection.
pub fn handle_enter_remote(
    conn_id: i32,
    sender: ConnInner,
    enter: &KvmEnterRemote,
) -> Option<(i32, i32)> {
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
    let deadzone = if enter.corner_deadzone_px == 0 {
        DEFAULT_CORNER_DEADZONE_PX
    } else {
        enter.corner_deadzone_px
    };
    let push_threshold = if enter.edge_push_threshold_px == 0 {
        DEFAULT_EDGE_PUSH_THRESHOLD_PX
    } else {
        enter.edge_push_threshold_px
    };
    let entry_pos = ratio_to_entry_pos(&displays, None, entry_edge, deadzone, enter.axis_ratio);

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    let pre_warp_pos = crate::get_cursor_pos();
    #[cfg(any(target_os = "android", target_os = "ios"))]
    let pre_warp_pos: Option<(i32, i32)> = None;

    {
        let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        let session = map.entry(conn_id).or_insert_with(|| HostKvmSession {
            sender: sender.clone(),
            displays: Vec::new(),
            active_return_edge: None,
            pointer: KvmPointerState::default(),
            last_cursor: None,
        });
        session.sender = sender;
        session.displays = displays;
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
    }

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
    let mut map = HOST_SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(session) = map.get_mut(&conn_id) {
        session.active_return_edge = None;
        session.pointer.reset();
        session.last_cursor = None;
    }
    log::trace!("#{} KVM LeaveRemote", conn_id);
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
}

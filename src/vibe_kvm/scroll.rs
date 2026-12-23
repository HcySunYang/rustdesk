use crate::common::input::{
    MOUSE_SCROLL_DIR_MASK, MOUSE_SCROLL_DIR_NATURAL, MOUSE_SCROLL_DIR_SHIFT,
    MOUSE_SCROLL_DIR_TRADITIONAL, MOUSE_SCROLL_PHASE_BEGAN, MOUSE_SCROLL_PHASE_CHANGED,
    MOUSE_SCROLL_PHASE_ENDED, MOUSE_SCROLL_PHASE_MASK, MOUSE_SCROLL_PHASE_MOMENTUM_BEGIN,
    MOUSE_SCROLL_PHASE_MOMENTUM_CONTINUE, MOUSE_SCROLL_PHASE_MOMENTUM_END,
    MOUSE_SCROLL_PHASE_SHIFT, MOUSE_SCROLL_PHASE_UNSPECIFIED, MOUSE_TYPE_TRACKPAD,
    MOUSE_TYPE_WHEEL,
};
use base::message_proto::{kvm_control, KvmControl, KvmDockSwipe, Message, Misc, MouseEvent};

/// Matches `enigo`'s macOS `MAX_SCROLL_DELTA` and prevents `-i32::MIN` overflow.
pub const MAX_KVM_SCROLL_DELTA: i32 = 4096;

pub const KVM_DOCK_SWIPE_MOTION_HORIZONTAL: u32 = 1;
pub const KVM_DOCK_SWIPE_MOTION_VERTICAL: u32 = 2;

pub const KVM_DOCK_SWIPE_PHASE_BEGAN: u32 = 1;
pub const KVM_DOCK_SWIPE_PHASE_CHANGED: u32 = 2;
pub const KVM_DOCK_SWIPE_PHASE_ENDED: u32 = 4;
pub const KVM_DOCK_SWIPE_PHASE_CANCELLED: u32 = 8;

/// Sentinel indicating the CGEvent did not expose `invertedFromDevice` (field 136).
pub const KVM_DOCK_SWIPE_INVERTED_UNKNOWN: u8 = 0xFF;

const MAX_DOCK_SWIPE_PROGRESS: f32 = 20.0;
const MAX_DOCK_SWIPE_VELOCITY: f32 = 20_000.0;

pub const CG_SCROLL_PHASE_NONE: u32 = 0;
pub const CG_SCROLL_PHASE_BEGAN: u32 = 1;
pub const CG_SCROLL_PHASE_CHANGED: u32 = 2;
pub const CG_SCROLL_PHASE_ENDED: u32 = 4;
pub const CG_SCROLL_PHASE_CANCELLED: u32 = 8;
pub const CG_SCROLL_PHASE_MAY_BEGIN: u32 = 128;

pub const CG_MOMENTUM_PHASE_NONE: u32 = 0;
pub const CG_MOMENTUM_PHASE_BEGIN: u32 = 1;
pub const CG_MOMENTUM_PHASE_CONTINUE: u32 = 2;
pub const CG_MOMENTUM_PHASE_END: u32 = 3;

/// Raw scroll fields captured from a macOS `CGEvent` (`kCGEventScrollWheel`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RawMacScrollEvent {
    /// Horizontal delta (`kCGScrollWheelEventPointDeltaAxis2` if continuous, else `DeltaAxis2`).
    pub point_delta_x: i32,
    /// Vertical delta (`kCGScrollWheelEventPointDeltaAxis1` if continuous, else `DeltaAxis1`).
    pub point_delta_y: i32,
    /// `kCGScrollWheelEventIsContinuous != 0` (Magic Mouse / Trackpad).
    pub is_continuous: bool,
    /// `kCGScrollWheelEventScrollPhase` (field 99).
    pub scroll_phase: u32,
    /// `kCGScrollWheelEventMomentumPhase` (field 123).
    pub momentum_phase: u32,
    /// `NSEvent.isDirectionInvertedFromDevice` (field 137, `true` when Natural Scrolling is ON).
    pub is_direction_inverted: bool,
}

/// Maps CoreGraphics scroll/momentum phase bitmasks into `MouseEvent.mask` phase codes.
#[inline]
pub fn encode_cg_scroll_phase(scroll_phase: u32, momentum_phase: u32, has_delta: bool) -> i32 {
    if momentum_phase != CG_MOMENTUM_PHASE_NONE {
        return match momentum_phase {
            CG_MOMENTUM_PHASE_BEGIN => MOUSE_SCROLL_PHASE_MOMENTUM_BEGIN,
            CG_MOMENTUM_PHASE_CONTINUE => MOUSE_SCROLL_PHASE_MOMENTUM_CONTINUE,
            CG_MOMENTUM_PHASE_END => MOUSE_SCROLL_PHASE_MOMENTUM_END,
            _ => MOUSE_SCROLL_PHASE_UNSPECIFIED,
        };
    }
    match scroll_phase {
        CG_SCROLL_PHASE_BEGAN => MOUSE_SCROLL_PHASE_BEGAN,
        CG_SCROLL_PHASE_CHANGED => MOUSE_SCROLL_PHASE_CHANGED,
        // Map Cancelled to Ended so the controlled Mac cleanly terminates the AppKit gesture.
        CG_SCROLL_PHASE_ENDED | CG_SCROLL_PHASE_CANCELLED => MOUSE_SCROLL_PHASE_ENDED,
        CG_SCROLL_PHASE_MAY_BEGIN if has_delta => MOUSE_SCROLL_PHASE_BEGAN,
        _ => MOUSE_SCROLL_PHASE_UNSPECIFIED,
    }
}

/// Encodes a raw macOS `CGEvent` scroll wheel event into a VibeRemote `MouseEvent`.
///
/// Sign calibration across the macOS controlled pipeline:
/// 1. `src/server/input_service.rs` (`MOUSE_TYPE_WHEEL | MOUSE_TYPE_TRACKPAD`) negates both axes
///    on macOS: `x = -evt.x`, `y = -evt.y`.
/// 2. `libs/enigo/src/macos/macos_impl.rs` (`mouse_scroll_xy` -> `normalize_scroll_delta`)
///    negates both axes again: `cg_dx = -x = +evt.x`, `cg_dy = -y = +evt.y`, and passes
///    `(wheel1 = cg_dy, wheel2 = cg_dx)` to `CGEventCreateScrollWheelEvent`.
///
/// Therefore preserving the raw CoreGraphics sign in `(evt.x, evt.y)` produces 100% identical
/// `point_delta_x/y` (and macOS natural scrolling direction) on the controlled Mac.
pub fn encode_macos_scroll_event(raw: RawMacScrollEvent) -> Option<MouseEvent> {
    let dx = raw
        .point_delta_x
        .clamp(-MAX_KVM_SCROLL_DELTA, MAX_KVM_SCROLL_DELTA);
    let dy = raw
        .point_delta_y
        .clamp(-MAX_KVM_SCROLL_DELTA, MAX_KVM_SCROLL_DELTA);

    if raw.is_continuous {
        let phase_code =
            encode_cg_scroll_phase(raw.scroll_phase, raw.momentum_phase, dx != 0 || dy != 0);
        if dx == 0 && dy == 0 && phase_code == MOUSE_SCROLL_PHASE_UNSPECIFIED {
            return None;
        }
        let dir_code = if raw.is_direction_inverted {
            MOUSE_SCROLL_DIR_NATURAL
        } else {
            MOUSE_SCROLL_DIR_TRADITIONAL
        };
        let mask = MOUSE_TYPE_TRACKPAD
            | ((phase_code & MOUSE_SCROLL_PHASE_MASK) << MOUSE_SCROLL_PHASE_SHIFT)
            | ((dir_code & MOUSE_SCROLL_DIR_MASK) << MOUSE_SCROLL_DIR_SHIFT);
        Some(MouseEvent {
            mask,
            x: dx,
            y: dy,
            ..Default::default()
        })
    } else {
        if dx == 0 && dy == 0 {
            return None;
        }
        Some(MouseEvent {
            mask: MOUSE_TYPE_WHEEL,
            x: dx,
            y: dy,
            ..Default::default()
        })
    }
}

/// Raw macOS DockSwipe gesture sample captured from `kCGSessionEventTap`
/// (Magic Mouse two-finger horizontal swipe for Spaces / full-screen apps, or
/// Trackpad 3/4-finger horizontal/vertical dock swipes).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RawMacDockSwipeEvent {
    pub motion: u32,
    pub phase: u32,
    pub progress: f32,
    pub velocity_x: f32,
    pub velocity_y: f32,
    /// `0` = not inverted, `1` = inverted from device (field 136), `0xFF` = unknown.
    pub inverted_from_device: u8,
}

/// Canonical wire-level DockSwipe gesture independent of sender/receiver macOS version
/// and natural-scrolling preference:
/// - Horizontal (`motion == 1`): `+` moves toward the Space on the right, `-` toward the left.
/// - Vertical (`motion == 2`): `+` opens Mission Control (up), `-` opens App Exposé (down).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CanonicalDockSwipe {
    pub motion: u32,
    pub phase: u32,
    pub progress: f32,
    pub velocity_x: f32,
    pub velocity_y: f32,
}

#[inline]
fn sanitize_float(v: f32, max_abs: f32) -> f32 {
    if !v.is_finite() {
        return 0.0;
    }
    let clamped = v.clamp(-max_abs, max_abs);
    if clamped == 0.0 {
        0.0
    } else {
        clamped
    }
}

#[inline]
pub fn is_valid_dock_swipe_motion(motion: u32) -> bool {
    matches!(
        motion,
        KVM_DOCK_SWIPE_MOTION_HORIZONTAL | KVM_DOCK_SWIPE_MOTION_VERTICAL
    )
}

#[inline]
pub fn is_valid_dock_swipe_phase(phase: u32) -> bool {
    matches!(
        phase,
        KVM_DOCK_SWIPE_PHASE_BEGAN
            | KVM_DOCK_SWIPE_PHASE_CHANGED
            | KVM_DOCK_SWIPE_PHASE_ENDED
            | KVM_DOCK_SWIPE_PHASE_CANCELLED
    )
}

/// Normalizes a raw macOS DockSwipe event from the controller Mac into canonical sign:
/// - macOS >= 27: raw `IOHIDEvent` horizontal progress/velocity `< 0` moves to the right Space
///   when natural scrolling is enabled (`> 0` when disabled), because WindowServer applies the
///   user's scroll direction after event creation.
/// - macOS <= 26 (Sonoma / Sequoia / Tahoe): WindowServer already expresses `field 124/129`
///   in logical Space direction (`+` = right Space, `-` = left Space), matching synthetic
///   injection with `field 136 (invertedFromDevice) = 0`.
pub fn normalize_dock_swipe_to_canonical(
    raw: RawMacDockSwipeEvent,
    os_major: u32,
    natural_scrolling: bool,
) -> Option<CanonicalDockSwipe> {
    if !is_valid_dock_swipe_motion(raw.motion) || !is_valid_dock_swipe_phase(raw.phase) {
        return None;
    }
    let mut progress = sanitize_float(raw.progress, MAX_DOCK_SWIPE_PROGRESS);
    let mut velocity_x = sanitize_float(raw.velocity_x, MAX_DOCK_SWIPE_VELOCITY);
    let velocity_y = sanitize_float(raw.velocity_y, MAX_DOCK_SWIPE_VELOCITY);

    if raw.motion == KVM_DOCK_SWIPE_MOTION_HORIZONTAL && os_major >= 27 && natural_scrolling {
        progress = -progress;
        velocity_x = -velocity_x;
    }

    Some(CanonicalDockSwipe {
        motion: raw.motion,
        phase: raw.phase,
        progress: if progress == 0.0 { 0.0 } else { progress },
        velocity_x: if velocity_x == 0.0 { 0.0 } else { velocity_x },
        velocity_y,
    })
}

/// Converts a canonical `KvmDockSwipe` received on the controlled Mac into the target OS's
/// native sign expected by `MacKvmInjectDockSwipe`:
/// - macOS >= 27: WindowServer applies `target_natural_scrolling` to the attached `IOHIDEvent`,
///   so horizontal values are negated when `target_natural_scrolling == true`.
/// - macOS <= 26: synthetic CGEvent sets `field 136 (invertedFromDevice) = 0`, so canonical
///   `+` maps directly to right Space / Mission Control.
pub fn denormalize_dock_swipe_for_os(
    swipe: &KvmDockSwipe,
    target_os_major: u32,
    target_natural_scrolling: bool,
) -> Option<CanonicalDockSwipe> {
    if !is_valid_dock_swipe_motion(swipe.motion) || !is_valid_dock_swipe_phase(swipe.phase) {
        return None;
    }
    let mut progress = sanitize_float(swipe.progress, MAX_DOCK_SWIPE_PROGRESS);
    let mut velocity_x = sanitize_float(swipe.velocity_x, MAX_DOCK_SWIPE_VELOCITY);
    let velocity_y = sanitize_float(swipe.velocity_y, MAX_DOCK_SWIPE_VELOCITY);

    if swipe.motion == KVM_DOCK_SWIPE_MOTION_HORIZONTAL
        && target_os_major >= 27
        && target_natural_scrolling
    {
        progress = -progress;
        velocity_x = -velocity_x;
    }

    Some(CanonicalDockSwipe {
        motion: swipe.motion,
        phase: swipe.phase,
        progress: if progress == 0.0 { 0.0 } else { progress },
        velocity_x: if velocity_x == 0.0 { 0.0 } else { velocity_x },
        velocity_y,
    })
}

pub fn make_dock_swipe_msg(swipe: CanonicalDockSwipe) -> Message {
    let proto = KvmDockSwipe {
        motion: swipe.motion,
        phase: swipe.phase,
        progress: swipe.progress,
        velocity_x: swipe.velocity_x,
        velocity_y: swipe.velocity_y,
        ..Default::default()
    };
    let mut ctrl = KvmControl::new();
    ctrl.union = Some(kvm_control::Union::DockSwipe(proto));
    let mut misc = Misc::new();
    misc.set_kvm_control(ctrl);
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::common::input::MOUSE_TYPE_MASK;

    #[cfg(target_os = "macos")]
    fn enigo_normalize(delta: i32) -> i32 {
        enigo::Enigo::normalize_scroll_delta(delta)
    }

    #[cfg(not(target_os = "macos"))]
    fn enigo_normalize(delta: i32) -> i32 {
        delta
            .saturating_neg()
            .clamp(-MAX_KVM_SCROLL_DELTA, MAX_KVM_SCROLL_DELTA)
    }

    #[cfg(not(target_os = "ios"))]
    fn simulate_controlled_macos_pipeline(
        raw: RawMacScrollEvent,
    ) -> Option<(i32, i32, bool, u32, u32, bool)> {
        let evt = encode_macos_scroll_event(raw)?;
        let (x, y, is_track_pad, scroll_phase, momentum_phase, is_direction_inverted) =
            crate::server::input_service::macos_scroll_event_to_enigo_args(&evt)?;
        let cg_dx = enigo_normalize(x);
        let cg_dy = enigo_normalize(y);
        if cg_dx == 0
            && cg_dy == 0
            && (!is_track_pad || (scroll_phase == 0 && momentum_phase == 0))
        {
            return None;
        }
        Some((
            cg_dx,
            cg_dy,
            is_track_pad,
            scroll_phase,
            momentum_phase,
            is_direction_inverted,
        ))
    }

    #[cfg(not(target_os = "ios"))]
    #[test]
    fn continuous_scroll_preserves_exact_sign_and_all_phases_end_to_end() {
        let cases = [
            (0, -18, CG_SCROLL_PHASE_BEGAN, 0, true, 0, -18, 1, 0, true),
            (12, -24, CG_SCROLL_PHASE_CHANGED, 0, true, 12, -24, 2, 0, true),
            (-7, 15, CG_SCROLL_PHASE_CHANGED, 0, false, -7, 15, 2, 0, false),
            (0, 0, CG_SCROLL_PHASE_ENDED, 0, true, 0, 0, 4, 0, true),
            (0, 0, CG_SCROLL_PHASE_CANCELLED, 0, false, 0, 0, 4, 0, false),
            (0, -10, 0, CG_MOMENTUM_PHASE_BEGIN, true, 0, -10, 0, 1, true),
            (3, -5, 0, CG_MOMENTUM_PHASE_CONTINUE, false, 3, -5, 0, 2, false),
            (0, 0, 0, CG_MOMENTUM_PHASE_END, true, 0, 0, 0, 3, true),
        ];

        for (dx, dy, sp, mp, inv, exp_dx, exp_dy, exp_sp, exp_mp, exp_inv) in cases {
            let raw = RawMacScrollEvent {
                point_delta_x: dx,
                point_delta_y: dy,
                is_continuous: true,
                scroll_phase: sp,
                momentum_phase: mp,
                is_direction_inverted: inv,
            };
            let res = simulate_controlled_macos_pipeline(raw)
                .unwrap_or_else(|| panic!("expected event for {raw:?}"));
            assert_eq!(
                res,
                (exp_dx, exp_dy, true, exp_sp, exp_mp, exp_inv),
                "case {raw:?}"
            );
        }
    }

    #[cfg(not(target_os = "ios"))]
    #[test]
    fn discrete_wheel_preserves_sign_and_zero_phase() {
        for (dx, dy) in [(0, 3), (0, -3), (2, 0), (-2, 4)] {
            let raw = RawMacScrollEvent {
                point_delta_x: dx,
                point_delta_y: dy,
                is_continuous: false,
                scroll_phase: CG_SCROLL_PHASE_CHANGED,
                momentum_phase: CG_MOMENTUM_PHASE_CONTINUE,
                is_direction_inverted: false,
            };
            let evt = encode_macos_scroll_event(raw).unwrap();
            assert_eq!(evt.mask & MOUSE_TYPE_MASK, MOUSE_TYPE_WHEEL);
            let res = simulate_controlled_macos_pipeline(raw).unwrap();
            assert_eq!(res, (dx, dy, false, 0, 0, false));
        }

        assert!(encode_macos_scroll_event(RawMacScrollEvent {
            point_delta_x: 0,
            point_delta_y: 0,
            is_continuous: false,
            scroll_phase: 0,
            momentum_phase: 0,
            is_direction_inverted: false,
        })
        .is_none());
        assert!(encode_macos_scroll_event(RawMacScrollEvent {
            point_delta_x: 0,
            point_delta_y: 0,
            is_continuous: true,
            scroll_phase: CG_SCROLL_PHASE_MAY_BEGIN,
            momentum_phase: 0,
            is_direction_inverted: true,
        })
        .is_none());
    }

    #[cfg(not(target_os = "ios"))]
    #[test]
    fn extreme_deltas_clamp_safely_without_overflow() {
        let raw = RawMacScrollEvent {
            point_delta_x: i32::MIN,
            point_delta_y: i32::MAX,
            is_continuous: true,
            scroll_phase: CG_SCROLL_PHASE_CHANGED,
            momentum_phase: 0,
            is_direction_inverted: true,
        };
        let res = simulate_controlled_macos_pipeline(raw).unwrap();
        assert_eq!(
            res,
            (-MAX_KVM_SCROLL_DELTA, MAX_KVM_SCROLL_DELTA, true, 2, 0, true)
        );
    }

    #[test]
    fn dock_swipe_cross_os_horizontal_sign_round_trip() {
        // Every sender OS/natural-scrolling combination representing "move to right Space":
        let sender_cases = [
            // (os_major, natural_scrolling, inverted_field, raw_progress, raw_vel_x)
            (27, true, KVM_DOCK_SWIPE_INVERTED_UNKNOWN, -0.75, -400.0),
            (27, false, KVM_DOCK_SWIPE_INVERTED_UNKNOWN, 0.75, 400.0),
            (26, true, 1, 0.75, 400.0),
            (26, false, 0, 0.75, 400.0),
            (15, true, 1, 0.75, 400.0),
            (15, false, 0, 0.75, 400.0),
            (15, true, KVM_DOCK_SWIPE_INVERTED_UNKNOWN, 0.75, 400.0),
        ];

        for (src_os, src_nat, inv, raw_p, raw_vx) in sender_cases {
            let canon = normalize_dock_swipe_to_canonical(
                RawMacDockSwipeEvent {
                    motion: KVM_DOCK_SWIPE_MOTION_HORIZONTAL,
                    phase: KVM_DOCK_SWIPE_PHASE_ENDED,
                    progress: raw_p,
                    velocity_x: raw_vx,
                    velocity_y: 0.0,
                    inverted_from_device: inv,
                },
                src_os,
                src_nat,
            )
            .expect("valid horizontal swipe");
            assert_eq!(canon.progress, 0.75, "src=({src_os},{src_nat},{inv})");
            assert_eq!(canon.velocity_x, 400.0, "src=({src_os},{src_nat},{inv})");

            let proto = KvmDockSwipe {
                motion: canon.motion,
                phase: canon.phase,
                progress: canon.progress,
                velocity_x: canon.velocity_x,
                velocity_y: canon.velocity_y,
                ..Default::default()
            };

            // Same-OS identity invariant: denormalize(normalize(x, os, nat), os, nat) == x.
            let same_os = denormalize_dock_swipe_for_os(&proto, src_os, src_nat).unwrap();
            assert_eq!(same_os.progress, raw_p, "same-OS identity ({src_os},{src_nat})");
            assert_eq!(same_os.velocity_x, raw_vx, "same-OS identity ({src_os},{src_nat})");

            // Target macOS 27 (natural scrolling ON -> negative native, OFF -> positive native)
            let dst27_nat = denormalize_dock_swipe_for_os(&proto, 27, true).unwrap();
            assert_eq!(dst27_nat.progress, -0.75);
            assert_eq!(dst27_nat.velocity_x, -400.0);

            let dst27_non = denormalize_dock_swipe_for_os(&proto, 27, false).unwrap();
            assert_eq!(dst27_non.progress, 0.75);
            assert_eq!(dst27_non.velocity_x, 400.0);

            // Target macOS <= 26 (always field 136 = 0 -> positive native)
            let dst15 = denormalize_dock_swipe_for_os(&proto, 15, true).unwrap();
            assert_eq!(dst15.progress, 0.75);
            assert_eq!(dst15.velocity_x, 400.0);

            let dst26_nat = denormalize_dock_swipe_for_os(&proto, 26, true).unwrap();
            assert_eq!(dst26_nat.progress, 0.75);
            assert_eq!(dst26_nat.velocity_x, 400.0);

            let dst26_non = denormalize_dock_swipe_for_os(&proto, 26, false).unwrap();
            assert_eq!(dst26_non.progress, 0.75);
            assert_eq!(dst26_non.velocity_x, 400.0);
        }
    }

    #[test]
    fn dock_swipe_rejects_invalid_and_sanitizes_non_finite() {
        assert!(normalize_dock_swipe_to_canonical(
            RawMacDockSwipeEvent {
                motion: 99,
                phase: KVM_DOCK_SWIPE_PHASE_BEGAN,
                progress: 0.0,
                velocity_x: 0.0,
                velocity_y: 0.0,
                inverted_from_device: 0,
            },
            27,
            true,
        )
        .is_none());

        assert!(normalize_dock_swipe_to_canonical(
            RawMacDockSwipeEvent {
                motion: KVM_DOCK_SWIPE_MOTION_HORIZONTAL,
                phase: 128,
                progress: 0.0,
                velocity_x: 0.0,
                velocity_y: 0.0,
                inverted_from_device: 0,
            },
            27,
            true,
        )
        .is_none());

        let sanitized = normalize_dock_swipe_to_canonical(
            RawMacDockSwipeEvent {
                motion: KVM_DOCK_SWIPE_MOTION_VERTICAL,
                phase: KVM_DOCK_SWIPE_PHASE_CHANGED,
                progress: f32::NAN,
                velocity_x: f32::INFINITY,
                velocity_y: -999_999.0,
                inverted_from_device: 1,
            },
            27,
            true,
        )
        .unwrap();
        assert_eq!(sanitized.progress, 0.0);
        assert_eq!(sanitized.velocity_x, 0.0);
        assert_eq!(sanitized.velocity_y, -MAX_DOCK_SWIPE_VELOCITY);
    }
}

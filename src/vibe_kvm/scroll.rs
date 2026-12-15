use crate::common::input::{
    MOUSE_SCROLL_PHASE_BEGAN, MOUSE_SCROLL_PHASE_CHANGED, MOUSE_SCROLL_PHASE_ENDED,
    MOUSE_SCROLL_PHASE_MASK, MOUSE_SCROLL_PHASE_MOMENTUM_BEGIN,
    MOUSE_SCROLL_PHASE_MOMENTUM_CONTINUE, MOUSE_SCROLL_PHASE_MOMENTUM_END,
    MOUSE_SCROLL_PHASE_SHIFT, MOUSE_SCROLL_PHASE_UNSPECIFIED, MOUSE_TYPE_TRACKPAD,
    MOUSE_TYPE_WHEEL,
};
use base::message_proto::MouseEvent;

/// Matches `enigo`'s macOS `MAX_SCROLL_DELTA` and prevents `-i32::MIN` overflow.
pub const MAX_KVM_SCROLL_DELTA: i32 = 4096;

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
        let mask = MOUSE_TYPE_TRACKPAD
            | ((phase_code & MOUSE_SCROLL_PHASE_MASK) << MOUSE_SCROLL_PHASE_SHIFT);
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
    ) -> Option<(i32, i32, bool, u32, u32)> {
        let evt = encode_macos_scroll_event(raw)?;
        let (x, y, is_track_pad, scroll_phase, momentum_phase) =
            crate::server::input_service::macos_scroll_event_to_enigo_args(&evt)?;
        let cg_dx = enigo_normalize(x);
        let cg_dy = enigo_normalize(y);
        if cg_dx == 0
            && cg_dy == 0
            && (!is_track_pad || (scroll_phase == 0 && momentum_phase == 0))
        {
            return None;
        }
        Some((cg_dx, cg_dy, is_track_pad, scroll_phase, momentum_phase))
    }

    #[cfg(not(target_os = "ios"))]
    #[test]
    fn continuous_scroll_preserves_exact_sign_and_all_phases_end_to_end() {
        let cases = [
            (0, -18, CG_SCROLL_PHASE_BEGAN, 0, 0, -18, 1, 0),
            (12, -24, CG_SCROLL_PHASE_CHANGED, 0, 12, -24, 2, 0),
            (-7, 15, CG_SCROLL_PHASE_CHANGED, 0, -7, 15, 2, 0),
            (0, 0, CG_SCROLL_PHASE_ENDED, 0, 0, 0, 4, 0),
            (0, 0, CG_SCROLL_PHASE_CANCELLED, 0, 0, 0, 4, 0),
            (0, -10, 0, CG_MOMENTUM_PHASE_BEGIN, 0, -10, 0, 1),
            (3, -5, 0, CG_MOMENTUM_PHASE_CONTINUE, 3, -5, 0, 2),
            (0, 0, 0, CG_MOMENTUM_PHASE_END, 0, 0, 0, 3),
        ];

        for (dx, dy, sp, mp, exp_dx, exp_dy, exp_sp, exp_mp) in cases {
            let raw = RawMacScrollEvent {
                point_delta_x: dx,
                point_delta_y: dy,
                is_continuous: true,
                scroll_phase: sp,
                momentum_phase: mp,
            };
            let res = simulate_controlled_macos_pipeline(raw)
                .unwrap_or_else(|| panic!("expected event for {raw:?}"));
            assert_eq!(res, (exp_dx, exp_dy, true, exp_sp, exp_mp), "case {raw:?}");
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
            };
            let evt = encode_macos_scroll_event(raw).unwrap();
            assert_eq!(evt.mask & MOUSE_TYPE_MASK, MOUSE_TYPE_WHEEL);
            let res = simulate_controlled_macos_pipeline(raw).unwrap();
            assert_eq!(res, (dx, dy, false, 0, 0));
        }

        assert!(encode_macos_scroll_event(RawMacScrollEvent {
            point_delta_x: 0,
            point_delta_y: 0,
            is_continuous: false,
            scroll_phase: 0,
            momentum_phase: 0,
        })
        .is_none());
        assert!(encode_macos_scroll_event(RawMacScrollEvent {
            point_delta_x: 0,
            point_delta_y: 0,
            is_continuous: true,
            scroll_phase: CG_SCROLL_PHASE_MAY_BEGIN,
            momentum_phase: 0,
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
        };
        let res = simulate_controlled_macos_pipeline(raw).unwrap();
        assert_eq!(
            res,
            (-MAX_KVM_SCROLL_DELTA, MAX_KVM_SCROLL_DELTA, true, 2, 0)
        );
    }
}

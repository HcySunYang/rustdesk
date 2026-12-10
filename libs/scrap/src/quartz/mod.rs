pub use self::capturer::Capturer;
pub use self::config::Config;
pub use self::display::Display;
pub use self::ffi::{CGError, PixelFormat};
pub use self::frame::Frame;

mod capturer;
mod config;
mod display;
pub mod ffi;
mod frame;

use std::sync::{Arc, Mutex};

pub const RETINA_AUTO_1X_PHYSICAL_WIDTH_THRESHOLD: usize = 3840;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RetinaCapturePolicy {
    Auto = 0,
    Logical1x = 1,
    NativeRetina = 2,
}

impl Default for RetinaCapturePolicy {
    fn default() -> Self {
        Self::Auto
    }
}

impl RetinaCapturePolicy {
    pub fn from_proto(code: u32) -> Option<Self> {
        match code {
            0 => Some(Self::Auto),
            1 => Some(Self::Logical1x),
            2 => Some(Self::NativeRetina),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct RetinaCaptureState {
    pub policy: RetinaCapturePolicy,
    pub prefer_1x_over_4k: bool,
}

lazy_static::lazy_static! {
    pub static ref ENABLE_RETINA: Arc<Mutex<bool>> = Arc::new(Mutex::new(true));
    static ref RETINA_CAPTURE_STATE: Mutex<RetinaCaptureState> =
        Mutex::new(RetinaCaptureState::default());
}

pub fn retina_capture_state() -> RetinaCaptureState {
    *RETINA_CAPTURE_STATE.lock().unwrap()
}

pub fn set_retina_capture_state(policy: RetinaCapturePolicy, prefer_1x_over_4k: bool) -> bool {
    let next = RetinaCaptureState {
        policy,
        prefer_1x_over_4k,
    };
    let mut guard = RETINA_CAPTURE_STATE.lock().unwrap();
    if *guard == next {
        return false;
    }
    *guard = next;
    true
}

pub fn resolve_effective_scale(
    logical_width: usize,
    backing_scale: f64,
    enable_retina: bool,
    policy: RetinaCapturePolicy,
    prefer_1x_over_4k: bool,
) -> f64 {
    if !backing_scale.is_finite() || backing_scale <= 1.0 || !enable_retina {
        return 1.0;
    }
    match policy {
        RetinaCapturePolicy::Logical1x => 1.0,
        RetinaCapturePolicy::NativeRetina => backing_scale,
        RetinaCapturePolicy::Auto => {
            let physical_width = ((logical_width as f64) * backing_scale).round() as usize;
            if prefer_1x_over_4k && physical_width > RETINA_AUTO_1X_PHYSICAL_WIDTH_THRESHOLD {
                1.0
            } else {
                backing_scale
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolve_effective_scale_respects_policy_threshold_and_guards() {
        // Non-Retina, invalid, or ENABLE_RETINA=false always resolves to 1.0.
        assert_eq!(
            resolve_effective_scale(2560, 1.0, true, RetinaCapturePolicy::NativeRetina, false),
            1.0
        );
        assert_eq!(
            resolve_effective_scale(2560, 0.0, true, RetinaCapturePolicy::NativeRetina, false),
            1.0
        );
        assert_eq!(
            resolve_effective_scale(2560, f64::NAN, true, RetinaCapturePolicy::NativeRetina, false),
            1.0
        );
        assert_eq!(
            resolve_effective_scale(
                2560,
                f64::INFINITY,
                true,
                RetinaCapturePolicy::NativeRetina,
                false
            ),
            1.0
        );
        assert_eq!(
            resolve_effective_scale(2560, 2.0, false, RetinaCapturePolicy::NativeRetina, false),
            1.0
        );

        // Explicit Logical1x / NativeRetina policies.
        assert_eq!(
            resolve_effective_scale(2560, 2.0, true, RetinaCapturePolicy::Logical1x, false),
            1.0
        );
        assert_eq!(
            resolve_effective_scale(2560, 2.0, true, RetinaCapturePolicy::NativeRetina, true),
            2.0
        );

        // Auto policy: 5K (5120px > 3840px) drops to 1.0 only when prefer_1x_over_4k is true.
        assert_eq!(
            resolve_effective_scale(2560, 2.0, true, RetinaCapturePolicy::Auto, true),
            1.0
        );
        assert_eq!(
            resolve_effective_scale(2560, 2.0, true, RetinaCapturePolicy::Auto, false),
            2.0
        );

        // Auto policy: exact 4K (3840px) and 16" MBP (3456px) remain Retina even when prefer_1x_over_4k is true.
        assert_eq!(
            resolve_effective_scale(1920, 2.0, true, RetinaCapturePolicy::Auto, true),
            2.0
        );
        assert_eq!(
            resolve_effective_scale(1728, 2.0, true, RetinaCapturePolicy::Auto, true),
            2.0
        );
    }

    #[test]
    fn retina_capture_state_defaults_and_reports_changes() {
        // Default state keeps local callers untouched.
        assert_eq!(
            RetinaCaptureState::default(),
            RetinaCaptureState {
                policy: RetinaCapturePolicy::Auto,
                prefer_1x_over_4k: false,
            }
        );
        assert_eq!(
            RetinaCapturePolicy::from_proto(0),
            Some(RetinaCapturePolicy::Auto)
        );
        assert_eq!(
            RetinaCapturePolicy::from_proto(1),
            Some(RetinaCapturePolicy::Logical1x)
        );
        assert_eq!(
            RetinaCapturePolicy::from_proto(2),
            Some(RetinaCapturePolicy::NativeRetina)
        );
        assert_eq!(RetinaCapturePolicy::from_proto(3), None);

        let prev = retina_capture_state();
        let _ = set_retina_capture_state(RetinaCapturePolicy::Auto, false);
        assert!(!set_retina_capture_state(RetinaCapturePolicy::Auto, false));
        assert!(set_retina_capture_state(RetinaCapturePolicy::Auto, true));
        assert!(!set_retina_capture_state(RetinaCapturePolicy::Auto, true));
        assert!(set_retina_capture_state(
            RetinaCapturePolicy::Logical1x,
            true
        ));
        let _ = set_retina_capture_state(prev.policy, prev.prefer_1x_over_4k);
    }
}

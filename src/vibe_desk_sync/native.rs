use hbb_common::lazy_static;
use std::{
    ffi::CString,
    mem,
    os::raw::c_char,
    panic::{catch_unwind, AssertUnwindSafe},
    sync::{Arc, Mutex, Once},
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeskSyncOsEvent {
    ScreenLocked,
    ScreenUnlocked,
    DndEnabled,
    DndDisabled,
}

impl DeskSyncOsEvent {
    pub const RAW_SCREEN_LOCKED: u32 = 1;
    pub const RAW_SCREEN_UNLOCKED: u32 = 2;
    pub const RAW_DND_ENABLED: u32 = 3;
    pub const RAW_DND_DISABLED: u32 = 4;

    pub fn from_raw(code: u32) -> Option<Self> {
        match code {
            Self::RAW_SCREEN_LOCKED => Some(Self::ScreenLocked),
            Self::RAW_SCREEN_UNLOCKED => Some(Self::ScreenUnlocked),
            Self::RAW_DND_ENABLED => Some(Self::DndEnabled),
            Self::RAW_DND_DISABLED => Some(Self::DndDisabled),
            _ => None,
        }
    }
}

pub type DeskSyncEventCallback = Arc<dyn Fn(DeskSyncOsEvent) + Send + Sync>;

extern "C" {
    fn MacDeskSyncLockScreenImmediate() -> bool;
    fn MacDeskSyncWakeDisplay() -> bool;
    fn MacDeskSyncReportRemoteInputActivity() -> bool;
    fn MacDeskSyncIsMainDisplayAsleep() -> bool;
    fn MacDeskSyncHidIdleSeconds() -> f64;
    fn MacDeskSyncIsScreenLocked() -> bool;
    fn MacDeskSyncStartObserver(callback: extern "C" fn(u32)) -> bool;
    fn MacDeskSyncStopObserver();
    fn MacDeskSyncIsOnAcPower() -> bool;
    fn MacDeskSyncBatteryPercent() -> i32;
    fn MacDeskSyncCreateKeepAwakeAssertion() -> u32;
    fn MacDeskSyncReleaseKeepAwakeAssertion(assertion_id: u32) -> bool;
    fn MacDeskSyncReleaseAllKeepAwakeSilent();
    fn MacDeskSyncIsWiredEthernetIface(bsd_name: *const c_char) -> bool;
}

lazy_static::lazy_static! {
    static ref OBSERVER_CALLBACK: Mutex<Option<DeskSyncEventCallback>> = Mutex::new(None);
}

extern "C" fn on_native_os_event(event_code: u32) {
    let Some(event) = DeskSyncOsEvent::from_raw(event_code) else {
        return;
    };
    let callback = OBSERVER_CALLBACK
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .clone();
    // Lock is dropped before invoking callback so re-entrant start/stop cannot deadlock.
    if let Some(cb) = callback {
        let _ = catch_unwind(AssertUnwindSafe(|| cb(event)));
    }
}

pub fn lock_screen_immediate() -> bool {
    unsafe { MacDeskSyncLockScreenImmediate() }
}

pub fn wake_display() -> bool {
    ensure_keep_awake_shutdown_hook();
    unsafe { MacDeskSyncWakeDisplay() }
}

pub fn report_remote_input_activity() -> bool {
    ensure_keep_awake_shutdown_hook();
    unsafe { MacDeskSyncReportRemoteInputActivity() }
}

pub fn is_main_display_asleep() -> bool {
    unsafe { MacDeskSyncIsMainDisplayAsleep() }
}

pub fn hid_idle_seconds() -> Option<f64> {
    let raw = unsafe { MacDeskSyncHidIdleSeconds() };
    if raw.is_finite() && raw >= 0.0 {
        Some(raw)
    } else {
        None
    }
}

pub fn is_screen_locked() -> bool {
    unsafe { MacDeskSyncIsScreenLocked() }
}

pub fn start_observer(callback: DeskSyncEventCallback) -> bool {
    {
        let mut slot = OBSERVER_CALLBACK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        *slot = Some(callback);
    }
    let ok = unsafe { MacDeskSyncStartObserver(on_native_os_event) };
    if !ok {
        let mut slot = OBSERVER_CALLBACK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        *slot = None;
    }
    ok
}

pub fn stop_observer() {
    unsafe { MacDeskSyncStopObserver() };
    let mut slot = OBSERVER_CALLBACK
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    *slot = None;
}

pub fn is_on_ac_power() -> bool {
    unsafe { MacDeskSyncIsOnAcPower() }
}

pub fn battery_percent() -> Option<u8> {
    let raw = unsafe { MacDeskSyncBatteryPercent() };
    if (0..=100).contains(&raw) {
        Some(raw as u8)
    } else {
        None
    }
}

pub fn is_wired_ethernet_iface(bsd_name: &str) -> bool {
    let trimmed = bsd_name.trim();
    if trimmed.is_empty() {
        return false;
    }
    let Ok(c_name) = CString::new(trimmed) else {
        return false;
    };
    unsafe { MacDeskSyncIsWiredEthernetIface(c_name.as_ptr()) }
}

extern "C" fn desk_sync_keep_awake_shutdown_hook() {
    release_all_keep_awake_silent();
}

pub fn ensure_keep_awake_shutdown_hook() {
    static HOOK_ONCE: Once = Once::new();
    HOOK_ONCE.call_once(|| {
        shutdown_hooks::add_shutdown_hook(desk_sync_keep_awake_shutdown_hook);
    });
}

/// Lock-free, allocation-free, zero-logging assertion release for `atexit`.
pub fn release_all_keep_awake_silent() {
    unsafe { MacDeskSyncReleaseAllKeepAwakeSilent() };
}

pub fn acquire_keep_awake_assertion() -> Option<u32> {
    ensure_keep_awake_shutdown_hook();
    let assertion_id = unsafe { MacDeskSyncCreateKeepAwakeAssertion() };
    if assertion_id == 0 {
        None
    } else {
        Some(assertion_id)
    }
}

pub fn release_keep_awake_assertion(assertion_id: u32) -> bool {
    if assertion_id == 0 {
        return false;
    }
    unsafe { MacDeskSyncReleaseKeepAwakeAssertion(assertion_id) }
}

pub struct KeepAwakeGuard {
    assertion_id: u32,
}

impl KeepAwakeGuard {
    pub fn acquire() -> Option<Self> {
        acquire_keep_awake_assertion().map(|assertion_id| Self { assertion_id })
    }

    pub fn assertion_id(&self) -> u32 {
        self.assertion_id
    }
}

impl Drop for KeepAwakeGuard {
    fn drop(&mut self) {
        let id = mem::replace(&mut self.assertion_id, 0);
        if id != 0 {
            let _ = release_keep_awake_assertion(id);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    // Serialize tests that touch process-global IOPMAssertion slots & shutdown hooks.
    static POWER_TEST_MUTEX: Mutex<()> = Mutex::new(());

    #[test]
    fn os_event_from_raw_maps_known_codes_only() {
        assert_eq!(DeskSyncOsEvent::from_raw(0), None);
        assert_eq!(
            DeskSyncOsEvent::from_raw(1),
            Some(DeskSyncOsEvent::ScreenLocked)
        );
        assert_eq!(
            DeskSyncOsEvent::from_raw(2),
            Some(DeskSyncOsEvent::ScreenUnlocked)
        );
        assert_eq!(
            DeskSyncOsEvent::from_raw(3),
            Some(DeskSyncOsEvent::DndEnabled)
        );
        assert_eq!(
            DeskSyncOsEvent::from_raw(4),
            Some(DeskSyncOsEvent::DndDisabled)
        );
        assert_eq!(DeskSyncOsEvent::from_raw(5), None);
        assert_eq!(DeskSyncOsEvent::from_raw(u32::MAX), None);
    }

    #[test]
    fn observer_lifecycle_and_reentrant_callback_do_not_deadlock() {
        let count = Arc::new(AtomicUsize::new(0));
        let c1 = Arc::clone(&count);
        assert!(start_observer(Arc::new(move |ev| {
            if ev == DeskSyncOsEvent::ScreenLocked {
                c1.fetch_add(1, Ordering::SeqCst);
                stop_observer();
            }
        })));
        // Invoke trampoline directly to verify lock is dropped before callback runs.
        on_native_os_event(DeskSyncOsEvent::RAW_SCREEN_LOCKED);
        assert_eq!(count.load(Ordering::SeqCst), 1);

        // Restarting and stopping repeatedly must be clean and leak-free.
        assert!(start_observer(Arc::new(|_| {})));
        assert!(start_observer(Arc::new(|_| {})));
        stop_observer();
        stop_observer();
    }

    #[test]
    fn power_and_screen_queries_are_safe() {
        let _ = is_screen_locked();
        let _ = is_on_ac_power();
        if let Some(pct) = battery_percent() {
            assert!(pct <= 100);
        }
    }

    #[test]
    fn keep_awake_guard_acquire_drop_and_silent_release_are_safe() {
        let _test_guard = POWER_TEST_MUTEX.lock().unwrap_or_else(|e| e.into_inner());
        {
            let guard = KeepAwakeGuard::acquire();
            if let Some(g) = &guard {
                assert_ne!(g.assertion_id(), 0);
            }
        }

        // Silent release before Drop must not cause double-release on Drop.
        {
            let guard = KeepAwakeGuard::acquire();
            release_all_keep_awake_silent();
            release_all_keep_awake_silent();
            drop(guard);
        }
    }

    #[test]
    fn wake_display_and_remote_activity_throttle_and_clean_up() {
        let _test_guard = POWER_TEST_MUTEX.lock().unwrap_or_else(|e| e.into_inner());
        release_all_keep_awake_silent();
        assert!(wake_display());
        assert!(wake_display());
        if !is_main_display_asleep() {
            // Immediately after wake_display(), the 30s awake throttle must short-circuit.
            assert!(!report_remote_input_activity());
        } else {
            let _ = report_remote_input_activity();
        }
        if let Some(idle) = hid_idle_seconds() {
            assert!(idle.is_finite() && idle >= 0.0);
        }
        release_all_keep_awake_silent();
        release_all_keep_awake_silent();
    }
}

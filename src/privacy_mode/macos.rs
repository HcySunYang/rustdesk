use super::{PrivacyMode, PrivacyModeState, INVALID_PRIVACY_MODE_CONN_ID};
use crate::vibe_desk_sync::audio_arbiter::{
    AudioMuteArbiter, AudioMuteBackend, RealMacAudioMuteBackend, GLOBAL_AUDIO_MUTE_ARBITER,
    MUTE_OWNER_PRIVACY,
};
use base::config::keys;
use hbb_common::{anyhow::anyhow, config::Config, lazy_static, log, ResultType};
use std::sync::{
    atomic::{AtomicI32, Ordering},
    Arc, Once,
};

pub const MAC_AUDIO_MAX_CHANNELS: usize = 8;
pub const MAC_AUDIO_MODE_NONE: u8 = 0;
pub const MAC_AUDIO_MODE_MUTE_MAIN: u8 = 1;
pub const MAC_AUDIO_MODE_MUTE_CHANNELS: u8 = 2;
pub const MAC_AUDIO_MODE_VOLUME_SCALAR: u8 = 3;

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MacAudioMuteSnapshot {
    pub device_id: u32,
    pub valid: u8,
    pub was_muted: u8,
    pub mode: u8,
    pub channel_count: u8,
    pub channels: [u32; MAC_AUDIO_MAX_CHANNELS],
    pub prev_mute: [u32; MAC_AUDIO_MAX_CHANNELS],
    pub prev_volume: [f32; MAC_AUDIO_MAX_CHANNELS],
}

impl Default for MacAudioMuteSnapshot {
    fn default() -> Self {
        Self {
            device_id: 0,
            valid: 0,
            was_muted: 0,
            mode: MAC_AUDIO_MODE_NONE,
            channel_count: 0,
            channels: [0; MAC_AUDIO_MAX_CHANNELS],
            prev_mute: [0; MAC_AUDIO_MAX_CHANNELS],
            prev_volume: [0.0; MAC_AUDIO_MAX_CHANNELS],
        }
    }
}

impl MacAudioMuteSnapshot {
    #[inline]
    pub fn should_restore(&self) -> bool {
        self.valid != 0 && self.was_muted == 0
    }
}

extern "C" {
    fn MacSetPrivacyMode(on: bool) -> bool;
    fn MacRestorePrivacyModeSilent();
    fn MacSetPrivacyAsyncShutdownCallback(cb: Option<extern "C" fn(bool)>);
    fn MacCaptureAndMuteDefaultOutput(out_snapshot: *mut MacAudioMuteSnapshot) -> bool;
    fn MacRestoreOutputMute(snapshot: *const MacAudioMuteSnapshot, silent: bool) -> bool;
}

pub(crate) fn capture_and_mute_default_output() -> Option<MacAudioMuteSnapshot> {
    let mut snapshot = MacAudioMuteSnapshot::default();
    let ok = unsafe { MacCaptureAndMuteDefaultOutput(&mut snapshot) };
    if ok && snapshot.valid != 0 {
        Some(snapshot)
    } else {
        None
    }
}

pub(crate) fn restore_output_mute(snapshot: &MacAudioMuteSnapshot, silent: bool) -> bool {
    unsafe { MacRestoreOutputMute(snapshot, silent) }
}

pub const PRIVACY_MODE_IMPL: &str = "privacy_mode_impl_macos";

lazy_static::lazy_static! {
    static ref ACTIVE_CONN_ID: Arc<AtomicI32> = Arc::new(AtomicI32::new(INVALID_PRIVACY_MODE_CONN_ID));
}

/// Lock-free query of whether macOS privacy mode (local physical HID EventTap isolation)
/// is currently active. Safe to invoke from `Queue::main()` / AppKit main thread without
/// acquiring `PRIVACY_MODE`, preventing AB-BA deadlock with `MacSetPrivacyMode`'s
/// `dispatch_sync(dispatch_get_main_queue(), ...)`.
#[inline]
pub fn is_privacy_mode_active_lockfree() -> bool {
    ACTIVE_CONN_ID.load(Ordering::SeqCst) != INVALID_PRIVACY_MODE_CONN_ID
}

#[cfg(test)]
pub(crate) fn swap_active_conn_id_for_test(conn_id: i32) -> i32 {
    ACTIVE_CONN_ID.swap(conn_id, Ordering::SeqCst)
}

trait MacPrivacyBackend: Send + Sync {
    fn set_privacy_mode(&self, on: bool) -> bool;
    fn is_auto_mute_enabled(&self) -> bool;
    fn restore_privacy_mode_silent(&self);
    fn register_hooks(&self) {}
}

struct RealMacPrivacyBackend;

impl MacPrivacyBackend for RealMacPrivacyBackend {
    fn set_privacy_mode(&self, on: bool) -> bool {
        unsafe { MacSetPrivacyMode(on) }
    }

    fn is_auto_mute_enabled(&self) -> bool {
        Config::get_bool_option(keys::OPTION_ENABLE_PRIVACY_MODE_AUTO_MUTE)
    }

    fn restore_privacy_mode_silent(&self) {
        unsafe { MacRestorePrivacyModeSilent() }
    }

    fn register_hooks(&self) {
        static HOOKS_ONCE: Once = Once::new();
        HOOKS_ONCE.call_once(|| {
            unsafe {
                MacSetPrivacyAsyncShutdownCallback(Some(on_async_privacy_shutdown));
            }
            shutdown_hooks::add_shutdown_hook(privacy_shutdown_hook);
        });
    }
}

struct MacPrivacyController<B: MacPrivacyBackend, A: AudioMuteBackend> {
    impl_key: String,
    conn_id: Arc<AtomicI32>,
    audio_arbiter: Arc<AudioMuteArbiter<A>>,
    backend: B,
}

impl<B: MacPrivacyBackend, A: AudioMuteBackend> MacPrivacyController<B, A> {
    fn with_shared_state(
        impl_key: &str,
        backend: B,
        conn_id: Arc<AtomicI32>,
        audio_arbiter: Arc<AudioMuteArbiter<A>>,
    ) -> Self {
        Self {
            impl_key: impl_key.to_owned(),
            conn_id,
            audio_arbiter,
            backend,
        }
    }

    fn restore_audio_snapshot(&self, silent: bool) {
        if !self.audio_arbiter.release(MUTE_OWNER_PRIVACY, silent) && !silent {
            log::warn!("Failed to restore default audio output mute state");
        }
    }
}

impl<B: MacPrivacyBackend, A: AudioMuteBackend> PrivacyMode for MacPrivacyController<B, A> {
    fn is_async_privacy_mode(&self) -> bool {
        false
    }

    fn init(&self) -> ResultType<()> {
        Ok(())
    }

    fn clear(&mut self) {
        self.conn_id
            .store(INVALID_PRIVACY_MODE_CONN_ID, Ordering::SeqCst);
        let _ = self.backend.set_privacy_mode(false);
        self.restore_audio_snapshot(false);
    }

    fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool> {
        if self.check_on_conn_id(conn_id)? {
            return Ok(true);
        }
        self.backend.register_hooks();
        if !self.backend.set_privacy_mode(true) {
            return Err(anyhow!("Failed to turn on privacy mode"));
        }
        self.conn_id.store(conn_id, Ordering::SeqCst);
        if self.backend.is_auto_mute_enabled() && !self.audio_arbiter.acquire(MUTE_OWNER_PRIVACY) {
            log::warn!("Privacy mode enabled, but failed to mute default audio output device");
        }
        Ok(true)
    }

    fn turn_off_privacy(
        &mut self,
        conn_id: i32,
        _state: Option<PrivacyModeState>,
    ) -> ResultType<()> {
        // Note: The `_state` parameter is intentionally ignored on macOS.
        // On Windows, it's used to notify the connection manager about privacy mode state changes
        // (see win_topmost_window.rs). macOS currently has a simpler single-mode implementation
        // without the need for such cross-component state synchronization.
        self.check_off_conn_id(conn_id)?;
        // Clear the lock-free active flag BEFORE tearing down the CGEventTap so Queue::main()
        // ghost-button inspection can never observe privacy_active=true once local physical
        // HID input is unblocked. Restore only if teardown itself fails.
        let prev_conn_id = self
            .conn_id
            .swap(INVALID_PRIVACY_MODE_CONN_ID, Ordering::SeqCst);
        let success = self.backend.set_privacy_mode(false);
        // Always attempt to restore audio even if blackout teardown failed so physical
        // speakers are never left permanently muted.
        self.restore_audio_snapshot(false);
        if !success {
            self.conn_id.store(prev_conn_id, Ordering::SeqCst);
            return Err(anyhow!("Failed to turn off privacy mode"));
        }
        Ok(())
    }

    fn transfer_owner(&mut self, from_conn_id: i32, to_conn_id: i32) -> ResultType<bool> {
        if from_conn_id == INVALID_PRIVACY_MODE_CONN_ID
            || to_conn_id == INVALID_PRIVACY_MODE_CONN_ID
        {
            return Ok(false);
        }
        if from_conn_id == to_conn_id {
            return Ok(self.conn_id.load(Ordering::SeqCst) == from_conn_id);
        }
        Ok(self
            .conn_id
            .compare_exchange(
                from_conn_id,
                to_conn_id,
                Ordering::SeqCst,
                Ordering::SeqCst,
            )
            .is_ok())
    }

    fn pre_conn_id(&self) -> i32 {
        self.conn_id.load(Ordering::SeqCst)
    }

    fn get_impl_key(&self) -> &str {
        &self.impl_key
    }
}

impl<B: MacPrivacyBackend, A: AudioMuteBackend> Drop for MacPrivacyController<B, A> {
    fn drop(&mut self) {
        // Use the same cleanup logic as other code paths to keep conn_id consistent
        // and ensure all cleanup is centralized in one place.
        self.clear();
    }
}

fn notify_privacy_mode_off(owner_id: i32, state: PrivacyModeState) {
    if owner_id == INVALID_PRIVACY_MODE_CONN_ID {
        return;
    }
    let sender = {
        let conns = crate::server::AUTHED_CONNS
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        conns
            .iter()
            .find(|c| c.conn_id == owner_id)
            .map(|c| c.sender.clone())
    };
    if let Some(tx) = sender {
        if let Err(err) = tx.send(crate::ipc::Data::PrivacyModeState((
            owner_id,
            state,
            PRIVACY_MODE_IMPL.to_owned(),
        ))) {
            log::debug!(
                "Failed to notify connection {} of privacy mode off: {}",
                owner_id,
                err
            );
        }
    }
}

fn handle_async_shutdown_with<A: AudioMuteBackend>(
    conn_id: &AtomicI32,
    audio_arbiter: &AudioMuteArbiter<A>,
) -> i32 {
    if !audio_arbiter.release(MUTE_OWNER_PRIVACY, false) {
        log::warn!("Failed to restore audio output mute state after async privacy shutdown");
    }
    conn_id.swap(INVALID_PRIVACY_MODE_CONN_ID, Ordering::SeqCst)
}

fn restore_privacy_silent_with<B: MacPrivacyBackend, A: AudioMuteBackend>(
    backend: &B,
    audio_arbiter: &AudioMuteArbiter<A>,
) {
    backend.restore_privacy_mode_silent();
    audio_arbiter.restore_all_silent();
}

#[inline]
fn async_shutdown_state(by_local_escape: bool) -> PrivacyModeState {
    if by_local_escape {
        PrivacyModeState::OffByPeer
    } else {
        PrivacyModeState::OffUnknown
    }
}

extern "C" fn on_async_privacy_shutdown(by_local_escape: bool) {
    let owner_id = handle_async_shutdown_with(&ACTIVE_CONN_ID, &GLOBAL_AUDIO_MUTE_ARBITER);
    if owner_id != INVALID_PRIVACY_MODE_CONN_ID {
        notify_privacy_mode_off(owner_id, async_shutdown_state(by_local_escape));
    }
}

extern "C" fn privacy_shutdown_hook() {
    restore_privacy_mode_silent();
}

/// Silent best-effort recovery for `atexit` shutdown hooks:
/// no logging, no blocking locks, and no main-queue `dispatch_sync`.
pub fn restore_privacy_mode_silent() {
    restore_privacy_silent_with(&RealMacPrivacyBackend, &GLOBAL_AUDIO_MUTE_ARBITER);
}

pub struct PrivacyModeImpl(MacPrivacyController<RealMacPrivacyBackend, RealMacAudioMuteBackend>);

impl PrivacyModeImpl {
    pub fn new(impl_key: &str) -> Self {
        Self(MacPrivacyController::with_shared_state(
            impl_key,
            RealMacPrivacyBackend,
            Arc::clone(&ACTIVE_CONN_ID),
            Arc::clone(&GLOBAL_AUDIO_MUTE_ARBITER),
        ))
    }
}

impl PrivacyMode for PrivacyModeImpl {
    fn is_async_privacy_mode(&self) -> bool {
        self.0.is_async_privacy_mode()
    }

    fn init(&self) -> ResultType<()> {
        self.0.init()
    }

    fn clear(&mut self) {
        self.0.clear()
    }

    fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool> {
        self.0.turn_on_privacy(conn_id)
    }

    fn turn_off_privacy(
        &mut self,
        conn_id: i32,
        state: Option<PrivacyModeState>,
    ) -> ResultType<()> {
        self.0.turn_off_privacy(conn_id, state)
    }

    fn transfer_owner(&mut self, from_conn_id: i32, to_conn_id: i32) -> ResultType<bool> {
        self.0.transfer_owner(from_conn_id, to_conn_id)
    }

    fn pre_conn_id(&self) -> i32 {
        self.0.pre_conn_id()
    }

    fn get_impl_key(&self) -> &str {
        self.0.get_impl_key()
    }
}

pub fn execute_lock_after_privacy_off<FOff, FLock>(turn_off: FOff, lock: FLock)
where
    FOff: FnOnce() -> ResultType<()>,
    FLock: FnOnce(),
{
    if let Err(e) = turn_off() {
        log::error!("Failed to turn off privacy mode before locking: {}", e);
    }
    lock();
}

/// Most closes lock before the connection loop turns privacy mode off, and a lock shortcut
/// injected while the tap and the blackout are torn down can be lost (#15875).
pub fn turn_off_before_lock(conn_id: i32) {
    if super::get_privacy_mode_conn_id() == Some(conn_id) {
        if let Some(Err(e)) = super::turn_off_privacy(conn_id, None) {
            log::error!("Failed to turn off privacy mode before locking: {}", e);
        }
    }
}

fn turn_off_any_and_notify<FOff, FNotify>(
    owner_id: Option<i32>,
    turn_off: FOff,
    notify: FNotify,
) -> ResultType<()>
where
    FOff: FnOnce() -> Option<ResultType<()>>,
    FNotify: FnOnce(i32, PrivacyModeState),
{
    let Some(owner_id) = owner_id.filter(|&id| id != INVALID_PRIVACY_MODE_CONN_ID) else {
        return Ok(());
    };
    match turn_off() {
        Some(Ok(())) => {
            notify(owner_id, PrivacyModeState::OffSucceeded);
            Ok(())
        }
        Some(Err(err)) => Err(err),
        None => Ok(()),
    }
}

/// Turns off any active privacy mode regardless of owner before manually locking the screen,
/// ensuring display gamma, EventTap, and physical speaker mute are restored first, and
/// notifies the owning peer if privacy mode was turned off.
pub fn turn_off_before_lock_any() -> ResultType<()> {
    turn_off_any_and_notify(
        super::get_privacy_mode_conn_id(),
        || super::turn_off_privacy(INVALID_PRIVACY_MODE_CONN_ID, None),
        notify_privacy_mode_off,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        privacy_mode::{OCCUPIED, TURN_OFF_OTHER_ID},
        vibe_desk_sync::audio_arbiter::{MUTE_OWNER_LOCK_SYNC, MUTE_OWNER_MEETING},
    };
    use std::sync::Mutex;

    #[derive(Default)]
    struct MockState {
        set_on_result: bool,
        set_off_result: bool,
        auto_mute_enabled: bool,
        capture_result: Option<MacAudioMuteSnapshot>,
        restore_result: bool,
        set_calls: Vec<bool>,
        capture_calls: usize,
        restore_calls: Vec<(MacAudioMuteSnapshot, bool)>,
        silent_privacy_restore_calls: usize,
        hook_registrations: usize,
    }

    #[derive(Clone)]
    struct MockBackend {
        state: Arc<Mutex<MockState>>,
    }

    impl MockBackend {
        fn new() -> Self {
            Self {
                state: Arc::new(Mutex::new(MockState {
                    set_on_result: true,
                    set_off_result: true,
                    auto_mute_enabled: true,
                    capture_result: Some(unmuted_snapshot()),
                    restore_result: true,
                    ..Default::default()
                })),
            }
        }
    }

    impl MacPrivacyBackend for MockBackend {
        fn set_privacy_mode(&self, on: bool) -> bool {
            let mut st = self.state.lock().unwrap();
            st.set_calls.push(on);
            if on {
                st.set_on_result
            } else {
                st.set_off_result
            }
        }

        fn is_auto_mute_enabled(&self) -> bool {
            self.state.lock().unwrap().auto_mute_enabled
        }

        fn restore_privacy_mode_silent(&self) {
            self.state.lock().unwrap().silent_privacy_restore_calls += 1;
        }

        fn register_hooks(&self) {
            self.state.lock().unwrap().hook_registrations += 1;
        }
    }

    impl AudioMuteBackend for MockBackend {
        fn capture_and_mute_default_output(&self) -> Option<MacAudioMuteSnapshot> {
            let mut st = self.state.lock().unwrap();
            st.capture_calls += 1;
            st.capture_result
        }

        fn restore_output_mute(&self, snapshot: &MacAudioMuteSnapshot, silent: bool) -> bool {
            let mut st = self.state.lock().unwrap();
            st.restore_calls.push((*snapshot, silent));
            st.restore_result
        }
    }

    fn unmuted_snapshot() -> MacAudioMuteSnapshot {
        let mut s = MacAudioMuteSnapshot {
            device_id: 42,
            valid: 1,
            was_muted: 0,
            mode: MAC_AUDIO_MODE_MUTE_MAIN,
            channel_count: 1,
            ..Default::default()
        };
        s.channels[0] = 0;
        s.prev_mute[0] = 0;
        s
    }

    fn already_muted_snapshot() -> MacAudioMuteSnapshot {
        let mut s = unmuted_snapshot();
        s.was_muted = 1;
        s.prev_mute[0] = 1;
        s
    }

    fn new_controller(
        backend: MockBackend,
    ) -> (
        MacPrivacyController<MockBackend, MockBackend>,
        Arc<AtomicI32>,
        Arc<AudioMuteArbiter<MockBackend>>,
    ) {
        let conn_id = Arc::new(AtomicI32::new(INVALID_PRIVACY_MODE_CONN_ID));
        let arbiter = Arc::new(AudioMuteArbiter::new(backend.clone()));
        let ctrl = MacPrivacyController::with_shared_state(
            PRIVACY_MODE_IMPL,
            backend,
            Arc::clone(&conn_id),
            Arc::clone(&arbiter),
        );
        (ctrl, conn_id, arbiter)
    }

    #[test]
    fn mute_unmuted_speaker_and_restore_on_turn_off() {
        let backend = MockBackend::new();
        let (mut ctrl, _, _) = new_controller(backend.clone());

        assert!(ctrl.turn_on_privacy(7).unwrap());
        assert_eq!(ctrl.pre_conn_id(), 7);
        {
            let st = backend.state.lock().unwrap();
            assert_eq!(st.set_calls, vec![true]);
            assert_eq!(st.capture_calls, 1);
            assert!(st.restore_calls.is_empty());
        }

        ctrl.turn_off_privacy(7, None).unwrap();
        assert_eq!(ctrl.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);
        {
            let st = backend.state.lock().unwrap();
            assert_eq!(st.set_calls, vec![true, false]);
            assert_eq!(st.restore_calls, vec![(unmuted_snapshot(), false)]);
        }
    }

    #[test]
    fn already_muted_speaker_is_not_unmuted_on_turn_off() {
        let backend = MockBackend::new();
        backend.state.lock().unwrap().capture_result = Some(already_muted_snapshot());
        let (mut ctrl, _, _) = new_controller(backend.clone());

        assert!(ctrl.turn_on_privacy(9).unwrap());
        ctrl.turn_off_privacy(9, None).unwrap();

        let st = backend.state.lock().unwrap();
        assert_eq!(st.capture_calls, 1);
        assert!(
            st.restore_calls.is_empty(),
            "speakers that were already muted must stay muted"
        );
    }

    #[test]
    fn auto_mute_disabled_does_not_touch_audio() {
        let backend = MockBackend::new();
        backend.state.lock().unwrap().auto_mute_enabled = false;
        let (mut ctrl, _, _) = new_controller(backend.clone());

        assert!(ctrl.turn_on_privacy(11).unwrap());
        ctrl.turn_off_privacy(11, None).unwrap();

        let st = backend.state.lock().unwrap();
        assert_eq!(st.capture_calls, 0);
        assert!(st.restore_calls.is_empty());
    }

    #[test]
    fn blackout_failure_does_not_mute_audio() {
        let backend = MockBackend::new();
        backend.state.lock().unwrap().set_on_result = false;
        let (mut ctrl, _, _) = new_controller(backend.clone());

        assert!(ctrl.turn_on_privacy(12).is_err());
        assert_eq!(ctrl.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);

        let st = backend.state.lock().unwrap();
        assert_eq!(st.capture_calls, 0);
        assert!(st.restore_calls.is_empty());
    }

    #[test]
    fn audio_mute_failure_does_not_block_privacy_mode() {
        let backend = MockBackend::new();
        backend.state.lock().unwrap().capture_result = None;
        let (mut ctrl, _, _) = new_controller(backend.clone());

        assert!(ctrl.turn_on_privacy(13).unwrap());
        assert_eq!(ctrl.pre_conn_id(), 13);

        ctrl.turn_off_privacy(13, None).unwrap();
        assert_eq!(ctrl.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);
        let st = backend.state.lock().unwrap();
        assert_eq!(st.capture_calls, 1);
        assert!(st.restore_calls.is_empty());
    }

    #[test]
    fn turn_off_failure_still_restores_audio_and_returns_error() {
        let backend = MockBackend::new();
        backend.state.lock().unwrap().set_off_result = false;
        let (mut ctrl, _, _) = new_controller(backend.clone());

        assert!(ctrl.turn_on_privacy(14).unwrap());
        assert!(ctrl.turn_off_privacy(14, None).is_err());

        let st = backend.state.lock().unwrap();
        assert_eq!(st.restore_calls, vec![(unmuted_snapshot(), false)]);
    }

    #[test]
    fn idempotent_reentry_preserves_original_mute_snapshot_and_rejects_other_conn() {
        let backend = MockBackend::new();
        let (mut ctrl, _, _) = new_controller(backend.clone());

        assert!(ctrl.turn_on_privacy(20).unwrap());

        // Simulate speakers now being muted; re-entering with same conn_id must not re-capture.
        backend.state.lock().unwrap().capture_result = Some(already_muted_snapshot());
        assert!(ctrl.turn_on_privacy(20).unwrap());
        assert_eq!(backend.state.lock().unwrap().capture_calls, 1);

        // Another conn_id cannot hijack or turn off.
        let err_on = ctrl.turn_on_privacy(21).unwrap_err();
        assert!(err_on.to_string().contains(OCCUPIED));
        let err_off = ctrl.turn_off_privacy(21, None).unwrap_err();
        assert!(err_off.to_string().contains(TURN_OFF_OTHER_ID));
        assert_eq!(ctrl.pre_conn_id(), 20);
        assert!(backend.state.lock().unwrap().restore_calls.is_empty());

        // Original owner turning off restores the original unmuted snapshot.
        ctrl.turn_off_privacy(20, None).unwrap();
        assert_eq!(
            backend.state.lock().unwrap().restore_calls,
            vec![(unmuted_snapshot(), false)]
        );
    }

    #[test]
    fn clear_drop_async_shutdown_and_silent_restore_are_idempotent() {
        // 1. clear() + Drop
        let backend = MockBackend::new();
        {
            let (mut ctrl, _, _) = new_controller(backend.clone());
            assert!(ctrl.turn_on_privacy(30).unwrap());
            ctrl.clear();
            ctrl.clear();
            assert_eq!(ctrl.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);
        }
        assert_eq!(backend.state.lock().unwrap().restore_calls.len(), 1);

        // 2. Drop alone without explicit turn_off
        let backend_drop = MockBackend::new();
        {
            let (mut ctrl, _, _) = new_controller(backend_drop.clone());
            assert!(ctrl.turn_on_privacy(31).unwrap());
        }
        assert_eq!(backend_drop.state.lock().unwrap().restore_calls.len(), 1);

        // 3. Async shutdown callback
        let backend_async = MockBackend::new();
        let (mut ctrl, conn_id, arbiter) = new_controller(backend_async.clone());
        assert!(ctrl.turn_on_privacy(32).unwrap());
        assert_eq!(handle_async_shutdown_with(&conn_id, &arbiter), 32);
        assert_eq!(
            handle_async_shutdown_with(&conn_id, &arbiter),
            INVALID_PRIVACY_MODE_CONN_ID
        );
        assert_eq!(ctrl.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);
        assert_eq!(
            backend_async.state.lock().unwrap().restore_calls,
            vec![(unmuted_snapshot(), false)]
        );
        drop(ctrl);
        assert_eq!(backend_async.state.lock().unwrap().restore_calls.len(), 1);

        // 4. Silent atexit restore
        let backend_silent = MockBackend::new();
        let (mut ctrl, _, arbiter) = new_controller(backend_silent.clone());
        assert!(ctrl.turn_on_privacy(33).unwrap());
        restore_privacy_silent_with(&backend_silent, &arbiter);
        restore_privacy_silent_with(&backend_silent, &arbiter);
        {
            let st = backend_silent.state.lock().unwrap();
            assert_eq!(st.silent_privacy_restore_calls, 2);
            assert_eq!(st.restore_calls, vec![(unmuted_snapshot(), true)]);
        }
        drop(ctrl);
        // Drop after silent restore must not double-restore audio.
        assert_eq!(backend_silent.state.lock().unwrap().restore_calls.len(), 1);
    }

    #[test]
    fn execute_lock_after_privacy_off_enforces_strict_order_even_on_error() {
        use std::cell::RefCell;

        let backend = MockBackend::new();
        let (mut ctrl, _, _) = new_controller(backend.clone());
        assert!(ctrl.turn_on_privacy(40).unwrap());

        let events = RefCell::new(Vec::<&'static str>::new());
        execute_lock_after_privacy_off(
            || {
                ctrl.turn_off_privacy(40, None)?;
                events.borrow_mut().push("privacy_off_and_audio_restored");
                Ok(())
            },
            || {
                events.borrow_mut().push("lock_screen");
            },
        );
        assert_eq!(
            *events.borrow(),
            vec!["privacy_off_and_audio_restored", "lock_screen"]
        );
        assert_eq!(backend.state.lock().unwrap().restore_calls.len(), 1);

        // Even if privacy teardown errors, lock_screen must still run without deadlocking.
        let err_events = RefCell::new(Vec::<&'static str>::new());
        execute_lock_after_privacy_off(
            || {
                err_events.borrow_mut().push("privacy_off_failed");
                Err(anyhow!("simulated failure"))
            },
            || {
                err_events.borrow_mut().push("lock_screen");
            },
        );
        assert_eq!(
            *err_events.borrow(),
            vec!["privacy_off_failed", "lock_screen"]
        );
    }

    #[test]
    fn turn_off_any_and_notify_handles_success_failure_and_inactive_states() {
        // 1. Active owner + turn_off succeeds -> notifies OffSucceeded.
        let mut turn_off_calls = 0usize;
        let mut notified: Option<(i32, PrivacyModeState)> = None;
        let res = turn_off_any_and_notify(
            Some(42),
            || {
                turn_off_calls += 1;
                Some(Ok(()))
            },
            |id, state| notified = Some((id, state)),
        );
        assert!(res.is_ok());
        assert_eq!(turn_off_calls, 1);
        assert!(matches!(
            notified,
            Some((42, PrivacyModeState::OffSucceeded))
        ));

        // 2. Active owner + turn_off fails -> returns Err and does NOT notify.
        let mut turn_off_calls = 0usize;
        let mut notified = false;
        let res = turn_off_any_and_notify(
            Some(42),
            || {
                turn_off_calls += 1;
                Some(Err(anyhow!("teardown failed")))
            },
            |_, _| notified = true,
        );
        assert!(res.is_err());
        assert_eq!(turn_off_calls, 1);
        assert!(!notified);

        // 3. Inactive states (INVALID_PRIVACY_MODE_CONN_ID / None) -> skips turn_off and notify.
        for owner in [Some(INVALID_PRIVACY_MODE_CONN_ID), None] {
            let mut turn_off_calls = 0usize;
            let mut notified = false;
            let res = turn_off_any_and_notify(
                owner,
                || {
                    turn_off_calls += 1;
                    Some(Ok(()))
                },
                |_, _| notified = true,
            );
            assert!(res.is_ok());
            assert_eq!(turn_off_calls, 0);
            assert!(!notified);
        }
    }

    #[test]
    fn lock_sync_and_meeting_owners_prevent_audio_unmute_on_privacy_teardown() {
        // 1. LOCK_SYNC handoff during turn_off_privacy: zero unmute flicker.
        let backend = MockBackend::new();
        let (mut ctrl, _, arbiter) = new_controller(backend.clone());
        assert!(ctrl.turn_on_privacy(50).unwrap());
        assert!(arbiter.acquire(MUTE_OWNER_LOCK_SYNC));
        assert_eq!(backend.state.lock().unwrap().capture_calls, 1);

        ctrl.turn_off_privacy(50, None).unwrap();
        assert_eq!(arbiter.active_owners(), MUTE_OWNER_LOCK_SYNC);
        assert!(
            backend.state.lock().unwrap().restore_calls.is_empty(),
            "turn_off_privacy must not unmute while MUTE_OWNER_LOCK_SYNC is held"
        );

        assert!(arbiter.release(MUTE_OWNER_LOCK_SYNC, false));
        assert_eq!(
            backend.state.lock().unwrap().restore_calls,
            vec![(unmuted_snapshot(), false)]
        );

        // 2. Async privacy shutdown while MEETING is active: releases only PRIVACY.
        let backend2 = MockBackend::new();
        let (mut ctrl2, conn_id2, arbiter2) = new_controller(backend2.clone());
        assert!(ctrl2.turn_on_privacy(51).unwrap());
        assert!(arbiter2.acquire(MUTE_OWNER_MEETING));

        assert_eq!(handle_async_shutdown_with(&conn_id2, &arbiter2), 51);
        assert_eq!(arbiter2.active_owners(), MUTE_OWNER_MEETING);
        assert!(
            backend2.state.lock().unwrap().restore_calls.is_empty(),
            "async privacy shutdown must not unmute while MUTE_OWNER_MEETING is held"
        );

        assert!(arbiter2.release(MUTE_OWNER_MEETING, false));
        assert_eq!(
            backend2.state.lock().unwrap().restore_calls,
            vec![(unmuted_snapshot(), false)]
        );
    }

    #[test]
    fn transfer_owner_updates_conn_id_without_toggling_blackout_or_audio() {
        let backend = MockBackend::new();
        let (mut ctrl, _, _) = new_controller(backend.clone());

        // Transferring while inactive must fail cleanly.
        assert!(!ctrl.transfer_owner(10, 20).unwrap());
        assert_eq!(ctrl.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);

        assert!(ctrl.turn_on_privacy(10).unwrap());
        assert_eq!(ctrl.pre_conn_id(), 10);

        // Wrong owner or invalid IDs must be rejected without touching state.
        assert!(!ctrl.transfer_owner(11, 20).unwrap());
        assert!(!ctrl.transfer_owner(INVALID_PRIVACY_MODE_CONN_ID, 20).unwrap());
        assert!(!ctrl.transfer_owner(10, INVALID_PRIVACY_MODE_CONN_ID).unwrap());
        assert_eq!(ctrl.pre_conn_id(), 10);

        // Same-ID transfer is idempotent.
        assert!(ctrl.transfer_owner(10, 10).unwrap());
        assert_eq!(ctrl.pre_conn_id(), 10);

        // Atomic handover from old owner 10 to new owner 20: zero set_privacy_mode or audio calls.
        assert!(ctrl.transfer_owner(10, 20).unwrap());
        assert_eq!(ctrl.pre_conn_id(), 20);
        {
            let st = backend.state.lock().unwrap();
            assert_eq!(st.set_calls, vec![true]);
            assert_eq!(st.capture_calls, 1);
            assert!(st.restore_calls.is_empty());
        }

        // Old owner can no longer turn off privacy mode.
        let err = ctrl.turn_off_privacy(10, None).unwrap_err();
        assert!(err.to_string().contains(TURN_OFF_OTHER_ID));
        assert_eq!(ctrl.pre_conn_id(), 20);
        assert!(backend.state.lock().unwrap().restore_calls.is_empty());

        // New owner turning off tears down blackout and restores original audio snapshot once.
        ctrl.turn_off_privacy(20, None).unwrap();
        assert_eq!(ctrl.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);
        let st = backend.state.lock().unwrap();
        assert_eq!(st.set_calls, vec![true, false]);
        assert_eq!(st.restore_calls, vec![(unmuted_snapshot(), false)]);
    }

    #[test]
    fn transfer_owner_and_async_shutdown_linearize_cleanly() {
        // Case 1: async shutdown wins first -> transfer_owner must NOT resurrect privacy mode.
        let backend1 = MockBackend::new();
        let (mut ctrl1, conn_id1, arbiter1) = new_controller(backend1.clone());
        assert!(ctrl1.turn_on_privacy(60).unwrap());
        assert_eq!(handle_async_shutdown_with(&conn_id1, &arbiter1), 60);
        assert!(!ctrl1.transfer_owner(60, 61).unwrap());
        assert_eq!(ctrl1.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);

        // Case 2: transfer_owner wins first -> async shutdown returns the new owner id.
        let backend2 = MockBackend::new();
        let (mut ctrl2, conn_id2, arbiter2) = new_controller(backend2.clone());
        assert!(ctrl2.turn_on_privacy(70).unwrap());
        assert!(ctrl2.transfer_owner(70, 71).unwrap());
        assert_eq!(handle_async_shutdown_with(&conn_id2, &arbiter2), 71);
        assert_eq!(ctrl2.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);
        assert_eq!(
            backend2.state.lock().unwrap().restore_calls,
            vec![(unmuted_snapshot(), false)]
        );

        // Async shutdown state mapping distinguishes local escape hotkey vs display errors.
        assert!(matches!(
            async_shutdown_state(true),
            PrivacyModeState::OffByPeer
        ));
        assert!(matches!(
            async_shutdown_state(false),
            PrivacyModeState::OffUnknown
        ));
    }

    #[test]
    fn turn_off_and_clear_drop_lockfree_active_flag_before_teardown_and_rollback_on_failure() {
        struct ObservingBackend {
            conn_id: Arc<AtomicI32>,
            observed_during_set_off: Arc<Mutex<Vec<i32>>>,
            set_off_result: Arc<std::sync::atomic::AtomicBool>,
        }

        impl MacPrivacyBackend for ObservingBackend {
            fn set_privacy_mode(&self, on: bool) -> bool {
                if on {
                    true
                } else {
                    self.observed_during_set_off
                        .lock()
                        .unwrap()
                        .push(self.conn_id.load(Ordering::SeqCst));
                    self.set_off_result.load(Ordering::SeqCst)
                }
            }

            fn is_auto_mute_enabled(&self) -> bool {
                false
            }

            fn restore_privacy_mode_silent(&self) {}
        }

        let conn_id = Arc::new(AtomicI32::new(INVALID_PRIVACY_MODE_CONN_ID));
        let observed = Arc::new(Mutex::new(Vec::new()));
        let set_off_ok = Arc::new(std::sync::atomic::AtomicBool::new(true));
        let backend = ObservingBackend {
            conn_id: Arc::clone(&conn_id),
            observed_during_set_off: Arc::clone(&observed),
            set_off_result: Arc::clone(&set_off_ok),
        };
        let audio_backend = MockBackend::new();
        let arbiter = Arc::new(AudioMuteArbiter::new(audio_backend));
        let mut ctrl = MacPrivacyController::with_shared_state(
            PRIVACY_MODE_IMPL,
            backend,
            Arc::clone(&conn_id),
            arbiter,
        );

        // 1. turn_off_privacy succeeds: conn_id must ALREADY be cleared before EventTap teardown.
        assert!(ctrl.turn_on_privacy(88).unwrap());
        assert_eq!(conn_id.load(Ordering::SeqCst), 88);
        ctrl.turn_off_privacy(88, None).unwrap();
        assert_eq!(*observed.lock().unwrap(), vec![INVALID_PRIVACY_MODE_CONN_ID]);
        assert_eq!(conn_id.load(Ordering::SeqCst), INVALID_PRIVACY_MODE_CONN_ID);

        // 2. turn_off_privacy fails: conn_id cleared during teardown attempt, then rolled back to 89.
        assert!(ctrl.turn_on_privacy(89).unwrap());
        set_off_ok.store(false, Ordering::SeqCst);
        assert!(ctrl.turn_off_privacy(89, None).is_err());
        assert_eq!(
            *observed.lock().unwrap(),
            vec![INVALID_PRIVACY_MODE_CONN_ID, INVALID_PRIVACY_MODE_CONN_ID]
        );
        assert_eq!(conn_id.load(Ordering::SeqCst), 89);

        // 3. clear() clears conn_id before calling set_privacy_mode(false).
        set_off_ok.store(true, Ordering::SeqCst);
        ctrl.clear();
        assert_eq!(
            *observed.lock().unwrap(),
            vec![
                INVALID_PRIVACY_MODE_CONN_ID,
                INVALID_PRIVACY_MODE_CONN_ID,
                INVALID_PRIVACY_MODE_CONN_ID
            ]
        );
        assert_eq!(conn_id.load(Ordering::SeqCst), INVALID_PRIVACY_MODE_CONN_ID);
    }
}

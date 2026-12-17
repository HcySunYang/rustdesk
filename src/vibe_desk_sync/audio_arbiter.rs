use crate::privacy_mode::macos::{
    capture_and_mute_default_output, restore_output_mute, MacAudioMuteSnapshot,
};
use hbb_common::{lazy_static, log, ResultType};
use std::sync::{Arc, Mutex, Once};

pub const MUTE_OWNER_PRIVACY: u8 = 1 << 0;
pub const MUTE_OWNER_LOCK_SYNC: u8 = 1 << 1;
pub const MUTE_OWNER_MEETING: u8 = 1 << 2;
pub const MUTE_OWNER_ALL_KNOWN: u8 =
    MUTE_OWNER_PRIVACY | MUTE_OWNER_LOCK_SYNC | MUTE_OWNER_MEETING;

pub trait AudioMuteBackend: Send + Sync {
    fn capture_and_mute_default_output(&self) -> Option<MacAudioMuteSnapshot>;
    fn restore_output_mute(&self, snapshot: &MacAudioMuteSnapshot, silent: bool) -> bool;
    fn register_shutdown_hook(&self) {}
}

#[derive(Default)]
struct ArbiterState {
    owners: u8,
    snapshot: Option<MacAudioMuteSnapshot>,
}

pub struct AudioMuteArbiter<B: AudioMuteBackend> {
    state: Mutex<ArbiterState>,
    backend: B,
}

impl<B: AudioMuteBackend> AudioMuteArbiter<B> {
    pub fn new(backend: B) -> Self {
        Self {
            state: Mutex::new(ArbiterState::default()),
            backend,
        }
    }

    pub fn acquire(&self, owner: u8) -> bool {
        if owner == 0 || (owner & !MUTE_OWNER_ALL_KNOWN) != 0 {
            return false;
        }
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if (state.owners & owner) == owner {
            return true;
        }
        if state.owners != 0 {
            state.owners |= owner;
            return true;
        }
        self.backend.register_shutdown_hook();
        match self.backend.capture_and_mute_default_output() {
            Some(snapshot) => {
                state.snapshot = Some(snapshot);
                state.owners |= owner;
                true
            }
            None => false,
        }
    }

    pub fn release(&self, owner: u8, silent: bool) -> bool {
        if owner == 0 {
            return true;
        }
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if (state.owners & owner) == 0 {
            return true;
        }
        state.owners &= !owner;
        if state.owners != 0 {
            return true;
        }
        if let Some(snapshot) = state.snapshot.take() {
            if snapshot.should_restore() {
                return self.backend.restore_output_mute(&snapshot, silent);
            }
        }
        true
    }

    /// Non-blocking silent recovery for `atexit` shutdown hooks:
    /// uses `try_lock()` only, zero logging, and zero main-queue dispatch.
    pub fn restore_all_silent(&self) {
        if let Ok(mut state) = self.state.try_lock() {
            state.owners = 0;
            if let Some(snapshot) = state.snapshot.take() {
                if snapshot.should_restore() {
                    let _ = self.backend.restore_output_mute(&snapshot, true);
                }
            }
        }
    }

    pub fn active_owners(&self) -> u8 {
        self.state.lock().unwrap_or_else(|e| e.into_inner()).owners
    }

    pub fn is_owner_active(&self, owner: u8) -> bool {
        if owner == 0 || (owner & !MUTE_OWNER_ALL_KNOWN) != 0 {
            return false;
        }
        (self.active_owners() & owner) == owner
    }
}

pub struct RealMacAudioMuteBackend;

impl AudioMuteBackend for RealMacAudioMuteBackend {
    fn capture_and_mute_default_output(&self) -> Option<MacAudioMuteSnapshot> {
        capture_and_mute_default_output()
    }

    fn restore_output_mute(&self, snapshot: &MacAudioMuteSnapshot, silent: bool) -> bool {
        restore_output_mute(snapshot, silent)
    }

    fn register_shutdown_hook(&self) {
        static HOOK_ONCE: Once = Once::new();
        HOOK_ONCE.call_once(|| {
            shutdown_hooks::add_shutdown_hook(desk_sync_audio_shutdown_hook);
        });
    }
}

extern "C" fn desk_sync_audio_shutdown_hook() {
    restore_all_mute_silent();
}

lazy_static::lazy_static! {
    pub static ref GLOBAL_AUDIO_MUTE_ARBITER: Arc<AudioMuteArbiter<RealMacAudioMuteBackend>> =
        Arc::new(AudioMuteArbiter::new(RealMacAudioMuteBackend));
}

pub fn acquire_mute(owner: u8) -> bool {
    GLOBAL_AUDIO_MUTE_ARBITER.acquire(owner)
}

pub fn release_mute(owner: u8, silent: bool) -> bool {
    GLOBAL_AUDIO_MUTE_ARBITER.release(owner, silent)
}

pub fn restore_all_mute_silent() {
    GLOBAL_AUDIO_MUTE_ARBITER.restore_all_silent();
}

pub fn active_mute_owners() -> u8 {
    GLOBAL_AUDIO_MUTE_ARBITER.active_owners()
}

pub fn is_mute_owner_active(owner: u8) -> bool {
    GLOBAL_AUDIO_MUTE_ARBITER.is_owner_active(owner)
}

/// Atomic lock-screen handoff sequence:
/// 1. Acquire `MUTE_OWNER_LOCK_SYNC` first (if `mute_audio`) so tearing down privacy mode
///    cannot momentarily unmute speakers when `MUTE_OWNER_PRIVACY` is released.
/// 2. Turn off any active privacy mode (`turn_off_before_lock_any`).
/// 3. Lock the screen. If locking fails and this call newly acquired `MUTE_OWNER_LOCK_SYNC`,
///    release it so speakers are not left stuck muted.
pub fn lock_screen_with_privacy_handoff<B, FPrivacyOff, FLock>(
    arbiter: &AudioMuteArbiter<B>,
    mute_audio: bool,
    turn_off_privacy: bool,
    privacy_off: FPrivacyOff,
    lock_screen: FLock,
) -> bool
where
    B: AudioMuteBackend,
    FPrivacyOff: FnOnce() -> ResultType<()>,
    FLock: FnOnce() -> bool,
{
    let was_held = mute_audio && arbiter.is_owner_active(MUTE_OWNER_LOCK_SYNC);
    let acquired_here = if mute_audio {
        let ok = arbiter.acquire(MUTE_OWNER_LOCK_SYNC);
        if !ok {
            log::warn!("Desk Sync failed to acquire lock-sync audio mute before locking");
        }
        ok && !was_held
    } else {
        false
    };

    if turn_off_privacy {
        if let Err(err) = privacy_off() {
            log::error!(
                "Failed to turn off privacy mode before desk-sync lock: {}",
                err
            );
        }
    }

    let locked = lock_screen();
    if !locked && acquired_here {
        let _ = arbiter.release(MUTE_OWNER_LOCK_SYNC, false);
    }
    locked
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::privacy_mode::macos::MAC_AUDIO_MODE_MUTE_MAIN;
    use hbb_common::anyhow::anyhow;
    use std::{
        cell::RefCell,
        sync::atomic::{AtomicBool, Ordering},
        thread,
    };

    #[derive(Default)]
    struct MockAudioState {
        speaker_muted: bool,
        capture_fail: bool,
        restore_result: bool,
        capture_calls: usize,
        restore_calls: Vec<(MacAudioMuteSnapshot, bool)>,
        hook_registrations: usize,
    }

    #[derive(Clone)]
    struct MockAudioBackend {
        state: Arc<Mutex<MockAudioState>>,
    }

    impl MockAudioBackend {
        fn new(initially_muted: bool) -> Self {
            Self {
                state: Arc::new(Mutex::new(MockAudioState {
                    speaker_muted: initially_muted,
                    restore_result: true,
                    ..Default::default()
                })),
            }
        }
    }

    impl AudioMuteBackend for MockAudioBackend {
        fn capture_and_mute_default_output(&self) -> Option<MacAudioMuteSnapshot> {
            let mut st = self.state.lock().unwrap();
            st.capture_calls += 1;
            if st.capture_fail {
                return None;
            }
            let was_muted = if st.speaker_muted { 1 } else { 0 };
            st.speaker_muted = true;
            let mut snap = MacAudioMuteSnapshot {
                device_id: 77,
                valid: 1,
                was_muted,
                mode: MAC_AUDIO_MODE_MUTE_MAIN,
                channel_count: 1,
                ..Default::default()
            };
            snap.channels[0] = 0;
            snap.prev_mute[0] = was_muted as u32;
            Some(snap)
        }

        fn restore_output_mute(&self, snapshot: &MacAudioMuteSnapshot, silent: bool) -> bool {
            let mut st = self.state.lock().unwrap();
            st.restore_calls.push((*snapshot, silent));
            if st.restore_result {
                st.speaker_muted = snapshot.prev_mute[0] != 0;
            }
            st.restore_result
        }

        fn register_shutdown_hook(&self) {
            self.state.lock().unwrap().hook_registrations += 1;
        }
    }

    #[test]
    fn rejects_zero_and_unknown_owner_bits() {
        let backend = MockAudioBackend::new(false);
        let arbiter = AudioMuteArbiter::new(backend.clone());

        assert!(!arbiter.acquire(0));
        assert!(!arbiter.acquire(1 << 3));
        assert!(!arbiter.acquire(MUTE_OWNER_PRIVACY | (1 << 5)));
        assert_eq!(arbiter.active_owners(), 0);
        assert!(!arbiter.is_owner_active(0));
        assert!(!arbiter.is_owner_active(1 << 3));
        assert_eq!(backend.state.lock().unwrap().capture_calls, 0);
        assert!(arbiter.release(0, false));
        assert!(arbiter.release(1 << 4, false));
    }

    #[test]
    fn three_owner_overlapping_acquire_and_release_restores_only_when_zero() {
        let backend = MockAudioBackend::new(false);
        let arbiter = AudioMuteArbiter::new(backend.clone());

        assert!(arbiter.acquire(MUTE_OWNER_PRIVACY));
        assert!(arbiter.is_owner_active(MUTE_OWNER_PRIVACY));
        assert!(backend.state.lock().unwrap().speaker_muted);
        assert_eq!(backend.state.lock().unwrap().capture_calls, 1);

        // Idempotent re-acquire does not re-capture.
        assert!(arbiter.acquire(MUTE_OWNER_PRIVACY));
        assert_eq!(backend.state.lock().unwrap().capture_calls, 1);

        // Second & third owners join without re-capturing muted state as baseline.
        assert!(arbiter.acquire(MUTE_OWNER_LOCK_SYNC));
        assert!(arbiter.acquire(MUTE_OWNER_MEETING));
        assert_eq!(arbiter.active_owners(), MUTE_OWNER_ALL_KNOWN);
        assert_eq!(backend.state.lock().unwrap().capture_calls, 1);
        assert_eq!(backend.state.lock().unwrap().hook_registrations, 1);

        // Releasing first two owners must NOT unmute speakers.
        assert!(arbiter.release(MUTE_OWNER_PRIVACY, false));
        assert!(!arbiter.is_owner_active(MUTE_OWNER_PRIVACY));
        assert!(backend.state.lock().unwrap().restore_calls.is_empty());
        assert!(backend.state.lock().unwrap().speaker_muted);

        assert!(arbiter.release(MUTE_OWNER_MEETING, false));
        assert!(backend.state.lock().unwrap().restore_calls.is_empty());
        assert!(backend.state.lock().unwrap().speaker_muted);

        // Releasing the last owner restores the original unmuted baseline exactly once.
        assert!(arbiter.release(MUTE_OWNER_LOCK_SYNC, false));
        assert_eq!(arbiter.active_owners(), 0);
        let st = backend.state.lock().unwrap();
        assert_eq!(st.restore_calls.len(), 1);
        assert!(!st.restore_calls[0].1);
        assert_eq!(st.restore_calls[0].0.was_muted, 0);
        assert!(!st.speaker_muted);
    }

    #[test]
    fn already_muted_speaker_is_never_unmuted_across_all_owners() {
        let backend = MockAudioBackend::new(true);
        let arbiter = AudioMuteArbiter::new(backend.clone());

        assert!(arbiter.acquire(MUTE_OWNER_PRIVACY));
        assert!(arbiter.acquire(MUTE_OWNER_LOCK_SYNC));
        assert!(arbiter.acquire(MUTE_OWNER_MEETING));
        assert!(arbiter.release(MUTE_OWNER_PRIVACY, false));
        assert!(arbiter.release(MUTE_OWNER_LOCK_SYNC, false));
        assert!(arbiter.release(MUTE_OWNER_MEETING, false));

        let st = backend.state.lock().unwrap();
        assert_eq!(st.capture_calls, 1);
        assert!(st.restore_calls.is_empty());
        assert!(st.speaker_muted);
    }

    #[test]
    fn capture_failure_leaves_owners_empty_and_allows_retry() {
        let backend = MockAudioBackend::new(false);
        backend.state.lock().unwrap().capture_fail = true;
        let arbiter = AudioMuteArbiter::new(backend.clone());

        assert!(!arbiter.acquire(MUTE_OWNER_MEETING));
        assert_eq!(arbiter.active_owners(), 0);

        backend.state.lock().unwrap().capture_fail = false;
        assert!(arbiter.acquire(MUTE_OWNER_MEETING));
        assert_eq!(arbiter.active_owners(), MUTE_OWNER_MEETING);
        assert!(arbiter.release(MUTE_OWNER_MEETING, false));
        assert_eq!(backend.state.lock().unwrap().restore_calls.len(), 1);
    }

    #[test]
    fn restore_all_silent_is_idempotent_and_non_blocking() {
        let backend = MockAudioBackend::new(false);
        let arbiter = AudioMuteArbiter::new(backend.clone());

        assert!(arbiter.acquire(MUTE_OWNER_PRIVACY));
        assert!(arbiter.acquire(MUTE_OWNER_MEETING));

        // Verify non-blocking try_lock behavior when state lock is already held.
        {
            let _held = arbiter.state.lock().unwrap();
            arbiter.restore_all_silent();
        }
        assert_eq!(
            arbiter.active_owners(),
            MUTE_OWNER_PRIVACY | MUTE_OWNER_MEETING
        );
        assert!(backend.state.lock().unwrap().restore_calls.is_empty());

        arbiter.restore_all_silent();
        arbiter.restore_all_silent();
        assert_eq!(arbiter.active_owners(), 0);
        let st = backend.state.lock().unwrap();
        assert_eq!(st.restore_calls.len(), 1);
        assert!(st.restore_calls[0].1, "silent flag must be true");
        assert!(!st.speaker_muted);
    }

    #[test]
    fn lock_screen_with_privacy_handoff_has_zero_audio_unmute_flicker() {
        let backend = MockAudioBackend::new(false);
        let arbiter = AudioMuteArbiter::new(backend.clone());

        // Privacy mode is already active and muted speakers.
        assert!(arbiter.acquire(MUTE_OWNER_PRIVACY));
        assert_eq!(backend.state.lock().unwrap().capture_calls, 1);

        let trace = RefCell::new(Vec::new());
        let locked = lock_screen_with_privacy_handoff(
            &arbiter,
            true,
            true,
            || {
                assert!(arbiter.is_owner_active(MUTE_OWNER_LOCK_SYNC));
                assert!(arbiter.release(MUTE_OWNER_PRIVACY, false));
                // Must still be muted with ZERO restore calls during handoff!
                assert!(backend.state.lock().unwrap().restore_calls.is_empty());
                assert!(backend.state.lock().unwrap().speaker_muted);
                trace.borrow_mut().push("privacy_off");
                Ok(())
            },
            || {
                assert_eq!(arbiter.active_owners(), MUTE_OWNER_LOCK_SYNC);
                assert!(backend.state.lock().unwrap().restore_calls.is_empty());
                trace.borrow_mut().push("lock_screen");
                true
            },
        );
        assert!(locked);
        assert_eq!(*trace.borrow(), vec!["privacy_off", "lock_screen"]);
        assert_eq!(backend.state.lock().unwrap().capture_calls, 1);
        assert!(backend.state.lock().unwrap().restore_calls.is_empty());
        assert!(backend.state.lock().unwrap().speaker_muted);

        // Unlocking screen releases LOCK_SYNC and finally unmutes original speaker state.
        assert!(arbiter.release(MUTE_OWNER_LOCK_SYNC, false));
        assert_eq!(arbiter.active_owners(), 0);
        assert_eq!(backend.state.lock().unwrap().restore_calls.len(), 1);
        assert!(!backend.state.lock().unwrap().speaker_muted);
    }

    #[test]
    fn lock_screen_handoff_rolls_back_newly_acquired_mute_if_lock_fails() {
        let backend = MockAudioBackend::new(false);
        let arbiter = AudioMuteArbiter::new(backend.clone());

        let locked = lock_screen_with_privacy_handoff(
            &arbiter,
            true,
            true,
            || Err(anyhow!("simulated privacy teardown error")),
            || false,
        );
        assert!(!locked);
        assert_eq!(arbiter.active_owners(), 0);
        assert_eq!(backend.state.lock().unwrap().restore_calls.len(), 1);
        assert!(!backend.state.lock().unwrap().speaker_muted);
    }

    #[test]
    fn concurrent_acquires_never_capture_muted_state_as_baseline() {
        let backend = MockAudioBackend::new(false);
        let arbiter = Arc::new(AudioMuteArbiter::new(backend.clone()));
        let saw_error = Arc::new(AtomicBool::new(false));

        let owners = [MUTE_OWNER_PRIVACY, MUTE_OWNER_LOCK_SYNC, MUTE_OWNER_MEETING];
        let mut handles = Vec::new();
        for owner in owners {
            let a = Arc::clone(&arbiter);
            let err = Arc::clone(&saw_error);
            handles.push(thread::spawn(move || {
                for _ in 0..50 {
                    if !a.acquire(owner) {
                        err.store(true, Ordering::SeqCst);
                    }
                    if !a.release(owner, false) {
                        err.store(true, Ordering::SeqCst);
                    }
                }
            }));
        }
        for h in handles {
            h.join().unwrap();
        }
        assert!(!saw_error.load(Ordering::SeqCst));
        assert_eq!(arbiter.active_owners(), 0);
        let st = backend.state.lock().unwrap();
        assert!(!st.speaker_muted, "speaker must end unmuted after all owners release");
        for (snap, _) in &st.restore_calls {
            assert_eq!(
                snap.was_muted, 0,
                "concurrent acquire must never capture a muted baseline"
            );
        }
    }
}

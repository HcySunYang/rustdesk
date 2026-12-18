use super::{config::MAX_KEEP_AWAKE_MINS, native};
use hbb_common::log;
use std::{
    process::{Command, Stdio},
    sync::atomic::{AtomicBool, Ordering},
    thread,
    time::{Duration, Instant},
};

pub const LUNCH_DISPLAY_SLEEP_DELAY: Duration = Duration::from_millis(300);
pub const PMSET_BIN: &str = "/usr/bin/pmset";
pub const PMSET_TIMEOUT: Duration = Duration::from_secs(3);
pub const MIN_BATTERY_PERCENT_FOR_KEEP_AWAKE: u8 = 20;
pub const POWER_WATCHDOG_POLL_INTERVAL: Duration = Duration::from_secs(10);

const PMSET_POLL_INTERVAL: Duration = Duration::from_millis(15);

static PMSET_IN_FLIGHT: AtomicBool = AtomicBool::new(false);

struct AtomicFlagResetGuard(&'static AtomicBool);

impl Drop for AtomicFlagResetGuard {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeepAwakeDenyReason {
    Disabled,
    BatteryPower,
    LowBattery,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeepAwakeDecision {
    Allow(u32),
    Deny(KeepAwakeDenyReason),
}

/// Pure policy gate for macOS `IOPMAssertionTypePreventUserIdleSystemSleep`:
/// - `grace_secs == 0` -> disabled by user or remote opt-out.
/// - `!is_on_ac` -> running on battery; never prevent system sleep.
/// - `battery_pct == Some(p)` with `p < 20` -> protect low battery even when plugged in.
/// - `battery_pct == None` -> desktop Mac without internal battery (e.g. Mac mini) -> allowed on AC.
pub fn evaluate_keep_awake_policy(
    is_on_ac: bool,
    battery_pct: Option<u8>,
    grace_secs: u32,
) -> KeepAwakeDecision {
    if grace_secs == 0 {
        return KeepAwakeDecision::Deny(KeepAwakeDenyReason::Disabled);
    }
    if !is_on_ac {
        return KeepAwakeDecision::Deny(KeepAwakeDenyReason::BatteryPower);
    }
    if battery_pct.is_some_and(|pct| pct < MIN_BATTERY_PERCENT_FOR_KEEP_AWAKE) {
        return KeepAwakeDecision::Deny(KeepAwakeDenyReason::LowBattery);
    }
    let max_secs = MAX_KEEP_AWAKE_MINS.saturating_mul(60);
    KeepAwakeDecision::Allow(grace_secs.min(max_secs))
}

pub trait PowerBackend: Send + Sync {
    fn is_on_ac_power(&self) -> bool;
    fn battery_percent(&self) -> Option<u8>;
    fn acquire_keep_awake(&self) -> Option<u32>;
    fn release_keep_awake(&self, id: u32);
    fn sleep_display_now(&self) -> bool;
}

#[derive(Debug, Default)]
pub struct RealMacPowerBackend;

impl PowerBackend for RealMacPowerBackend {
    fn is_on_ac_power(&self) -> bool {
        native::is_on_ac_power()
    }

    fn battery_percent(&self) -> Option<u8> {
        native::battery_percent()
    }

    fn acquire_keep_awake(&self) -> Option<u32> {
        native::acquire_keep_awake_assertion()
    }

    fn release_keep_awake(&self, id: u32) {
        let _ = native::release_keep_awake_assertion(id);
    }

    fn sleep_display_now(&self) -> bool {
        if PMSET_IN_FLIGHT
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .is_err()
        {
            return false;
        }
        let spawn_res = thread::Builder::new()
            .name("vibe-desk-pmset".to_owned())
            .spawn(|| {
                let _reset = AtomicFlagResetGuard(&PMSET_IN_FLIGHT);
                run_pmset_displaysleepnow_bounded(PMSET_BIN, PMSET_TIMEOUT);
            });
        if let Err(err) = spawn_res {
            PMSET_IN_FLIGHT.store(false, Ordering::Release);
            log::warn!("Desk Sync failed to spawn pmset helper thread: {err}");
            return false;
        }
        true
    }
}

fn run_pmset_displaysleepnow_bounded(bin: &str, timeout: Duration) {
    let mut child = match Command::new(bin)
        .arg("displaysleepnow")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    {
        Ok(c) => c,
        Err(err) => {
            log::warn!("Desk Sync failed to spawn pmset displaysleepnow: {err}");
            return;
        }
    };

    let deadline = Instant::now() + timeout;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                if !status.success() {
                    log::warn!("Desk Sync pmset displaysleepnow exited with status {status}");
                }
                return;
            }
            Ok(None) => {
                let now = Instant::now();
                if now >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    log::warn!("Desk Sync pmset displaysleepnow timed out and was terminated");
                    return;
                }
                let remaining = deadline.saturating_duration_since(now);
                thread::sleep(remaining.min(PMSET_POLL_INTERVAL));
            }
            Err(err) => {
                let _ = child.kill();
                let _ = child.wait();
                log::warn!("Desk Sync pmset try_wait failed: {err}");
                return;
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct ActiveKeepAwake {
    assertion_id: u32,
    deadline: Instant,
    next_poll: Instant,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct PowerTickOutcome {
    pub display_sleep_triggered: bool,
    pub status_changed: bool,
    pub keep_awake_active: bool,
    pub keep_awake_remaining_secs: u32,
}

pub struct PowerWatchdog<B: PowerBackend> {
    backend: B,
    pending_display_sleep: Option<Instant>,
    active_keep_awake: Option<ActiveKeepAwake>,
    last_reported_active: bool,
    last_reported_remaining_secs: u32,
}

impl<B: PowerBackend> PowerWatchdog<B> {
    pub fn new(backend: B) -> Self {
        Self {
            backend,
            pending_display_sleep: None,
            active_keep_awake: None,
            last_reported_active: false,
            last_reported_remaining_secs: 0,
        }
    }

    fn remaining_secs_for(deadline: Instant, now: Instant) -> u32 {
        let rem_ms = deadline.saturating_duration_since(now).as_millis();
        ((rem_ms + 999) / 1000).min(u32::MAX as u128) as u32
    }

    pub fn schedule_display_sleep(&mut self, now: Instant) {
        self.pending_display_sleep = Some(now + LUNCH_DISPLAY_SLEEP_DELAY);
    }

    pub fn arm_keep_awake(&mut self, grace_secs: u32, now: Instant) -> KeepAwakeDecision {
        let decision = evaluate_keep_awake_policy(
            self.backend.is_on_ac_power(),
            self.backend.battery_percent(),
            grace_secs,
        );
        match decision {
            KeepAwakeDecision::Deny(reason) => {
                let _ = self.release_keep_awake();
                KeepAwakeDecision::Deny(reason)
            }
            KeepAwakeDecision::Allow(clamped) => {
                let deadline = now + Duration::from_secs(clamped as u64);
                let next_poll = (now + POWER_WATCHDOG_POLL_INTERVAL).min(deadline);
                if let Some(active) = self.active_keep_awake.as_mut() {
                    active.deadline = deadline;
                    active.next_poll = next_poll;
                    self.last_reported_active = true;
                    self.last_reported_remaining_secs = Self::remaining_secs_for(deadline, now);
                } else if let Some(assertion_id) = self.backend.acquire_keep_awake() {
                    self.active_keep_awake = Some(ActiveKeepAwake {
                        assertion_id,
                        deadline,
                        next_poll,
                    });
                    self.last_reported_active = true;
                    self.last_reported_remaining_secs = Self::remaining_secs_for(deadline, now);
                } else {
                    log::warn!("Desk Sync failed to acquire keep-awake power assertion");
                    self.last_reported_active = false;
                    self.last_reported_remaining_secs = 0;
                }
                KeepAwakeDecision::Allow(clamped)
            }
        }
    }

    pub fn release_keep_awake(&mut self) -> bool {
        if let Some(active) = self.active_keep_awake.take() {
            self.backend.release_keep_awake(active.assertion_id);
            self.last_reported_active = false;
            self.last_reported_remaining_secs = 0;
            return true;
        }
        if self.last_reported_active || self.last_reported_remaining_secs != 0 {
            self.last_reported_active = false;
            self.last_reported_remaining_secs = 0;
            return true;
        }
        false
    }

    pub fn on_screen_unlocked(&mut self) -> bool {
        self.pending_display_sleep = None;
        self.release_keep_awake()
    }

    pub fn on_tick(&mut self, now: Instant) -> PowerTickOutcome {
        let prev_active = self.last_reported_active;
        let prev_rem = self.last_reported_remaining_secs;
        let mut display_sleep_triggered = false;

        if self.pending_display_sleep.is_some_and(|at| now >= at) {
            self.pending_display_sleep = None;
            display_sleep_triggered = self.backend.sleep_display_now();
        }

        if let Some(active) = self.active_keep_awake {
            if now >= active.deadline {
                let _ = self.release_keep_awake();
            } else if now >= active.next_poll {
                let remaining = Self::remaining_secs_for(active.deadline, now);
                match evaluate_keep_awake_policy(
                    self.backend.is_on_ac_power(),
                    self.backend.battery_percent(),
                    remaining,
                ) {
                    KeepAwakeDecision::Deny(_) => {
                        let _ = self.release_keep_awake();
                    }
                    KeepAwakeDecision::Allow(_) => {
                        if let Some(entry) = self.active_keep_awake.as_mut() {
                            entry.next_poll =
                                (now + POWER_WATCHDOG_POLL_INTERVAL).min(entry.deadline);
                        }
                    }
                }
            }
        }

        let (cur_active, cur_rem) = self.status(now);
        let status_changed = cur_active != prev_active || cur_rem != prev_rem;
        self.last_reported_active = cur_active;
        self.last_reported_remaining_secs = cur_rem;

        PowerTickOutcome {
            display_sleep_triggered,
            status_changed,
            keep_awake_active: cur_active,
            keep_awake_remaining_secs: cur_rem,
        }
    }

    pub fn next_deadline(&self) -> Option<Instant> {
        let keep_awake_dl = self
            .active_keep_awake
            .map(|a| a.next_poll.min(a.deadline));
        match (self.pending_display_sleep, keep_awake_dl) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        }
    }

    pub fn status(&self, now: Instant) -> (bool, u32) {
        match self.active_keep_awake {
            Some(active) if now < active.deadline => {
                (true, Self::remaining_secs_for(active.deadline, now))
            }
            _ => (false, 0),
        }
    }
}

impl<B: PowerBackend> Drop for PowerWatchdog<B> {
    fn drop(&mut self) {
        let _ = self.release_keep_awake();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};

    #[derive(Debug, Default)]
    struct MockPowerState {
        is_on_ac: bool,
        battery_pct: Option<u8>,
        next_id: u32,
        acquired: Vec<u32>,
        released: Vec<u32>,
        sleep_calls: usize,
        fail_acquire: bool,
    }

    #[derive(Clone)]
    struct MockPowerBackend {
        state: Arc<Mutex<MockPowerState>>,
    }

    impl MockPowerBackend {
        fn new(is_on_ac: bool, battery_pct: Option<u8>) -> (Self, Arc<Mutex<MockPowerState>>) {
            let state = Arc::new(Mutex::new(MockPowerState {
                is_on_ac,
                battery_pct,
                next_id: 1,
                ..Default::default()
            }));
            (
                Self {
                    state: Arc::clone(&state),
                },
                state,
            )
        }
    }

    impl PowerBackend for MockPowerBackend {
        fn is_on_ac_power(&self) -> bool {
            self.state.lock().unwrap().is_on_ac
        }

        fn battery_percent(&self) -> Option<u8> {
            self.state.lock().unwrap().battery_pct
        }

        fn acquire_keep_awake(&self) -> Option<u32> {
            let mut st = self.state.lock().unwrap();
            if st.fail_acquire {
                return None;
            }
            let id = st.next_id;
            st.next_id += 1;
            st.acquired.push(id);
            Some(id)
        }

        fn release_keep_awake(&self, id: u32) {
            self.state.lock().unwrap().released.push(id);
        }

        fn sleep_display_now(&self) -> bool {
            self.state.lock().unwrap().sleep_calls += 1;
            true
        }
    }

    #[test]
    fn keep_awake_policy_gates_ac_desktop_battery_and_low_battery() {
        assert_eq!(
            evaluate_keep_awake_policy(true, Some(100), 0),
            KeepAwakeDecision::Deny(KeepAwakeDenyReason::Disabled)
        );
        assert_eq!(
            evaluate_keep_awake_policy(false, Some(95), 1800),
            KeepAwakeDecision::Deny(KeepAwakeDenyReason::BatteryPower)
        );
        assert_eq!(
            evaluate_keep_awake_policy(false, None, 1800),
            KeepAwakeDecision::Deny(KeepAwakeDenyReason::BatteryPower)
        );
        assert_eq!(
            evaluate_keep_awake_policy(true, Some(19), 1800),
            KeepAwakeDecision::Deny(KeepAwakeDenyReason::LowBattery)
        );
        assert_eq!(
            evaluate_keep_awake_policy(true, Some(20), 1800),
            KeepAwakeDecision::Allow(1800)
        );
        // Desktop Mac (e.g. Mac mini) reports battery_pct = None and is allowed when on AC.
        assert_eq!(
            evaluate_keep_awake_policy(true, None, 7200),
            KeepAwakeDecision::Allow(7200)
        );
        // Clamps above MAX_KEEP_AWAKE_MINS * 60.
        assert_eq!(
            evaluate_keep_awake_policy(true, Some(80), u32::MAX),
            KeepAwakeDecision::Allow(MAX_KEEP_AWAKE_MINS * 60)
        );
    }

    #[test]
    fn watchdog_releases_assertion_on_grace_expiry() {
        let (backend, state) = MockPowerBackend::new(true, Some(85));
        let mut wd = PowerWatchdog::new(backend);
        let t0 = Instant::now();

        assert_eq!(wd.arm_keep_awake(60, t0), KeepAwakeDecision::Allow(60));
        assert_eq!(wd.status(t0), (true, 60));
        assert_eq!(wd.next_deadline(), Some(t0 + POWER_WATCHDOG_POLL_INTERVAL));
        assert_eq!(state.lock().unwrap().acquired, vec![1]);

        let tick1 = wd.on_tick(t0 + Duration::from_secs(10));
        assert!(tick1.status_changed);
        assert!(tick1.keep_awake_active);
        assert_eq!(tick1.keep_awake_remaining_secs, 50);
        assert!(state.lock().unwrap().released.is_empty());

        let tick_end = wd.on_tick(t0 + Duration::from_secs(60));
        assert!(tick_end.status_changed);
        assert!(!tick_end.keep_awake_active);
        assert_eq!(tick_end.keep_awake_remaining_secs, 0);
        assert_eq!(wd.next_deadline(), None);
        assert_eq!(state.lock().unwrap().released, vec![1]);
    }

    #[test]
    fn watchdog_releases_immediately_when_unplugged_or_low_battery_on_poll() {
        let (backend, state) = MockPowerBackend::new(true, Some(50));
        let mut wd = PowerWatchdog::new(backend);
        let t0 = Instant::now();

        // 1) Unplugged AC during periodic poll releases assertion immediately.
        assert_eq!(wd.arm_keep_awake(600, t0), KeepAwakeDecision::Allow(600));
        state.lock().unwrap().is_on_ac = false;

        let out = wd.on_tick(t0 + POWER_WATCHDOG_POLL_INTERVAL);
        assert!(out.status_changed);
        assert!(!out.keep_awake_active);
        assert_eq!(out.keep_awake_remaining_secs, 0);
        assert_eq!(state.lock().unwrap().released, vec![1]);

        // 2) Plugged back in, then battery drops below 20% -> releases immediately on poll.
        {
            let mut st = state.lock().unwrap();
            st.is_on_ac = true;
            st.battery_pct = Some(25);
        }
        let t1 = t0 + Duration::from_secs(20);
        assert_eq!(wd.arm_keep_awake(600, t1), KeepAwakeDecision::Allow(600));
        assert_eq!(state.lock().unwrap().acquired, vec![1, 2]);

        state.lock().unwrap().battery_pct = Some(19);
        let out2 = wd.on_tick(t1 + POWER_WATCHDOG_POLL_INTERVAL);
        assert!(out2.status_changed);
        assert!(!out2.keep_awake_active);
        assert_eq!(state.lock().unwrap().released, vec![1, 2]);
    }

    #[test]
    fn watchdog_rearming_reuses_assertion_without_leaking_old_id() {
        let (backend, state) = MockPowerBackend::new(true, None);
        let mut wd = PowerWatchdog::new(backend);
        let t0 = Instant::now();

        assert_eq!(wd.arm_keep_awake(1800, t0), KeepAwakeDecision::Allow(1800));
        assert_eq!(wd.arm_keep_awake(7200, t0), KeepAwakeDecision::Allow(7200));
        assert_eq!(state.lock().unwrap().acquired, vec![1]);
        assert!(state.lock().unwrap().released.is_empty());
        assert_eq!(wd.status(t0), (true, 7200));

        assert_eq!(
            wd.arm_keep_awake(0, t0),
            KeepAwakeDecision::Deny(KeepAwakeDenyReason::Disabled)
        );
        assert_eq!(state.lock().unwrap().released, vec![1]);
        assert_eq!(wd.status(t0), (false, 0));
    }

    #[test]
    fn watchdog_lunch_display_sleep_fires_at_300ms_and_not_before() {
        let (backend, state) = MockPowerBackend::new(true, None);
        let mut wd = PowerWatchdog::new(backend);
        let t0 = Instant::now();

        wd.schedule_display_sleep(t0);
        assert_eq!(wd.next_deadline(), Some(t0 + LUNCH_DISPLAY_SLEEP_DELAY));

        let before = wd.on_tick(t0 + Duration::from_millis(299));
        assert!(!before.display_sleep_triggered);
        assert_eq!(state.lock().unwrap().sleep_calls, 0);

        let at = wd.on_tick(t0 + LUNCH_DISPLAY_SLEEP_DELAY);
        assert!(at.display_sleep_triggered);
        assert_eq!(state.lock().unwrap().sleep_calls, 1);
        assert_eq!(wd.next_deadline(), None);

        let after = wd.on_tick(t0 + Duration::from_millis(500));
        assert!(!after.display_sleep_triggered);
        assert_eq!(state.lock().unwrap().sleep_calls, 1);
    }

    #[test]
    fn watchdog_screen_unlocked_cancels_pending_display_sleep_and_releases_assertion() {
        let (backend, state) = MockPowerBackend::new(true, Some(90));
        let mut wd = PowerWatchdog::new(backend);
        let t0 = Instant::now();

        wd.schedule_display_sleep(t0);
        assert_eq!(wd.arm_keep_awake(1800, t0), KeepAwakeDecision::Allow(1800));
        assert!(wd.on_screen_unlocked());
        assert_eq!(state.lock().unwrap().released, vec![1]);
        assert_eq!(wd.next_deadline(), None);

        let later = wd.on_tick(t0 + Duration::from_secs(1));
        assert!(!later.display_sleep_triggered);
        assert_eq!(state.lock().unwrap().sleep_calls, 0);
    }

    #[test]
    fn watchdog_drop_releases_active_assertion() {
        let (backend, state) = MockPowerBackend::new(true, Some(75));
        {
            let mut wd = PowerWatchdog::new(backend);
            assert_eq!(
                wd.arm_keep_awake(1800, Instant::now()),
                KeepAwakeDecision::Allow(1800)
            );
            assert!(state.lock().unwrap().released.is_empty());
        }
        assert_eq!(state.lock().unwrap().released, vec![1]);
    }
}

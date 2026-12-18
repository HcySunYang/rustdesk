use super::coordinator::{RESULT_DND_SHORTCUT_MISSING, RESULT_OK};
use hbb_common::log;
use std::{
    io::Read,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{Arc, Condvar, Mutex},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

pub const SHORTCUT_FOCUS_ON: &str = "VibeRemote Focus On";
pub const SHORTCUT_FOCUS_OFF: &str = "VibeRemote Focus Off";

pub const SHORTCUT_FILE_ON: &str = "VibeRemote Focus On.shortcut";
pub const SHORTCUT_FILE_OFF: &str = "VibeRemote Focus Off.shortcut";

pub const SHORTCUTS_BIN: &str = "/usr/bin/shortcuts";
pub const OPEN_BIN: &str = "/usr/bin/open";

pub const SHORTCUTS_LIST_TIMEOUT: Duration = Duration::from_secs(3);
pub const SHORTCUTS_RUN_TIMEOUT: Duration = Duration::from_secs(5);
const PROCESS_POLL_INTERVAL: Duration = Duration::from_millis(15);

pub const RESULT_DND_TIMEOUT: &str = "dnd_timeout";
pub const RESULT_DND_EXEC_FAILED: &str = "dnd_exec_failed";
pub const RESULT_SHORTCUT_BUNDLE_MISSING: &str = "shortcut_bundle_missing";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FocusShortcutKind {
    On,
    Off,
}

impl FocusShortcutKind {
    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "on" => Some(Self::On),
            "off" => Some(Self::Off),
            _ => None,
        }
    }

    #[inline]
    pub fn shortcut_name(self) -> &'static str {
        match self {
            Self::On => SHORTCUT_FOCUS_ON,
            Self::Off => SHORTCUT_FOCUS_OFF,
        }
    }

    #[inline]
    pub fn file_name(self) -> &'static str {
        match self {
            Self::On => SHORTCUT_FILE_ON,
            Self::Off => SHORTCUT_FILE_OFF,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FocusExecError {
    Missing,
    Timeout,
    Failed,
}

impl FocusExecError {
    #[inline]
    pub fn as_result_code(self) -> &'static str {
        match self {
            Self::Missing => RESULT_DND_SHORTCUT_MISSING,
            Self::Timeout => RESULT_DND_TIMEOUT,
            Self::Failed => RESULT_DND_EXEC_FAILED,
        }
    }
}

/// Parses stdout from `/usr/bin/shortcuts list` and returns `(on_ready, off_ready)`.
/// Performs exact trimmed line matching so partial prefixes like `"VibeRemote Focus On 2"`
/// never trigger a false positive.
pub fn parse_shortcuts_list_output(stdout: &str) -> (bool, bool) {
    let mut on_ready = false;
    let mut off_ready = false;
    for line in stdout.lines() {
        let trimmed = line.trim();
        if trimmed == SHORTCUT_FOCUS_ON {
            on_ready = true;
        } else if trimmed == SHORTCUT_FOCUS_OFF {
            off_ready = true;
        }
        if on_ready && off_ready {
            break;
        }
    }
    (on_ready, off_ready)
}

/// Locates the pre-signed `.shortcut` resource bundled inside `VibeRemote.app/Contents/Resources/shortcuts/`
/// (works for both `Contents/MacOS/VibeRemote` and `Contents/MacOS/service`), with a local dev fallback.
pub fn resolve_bundled_shortcut_path(kind: FocusShortcutKind) -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    resolve_bundled_shortcut_path_from_exe(&exe, kind)
}

fn resolve_bundled_shortcut_path_from_exe(exe: &Path, kind: FocusShortcutKind) -> Option<PathBuf> {
    let file_name = kind.file_name();
    let exe_dir = exe.parent()?;

    // Primary: `<App>.app/Contents/MacOS/{VibeRemote,service}` -> `../Resources/shortcuts/<file>`
    let app_resources = exe_dir
        .parent()
        .map(|contents| contents.join("Resources").join("shortcuts").join(file_name));
    if let Some(path) = app_resources.filter(|p| p.is_file()) {
        return Some(path);
    }

    // Secondary: local dev build output (`target/desk-sync-shortcuts/<file>`).
    for ancestor in exe_dir.ancestors().take(4) {
        let candidate = ancestor
            .join("target")
            .join("desk-sync-shortcuts")
            .join(file_name);
        if candidate.is_file() {
            return Some(candidate);
        }
        let direct = ancestor.join("desk-sync-shortcuts").join(file_name);
        if direct.is_file() {
            return Some(direct);
        }
    }
    None
}

/// Launches macOS native Shortcuts import sheet for the bundled pre-signed `.shortcut` file
/// using `/usr/bin/open` (non-blocking; never requires Full Disk Access).
pub fn open_bundled_shortcut(kind: FocusShortcutKind) -> Result<PathBuf, &'static str> {
    let Some(path) = resolve_bundled_shortcut_path(kind) else {
        return Err(RESULT_SHORTCUT_BUNDLE_MISSING);
    };
    let spawn_path = path.clone();
    let spawn_res = thread::Builder::new()
        .name("vibe-desk-open-shortcut".to_owned())
        .spawn(move || {
            let _ = run_command_with_timeout(
                OPEN_BIN,
                &[spawn_path.as_os_str()],
                SHORTCUTS_RUN_TIMEOUT,
            );
        });
    if let Err(err) = spawn_res {
        log::warn!("Desk Sync failed to spawn open-shortcut helper: {err}");
        return Err(RESULT_DND_EXEC_FAILED);
    }
    Ok(path)
}

#[derive(Debug)]
struct CommandRunOutput {
    success: bool,
    stdout: String,
    stderr: String,
}

/// Executes an external binary with a hard wall-clock deadline.
/// Always drains stdout/stderr concurrently to avoid pipe deadlocks, and kills + reaps the
/// child on timeout so zero zombie processes can accumulate.
fn run_command_with_timeout<S: AsRef<std::ffi::OsStr>>(
    bin: &str,
    args: &[S],
    timeout: Duration,
) -> Result<CommandRunOutput, FocusExecError> {
    let mut child = Command::new(bin)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|_| FocusExecError::Failed)?;

    let stdout_pipe = child.stdout.take();
    let stderr_pipe = child.stderr.take();

    let stdout_reader = thread::spawn(move || -> String {
        let mut buf = String::new();
        if let Some(mut pipe) = stdout_pipe {
            let _ = pipe.read_to_string(&mut buf);
        }
        buf
    });
    let stderr_reader = thread::spawn(move || -> String {
        let mut buf = String::new();
        if let Some(mut pipe) = stderr_pipe {
            let _ = pipe.read_to_string(&mut buf);
        }
        buf
    });

    let deadline = Instant::now() + timeout;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break Ok(status),
            Ok(None) => {
                let now = Instant::now();
                if now >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    break Err(FocusExecError::Timeout);
                }
                let remaining = deadline.saturating_duration_since(now);
                thread::sleep(remaining.min(PROCESS_POLL_INTERVAL));
            }
            Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                break Err(FocusExecError::Failed);
            }
        }
    };

    let stdout = stdout_reader.join().unwrap_or_default();
    let stderr = stderr_reader.join().unwrap_or_default();

    let status = status?;
    Ok(CommandRunOutput {
        success: status.success(),
        stdout,
        stderr,
    })
}

pub trait ShortcutsBackend: Send + Sync {
    fn list_shortcuts(&self, timeout: Duration) -> Result<(bool, bool), FocusExecError>;
    fn run_shortcut(&self, name: &str, timeout: Duration) -> Result<(), FocusExecError>;
}

#[derive(Debug, Default)]
pub struct MacShortcutsBackend;

impl ShortcutsBackend for MacShortcutsBackend {
    fn list_shortcuts(&self, timeout: Duration) -> Result<(bool, bool), FocusExecError> {
        let out = run_command_with_timeout(SHORTCUTS_BIN, &["list"], timeout)?;
        if !out.success {
            return Err(FocusExecError::Failed);
        }
        Ok(parse_shortcuts_list_output(&out.stdout))
    }

    fn run_shortcut(&self, name: &str, timeout: Duration) -> Result<(), FocusExecError> {
        let out = run_command_with_timeout(SHORTCUTS_BIN, &["run", name], timeout)?;
        if out.success {
            return Ok(());
        }
        // Normalize macOS typographic apostrophes (`’` U+2019 / `‘` U+2018) as a fast path;
        // worker_loop also re-queries `shortcuts list` on `Failed` so non-English locales
        // (e.g. zh-CN "找不到快捷指令") and future stderr changes are 100% covered.
        let normalized = out
            .stderr
            .replace(['\u{2019}', '\u{2018}'], "'")
            .to_ascii_lowercase();
        if normalized.contains("couldn't find")
            || normalized.contains("could not find")
            || normalized.contains("no shortcut")
            || normalized.contains("not found")
        {
            return Err(FocusExecError::Missing);
        }
        Err(FocusExecError::Failed)
    }
}

pub type AckTarget = (u64, Option<i32>);

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FocusExecutorEvent {
    ShortcutsReady {
        on_ready: bool,
        off_ready: bool,
    },
    DndCompleted {
        enabled: bool,
        result_code: &'static str,
        generation: u64,
        ack_target: Option<AckTarget>,
        /// True when `run_shortcut` was actually invoked (so coordinator re-anchors
        /// `suppress_focus_until` from completion time to cover async OS DND notifications).
        executed_shortcut: bool,
        /// Optional updated readiness tuple if a refresh ran during this job.
        refreshed_ready: Option<(bool, bool)>,
    },
}

#[derive(Debug, Clone)]
struct PendingDndJob {
    enabled: bool,
    generation: u64,
    ack_target: Option<AckTarget>,
}

#[derive(Debug, Default)]
struct ExecutorQueue {
    shutdown: bool,
    check_requested: bool,
    pending_dnd: Option<PendingDndJob>,
    next_generation: u64,
    cached_ready: Option<(bool, bool)>,
}

/// Non-blocking single-flight serial Latest-Wins executor for macOS Shortcuts Focus DND.
///
/// - Rapidly toggling `⌃⌥M` (`On -> Off -> On -> Off -> On`) while a shortcut invocation is
///   in flight coalesces all intermediate states so only the latest desired state runs next.
/// - Never blocks the caller or the `vibe-desk-sync` coordinator worker thread.
/// - Gracefully degrades to `dnd_shortcut_missing` when shortcuts are absent without ever
///   interfering with CoreAudio speaker mute.
pub struct ShortcutsFocusExecutor {
    shared: Arc<(Mutex<ExecutorQueue>, Condvar)>,
    worker: Option<JoinHandle<()>>,
}

impl ShortcutsFocusExecutor {
    pub fn new<F>(backend: Arc<dyn ShortcutsBackend>, on_event: F) -> Self
    where
        F: Fn(FocusExecutorEvent) + Send + Sync + 'static,
    {
        let shared = Arc::new((Mutex::new(ExecutorQueue::default()), Condvar::new()));
        let shared_worker = Arc::clone(&shared);
        let callback: Arc<dyn Fn(FocusExecutorEvent) + Send + Sync> = Arc::new(on_event);

        let worker = thread::Builder::new()
            .name("vibe-desk-focus".to_owned())
            .spawn(move || Self::worker_loop(shared_worker, backend, callback))
            .ok();

        Self { shared, worker }
    }

    pub fn request_check_shortcuts(&self) {
        let (lock, cvar) = &*self.shared;
        let mut q = lock.lock().unwrap_or_else(|e| e.into_inner());
        if q.shutdown {
            return;
        }
        q.check_requested = true;
        cvar.notify_one();
    }

    /// Enqueues a Latest-Wins Focus DND target state. Returns the monotonic generation ID
    /// assigned to this request and any `AckTarget` belonging to an unstarted superseded job.
    pub fn request_set_dnd(
        &self,
        enabled: bool,
        ack_target: Option<AckTarget>,
    ) -> (u64, Option<AckTarget>) {
        let (lock, cvar) = &*self.shared;
        let mut q = lock.lock().unwrap_or_else(|e| e.into_inner());
        q.next_generation = q.next_generation.wrapping_add(1).max(1);
        let generation = q.next_generation;
        if q.shutdown {
            return (generation, None);
        }
        let superseded_ack = q.pending_dnd.replace(PendingDndJob {
            enabled,
            generation,
            ack_target,
        })
        .and_then(|old| old.ack_target);
        cvar.notify_one();
        (generation, superseded_ack)
    }

    fn worker_loop(
        shared: Arc<(Mutex<ExecutorQueue>, Condvar)>,
        backend: Arc<dyn ShortcutsBackend>,
        on_event: Arc<dyn Fn(FocusExecutorEvent) + Send + Sync>,
    ) {
        let (lock, cvar) = &*shared;
        loop {
            let (do_check, dnd_job, cached_ready) = {
                let mut q = lock.lock().unwrap_or_else(|e| e.into_inner());
                while !q.shutdown && !q.check_requested && q.pending_dnd.is_none() {
                    q = cvar.wait(q).unwrap_or_else(|e| e.into_inner());
                }
                if q.shutdown {
                    return;
                }
                // Prioritize pending DND execution over passive list refresh so meeting mode
                // responds immediately; check_requested still runs right after.
                if let Some(job) = q.pending_dnd.take() {
                    (false, Some(job), q.cached_ready)
                } else {
                    q.check_requested = false;
                    (true, None, q.cached_ready)
                }
            };

            if do_check {
                match backend.list_shortcuts(SHORTCUTS_LIST_TIMEOUT) {
                    Ok((on_ready, off_ready)) => {
                        {
                            let mut q = lock.lock().unwrap_or_else(|e| e.into_inner());
                            q.cached_ready = Some((on_ready, off_ready));
                        }
                        on_event(FocusExecutorEvent::ShortcutsReady {
                            on_ready,
                            off_ready,
                        });
                    }
                    Err(err) => {
                        log::debug!("Desk Sync shortcuts list check failed: {err:?}");
                        // Preserve last known readiness or report (false, false) if never checked.
                        let (on_ready, off_ready) = cached_ready.unwrap_or((false, false));
                        on_event(FocusExecutorEvent::ShortcutsReady {
                            on_ready,
                            off_ready,
                        });
                    }
                }
                continue;
            }

            if let Some(job) = dnd_job {
                let kind = if job.enabled {
                    FocusShortcutKind::On
                } else {
                    FocusShortcutKind::Off
                };
                let needed_ready = |pair: (bool, bool)| match kind {
                    FocusShortcutKind::On => pair.0,
                    FocusShortcutKind::Off => pair.1,
                };

                // Refresh readiness lazily when unknown or previously missing so freshly imported
                // shortcuts work immediately on the first toggle without manual refresh.
                let mut refreshed_ready = None;
                let mut ready_pair = cached_ready;
                if !ready_pair.is_some_and(needed_ready) {
                    match backend.list_shortcuts(SHORTCUTS_LIST_TIMEOUT) {
                        Ok(pair) => {
                            ready_pair = Some(pair);
                            refreshed_ready = Some(pair);
                            let mut q = lock.lock().unwrap_or_else(|e| e.into_inner());
                            q.cached_ready = Some(pair);
                        }
                        Err(err) => {
                            log::warn!(
                                "Desk Sync shortcuts list refresh failed before run: {err:?}"
                            );
                            on_event(FocusExecutorEvent::DndCompleted {
                                enabled: job.enabled,
                                result_code: err.as_result_code(),
                                generation: job.generation,
                                ack_target: job.ack_target,
                                executed_shortcut: false,
                                refreshed_ready: None,
                            });
                            continue;
                        }
                    }
                }

                if !ready_pair.is_some_and(needed_ready) {
                    on_event(FocusExecutorEvent::DndCompleted {
                        enabled: job.enabled,
                        result_code: RESULT_DND_SHORTCUT_MISSING,
                        generation: job.generation,
                        ack_target: job.ack_target,
                        executed_shortcut: false,
                        refreshed_ready,
                    });
                    continue;
                }

                let result_code =
                    match backend.run_shortcut(kind.shortcut_name(), SHORTCUTS_RUN_TIMEOUT) {
                        Ok(()) => RESULT_OK,
                        Err(FocusExecError::Missing) => {
                            let mut pair = ready_pair.unwrap_or((false, false));
                            match kind {
                                FocusShortcutKind::On => pair.0 = false,
                                FocusShortcutKind::Off => pair.1 = false,
                            }
                            refreshed_ready = Some(pair);
                            let mut q = lock.lock().unwrap_or_else(|e| e.into_inner());
                            q.cached_ready = Some(pair);
                            RESULT_DND_SHORTCUT_MISSING
                        }
                        Err(FocusExecError::Failed) => {
                            // Locale-agnostic verification: re-check `shortcuts list` so deleted
                            // or renamed shortcuts on any macOS language (or Unicode `’` stderr)
                            // accurately refresh `cached_ready` and return `dnd_shortcut_missing`.
                            if let Ok(pair) = backend.list_shortcuts(SHORTCUTS_LIST_TIMEOUT) {
                                let prev = ready_pair;
                                {
                                    let mut q = lock.lock().unwrap_or_else(|e| e.into_inner());
                                    q.cached_ready = Some(pair);
                                }
                                if prev != Some(pair) {
                                    refreshed_ready = Some(pair);
                                }
                                if !needed_ready(pair) {
                                    RESULT_DND_SHORTCUT_MISSING
                                } else {
                                    log::warn!(
                                        "Desk Sync shortcuts run '{}' failed despite shortcut existing",
                                        kind.shortcut_name()
                                    );
                                    FocusExecError::Failed.as_result_code()
                                }
                            } else {
                                log::warn!(
                                    "Desk Sync shortcuts run '{}' failed and list verification errored",
                                    kind.shortcut_name()
                                );
                                FocusExecError::Failed.as_result_code()
                            }
                        }
                        Err(err) => {
                            log::warn!(
                                "Desk Sync shortcuts run '{}' failed: {:?}",
                                kind.shortcut_name(),
                                err
                            );
                            err.as_result_code()
                        }
                    };

                on_event(FocusExecutorEvent::DndCompleted {
                    enabled: job.enabled,
                    result_code,
                    generation: job.generation,
                    ack_target: job.ack_target,
                    executed_shortcut: true,
                    refreshed_ready,
                });
            }
        }
    }
}

impl Drop for ShortcutsFocusExecutor {
    fn drop(&mut self) {
        {
            let (lock, cvar) = &*self.shared;
            let mut q = lock.lock().unwrap_or_else(|e| e.into_inner());
            q.shutdown = true;
            q.pending_dnd = None;
            q.check_requested = false;
            cvar.notify_all();
        }
        if let Some(handle) = self.worker.take() {
            let _ = handle.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        mpsc,
    };

    #[test]
    fn parse_shortcuts_list_handles_cjk_spaces_empty_and_partial_names() {
        assert_eq!(parse_shortcuts_list_output(""), (false, false));
        assert_eq!(parse_shortcuts_list_output("   \n\r\n"), (false, false));

        // Partial suffixes or prefixes must NOT match.
        let partial = "VibeRemote Focus On 2\nMy VibeRemote Focus Off\n存储到相簿\n";
        assert_eq!(parse_shortcuts_list_output(partial), (false, false));

        // Mixed CJK, spaces, CRLF, and exact matches.
        let mixed = "存储到相簿\r\n打开 App 1\r\nVibeRemote Focus On\r\n微信\nVibeRemote Focus Off  \n";
        assert_eq!(parse_shortcuts_list_output(mixed), (true, true));

        let on_only = "工作流\nVibeRemote Focus On\n";
        assert_eq!(parse_shortcuts_list_output(on_only), (true, false));

        let off_only = "VibeRemote Focus Off\n";
        assert_eq!(parse_shortcuts_list_output(off_only), (false, true));
    }

    #[test]
    fn resolve_bundled_shortcut_path_checks_app_bundle_resources() {
        let base = std::env::temp_dir().join(format!(
            "vibe_desk_sync_bundle_test_{}",
            std::process::id()
        ));
        let macos_dir = base.join("VibeRemote.app").join("Contents").join("MacOS");
        let shortcuts_dir = base
            .join("VibeRemote.app")
            .join("Contents")
            .join("Resources")
            .join("shortcuts");
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(&macos_dir).unwrap();
        std::fs::create_dir_all(&shortcuts_dir).unwrap();

        let fake_exe = macos_dir.join("VibeRemote");
        std::fs::write(&fake_exe, b"").unwrap();
        let on_file = shortcuts_dir.join(SHORTCUT_FILE_ON);
        std::fs::write(&on_file, b"AEA1").unwrap();

        assert_eq!(
            resolve_bundled_shortcut_path_from_exe(&fake_exe, FocusShortcutKind::On),
            Some(on_file.clone())
        );
        assert_eq!(
            resolve_bundled_shortcut_path_from_exe(&fake_exe, FocusShortcutKind::Off),
            None
        );

        let _ = std::fs::remove_dir_all(&base);
    }

    struct BlockingMockBackend {
        ready: Mutex<(bool, bool)>,
        run_calls: Mutex<Vec<String>>,
        first_started: (Mutex<bool>, Condvar),
        release_first: (Mutex<bool>, Condvar),
        first_call_gate: AtomicBool,
        run_error: Mutex<Option<FocusExecError>>,
        list_calls: AtomicUsize,
    }

    impl BlockingMockBackend {
        fn new(on_ready: bool, off_ready: bool, block_first: bool) -> Self {
            Self {
                ready: Mutex::new((on_ready, off_ready)),
                run_calls: Mutex::new(Vec::new()),
                first_started: (Mutex::new(false), Condvar::new()),
                release_first: (Mutex::new(!block_first), Condvar::new()),
                first_call_gate: AtomicBool::new(block_first),
                run_error: Mutex::new(None),
                list_calls: AtomicUsize::new(0),
            }
        }

        fn wait_first_started(&self) {
            let (m, cv) = &self.first_started;
            let mut started = m.lock().unwrap();
            while !*started {
                started = cv.wait(started).unwrap();
            }
        }

        fn release_first_call(&self) {
            let (m, cv) = &self.release_first;
            *m.lock().unwrap() = true;
            cv.notify_all();
        }
    }

    impl ShortcutsBackend for BlockingMockBackend {
        fn list_shortcuts(&self, _timeout: Duration) -> Result<(bool, bool), FocusExecError> {
            self.list_calls.fetch_add(1, Ordering::SeqCst);
            Ok(*self.ready.lock().unwrap())
        }

        fn run_shortcut(&self, name: &str, _timeout: Duration) -> Result<(), FocusExecError> {
            self.run_calls.lock().unwrap().push(name.to_owned());
            if self.first_call_gate.swap(false, Ordering::SeqCst) {
                {
                    let (m, cv) = &self.first_started;
                    *m.lock().unwrap() = true;
                    cv.notify_all();
                }
                let (m, cv) = &self.release_first;
                let mut rel = m.lock().unwrap();
                while !*rel {
                    rel = cv.wait(rel).unwrap();
                }
            }
            if let Some(err) = *self.run_error.lock().unwrap() {
                return Err(err);
            }
            Ok(())
        }
    }

    #[test]
    fn latest_wins_coalesces_rapid_toggles_while_first_is_in_flight() {
        let backend = Arc::new(BlockingMockBackend::new(true, true, true));
        let (tx, rx) = mpsc::channel::<FocusExecutorEvent>();
        let exec = ShortcutsFocusExecutor::new(backend.clone(), move |ev| {
            let _ = tx.send(ev);
        });

        // 1st call starts immediately and blocks inside run_shortcut("On").
        let (g1, sup1) = exec.request_set_dnd(true, Some((101, Some(1))));
        assert!(sup1.is_none());
        backend.wait_first_started();

        // While 1st call is in flight, rapidly toggle Off -> On -> Off -> On.
        let (_g2, sup2) = exec.request_set_dnd(false, Some((102, Some(1))));
        assert!(sup2.is_none());
        let (_g3, sup3) = exec.request_set_dnd(true, Some((103, Some(1))));
        assert_eq!(sup3, Some((102, Some(1))));
        let (_g4, sup4) = exec.request_set_dnd(false, Some((104, Some(1))));
        assert_eq!(sup4, Some((103, Some(1))));
        let (g5, sup5) = exec.request_set_dnd(true, Some((105, Some(1))));
        assert_eq!(sup5, Some((104, Some(1))));
        assert!(g5 > g1);

        // Release 1st call; only the final coalesced job (g5 = On) should execute next.
        backend.release_first_call();

        let ev1 = rx.recv_timeout(Duration::from_secs(2)).unwrap();
        let ev2 = rx.recv_timeout(Duration::from_secs(2)).unwrap();

        assert!(matches!(
            ev1,
            FocusExecutorEvent::DndCompleted {
                enabled: true,
                result_code: RESULT_OK,
                generation,
                ack_target: Some((101, Some(1))),
                ..
            } if generation == g1
        ));
        assert!(matches!(
            ev2,
            FocusExecutorEvent::DndCompleted {
                enabled: true,
                result_code: RESULT_OK,
                generation,
                ack_target: Some((105, Some(1))),
                ..
            } if generation == g5
        ));

        // Total actual shortcut invocations = 2 (initial in-flight + final coalesced), NOT 5!
        let calls = backend.run_calls.lock().unwrap().clone();
        assert_eq!(calls, vec![SHORTCUT_FOCUS_ON, SHORTCUT_FOCUS_ON]);
    }

    #[test]
    fn missing_shortcuts_degrade_cleanly_without_running_command() {
        let backend = Arc::new(BlockingMockBackend::new(false, false, false));
        let (tx, rx) = mpsc::channel::<FocusExecutorEvent>();
        let exec = ShortcutsFocusExecutor::new(backend.clone(), move |ev| {
            let _ = tx.send(ev);
        });

        let (gen_id, _) = exec.request_set_dnd(true, Some((201, None)));
        let ev = rx.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(matches!(
            ev,
            FocusExecutorEvent::DndCompleted {
                enabled: true,
                result_code: RESULT_DND_SHORTCUT_MISSING,
                generation,
                ack_target: Some((201, None)),
                executed_shortcut: false,
                refreshed_ready: Some((false, false)),
            } if generation == gen_id
        ));
        assert!(backend.run_calls.lock().unwrap().is_empty());
    }

    #[test]
    fn deleted_shortcut_after_cached_ready_recovers_as_missing_regardless_of_locale() {
        let backend = Arc::new(BlockingMockBackend::new(true, true, false));
        let (tx, rx) = mpsc::channel::<FocusExecutorEvent>();
        let exec = ShortcutsFocusExecutor::new(backend.clone(), move |ev| {
            let _ = tx.send(ev);
        });

        // Prime cached_ready = Some((true, true)).
        exec.request_check_shortcuts();
        let ready_ev = rx.recv_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(
            ready_ev,
            FocusExecutorEvent::ShortcutsReady {
                on_ready: true,
                off_ready: true,
            }
        );

        // User deletes "VibeRemote Focus On" in Shortcuts.app; localized macOS returns generic
        // Failed stderr (e.g. zh-CN "找不到快捷指令" or typographic U+2019 apostrophe).
        *backend.ready.lock().unwrap() = (false, true);
        *backend.run_error.lock().unwrap() = Some(FocusExecError::Failed);

        let (gen_id, _) = exec.request_set_dnd(true, Some((250, Some(3))));
        let ev = rx.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(matches!(
            ev,
            FocusExecutorEvent::DndCompleted {
                enabled: true,
                result_code: RESULT_DND_SHORTCUT_MISSING,
                generation,
                ack_target: Some((250, Some(3))),
                executed_shortcut: true,
                refreshed_ready: Some((false, true)),
            } if generation == gen_id
        ));

        // Subsequent call sees updated cached_ready = (false, true) and degrades immediately.
        let before_runs = backend.run_calls.lock().unwrap().len();
        let (gen_id2, _) = exec.request_set_dnd(true, None);
        let ev2 = rx.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(matches!(
            ev2,
            FocusExecutorEvent::DndCompleted {
                enabled: true,
                result_code: RESULT_DND_SHORTCUT_MISSING,
                generation,
                executed_shortcut: false,
                ..
            } if generation == gen_id2
        ));
        assert_eq!(backend.run_calls.lock().unwrap().len(), before_runs);
    }

    #[test]
    fn timeout_error_is_propagated_cleanly() {
        let backend = Arc::new(BlockingMockBackend::new(true, true, false));
        *backend.run_error.lock().unwrap() = Some(FocusExecError::Timeout);
        let (tx, rx) = mpsc::channel::<FocusExecutorEvent>();
        let exec = ShortcutsFocusExecutor::new(backend.clone(), move |ev| {
            let _ = tx.send(ev);
        });

        let (gen_id, _) = exec.request_set_dnd(false, Some((301, Some(9))));
        let ev = rx.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(matches!(
            ev,
            FocusExecutorEvent::DndCompleted {
                enabled: false,
                result_code: RESULT_DND_TIMEOUT,
                generation,
                ack_target: Some((301, Some(9))),
                ..
            } if generation == gen_id
        ));
    }

    #[test]
    fn run_command_with_timeout_kills_hung_subprocess() {
        let start = Instant::now();
        let res = run_command_with_timeout("/bin/sleep", &["5"], Duration::from_millis(80));
        let elapsed = start.elapsed();
        assert_eq!(res.unwrap_err(), FocusExecError::Timeout);
        assert!(
            elapsed < Duration::from_secs(1),
            "timeout took too long: {elapsed:?}"
        );
    }
}

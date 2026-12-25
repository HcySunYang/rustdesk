pub mod audio_arbiter;
pub mod config;
pub mod coordinator;
pub mod focus;
pub mod native;
pub mod power;
pub mod wol;

use audio_arbiter::{
    active_mute_owners, acquire_mute, is_mute_owner_active, lock_screen_with_privacy_handoff,
    release_mute, AudioMuteArbiter, AudioMuteBackend, GLOBAL_AUDIO_MUTE_ARBITER,
    MUTE_OWNER_LOCK_SYNC, MUTE_OWNER_MEETING,
};
use base::message_proto::DeskSyncPayload;
use config::{
    DeskSyncConfig, DeskSyncIpcEnvelope, DeskSyncServerIpcState, DeskSyncStateSnapshot,
    DeskSyncTriggerAction, DeskSyncTriggerRequest,
};
use coordinator::{
    can_forward_payload, make_desk_sync_kvm_message, CoordinatorEffect, DeskSyncCoordinator,
    FocusDndHook, LocalActionRoute, ProcessOwnershipContext, ScreenLockContext, StubFocusDndHook,
    RESULT_OK, RESULT_SUPPRESSED,
};
use focus::{
    FocusExecutorEvent, FocusShortcutKind, MacShortcutsBackend, ShortcutsFocusExecutor,
};
use crate::server::ConnInner;
use hbb_common::{config::Config, log, tokio::sync::broadcast, ResultType};
use native::DeskSyncOsEvent;
use power::{PowerWatchdog, RealMacPowerBackend};
use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        mpsc::{self, RecvTimeoutError, Sender},
        Arc, OnceLock, RwLock,
    },
    time::{Duration, Instant},
};
#[cfg(not(test))]
use std::sync::Once;

const WORKER_IDLE_POLL: Duration = Duration::from_secs(60);
const SERVER_IPC_BROADCAST_CAP: usize = 32;
const SERVER_MEETING_HANDOFF_TIMEOUT: Duration = Duration::from_millis(500);

static CONTROLLER_CONNECTED: AtomicBool = AtomicBool::new(false);
static CONTROLLER_RECONNECTING: AtomicBool = AtomicBool::new(false);
static HOST_PEER_COUNT: AtomicUsize = AtomicUsize::new(0);
static SERVER_IPC_CONNECTED: AtomicBool = AtomicBool::new(false);
static SERVER_HAS_HOST_PEER: AtomicBool = AtomicBool::new(false);
static CUSTOM_FOCUS_HOOK_INSTALLED: AtomicBool = AtomicBool::new(false);
static HOTKEY_RECORDING_SUSPENDED: AtomicBool = AtomicBool::new(false);
#[cfg(not(test))]
static OBSERVER_STARTED: Once = Once::new();

static WORKER_TX: OnceLock<Sender<RuntimeMsg>> = OnceLock::new();
static SERVER_IPC_TX: OnceLock<broadcast::Sender<String>> = OnceLock::new();

lazy_static::lazy_static! {
    static ref LATEST_STATE_JSON: RwLock<String> = RwLock::new(
        DeskSyncCoordinator::new(
            DeskSyncConfig::load_from_local_config(),
            Config::get_id(),
            native::is_screen_locked(),
        )
        .snapshot()
        .to_json_string()
    );
    static ref LATEST_SERVER_STATE_JSON: RwLock<String> = RwLock::new(String::new());
    static ref SERVER_MIRROR_STATE: RwLock<Option<DeskSyncServerIpcState>> = RwLock::new(None);
    static ref FOCUS_DND_HOOK: RwLock<Arc<dyn FocusDndHook>> =
        RwLock::new(Arc::new(StubFocusDndHook));
}

enum RuntimeMsg {
    ControllerConnected {
        peer_id: String,
        peer_name: String,
    },
    ControllerDisconnected {
        reconnecting: bool,
    },
    HostConnected {
        conn_id: i32,
        sender: ConnInner,
        peer_name: String,
    },
    HostDisconnected {
        conn_id: i32,
    },
    SetHostPeerName {
        conn_id: i32,
        peer_name: String,
    },
    RemotePayload {
        payload: DeskSyncPayload,
        reply_conn_id: Option<i32>,
        reply_sender: Option<ConnInner>,
        peer_name_hint: Option<String>,
    },
    #[cfg_attr(test, allow(dead_code))]
    OsEvent(DeskSyncOsEvent),
    Trigger(DeskSyncTriggerRequest),
    UpdateConfig {
        config: DeskSyncConfig,
        persist: bool,
    },
    CheckShortcuts,
    InstallShortcut(String),
    FocusExecutor(FocusExecutorEvent),
    ReleaseIdleMeeting,
    RefreshFromServerMirror,
    ReapplyKvmTapHotkeys,
}

struct PendingServerMeetingHandoff {
    adopt_meeting: bool,
    remaining_secs: u32,
    deadline: Instant,
}

/// Optional synchronous Focus DND hook override (mainly for tests); production runtime uses the
/// asynchronous Latest-Wins `ShortcutsFocusExecutor` by default.
pub fn install_focus_dnd_hook(hook: Arc<dyn FocusDndHook>) {
    *FOCUS_DND_HOOK.write().unwrap_or_else(|e| e.into_inner()) = hook;
    CUSTOM_FOCUS_HOOK_INSTALLED.store(true, Ordering::Release);
}

fn current_focus_hook() -> Arc<dyn FocusDndHook> {
    FOCUS_DND_HOOK
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone()
}

fn server_ipc_broadcast() -> &'static broadcast::Sender<String> {
    SERVER_IPC_TX.get_or_init(|| {
        let (tx, _rx) = broadcast::channel(SERVER_IPC_BROADCAST_CAP);
        tx
    })
}

pub fn subscribe_server_ipc_updates() -> broadcast::Receiver<String> {
    server_ipc_broadcast().subscribe()
}

/// Deterministic local lock-screen execution order:
/// 1. Force `vibe_kvm` from `ActiveRemote` back to `ActiveLocal` FIRST (re-associating local
///    cursor, stopping `CGEventTap` swallowing, and sending `LeaveRemote`), so the Mac can
///    NEVER lock while hiding the cursor or swallowing keystrokes.
/// 2. Run `lock_screen_with_privacy_handoff` (acquire `MUTE_OWNER_LOCK_SYNC` -> turn off
///    privacy mode -> lock screen -> rollback newly acquired lock mute if lock fails).
pub fn execute_local_lock_sequence<B, FEnsureLocal, FPrivacyOff, FLock>(
    arbiter: &AudioMuteArbiter<B>,
    mute_audio: bool,
    turn_off_privacy: bool,
    ensure_local_focus: FEnsureLocal,
    privacy_off: FPrivacyOff,
    lock_screen: FLock,
) -> bool
where
    B: AudioMuteBackend,
    FEnsureLocal: FnOnce(),
    FPrivacyOff: FnOnce() -> ResultType<()>,
    FLock: FnOnce() -> bool,
{
    ensure_local_focus();
    lock_screen_with_privacy_handoff(
        arbiter,
        mute_audio,
        turn_off_privacy,
        privacy_off,
        lock_screen,
    )
}

fn current_ownership_context() -> ProcessOwnershipContext {
    let is_server_running_in_process = crate::common::is_server_running();
    let has_controller_peer = CONTROLLER_CONNECTED.load(Ordering::Acquire);
    let has_reconnecting_controller_peer = CONTROLLER_RECONNECTING.load(Ordering::Acquire);
    let has_in_process_host_peer = HOST_PEER_COUNT.load(Ordering::Acquire) > 0;
    let separate_server_ipc_connected =
        !is_server_running_in_process && SERVER_IPC_CONNECTED.load(Ordering::Acquire);
    let separate_server_has_host_peer =
        separate_server_ipc_connected && SERVER_HAS_HOST_PEER.load(Ordering::Acquire);
    ProcessOwnershipContext {
        is_server_running_in_process,
        has_controller_peer,
        has_reconnecting_controller_peer,
        has_in_process_host_peer,
        separate_server_has_host_peer,
        separate_server_ipc_connected,
    }
}

fn push_state_to_flutter(json: String) {
    #[cfg(feature = "flutter")]
    {
        let _ = crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, json);
    }
    #[cfg(not(feature = "flutter"))]
    {
        let _ = json;
    }
}

fn parse_suspend_flag(raw: &str) -> bool {
    matches!(
        raw.trim().to_ascii_lowercase().as_str(),
        "1" | "true" | "y" | "yes"
    )
}

fn should_enable_kvm_tap_hotkeys(cfg_enabled: bool, recording_suspended: bool) -> bool {
    cfg_enabled && !recording_suspended
}

fn apply_hotkeys_to_kvm_tap(cfg: &DeskSyncConfig) {
    if !should_enable_kvm_tap_hotkeys(
        cfg.enabled,
        HOTKEY_RECORDING_SUSPENDED.load(Ordering::Acquire),
    ) {
        crate::platform::macos::kvm_tap_set_desk_sync_hotkey(
            crate::platform::macos::MAC_KVM_DESK_SYNC_SLOT_LOCK,
            false,
            0,
            0,
        );
        crate::platform::macos::kvm_tap_set_desk_sync_hotkey(
            crate::platform::macos::MAC_KVM_DESK_SYNC_SLOT_MEETING,
            false,
            0,
            0,
        );
        return;
    }
    match &cfg.hotkey_lock_desk {
        Some(hk) if !hk.is_forbidden() => crate::platform::macos::kvm_tap_set_desk_sync_hotkey(
            crate::platform::macos::MAC_KVM_DESK_SYNC_SLOT_LOCK,
            true,
            hk.keycode,
            hk.cg_flags_mask(),
        ),
        _ => crate::platform::macos::kvm_tap_set_desk_sync_hotkey(
            crate::platform::macos::MAC_KVM_DESK_SYNC_SLOT_LOCK,
            false,
            0,
            0,
        ),
    }
    match &cfg.hotkey_meeting_mode {
        Some(hk) if !hk.is_forbidden() => crate::platform::macos::kvm_tap_set_desk_sync_hotkey(
            crate::platform::macos::MAC_KVM_DESK_SYNC_SLOT_MEETING,
            true,
            hk.keycode,
            hk.cg_flags_mask(),
        ),
        _ => crate::platform::macos::kvm_tap_set_desk_sync_hotkey(
            crate::platform::macos::MAC_KVM_DESK_SYNC_SLOT_MEETING,
            false,
            0,
            0,
        ),
    }
}

pub fn apply_kvm_tap_hotkeys() {
    let cfg = DeskSyncConfig::load_from_local_config();
    apply_hotkeys_to_kvm_tap(&cfg);
}

fn send_ipc_envelope_to_server(env: &DeskSyncIpcEnvelope) {
    if crate::common::is_server_running() {
        return;
    }
    if let Some(json) = env.to_json() {
        let sender = crate::ui_interface::SENDER
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let _ = sender.send(crate::ipc::Data::DeskSync(json));
    }
}

#[cfg(not(test))]
fn ensure_os_observer_started() {
    OBSERVER_STARTED.call_once(|| {
        let ok = native::start_observer(Arc::new(|ev| {
            // Strictly non-blocking OS callback: only pushes into the worker channel.
            if let Some(tx) = WORKER_TX.get() {
                let _ = tx.send(RuntimeMsg::OsEvent(ev));
            }
        }));
        if !ok {
            log::warn!("Desk Sync failed to start macOS distributed notification observer");
        }
    });
}

fn ensure_worker() -> &'static Sender<RuntimeMsg> {
    WORKER_TX.get_or_init(|| {
        let (tx, rx) = mpsc::channel::<RuntimeMsg>();
        let worker_tx = tx.clone();
        let spawn_res = std::thread::Builder::new()
            .name("vibe-desk-sync".to_owned())
            .spawn(move || run_worker_loop(rx, worker_tx));
        if let Err(err) = spawn_res {
            log::error!("Failed to spawn vibe-desk-sync worker thread: {err}");
        }
        tx
    })
}

/// Ensures the Desk Sync runtime and macOS OS observer are active (called on server startup
/// and when GUI / KVM initializes). Safe to call multiple times.
pub fn ensure_started() {
    let _ = ensure_worker();
    #[cfg(not(test))]
    ensure_os_observer_started();
    apply_kvm_tap_hotkeys();
}

fn publish_snapshot(coordinator: &mut DeskSyncCoordinator) {
    coordinator.set_audio_muted_owners(active_mute_owners());
    let local_snap = coordinator.snapshot();
    let ownership = current_ownership_context();

    // If this process is the server (standalone `--server` or embedded server), cache & push
    // `ServerState` over IPC to any subscribed GUI process.
    if ownership.is_server_running_in_process {
        let server_env = DeskSyncIpcEnvelope::ServerState(DeskSyncServerIpcState {
            has_host_peer: ownership.has_in_process_host_peer,
            snapshot: local_snap.clone(),
        });
        if let Some(env_json) = server_env.to_json() {
            *LATEST_SERVER_STATE_JSON
                .write()
                .unwrap_or_else(|e| e.into_inner()) = env_json.clone();
            let _ = server_ipc_broadcast().send(env_json);
        }
    }

    // Choose the effective UI snapshot: whenever GUI has no outbound controller peer and is
    // connected via IPC to standalone `--server`, mirror `--server`'s authoritative snapshot
    // regardless of `has_host_peer` so meeting/mute state stays single-writer across connects.
    let effective_snap: DeskSyncStateSnapshot = if ownership.should_mirror_separate_server() {
        SERVER_MIRROR_STATE
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .map(|m| m.snapshot.clone())
            .unwrap_or(local_snap)
    } else {
        local_snap
    };

    let json = effective_snap.to_json_string();
    *LATEST_STATE_JSON
        .write()
        .unwrap_or_else(|e| e.into_inner()) = json.clone();
    push_state_to_flutter(json);
}

fn send_payload_to_peers(
    payload: DeskSyncPayload,
    host_peers: &HashMap<i32, (ConnInner, String)>,
) {
    if !can_forward_payload(&payload) {
        return;
    }
    let msg = make_desk_sync_kvm_message(payload);
    if CONTROLLER_CONNECTED.load(Ordering::Acquire) {
        let _ = crate::vibe_kvm::session::send_desk_sync_message(msg.clone());
    }
    if !host_peers.is_empty() {
        for (sender, _) in host_peers.values() {
            let _ = sender.send_msg(msg.clone());
        }
    }
}

fn send_ack_to_origin(
    coordinator: &DeskSyncCoordinator,
    ack_event_id: u64,
    result_code: &str,
    reply_conn_id: Option<i32>,
    host_peers: &HashMap<i32, (ConnInner, String)>,
) {
    let ack = coordinator.build_ack_payload(ack_event_id, result_code);
    let msg = make_desk_sync_kvm_message(ack);
    if let Some(conn_id) = reply_conn_id {
        if let Some((sender, _)) = host_peers.get(&conn_id) {
            let _ = sender.send_msg(msg);
        }
    } else if CONTROLLER_CONNECTED.load(Ordering::Acquire) {
        let _ = crate::vibe_kvm::session::send_desk_sync_message(msg);
    }
}

fn execute_effects(
    effects: Vec<CoordinatorEffect>,
    coordinator: &mut DeskSyncCoordinator,
    host_peers: &HashMap<i32, (ConnInner, String)>,
    pending_server_handoff: &mut Option<PendingServerMeetingHandoff>,
    focus_executor: &ShortcutsFocusExecutor,
    power_watchdog: &mut PowerWatchdog<RealMacPowerBackend>,
) {
    let mut should_publish = false;
    for effect in effects {
        match effect {
            CoordinatorEffect::SendPayload(payload) => {
                send_payload_to_peers(payload, host_peers);
            }
            CoordinatorEffect::SendAck {
                ack_event_id,
                result_code,
                reply_conn_id,
            } => {
                send_ack_to_origin(
                    coordinator,
                    ack_event_id,
                    result_code,
                    reply_conn_id,
                    host_peers,
                );
            }
            CoordinatorEffect::ExecuteLocalLock {
                mute_audio,
                turn_off_privacy,
                sleep_display,
                keep_awake_grace_secs,
            } => {
                let locked = execute_local_lock_sequence(
                    &GLOBAL_AUDIO_MUTE_ARBITER,
                    mute_audio,
                    turn_off_privacy,
                    crate::vibe_kvm::session::ensure_local_focus_for_desk_sync,
                    crate::privacy_mode::macos::turn_off_before_lock_any,
                    native::lock_screen_immediate,
                );
                if locked {
                    let now_after = Instant::now();
                    if sleep_display {
                        power_watchdog.schedule_display_sleep(now_after);
                    }
                    if keep_awake_grace_secs > 0 {
                        let decision =
                            power_watchdog.arm_keep_awake(keep_awake_grace_secs, now_after);
                        let (active, rem) = power_watchdog.status(now_after);
                        let _ = coordinator.set_keep_awake_status(active, rem);
                        log::info!(
                            "Desk Sync lock keep-awake decision={decision:?} active={active}"
                        );
                    } else {
                        let _ = power_watchdog.release_keep_awake();
                        let _ = coordinator.set_keep_awake_status(false, 0);
                    }
                }
                log::info!("Desk Sync executed local lock (ok={locked})");
                should_publish = true;
            }
            CoordinatorEffect::ExecuteWakeDisplay => {
                let ok = native::wake_display();
                log::trace!("Desk Sync wake_display ok={ok}");
            }
            CoordinatorEffect::SetMeetingMute(enabled) => {
                if let Some(handoff) = pending_server_handoff.as_mut() {
                    // Defer local CoreAudio mute capture until standalone `--server` confirms
                    // release of its MUTE_OWNER_MEETING so GUI never captures `was_muted = 1`.
                    handoff.adopt_meeting = enabled;
                } else if enabled {
                    let _ = acquire_mute(MUTE_OWNER_MEETING);
                } else {
                    let _ = release_mute(MUTE_OWNER_MEETING, false);
                }
                should_publish = true;
            }
            CoordinatorEffect::ReleaseLockSyncMute => {
                let _ = release_mute(MUTE_OWNER_LOCK_SYNC, false);
                should_publish = true;
            }
            CoordinatorEffect::SetFocusDnd {
                enabled,
                ack_target,
            } => {
                if CUSTOM_FOCUS_HOOK_INSTALLED.load(Ordering::Acquire) {
                    let hook = current_focus_hook();
                    let result_code = match hook.set_dnd(enabled) {
                        Ok(()) => RESULT_OK,
                        Err(code) => code,
                    };
                    coordinator.set_dnd_active_after_hook(enabled, result_code);
                    if let Some((ack_event_id, reply_conn_id)) = ack_target {
                        send_ack_to_origin(
                            coordinator,
                            ack_event_id,
                            result_code,
                            reply_conn_id,
                            host_peers,
                        );
                    }
                    should_publish = true;
                } else {
                    // Non-blocking Latest-Wins dispatch onto dedicated `vibe-desk-focus` thread so
                    // `/usr/bin/shortcuts run` never stalls CoreAudio mute or `<50ms` lock sync.
                    let (gen_id, superseded_ack) =
                        focus_executor.request_set_dnd(enabled, ack_target);
                    coordinator.on_focus_dispatched(gen_id, Instant::now());
                    if let Some((ack_event_id, reply_conn_id)) = superseded_ack {
                        send_ack_to_origin(
                            coordinator,
                            ack_event_id,
                            RESULT_SUPPRESSED,
                            reply_conn_id,
                            host_peers,
                        );
                    }
                }
            }
            CoordinatorEffect::ArmKeepAwake { grace_secs } => {
                let now_arm = Instant::now();
                let decision = power_watchdog.arm_keep_awake(grace_secs, now_arm);
                let (active, rem) = power_watchdog.status(now_arm);
                let _ = coordinator.set_keep_awake_status(active, rem);
                log::info!("Desk Sync keep-awake armed decision={decision:?} active={active}");
                should_publish = true;
            }
            CoordinatorEffect::CancelKeepAwake => {
                let watchdog_changed = power_watchdog.on_screen_unlocked();
                let status_changed = coordinator.set_keep_awake_status(false, 0);
                if watchdog_changed || status_changed {
                    should_publish = true;
                }
            }
            CoordinatorEffect::StorePeerWolMac { peer_id, mac } => {
                let mut cache = wol::WolCache::load_from_local_config();
                match mac {
                    Some(valid_mac) => {
                        let subnets = wol::discover_local_subnet_broadcasts();
                        cache.upsert(&peer_id, valid_mac, subnets);
                        cache.save_to_local_config();
                    }
                    None => {
                        if cache.remove(&peer_id) {
                            cache.save_to_local_config();
                        }
                    }
                }
            }
            CoordinatorEffect::SendWolFallback { peer_id } => {
                let cache = wol::WolCache::load_from_local_config();
                let dispatched = if let Some((mac, cached_subnets)) = cache.get(&peer_id) {
                    let current_local = wol::discover_local_subnet_broadcasts();
                    let targets =
                        wol::resolve_wol_broadcast_targets(&cached_subnets, &current_local);
                    let ok = wol::send_wol_burst_async(mac, targets);
                    log::info!("Desk Sync WoL fallback dispatched={ok}");
                    ok
                } else {
                    log::info!("Desk Sync WoL fallback skipped (no cached wired Ethernet MAC)");
                    false
                };
                if dispatched {
                    coordinator.on_wol_dispatched(Instant::now());
                    should_publish = true;
                } else {
                    coordinator.clear_pending_wol_wake();
                }
            }
            CoordinatorEffect::PublishState => {
                should_publish = true;
            }
        }
    }
    if should_publish {
        publish_snapshot(coordinator);
    }
}

fn run_worker_loop(rx: mpsc::Receiver<RuntimeMsg>, worker_tx: Sender<RuntimeMsg>) {
    let initial_cfg = DeskSyncConfig::load_from_local_config();
    apply_hotkeys_to_kvm_tap(&initial_cfg);

    let initial_wol_enabled = initial_cfg.wol_enabled;
    let mut coordinator = DeskSyncCoordinator::new(
        initial_cfg,
        Config::get_id(),
        native::is_screen_locked(),
    );
    if initial_wol_enabled {
        coordinator.set_local_wol_mac_silent(wol::discover_local_wired_ethernet_mac());
    }
    let mut host_peers: HashMap<i32, (ConnInner, String)> = HashMap::new();
    let mut pending_server_handoff: Option<PendingServerMeetingHandoff> = None;
    let mut power_watchdog = PowerWatchdog::new(RealMacPowerBackend);

    let focus_tx = worker_tx.clone();
    let focus_executor = ShortcutsFocusExecutor::new(Arc::new(MacShortcutsBackend), move |ev| {
        let _ = focus_tx.send(RuntimeMsg::FocusExecutor(ev));
    });

    if CUSTOM_FOCUS_HOOK_INSTALLED.load(Ordering::Acquire) {
        let (on_ready, off_ready) = current_focus_hook().check_shortcuts_ready();
        let init_fx = coordinator.set_local_shortcuts_ready(on_ready, off_ready);
        execute_effects(
            init_fx,
            &mut coordinator,
            &host_peers,
            &mut pending_server_handoff,
            &focus_executor,
            &mut power_watchdog,
        );
    } else {
        publish_snapshot(&mut coordinator);
        focus_executor.request_check_shortcuts();
    }

    loop {
        let now = Instant::now();
        let next_dl = [
            coordinator.next_deadline(),
            pending_server_handoff.as_ref().map(|h| h.deadline),
            power_watchdog.next_deadline(),
        ]
        .into_iter()
        .flatten()
        .min();
        let wait = next_dl
            .map(|dl| dl.saturating_duration_since(now))
            .unwrap_or(WORKER_IDLE_POLL);

        let msg = match rx.recv_timeout(wait) {
            Ok(m) => Some(m),
            Err(RecvTimeoutError::Timeout) => None,
            Err(RecvTimeoutError::Disconnected) => break,
        };

        let now = Instant::now();
        if let Some(m) = msg {
            match m {
                RuntimeMsg::ControllerConnected { peer_id, peer_name } => {
                    if !crate::common::is_server_running()
                        && SERVER_IPC_CONNECTED.load(Ordering::Acquire)
                    {
                        let idle_server_meeting = SERVER_MIRROR_STATE
                            .read()
                            .unwrap_or_else(|e| e.into_inner())
                            .as_ref()
                            .filter(|m| {
                                !m.has_host_peer
                                    && (m.snapshot.meeting_active
                                        || (m.snapshot.audio_muted_owners & MUTE_OWNER_MEETING)
                                            != 0)
                            })
                            .map(|m| {
                                (
                                    m.snapshot.meeting_active,
                                    m.snapshot.meeting_remaining_secs,
                                )
                            });
                        if let Some((adopt_meeting, remaining_secs)) = idle_server_meeting {
                            send_ipc_envelope_to_server(&DeskSyncIpcEnvelope::ReleaseIdleMeeting);
                            pending_server_handoff = Some(PendingServerMeetingHandoff {
                                adopt_meeting,
                                remaining_secs,
                                deadline: now + SERVER_MEETING_HANDOFF_TIMEOUT,
                            });
                        }
                    }
                    CONTROLLER_RECONNECTING.store(false, Ordering::Release);
                    CONTROLLER_CONNECTED.store(true, Ordering::Release);
                    if coordinator.config().wol_enabled {
                        coordinator
                            .set_local_wol_mac_silent(wol::discover_local_wired_ethernet_mac());
                    }
                    let fx = coordinator.on_peer_connected(peer_id, peer_name, now);
                    execute_effects(
                        fx,
                        &mut coordinator,
                        &host_peers,
                        &mut pending_server_handoff,
                        &focus_executor,
                        &mut power_watchdog,
                    );
                }
                RuntimeMsg::ControllerDisconnected { reconnecting } => {
                    CONTROLLER_CONNECTED.store(false, Ordering::Release);
                    CONTROLLER_RECONNECTING.store(reconnecting, Ordering::Release);
                    pending_server_handoff = None;
                    if host_peers.is_empty() {
                        // When authority returns to standalone `--server` (which never entered
                        // meeting mode), atomically clear the timer, release MUTE_OWNER_MEETING,
                        // AND turn off macOS Focus DND so Focus can never get stuck on.
                        if current_ownership_context().should_mirror_separate_server() {
                            let cleanup_fx = coordinator.exit_local_meeting_on_authority_return(now);
                            if !cleanup_fx.is_empty() {
                                execute_effects(
                                    cleanup_fx,
                                    &mut coordinator,
                                    &host_peers,
                                    &mut pending_server_handoff,
                                    &focus_executor,
                                    &mut power_watchdog,
                                );
                            }
                            if is_mute_owner_active(MUTE_OWNER_MEETING) {
                                let _ = release_mute(MUTE_OWNER_MEETING, false);
                            }
                        }
                        let fx = coordinator.on_peer_disconnected(now, reconnecting);
                        execute_effects(
                            fx,
                            &mut coordinator,
                            &host_peers,
                            &mut pending_server_handoff,
                            &focus_executor,
                            &mut power_watchdog,
                        );
                    } else {
                        publish_snapshot(&mut coordinator);
                    }
                }
                RuntimeMsg::HostConnected {
                    conn_id,
                    sender,
                    peer_name,
                } => {
                    host_peers.insert(conn_id, (sender.clone(), peer_name.clone()));
                    HOST_PEER_COUNT.store(host_peers.len(), Ordering::Release);
                    if coordinator.config().wol_enabled {
                        coordinator
                            .set_local_wol_mac_silent(wol::discover_local_wired_ethernet_mac());
                    }
                    let fx = coordinator.on_peer_connected(String::new(), peer_name, now);
                    execute_effects(
                        fx,
                        &mut coordinator,
                        &host_peers,
                        &mut pending_server_handoff,
                        &focus_executor,
                        &mut power_watchdog,
                    );
                }
                RuntimeMsg::HostDisconnected { conn_id } => {
                    host_peers.remove(&conn_id);
                    HOST_PEER_COUNT.store(host_peers.len(), Ordering::Release);
                    if host_peers.is_empty() && !CONTROLLER_CONNECTED.load(Ordering::Acquire) {
                        let fx = coordinator.on_peer_disconnected(now, false);
                        execute_effects(
                            fx,
                            &mut coordinator,
                            &host_peers,
                            &mut pending_server_handoff,
                            &focus_executor,
                            &mut power_watchdog,
                        );
                    } else {
                        publish_snapshot(&mut coordinator);
                    }
                }
                RuntimeMsg::SetHostPeerName { conn_id, peer_name } => {
                    if let Some((_, existing_name)) = host_peers.get_mut(&conn_id) {
                        *existing_name = peer_name.clone();
                    }
                    if coordinator.set_peer_name(peer_name) {
                        publish_snapshot(&mut coordinator);
                    }
                }
                RuntimeMsg::RemotePayload {
                    payload,
                    reply_conn_id,
                    reply_sender,
                    peer_name_hint,
                } => {
                    if let (Some(conn_id), Some(sender)) = (reply_conn_id, reply_sender) {
                        let name = peer_name_hint.clone().unwrap_or_default();
                        host_peers.entry(conn_id).or_insert((sender, name));
                        HOST_PEER_COUNT.store(host_peers.len(), Ordering::Release);
                    }
                    if let Some(name) = peer_name_hint {
                        let _ = coordinator.set_peer_name(name);
                    }
                    let fx = coordinator.handle_remote_payload(payload, reply_conn_id, now);
                    execute_effects(
                        fx,
                        &mut coordinator,
                        &host_peers,
                        &mut pending_server_handoff,
                        &focus_executor,
                        &mut power_watchdog,
                    );
                }
                RuntimeMsg::OsEvent(ev) => {
                    let allow_outbound = current_ownership_context().should_send_on_os_event();
                    let lock_ctx = if ev == DeskSyncOsEvent::ScreenLocked {
                        let ctx = ScreenLockContext {
                            hid_idle_secs: native::hid_idle_seconds(),
                            display_asleep: native::is_main_display_asleep(),
                            kvm_remote_focus_active: crate::vibe_kvm::host::has_active_remote_focus(
                            ),
                        };
                        if ctx.is_likely_idle_auto_lock() {
                            log::info!(
                                "Desk Sync suppressed outbound lock sync for passive/idle lock (idle_secs={:?}, display_asleep={}, kvm_remote_focus={})",
                                ctx.hid_idle_secs,
                                ctx.display_asleep,
                                ctx.kvm_remote_focus_active,
                            );
                        }
                        ctx
                    } else {
                        ScreenLockContext::default()
                    };
                    let fx = coordinator.handle_os_event_with_lock_context(
                        ev,
                        now,
                        allow_outbound,
                        lock_ctx,
                    );
                    execute_effects(
                        fx,
                        &mut coordinator,
                        &host_peers,
                        &mut pending_server_handoff,
                        &focus_executor,
                        &mut power_watchdog,
                    );
                }
                RuntimeMsg::Trigger(req) => {
                    let fx = coordinator.trigger_local(req, now);
                    execute_effects(
                        fx,
                        &mut coordinator,
                        &host_peers,
                        &mut pending_server_handoff,
                        &focus_executor,
                        &mut power_watchdog,
                    );
                }
                RuntimeMsg::UpdateConfig { config, persist } => {
                    let clean = config.sanitized();
                    if persist {
                        clean.save_to_local_config();
                    }
                    apply_hotkeys_to_kvm_tap(&clean);
                    if !clean.wol_enabled {
                        wol::WolCache::clear_local_config();
                        coordinator.set_local_wol_mac_silent(None);
                    } else {
                        coordinator
                            .set_local_wol_mac_silent(wol::discover_local_wired_ethernet_mac());
                    }
                    let fx = coordinator.update_config(clean);
                    execute_effects(
                        fx,
                        &mut coordinator,
                        &host_peers,
                        &mut pending_server_handoff,
                        &focus_executor,
                        &mut power_watchdog,
                    );
                }
                RuntimeMsg::CheckShortcuts => {
                    if CUSTOM_FOCUS_HOOK_INSTALLED.load(Ordering::Acquire) {
                        let (on_r, off_r) = current_focus_hook().check_shortcuts_ready();
                        let fx = coordinator.set_local_shortcuts_ready(on_r, off_r);
                        execute_effects(
                            fx,
                            &mut coordinator,
                            &host_peers,
                            &mut pending_server_handoff,
                            &focus_executor,
                            &mut power_watchdog,
                        );
                    } else {
                        focus_executor.request_check_shortcuts();
                    }
                }
                RuntimeMsg::InstallShortcut(which) => {
                    if let Some(kind) = FocusShortcutKind::parse(&which) {
                        if let Err(code) = focus::open_bundled_shortcut(kind) {
                            log::warn!(
                                "Desk Sync failed to open bundled shortcut '{}': {code}",
                                kind.file_name()
                            );
                        }
                    }
                    publish_snapshot(&mut coordinator);
                }
                RuntimeMsg::FocusExecutor(ev) => match ev {
                    FocusExecutorEvent::ShortcutsReady {
                        on_ready,
                        off_ready,
                    } => {
                        let fx = coordinator.set_local_shortcuts_ready(on_ready, off_ready);
                        execute_effects(
                            fx,
                            &mut coordinator,
                            &host_peers,
                            &mut pending_server_handoff,
                            &focus_executor,
                            &mut power_watchdog,
                        );
                    }
                    FocusExecutorEvent::DndCompleted {
                        enabled,
                        result_code,
                        generation,
                        ack_target,
                        executed_shortcut,
                        refreshed_ready,
                    } => {
                        if let Some((on_r, off_r)) = refreshed_ready {
                            let fx = coordinator.set_local_shortcuts_ready(on_r, off_r);
                            execute_effects(
                                fx,
                                &mut coordinator,
                                &host_peers,
                                &mut pending_server_handoff,
                                &focus_executor,
                                &mut power_watchdog,
                            );
                        }
                        coordinator.on_focus_completed(
                            generation,
                            enabled,
                            result_code,
                            executed_shortcut,
                            now,
                        );
                        if let Some((ack_event_id, reply_conn_id)) = ack_target {
                            send_ack_to_origin(
                                &coordinator,
                                ack_event_id,
                                result_code,
                                reply_conn_id,
                                &host_peers,
                            );
                        }
                        publish_snapshot(&mut coordinator);
                    }
                },
                RuntimeMsg::ReleaseIdleMeeting => {
                    if host_peers.is_empty() {
                        let _ = coordinator.clear_local_meeting_for_handoff();
                        if is_mute_owner_active(MUTE_OWNER_MEETING) {
                            let _ = release_mute(MUTE_OWNER_MEETING, false);
                        }
                        publish_snapshot(&mut coordinator);
                    }
                }
                RuntimeMsg::RefreshFromServerMirror => {
                    if pending_server_handoff.is_some() {
                        let server_released = !SERVER_IPC_CONNECTED.load(Ordering::Acquire)
                            || SERVER_MIRROR_STATE
                                .read()
                                .unwrap_or_else(|e| e.into_inner())
                                .as_ref()
                                .map_or(true, |m| {
                                    !m.snapshot.meeting_active
                                        && (m.snapshot.audio_muted_owners & MUTE_OWNER_MEETING)
                                            == 0
                                });
                        if server_released {
                            if let Some(handoff) = pending_server_handoff.take() {
                                if handoff.adopt_meeting
                                    && CONTROLLER_CONNECTED.load(Ordering::Acquire)
                                {
                                    if coordinator.snapshot().meeting_active {
                                        let _ = acquire_mute(MUTE_OWNER_MEETING);
                                        publish_snapshot(&mut coordinator);
                                    } else {
                                        let fx = coordinator
                                            .adopt_handed_off_meeting(handoff.remaining_secs, now);
                                        execute_effects(
                                            fx,
                                            &mut coordinator,
                                            &host_peers,
                                            &mut pending_server_handoff,
                                            &focus_executor,
                                            &mut power_watchdog,
                                        );
                                    }
                                    continue;
                                }
                            }
                        }
                    }
                    publish_snapshot(&mut coordinator);
                }
                RuntimeMsg::ReapplyKvmTapHotkeys => {
                    apply_hotkeys_to_kvm_tap(coordinator.config());
                }
            }
        }

        let now_tick = Instant::now();
        if pending_server_handoff
            .as_ref()
            .is_some_and(|h| now_tick >= h.deadline)
        {
            pending_server_handoff = None;
            log::warn!(
                "Desk Sync timed out waiting for standalone --server to release idle meeting mute"
            );
            publish_snapshot(&mut coordinator);
        }

        let power_outcome = power_watchdog.on_tick(now_tick);
        let power_snap_changed = coordinator.set_keep_awake_status(
            power_outcome.keep_awake_active,
            power_outcome.keep_awake_remaining_secs,
        );
        let tick_fx = coordinator.on_tick(now_tick);
        if !tick_fx.is_empty() {
            execute_effects(
                tick_fx,
                &mut coordinator,
                &host_peers,
                &mut pending_server_handoff,
                &focus_executor,
                &mut power_watchdog,
            );
        } else if power_outcome.status_changed || power_snap_changed {
            publish_snapshot(&mut coordinator);
        }
    }
}

// --- Controller-side hooks (`src/vibe_kvm/session.rs`) ---

pub fn on_controller_peer_connected(peer_id: String, peer_name: String) {
    ensure_started();
    let _ = ensure_worker().send(RuntimeMsg::ControllerConnected { peer_id, peer_name });
}

pub fn on_controller_peer_disconnected(reconnecting: bool) {
    if let Some(tx) = WORKER_TX.get() {
        let _ = tx.send(RuntimeMsg::ControllerDisconnected { reconnecting });
    } else {
        CONTROLLER_CONNECTED.store(false, Ordering::Release);
        CONTROLLER_RECONNECTING.store(reconnecting, Ordering::Release);
    }
}

pub fn on_controller_desk_sync_payload(payload: DeskSyncPayload) {
    ensure_started();
    let _ = ensure_worker().send(RuntimeMsg::RemotePayload {
        payload,
        reply_conn_id: None,
        reply_sender: None,
        peer_name_hint: None,
    });
}

pub fn on_kvm_desk_sync_hotkey(slot: u32) {
    if HOTKEY_RECORDING_SUSPENDED.load(Ordering::Acquire) {
        return;
    }
    let action = match slot {
        crate::platform::macos::MAC_KVM_DESK_SYNC_SLOT_LOCK => DeskSyncTriggerAction::LockDesk,
        crate::platform::macos::MAC_KVM_DESK_SYNC_SLOT_MEETING => {
            DeskSyncTriggerAction::MeetingToggle
        }
        _ => return,
    };
    dispatch_user_trigger(DeskSyncTriggerRequest {
        action,
        auto_end_secs: 0,
        auto_end_override: false,
    });
}

// --- Host-side hooks (`src/server/connection.rs`) ---

pub fn on_host_peer_connected(conn_id: i32, sender: ConnInner, peer_name: &str) {
    ensure_started();
    let _ = ensure_worker().send(RuntimeMsg::HostConnected {
        conn_id,
        sender,
        peer_name: peer_name.to_owned(),
    });
}

pub fn on_host_peer_disconnected(conn_id: i32) {
    if let Some(tx) = WORKER_TX.get() {
        let _ = tx.send(RuntimeMsg::HostDisconnected { conn_id });
    }
}

pub fn set_host_peer_name(conn_id: i32, peer_name: &str) {
    if peer_name.is_empty() {
        return;
    }
    if let Some(tx) = WORKER_TX.get() {
        let _ = tx.send(RuntimeMsg::SetHostPeerName {
            conn_id,
            peer_name: peer_name.to_owned(),
        });
    }
}

pub fn handle_host_desk_sync_payload(
    conn_id: i32,
    sender: ConnInner,
    peer_name: &str,
    payload: DeskSyncPayload,
) {
    ensure_started();
    let _ = ensure_worker().send(RuntimeMsg::RemotePayload {
        payload,
        reply_conn_id: Some(conn_id),
        reply_sender: Some(sender),
        peer_name_hint: (!peer_name.is_empty()).then(|| peer_name.to_owned()),
    });
}

// --- Dual-process IPC hooks (`src/ipc.rs` & `src/ui_interface.rs`) ---

/// Builds the initial `Subscribe` IPC payload sent by the GUI's persistent main-IPC client.
pub fn build_gui_ipc_subscribe_payload() -> Option<String> {
    DeskSyncIpcEnvelope::Subscribe.to_json()
}

/// Handles an incoming `ipc::Data::DeskSync(raw)` on the `--server` side (`postfix == ""`).
/// Returns `(optional_new_broadcast_rx, optional_immediate_reply_payload)`.
pub fn handle_ipc_message_on_server(
    raw: &str,
    already_subscribed: bool,
) -> (Option<broadcast::Receiver<String>>, Option<String>) {
    ensure_started();
    let Some(env) = DeskSyncIpcEnvelope::from_json(raw) else {
        return (None, None);
    };
    match env {
        DeskSyncIpcEnvelope::Subscribe => {
            // Subscribe BEFORE reading cached snapshot so no concurrent update can slip between.
            let rx = (!already_subscribed).then(subscribe_server_ipc_updates);
            (rx, Some(current_server_ipc_state_json()))
        }
        DeskSyncIpcEnvelope::QueryState => (None, Some(current_server_ipc_state_json())),
        DeskSyncIpcEnvelope::Trigger(req) => {
            let _ = ensure_worker().send(RuntimeMsg::Trigger(req));
            (None, None)
        }
        DeskSyncIpcEnvelope::UpdateConfig(cfg) => {
            let _ = ensure_worker().send(RuntimeMsg::UpdateConfig {
                config: cfg,
                persist: false,
            });
            (None, None)
        }
        DeskSyncIpcEnvelope::CheckShortcuts => {
            let _ = ensure_worker().send(RuntimeMsg::CheckShortcuts);
            (None, None)
        }
        DeskSyncIpcEnvelope::ReleaseIdleMeeting => {
            let _ = ensure_worker().send(RuntimeMsg::ReleaseIdleMeeting);
            (None, None)
        }
        DeskSyncIpcEnvelope::ServerState(_) => (None, None),
    }
}

fn current_server_ipc_state_json() -> String {
    let cached = LATEST_SERVER_STATE_JSON
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone();
    if !cached.is_empty() {
        return cached;
    }
    let fallback_snap = DeskSyncCoordinator::new(
        DeskSyncConfig::load_from_local_config(),
        Config::get_id(),
        native::is_screen_locked(),
    )
    .snapshot();
    DeskSyncIpcEnvelope::ServerState(DeskSyncServerIpcState {
        has_host_peer: HOST_PEER_COUNT.load(Ordering::Acquire) > 0,
        snapshot: fallback_snap,
    })
    .to_json()
    .unwrap_or_default()
}

fn build_unstarted_local_state_json() -> String {
    let mut coordinator = DeskSyncCoordinator::new(
        DeskSyncConfig::load_from_local_config(),
        Config::get_id(),
        native::is_screen_locked(),
    );
    coordinator.set_audio_muted_owners(active_mute_owners());
    coordinator.snapshot().to_json_string()
}

/// Handles an incoming `ipc::Data::DeskSync(raw)` on the GUI side from standalone `--server`.
pub fn handle_ipc_message_on_gui(raw: &str) {
    if crate::common::is_server_running() {
        return;
    }
    let Some(DeskSyncIpcEnvelope::ServerState(state)) = DeskSyncIpcEnvelope::from_json(raw) else {
        return;
    };
    SERVER_IPC_CONNECTED.store(true, Ordering::Release);
    SERVER_HAS_HOST_PEER.store(state.has_host_peer, Ordering::Release);
    *SERVER_MIRROR_STATE
        .write()
        .unwrap_or_else(|e| e.into_inner()) = Some(state);
    if let Some(tx) = WORKER_TX.get() {
        let _ = tx.send(RuntimeMsg::RefreshFromServerMirror);
    } else if !CONTROLLER_CONNECTED.load(Ordering::Acquire) {
        if let Some(mirror) = SERVER_MIRROR_STATE
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
        {
            let json = mirror.snapshot.to_json_string();
            *LATEST_STATE_JSON
                .write()
                .unwrap_or_else(|e| e.into_inner()) = json.clone();
            push_state_to_flutter(json);
        }
    }
}

/// Called when GUI's persistent IPC connection to standalone `--server` drops so GUI does not
/// keep routing triggers to a dead server or display stale mirrored state.
pub fn on_gui_server_ipc_disconnected() {
    if crate::common::is_server_running() {
        return;
    }
    SERVER_IPC_CONNECTED.store(false, Ordering::Release);
    SERVER_HAS_HOST_PEER.store(false, Ordering::Release);
    *SERVER_MIRROR_STATE
        .write()
        .unwrap_or_else(|e| e.into_inner()) = None;
    if let Some(tx) = WORKER_TX.get() {
        let _ = tx.send(RuntimeMsg::RefreshFromServerMirror);
    } else if !CONTROLLER_CONNECTED.load(Ordering::Acquire) {
        let json = build_unstarted_local_state_json();
        *LATEST_STATE_JSON
            .write()
            .unwrap_or_else(|e| e.into_inner()) = json.clone();
        push_state_to_flutter(json);
    }
}

// --- Flutter FFI thin hooks (`main_get_common` / `main_set_common`, zero new FRB) ---

pub fn get_state_json() -> String {
    ensure_started();
    LATEST_STATE_JSON
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone()
}

pub fn cmd_update_config(raw: &str) {
    ensure_started();
    let Ok(cfg) = serde_json::from_str::<DeskSyncConfig>(raw) else {
        log::warn!("Desk Sync ignored invalid config JSON update");
        return;
    };
    let clean = cfg.sanitized();
    let _ = ensure_worker().send(RuntimeMsg::UpdateConfig {
        config: clean.clone(),
        persist: true,
    });
    if !crate::common::is_server_running() {
        send_ipc_envelope_to_server(&DeskSyncIpcEnvelope::UpdateConfig(clean));
    }
}

fn dispatch_user_trigger(req: DeskSyncTriggerRequest) {
    ensure_started();
    match current_ownership_context().route_user_trigger() {
        LocalActionRoute::ForwardToSeparateServer => {
            send_ipc_envelope_to_server(&DeskSyncIpcEnvelope::Trigger(req));
        }
        LocalActionRoute::ExecuteInProcess => {
            let _ = ensure_worker().send(RuntimeMsg::Trigger(req));
        }
    }
}

pub fn cmd_trigger(raw: &str) {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return;
    }
    let req = serde_json::from_str::<DeskSyncTriggerRequest>(trimmed).or_else(|_| {
        let action: DeskSyncTriggerAction = serde_json::from_str(&format!("\"{trimmed}\""))?;
        Ok::<_, serde_json::Error>(DeskSyncTriggerRequest {
            action,
            auto_end_secs: 0,
            auto_end_override: false,
        })
    });
    match req {
        Ok(r) => dispatch_user_trigger(r),
        Err(_) => log::warn!("Desk Sync ignored invalid trigger payload"),
    }
}

pub fn cmd_check_shortcuts() {
    ensure_started();
    let _ = ensure_worker().send(RuntimeMsg::CheckShortcuts);
    if !crate::common::is_server_running() {
        send_ipc_envelope_to_server(&DeskSyncIpcEnvelope::CheckShortcuts);
    }
}

pub fn cmd_install_shortcut(raw: &str) {
    ensure_started();
    let trimmed = raw.trim().to_ascii_lowercase();
    if trimmed != "on" && trimmed != "off" {
        return;
    }
    let _ = ensure_worker().send(RuntimeMsg::InstallShortcut(trimmed));
}

/// Temporarily disables or re-enables `macos_kvm.mm` HID EventTap interception of Desk Sync
/// hotkeys while the Flutter settings recorder is actively capturing a new shortcut.
pub fn cmd_set_hotkey_recording_suspended(raw: &str) {
    let suspended = parse_suspend_flag(raw);
    HOTKEY_RECORDING_SUSPENDED.store(suspended, Ordering::Release);
    if suspended {
        crate::platform::macos::kvm_tap_set_desk_sync_hotkey(
            crate::platform::macos::MAC_KVM_DESK_SYNC_SLOT_LOCK,
            false,
            0,
            0,
        );
        crate::platform::macos::kvm_tap_set_desk_sync_hotkey(
            crate::platform::macos::MAC_KVM_DESK_SYNC_SLOT_MEETING,
            false,
            0,
            0,
        );
    } else {
        apply_kvm_tap_hotkeys();
        if let Some(tx) = WORKER_TX.get() {
            let _ = tx.send(RuntimeMsg::ReapplyKvmTapHotkeys);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        privacy_mode::macos::{MacAudioMuteSnapshot, MAC_AUDIO_MODE_MUTE_MAIN},
        vibe_kvm::engine::{KvmAction, KvmStatus},
    };
    use std::{cell::RefCell, sync::Mutex};

    #[derive(Clone, Default)]
    struct TestAudioBackend {
        muted: Arc<Mutex<bool>>,
    }

    impl AudioMuteBackend for TestAudioBackend {
        fn capture_and_mute_default_output(&self) -> Option<MacAudioMuteSnapshot> {
            let mut m = self.muted.lock().unwrap();
            let was = if *m { 1 } else { 0 };
            *m = true;
            let mut snap = MacAudioMuteSnapshot {
                device_id: 1,
                valid: 1,
                was_muted: was,
                mode: MAC_AUDIO_MODE_MUTE_MAIN,
                channel_count: 1,
                ..Default::default()
            };
            snap.prev_mute[0] = was as u32;
            Some(snap)
        }

        fn restore_output_mute(&self, snapshot: &MacAudioMuteSnapshot, _silent: bool) -> bool {
            *self.muted.lock().unwrap() = snapshot.prev_mute[0] != 0;
            true
        }
    }

    #[test]
    fn active_remote_forces_active_local_before_privacy_off_and_lock() {
        use crate::vibe_kvm::{
            engine::{FocusTarget, KvmLayoutConfig, KvmStateMachine},
            geometry::DisplayRect,
        };

        let mut sm = KvmStateMachine::new(vec![DisplayRect {
            display_id: 1,
            x: 0,
            y: 0,
            width: 1920,
            height: 1080,
            is_primary: true,
        }]);
        let _ = sm.start_connecting(
            "peer-1".to_owned(),
            "Office".to_owned(),
            KvmLayoutConfig::default(),
            vec![DisplayRect {
                display_id: 1,
                x: 0,
                y: 0,
                width: 1920,
                height: 1080,
                is_primary: true,
            }],
        );
        let _ = sm.on_connected(
            "Office".to_owned(),
            vec![DisplayRect {
                display_id: 2,
                x: 0,
                y: 0,
                width: 1920,
                height: 1080,
                is_primary: true,
            }],
        );
        let _ = sm.switch_focus(FocusTarget::Remote, Instant::now());
        assert_eq!(sm.status(), KvmStatus::ActiveRemote);
        let sm = RefCell::new(sm);

        let backend = TestAudioBackend::default();
        let arbiter = AudioMuteArbiter::new(backend);
        let steps = RefCell::new(Vec::new());

        let locked = execute_local_lock_sequence(
            &arbiter,
            true,
            true,
            || {
                let mut sm = sm.borrow_mut();
                assert_eq!(sm.status(), KvmStatus::ActiveRemote);
                let actions = sm.switch_focus(FocusTarget::Local, Instant::now());
                assert!(actions
                    .iter()
                    .any(|a| matches!(a, KvmAction::SetNativeModeLocal { .. })));
                assert!(actions
                    .iter()
                    .any(|a| matches!(a, KvmAction::SendPeerMessage(_))));
                assert_eq!(sm.status(), KvmStatus::ActiveLocal);
                steps.borrow_mut().push("ensure_local_focus");
            },
            || {
                assert_eq!(sm.borrow().status(), KvmStatus::ActiveLocal);
                assert!(arbiter.is_owner_active(MUTE_OWNER_LOCK_SYNC));
                steps.borrow_mut().push("privacy_off");
                Ok(())
            },
            || {
                assert_eq!(sm.borrow().status(), KvmStatus::ActiveLocal);
                steps.borrow_mut().push("lock_screen");
                true
            },
        );

        assert!(locked);
        assert_eq!(
            *steps.borrow(),
            vec!["ensure_local_focus", "privacy_off", "lock_screen"]
        );
    }

    #[test]
    fn ipc_data_desk_sync_variant_serde_roundtrip() {
        let env = DeskSyncIpcEnvelope::Trigger(DeskSyncTriggerRequest {
            action: DeskSyncTriggerAction::MeetingToggle,
            auto_end_secs: 1800,
            auto_end_override: false,
        });
        let raw = env.to_json().unwrap();
        let data = crate::ipc::Data::DeskSync(raw.clone());
        let wire = serde_json::to_string(&data).unwrap();
        let decoded: crate::ipc::Data = serde_json::from_str(&wire).unwrap();
        match decoded {
            crate::ipc::Data::DeskSync(s) => {
                assert_eq!(s, raw);
                assert_eq!(DeskSyncIpcEnvelope::from_json(&s), Some(env));
            }
            other => panic!("unexpected ipc::Data variant: {other:?}"),
        }
    }

    #[test]
    fn gui_ipc_mirror_updates_latest_state_without_worker_and_clears_on_disconnect() {
        assert!(!crate::common::is_server_running());
        assert!(WORKER_TX.get().is_none());
        CONTROLLER_CONNECTED.store(false, Ordering::Release);

        // 1) ServerState with has_host_peer = true & meeting_active = true.
        let mut server_coord =
            DeskSyncCoordinator::new(DeskSyncConfig::default(), "server-id".to_owned(), false);
        let _ = server_coord.on_peer_connected(
            "peer-studio".to_owned(),
            "Mac Studio".to_owned(),
            Instant::now(),
        );
        let _ = server_coord.trigger_local(
            DeskSyncTriggerRequest {
                action: DeskSyncTriggerAction::MeetingOn,
                auto_end_secs: 900,
                auto_end_override: false,
            },
            Instant::now(),
        );
        let env_connected = DeskSyncIpcEnvelope::ServerState(DeskSyncServerIpcState {
            has_host_peer: true,
            snapshot: server_coord.snapshot(),
        });
        handle_ipc_message_on_gui(&env_connected.to_json().unwrap());

        assert!(SERVER_IPC_CONNECTED.load(Ordering::Acquire));
        let ctx = current_ownership_context();
        assert_eq!(ctx.route_user_trigger(), LocalActionRoute::ForwardToSeparateServer);
        assert!(ctx.should_mirror_separate_server());
        let snap1: DeskSyncStateSnapshot = serde_json::from_str(
            &LATEST_STATE_JSON
                .read()
                .unwrap_or_else(|e| e.into_inner()),
        )
        .unwrap();
        assert!(snap1.peer_connected);
        assert!(snap1.meeting_active);

        // 2) Host peer disconnects on --server while meeting remains active (has_host_peer = false).
        // Routing MUST stay pinned to --server, and LATEST_STATE_JSON MUST drop stale peer_connected.
        let _ = server_coord.on_peer_disconnected(Instant::now(), false);
        let env_idle_meeting = DeskSyncIpcEnvelope::ServerState(DeskSyncServerIpcState {
            has_host_peer: false,
            snapshot: server_coord.snapshot(),
        });
        handle_ipc_message_on_gui(&env_idle_meeting.to_json().unwrap());

        assert!(SERVER_IPC_CONNECTED.load(Ordering::Acquire));
        let ctx2 = current_ownership_context();
        assert_eq!(ctx2.route_user_trigger(), LocalActionRoute::ForwardToSeparateServer);
        assert!(ctx2.should_mirror_separate_server());
        let snap2: DeskSyncStateSnapshot = serde_json::from_str(
            &LATEST_STATE_JSON
                .read()
                .unwrap_or_else(|e| e.into_inner()),
        )
        .unwrap();
        assert!(!snap2.peer_connected);
        assert!(snap2.meeting_active);

        // 3) IPC disconnects -> falls back to ExecuteInProcess and clears mirrored state immediately.
        on_gui_server_ipc_disconnected();
        assert!(!SERVER_IPC_CONNECTED.load(Ordering::Acquire));
        let ctx3 = current_ownership_context();
        assert_eq!(ctx3.route_user_trigger(), LocalActionRoute::ExecuteInProcess);
        assert!(!ctx3.should_mirror_separate_server());
        let snap3: DeskSyncStateSnapshot = serde_json::from_str(
            &LATEST_STATE_JSON
                .read()
                .unwrap_or_else(|e| e.into_inner()),
        )
        .unwrap();
        assert!(!snap3.peer_connected);
        assert!(!snap3.meeting_active);
    }

    #[test]
    fn hotkey_recording_suspend_flag_gates_kvm_tap_hotkeys() {
        assert!(parse_suspend_flag("1"));
        assert!(parse_suspend_flag("true"));
        assert!(parse_suspend_flag("YES"));
        assert!(!parse_suspend_flag("0"));
        assert!(!parse_suspend_flag("false"));
        assert!(!parse_suspend_flag(""));

        assert!(should_enable_kvm_tap_hotkeys(true, false));
        assert!(!should_enable_kvm_tap_hotkeys(true, true));
        assert!(!should_enable_kvm_tap_hotkeys(false, false));
        assert!(!should_enable_kvm_tap_hotkeys(false, true));

        cmd_set_hotkey_recording_suspended("1");
        assert!(HOTKEY_RECORDING_SUSPENDED.load(Ordering::Acquire));
        cmd_set_hotkey_recording_suspended("0");
        assert!(!HOTKEY_RECORDING_SUSPENDED.load(Ordering::Acquire));
    }
}

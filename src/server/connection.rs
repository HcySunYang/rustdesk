#[cfg(target_os = "windows")]
use super::login_failure_check::try_acquire_os_credential_login_gate;
use super::login_failure_check::{
    evaluate_os_credential_policy, record_os_credential_failure, FailureScope,
};
use super::{input_service::*, *};
#[cfg(feature = "unix-file-copy-paste")]
use crate::clipboard::try_empty_clipboard_files;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
use crate::clipboard::{update_clipboard, ClipboardSide};
#[cfg(any(target_os = "windows", target_os = "linux", target_os = "macos"))]
use crate::clipboard_file::*;
#[cfg(target_os = "android")]
use crate::keyboard::client::map_key_to_control_key;
#[cfg(any(target_os = "windows", target_os = "linux"))]
use crate::platform::WallPaperRemover;
#[cfg(windows)]
use crate::portable_service::client as portable_client;
use crate::{
    client::{
        new_voice_call_request, new_voice_call_response, start_audio_thread, MediaData, MediaSender,
    },
    display_service, ipc, privacy_mode, video_service, VERSION,
};
#[cfg(any(target_os = "android", target_os = "ios"))]
use crate::{common::DEVICE_NAME, flutter::connection_manager::start_channel};
use cidr_utils::cidr::IpCidr;
#[cfg(target_os = "android")]
use hbb_common::protobuf::EnumOrUnknown;
use hbb_common::{
    config::{
        self, decode_permanent_password_h1_from_storage, decode_preset_password_h1_from_storage,
        local_permanent_password_storage_is_usable_for_auth,
        preset_permanent_password_storage_is_usable_for_auth, Config,
    },
    futures::{future::poll_fn, Future, Sink, SinkExt, Stream as FuturesStream, StreamExt},
    get_time, get_version_number,
    password_security::{self as password, ApproveMode},
    sha2::{Digest, Sha256},
    sleep, timeout,
    tokio::{
        net::TcpStream,
        sync::mpsc,
        time::{self, Duration, Instant},
    },
    tokio_util::codec::{BytesCodec, Framed},
};
use base::{
    config::keys,
    fs::{self, can_enable_overwrite_detection, JobType},
    message_proto::{option_message::BoolOption, permission_info::Permission},
};
#[cfg(any(target_os = "android", target_os = "ios"))]
use scrap::android::{call_main_service_key_event, call_main_service_pointer_input};
use scrap::camera;
use serde_derive::Serialize;
use serde_json::{json, value::Value};
use std::{
    collections::{HashSet, VecDeque},
    net::{IpAddr, Ipv6Addr},
    num::NonZeroI64,
    path::PathBuf,
    pin::Pin,
    str::FromStr,
    sync::{
        atomic::{AtomicBool, AtomicI64, Ordering},
        mpsc as std_mpsc,
    },
    task::Poll,
};
#[cfg(not(any(target_os = "android", target_os = "ios")))]
use system_shutdown;
#[cfg(target_os = "windows")]
use windows::Win32::Foundation::{CloseHandle, HANDLE};

#[cfg(any(windows, target_os = "macos"))]
use crate::virtual_display_manager;
pub type Sender = mpsc::UnboundedSender<(Instant, Arc<Message>)>;

mod trusted_devices;

const FAILURE_IDX_ID_WHITELIST: usize = 2;
// How long a rejection counts, so also how long a blocked address stays blocked. Longer
// throttles enumeration harder; shorter limits collateral on whitelisted neighbours.
const ID_WHITELIST_FAILURE_DECAY_MINUTES: i32 = 10;

/// A connection not authorized within this long of starting is closed, however alive it
/// keeps itself: a wrong password, a pending 2FA, an accept prompt or an admin-terminal
/// credential prompt still unanswered. The controller reconnects on its own and the prompt
/// comes back. A connection that says nothing at all goes at the 30 s idle timeout already.
const LOGIN_GRACE: Duration = Duration::from_secs(180);
/// Connections between accept and authorization, across every transport: the resource bound.
/// At this many a further arrival is refused and the oldest is told to go, one at a time.
const MAX_UNAUTHORIZED_CONNS: usize = 64;
/// Of those, how many one address may hold at once: a quarter of the room. A fairness cap
/// against the cheapest flood, one host with one address, not a security boundary: any pool
/// of addresses passes it, and the bound above is what holds. Meaningful only while the
/// address is the controller's own, which punch and relay messages carry today.
const MAX_UNAUTHORIZED_CONNS_PER_ADDR: usize = 16;
/// The largest message a connection may send before it authorizes. Until then a peer sends only
/// a public key, a login request, a test delay and a close reason, none of which carries an
/// unbounded field - a server hands the login request's avatar out as a URL, and only a custom
/// client that inlines an image into the avatar option instead reaches this. Sized to the read
/// buffer tungstenite allocates per WebSocket connection regardless, so there the cap costs
/// nothing beyond a floor already paid; with MAX_UNAUTHORIZED_CONNS it holds them to 8 MiB in
/// all, against the 1 GiB a single one could make us hold before.
pub const MAX_UNAUTHORIZED_MESSAGE: usize = 128 * 1024;

/// A place among the unauthorized connections, taken before the identity handshake and given
/// back on drop: at authorization, or when the connection ends first. The count of live
/// guards is the bound; an evicted one is told to go and keeps its place until it has.
pub struct UnauthorizedID {
    id: i32,
    shared: Arc<UnauthorizedShared>,
}

struct UnauthorizedShared {
    evicted: AtomicBool,
    notify: hbb_common::tokio::sync::Notify,
}

/// Admit a connection from `ip` among the unauthorized ones. `None` when that address already
/// holds its share, or when the global limit is reached: then the oldest connection is told to
/// go, unless one is on its way out already, and this one is refused rather than let in on a
/// place that is still occupied. At most one connection is ever on its way out, so a burst of
/// refused arrivals clears no more room than a single one. The controller retries on its own.
pub fn admit_unauthorized(id: i32, ip: IpAddr) -> Option<UnauthorizedID> {
    let mut conns = UNAUTHORIZED_CONNS.lock().unwrap();
    if conns.iter().filter(|(_, held, _)| *held == ip).count() >= MAX_UNAUTHORIZED_CONNS_PER_ADDR {
        return None;
    }
    if conns.len() >= MAX_UNAUTHORIZED_CONNS {
        if let Some((_, _, oldest)) = conns.first() {
            if !oldest.evicted.swap(true, Ordering::AcqRel) {
                oldest.notify.notify_one();
            }
        }
        return None;
    }
    let shared = Arc::new(UnauthorizedShared {
        evicted: AtomicBool::new(false),
        notify: hbb_common::tokio::sync::Notify::new(),
    });
    conns.push((id, ip, shared.clone()));
    Some(UnauthorizedID { id, shared })
}

impl UnauthorizedID {
    /// Whether this connection was told to go to make room for a newer one.
    pub fn is_evicted(&self) -> bool {
        self.shared.evicted.load(Ordering::Acquire)
    }

    /// Resolves once this connection is told to go; at once if it already was.
    pub async fn evicted(&self) {
        if self.is_evicted() {
            return;
        }
        self.shared.notify.notified().await;
    }
}

impl Drop for UnauthorizedID {
    fn drop(&mut self) {
        UNAUTHORIZED_CONNS
            .lock()
            .unwrap()
            .retain(|(id, _, _)| *id != self.id);
    }
}

/// Resolves when the connection holding `unauthorized` is evicted; never once it has
/// authorized and given its place back.
async fn unauthorized_evicted(unauthorized: &Option<UnauthorizedID>) {
    match unauthorized {
        Some(u) => u.evicted().await,
        None => std::future::pending().await,
    }
}

/// Resolves at the login deadline of a connection started at `started`; never once it has
/// authorized.
async fn login_deadline(authorized: bool, started: Instant) {
    if authorized {
        return std::future::pending().await;
    }
    time::sleep_until(started + LOGIN_GRACE).await
}

lazy_static::lazy_static! {
    // Connections between accept and authorization, oldest first; see admit_unauthorized.
    static ref UNAUTHORIZED_CONNS: Mutex<Vec<(i32, IpAddr, Arc<UnauthorizedShared>)>> = Default::default();
    // [0] password, [1] 2FA, [2] ID whitelist.
    // Bucket 2 is separate so its rejections do not touch the password / 2FA budgets. It is
    // decayed in `check_id_whitelist` and cleared on auth, never on a bare id match.
    static ref LOGIN_FAILURES: [Arc::<Mutex<HashMap<String, (i32, i32, i32)>>>; 3] = Default::default();
    static ref SESSIONS: Arc::<Mutex<HashMap<SessionKey, Session>>> = Default::default();
    static ref ALIVE_CONNS: Arc::<Mutex<Vec<i32>>> = Default::default();
    pub static ref AUTHED_CONNS: Arc::<Mutex<Vec<AuthedConn>>> = Default::default();
    pub static ref CONTROL_PERMISSIONS_ARRAY: Arc::<Mutex<Vec<(i32, ControlPermissions)>>> = Default::default();
    static ref WAKELOCK_SENDER: Arc::<Mutex<std::sync::mpsc::Sender<(usize, usize)>>> = Arc::new(Mutex::new(start_wakelock_thread()));
    static ref WAKELOCK_POLICY_CACHE: Arc::<Mutex<Option<WakeLockPolicy>>> = Default::default();
}

static WAKELOCK_THREAD_STARTED: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct WakeLockPolicy {
    keep_awake_incoming: bool,
    keep_awake_when_idle: bool,
    service_stopped: bool,
}

impl WakeLockPolicy {
    fn current() -> Self {
        let stop_service = config::Config::get_option("stop-service");
        Self {
            keep_awake_incoming: config::Config::get_bool_option(
                keys::OPTION_KEEP_AWAKE_DURING_INCOMING_SESSIONS,
            ),
            keep_awake_when_idle: cfg!(target_os = "macos")
                && config::Config::get_bool_option(keys::OPTION_ALLOW_KEEP_AWAKE_WHEN_IDLE),
            service_stopped: config::option2bool("stop-service", &stop_service),
        }
    }
}

#[cfg(target_os = "macos")]
fn wake_macos_display_for_video_session() {
    use std::process::Command;
    if let Ok(task) = Command::new("/usr/bin/caffeinate")
        .arg("-u")
        .arg("-t 5")
        .spawn()
    {
        super::CHILD_PROCESS.lock().unwrap().push(task);
    }
    log::info!("wake up macos");
}

fn wakelock_conn_counts(conns: &[AuthedConn]) -> (usize, usize) {
    let mut conn_count = 0usize;
    let mut remote_count = 0usize;
    for c in conns {
        // Headless KVM sessions (`disable_video = true`) stay connected persistently in the
        // background and must not hold `PreventUserIdleDisplaySleep` / `PreventUserIdleSystemSleep`
        // (which would keep the lock screen lit and bypass Desk Sync's AC/battery keep-awake policy).
        if c.conn_type == AuthConnType::Remote && c.disable_video {
            continue;
        }
        conn_count += 1;
        if c.conn_type == AuthConnType::Remote {
            remote_count += 1;
        }
    }
    (conn_count, remote_count)
}

fn compute_wakelock_state(
    conn_count: usize,
    remote_count: usize,
    keep_awake_incoming: bool,
    keep_awake_when_idle: bool,
    service_stopped: bool,
) -> Option<bool> {
    if service_stopped {
        return None;
    }
    if conn_count > 0 && keep_awake_incoming {
        let display = if cfg!(target_os = "linux") {
            true
        } else {
            remote_count > 0
        };
        return Some(display);
    }
    if keep_awake_when_idle {
        return Some(false);
    }
    None
}

#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
const SWITCH_SIDES_UUID_TTL: Duration = Duration::from_secs(10);

#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
lazy_static::lazy_static! {
    static ref SWITCH_SIDES_UUID: Arc::<Mutex<HashMap<String, (Instant, uuid::Uuid)>>> = Default::default();
    static ref PENDING_SWITCH_SIDES_UUID: Arc::<Mutex<HashMap<String, (Instant, uuid::Uuid, bool)>>> = Default::default();
}

#[cfg(target_os = "windows")]
const TERMINAL_OS_LOGIN_FAILED_MSG: &str = "Incorrect username or password.";

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    // Avoid data-dependent early exits.
    let mut x: u8 = 0;
    for i in 0..a.len() {
        x |= a[i] ^ b[i];
    }
    x == 0
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn should_use_terminal_os_login_scope(is_terminal: bool, os_login_username: &str) -> bool {
    cfg!(target_os = "windows") && is_terminal && !os_login_username.trim().is_empty()
}

#[cfg(any(target_os = "windows", target_os = "linux"))]
lazy_static::lazy_static! {
    static ref WALLPAPER_REMOVER: Arc<Mutex<Option<WallPaperRemover>>> = Default::default();
}
pub static CLICK_TIME: AtomicI64 = AtomicI64::new(0);
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub static MOUSE_MOVE_TIME: AtomicI64 = AtomicI64::new(0);

#[derive(Clone, Default)]
pub struct ConnInner {
    id: i32,
    tx: Option<Sender>,
    tx_video: Option<Sender>,
}

struct InputMouse {
    msg: MouseEvent,
    conn_id: i32,
    username: String,
    argb: u32,
    simulate: bool,
    show_cursor: bool,
}

enum MessageInput {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    Mouse(InputMouse),
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    Key((KeyEvent, bool)),
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    Pointer((PointerDeviceEvent, i32)),
    BlockOn,
    BlockOff,
}

#[derive(Clone, Debug, Hash, Eq, PartialEq)]
pub struct SessionKey {
    peer_id: String,
    name: String,
    session_id: u64,
}

impl SessionKey {
    #[cfg(test)]
    pub(crate) fn new_for_test(peer_id: &str, name: &str, session_id: u64) -> Self {
        Self {
            peer_id: peer_id.to_owned(),
            name: name.to_owned(),
            session_id,
        }
    }

    #[inline]
    pub(crate) fn peer_id(&self) -> &str {
        &self.peer_id
    }

    #[inline]
    pub(crate) fn name(&self) -> &str {
        &self.name
    }
}

#[derive(Clone, Debug)]
struct Session {
    last_recv_time: Arc<Mutex<Instant>>,
    random_password: String,
    tfa: bool,
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
struct StartCmIpcPara {
    rx_to_cm: mpsc::UnboundedReceiver<ipc::Data>,
    tx_from_cm: mpsc::UnboundedSender<ipc::Data>,
}

#[derive(Debug, Copy, Clone, Eq, PartialEq)]
pub enum AuthConnType {
    Remote,
    FileTransfer,
    PortForward,
    ViewCamera,
    Terminal,
}

impl AuthConnType {
    fn as_str(self) -> &'static str {
        match self {
            AuthConnType::Remote => "remote",
            AuthConnType::FileTransfer => "file_transfer",
            AuthConnType::PortForward => "port_forward",
            AuthConnType::ViewCamera => "view_camera",
            AuthConnType::Terminal => "terminal",
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(i64)]
enum ConnAuditPrimaryAuth {
    None = 0,
    Click = 1,
    TemporaryPassword = 2,
    PermanentPassword = 3,
    SwitchSides = 4,
    SameAccountTicket = 5,
}

impl ConnAuditPrimaryAuth {
    fn as_i64(self) -> i64 {
        self as i64
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(i64)]
enum ConnAuditTwoFactor {
    None = 0,
    Totp = 1,
    TrustedDevice = 2,
}

impl ConnAuditTwoFactor {
    fn as_i64(self) -> i64 {
        self as i64
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
#[derive(Clone, Debug)]
enum TerminalUserToken {
    SelfUser,
    #[cfg(target_os = "windows")]
    CurrentLogonUser(crate::terminal_service::UserToken),
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
impl TerminalUserToken {
    fn to_terminal_service_token(&self) -> Option<crate::terminal_service::UserToken> {
        match self {
            TerminalUserToken::SelfUser => None,
            #[cfg(target_os = "windows")]
            TerminalUserToken::CurrentLogonUser(token) => Some(*token),
        }
    }
}
pub struct Connection {
    inner: ConnInner,
    display_idx: usize,
    stream: super::Stream,
    server: super::ServerPtrWeak,
    hash: Hash,
    read_jobs: Vec<fs::TransferJob>,
    timer: crate::RustDeskInterval,
    file_timer: crate::RustDeskInterval,
    file_transfer: Option<(String, bool)>,
    view_camera: bool,
    terminal: bool,
    port_forward_socket: Option<Framed<TcpStream, BytesCodec>>,
    port_forward_mux: Option<super::port_forward_mux::PortForwardMux>,
    port_forward_address: String,
    tx_to_cm: mpsc::UnboundedSender<ipc::Data>,
    authorized: bool,
    // The place among the unauthorized connections; given back at authorization.
    unauthorized_id: Option<UnauthorizedID>,
    require_2fa: Option<totp_rs::TOTP>,
    awaiting_2fa: bool,
    trusted_device: Option<crate::trusted_devices::host::Attempt>,
    keyboard: bool,
    clipboard: bool,
    audio: bool,
    file: bool,
    restart: bool,
    recording: bool,
    block_input: bool,
    privacy_mode: bool,
    // Dropping the receiver cancels the pending activation.
    #[cfg(windows)]
    privacy_preparation: Option<(
        String,
        hbb_common::tokio::sync::oneshot::Receiver<ResultType<Option<u32>>>,
    )>,
    control_permissions: Option<ControlPermissions>,
    last_test_delay: Option<Instant>,
    pending_test_delay_id: Option<i64>,
    network_delay: u32,
    lock_after_session_end: bool,
    show_remote_cursor: bool,
    // by peer
    ip: String,
    // by peer
    disable_keyboard: bool,
    // by peer
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    show_my_cursor: bool,
    // by peer
    disable_clipboard: bool,
    // by peer
    disable_audio: bool,
    // by peer
    disable_video: bool,
    // by peer
    enable_file_transfer: bool,
    // by peer
    audio_sender: Option<MediaSender>,
    // audio by the remote peer/client
    tx_input: std_mpsc::Sender<MessageInput>,
    // handle input messages
    video_ack_required: bool,
    server_audit_conn: String,
    server_audit_file: String,
    controlled_context: Option<ControlledContext>,
    lr: LoginRequest,
    // Authentication retries may update credentials, but not the requested session scope.
    // A digest, so no peer-controlled strings are retained.
    login_scope: Option<[u8; 32]>,
    peer_argb: u32,
    session_last_recv_time: Option<Arc<Mutex<Instant>>>,
    chat_unanswered: bool,
    file_transferred: bool,
    #[cfg(windows)]
    portable: PortableState,
    from_switch: bool,
    voice_call_request_timestamp: Option<NonZeroI64>,
    voice_calling: bool,
    options_in_login: Option<OptionMessage>,
    #[cfg(not(any(target_os = "ios")))]
    pressed_modifiers: HashSet<rdev::Key>,
    closed: bool,
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    start_cm_ipc_para: Option<StartCmIpcPara>,
    auto_disconnect_timer: Option<(Instant, u64)>,
    authed_conn_id: Option<self::raii::AuthedConnID>,
    file_remove_log_control: FileRemoveLogControl,
    last_supported_encoding: Option<SupportedEncoding>,
    services_subed: bool,
    delayed_read_dir: Option<(String, bool)>,
    #[cfg(target_os = "macos")]
    retina: Retina,
    follow_remote_cursor: bool,
    follow_remote_window: bool,
    multi_ui_session: bool,
    tx_from_authed: mpsc::UnboundedSender<ipc::Data>,
    printer_data: Vec<(Instant, String, Vec<u8>)>,
    // For post requests that need to be sent sequentially.
    // eg. post_conn_audit
    tx_post_seq: mpsc::UnboundedSender<(String, Value)>,
    conn_audit_primary_auth: ConnAuditPrimaryAuth,
    conn_audit_two_factor: ConnAuditTwoFactor,
    // Tracks read job IDs delegated to CM process.
    // When a read job is delegated to CM (via FS::ReadFile), the job id is added here.
    // Used to filter stale responses (FileBlockFromCM, FileReadDone, etc.) for
    // cancelled or unknown jobs.
    cm_read_job_ids: HashSet<i32>,
    terminal_service_id: String,
    terminal_persistent: bool,
    // Used to avoid too many repeated scope violation warnings.
    scope_violation_messages: HashSet<&'static str>,
    // The user token must be set when terminal is enabled.
    // 0 indicates SYSTEM user
    // other values indicate current user
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    terminal_user_token: Option<TerminalUserToken>,
    terminal_generic_service: Option<Box<GenericService>>,
    hot_swap_rx: Option<mpsc::Receiver<crate::vibe_p2p::upgrade::HotSwapInbound>>,
    hot_swap_guard: Option<crate::vibe_p2p::upgrade::HotSwapRegistrationGuard>,
    is_relay: bool,
}

impl ConnInner {
    pub fn new(id: i32, tx: Option<Sender>, tx_video: Option<Sender>) -> Self {
        Self { id, tx, tx_video }
    }

    pub fn send_msg(&self, msg: Message) -> bool {
        self.tx
            .as_ref()
            .is_some_and(|tx| tx.send((Instant::now(), Arc::new(msg))).is_ok())
    }
}

impl Subscriber for ConnInner {
    #[inline]
    fn id(&self) -> i32 {
        self.id
    }

    #[inline]
    fn send(&mut self, msg: Arc<Message>) {
        // Send SwitchDisplay on the same channel as VideoFrame to avoid send order problems.
        let tx_by_video = match &msg.union {
            Some(message::Union::VideoFrame(_)) => true,
            Some(message::Union::Misc(misc)) => match &misc.union {
                Some(misc::Union::SwitchDisplay(_)) => true,
                _ => false,
            },
            _ => false,
        };
        let tx = if tx_by_video {
            self.tx_video.as_mut()
        } else {
            self.tx.as_mut()
        };
        tx.map(|tx| {
            allow_err!(tx.send((Instant::now(), msg)));
        });
    }
}

const TEST_DELAY_TIMEOUT: Duration = Duration::from_secs(1);
const SEC30: Duration = Duration::from_secs(30);
const SERVER_KCP_PEER_SILENCE_LIMIT: Duration = Duration::from_secs(8);
const SERVER_UNANSWERED_PROBE_TIMEOUT: Duration = Duration::from_secs(12);
const PRIVACY_MODE_OCCUPIED_LOGIN_ERROR: &str = "Someone turns on privacy mode, exit";
const REMOTE_OCCUPIED_UNAUTHORIZED_LOGIN_ERROR: &str = "Another device is controlling this computer";
const TAKEOVER_CLOSE_SEND_TIMEOUT_MS: u64 = 500;
const H1: Duration = Duration::from_secs(3600);
const MILLI1: Duration = Duration::from_millis(1);
const SEND_TIMEOUT_VIDEO: u64 = 12_000;
const SEND_TIMEOUT_OTHER: u64 = SEND_TIMEOUT_VIDEO * 10;
const SESSION_TIMEOUT: Duration = Duration::from_secs(30);

#[inline]
fn server_dead_link_timeout_reason(
    kcp_peer_silent: Option<Duration>,
    last_recv_elapsed: Duration,
    pending_test_delay_elapsed: Option<Duration>,
    authorized: bool,
    is_port_forward: bool,
) -> Option<&'static str> {
    if kcp_peer_silent.is_some_and(|silent| silent >= SERVER_KCP_PEER_SILENCE_LIMIT) {
        return Some("Peer silent timeout");
    }
    if authorized
        && !is_port_forward
        && pending_test_delay_elapsed
            .is_some_and(|elapsed| elapsed >= SERVER_UNANSWERED_PROBE_TIMEOUT)
        && last_recv_elapsed >= SERVER_UNANSWERED_PROBE_TIMEOUT
    {
        return Some("TestDelay timeout");
    }
    if last_recv_elapsed >= SEC30 {
        return Some("Timeout");
    }
    None
}

#[inline]
fn should_reject_unauthed_click_approve_in_privacy_mode(
    is_remote: bool,
    privacy_mode_active: bool,
    approve_mode: ApproveMode,
    allow_logon_screen_password: bool,
    has_valid_password: bool,
) -> bool {
    if !is_remote || !privacy_mode_active {
        return false;
    }
    (approve_mode == ApproveMode::Click && !allow_logon_screen_password)
        || (approve_mode == ApproveMode::Both && !has_valid_password)
}

#[inline]
fn format_taken_over_close_reason(by_name: &str, by_platform: &str) -> String {
    #[derive(serde::Serialize)]
    struct TakenOverPayload<'a> {
        by_name: &'a str,
        by_platform: &'a str,
    }
    let payload = TakenOverPayload {
        by_name,
        by_platform,
    };
    let json = serde_json::to_string(&payload)
        .unwrap_or_else(|_| r#"{"by_name":"","by_platform":""}"#.to_owned());
    format!("{}{}", crate::client::VIBE_TAKEN_OVER_PREFIX, json)
}

#[cfg(test)]
#[inline]
fn can_enable_video_in_privacy_mode(my_conn_id: i32, privacy_owner_id: Option<i32>) -> bool {
    !matches!(
        privacy_owner_id,
        Some(owner_id)
            if owner_id != privacy_mode::INVALID_PRIVACY_MODE_CONN_ID && owner_id != my_conn_id
    )
}

/// Whether the DRM backend can serve a Wayland login screen here.
///
/// A cold cache probes off-thread; admission still requires a definitive `Available` verdict.
#[cfg(all(target_os = "linux", feature = "drm"))]
fn drm_can_serve_login_screen() -> bool {
    super::drm_capturer::availability_cached() == super::drm_capturer::Availability::Available
}

/// Without the feature nothing can capture a Wayland greeter, so the refusal stands.
#[cfg(all(target_os = "linux", not(feature = "drm")))]
fn drm_can_serve_login_screen() -> bool {
    false
}

impl Connection {
    pub async fn start(
        addr: SocketAddr,
        stream: super::Stream,
        id: i32,
        server: super::ServerPtrWeak,
        meta: super::ConnectionMeta,
        unauthorized: UnauthorizedID,
    ) {
        Self::start_with_kcp(addr, stream, None, id, server, meta, unauthorized).await;
    }

    pub async fn start_with_kcp(
        addr: SocketAddr,
        stream: super::Stream,
        initial_kcp: Option<crate::kcp_stream::KcpStream>,
        id: i32,
        server: super::ServerPtrWeak,
        meta: super::ConnectionMeta,
        unauthorized: UnauthorizedID,
    ) {
        let super::ConnectionMeta {
            control_permissions,
            controlled_context,
            is_relay: meta_is_relay,
        } = meta;
        let is_relay = meta_is_relay || matches!(stream, Stream::WebSocket(_));
        // Android is not supported yet, so we always set control_permissions to None.
        #[cfg(target_os = "android")]
        let control_permissions = None;
        let _raii_id = raii::ConnectionID::new(id);
        let _raii_control_permissions_id =
            raii::ControlPermissionsID::new(id, &control_permissions);
        let salt = Config::get_effective_permanent_password_salt();
        let hash = Hash {
            salt,
            challenge: Config::get_auto_password(6),
            ..Default::default()
        };
        let (tx_from_cm_holder, mut rx_from_cm) = mpsc::unbounded_channel::<ipc::Data>();
        // holding tx_from_cm_holder to avoid cpu burning of rx_from_cm.recv when all sender closed
        let tx_from_cm = tx_from_cm_holder.clone();
        let (tx_to_cm, rx_to_cm) = mpsc::unbounded_channel::<ipc::Data>();
        let (tx, mut rx) = mpsc::unbounded_channel::<(Instant, Arc<Message>)>();
        let (tx_video, mut rx_video) = mpsc::unbounded_channel::<(Instant, Arc<Message>)>();
        let (tx_input, _rx_input) = std_mpsc::channel();
        let (tx_from_authed, mut rx_from_authed) = mpsc::unbounded_channel::<ipc::Data>();
        let mut hbbs_rx = crate::hbbs_http::sync::signal_receiver();
        let (tx_post_seq, rx_post_seq) = mpsc::unbounded_channel();
        tokio::spawn(async move {
            Self::post_seq_loop(rx_post_seq).await;
        });

        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        let tx_cloned = tx.clone();
        let mut conn = Self {
            inner: ConnInner {
                id,
                tx: Some(tx),
                tx_video: Some(tx_video),
            },
            require_2fa: crate::auth_2fa::get_2fa(None),
            awaiting_2fa: false,
            trusted_device: None,
            // Defer display enumeration until login succeeds. Monitor login replaces this
            // with the primary index returned with the refreshed display snapshot.
            display_idx: 0,
            stream,
            server,
            hash,
            read_jobs: Vec::new(),
            timer: crate::rustdesk_interval(time::interval(SEC30)),
            file_timer: crate::rustdesk_interval(time::interval(SEC30)),
            file_transfer: None,
            view_camera: false,
            terminal: false,
            port_forward_socket: None,
            port_forward_mux: None,
            port_forward_address: "".to_owned(),
            tx_to_cm,
            authorized: false,
            unauthorized_id: Some(unauthorized),
            keyboard: Self::permission(keys::OPTION_ENABLE_KEYBOARD, &control_permissions),
            clipboard: Self::permission(keys::OPTION_ENABLE_CLIPBOARD, &control_permissions),
            audio: Self::permission(keys::OPTION_ENABLE_AUDIO, &control_permissions),
            // to-do: make sure is the option correct here
            file: Self::permission(keys::OPTION_ENABLE_FILE_TRANSFER, &control_permissions),
            restart: Self::permission(keys::OPTION_ENABLE_REMOTE_RESTART, &control_permissions),
            recording: Self::permission(keys::OPTION_ENABLE_RECORD_SESSION, &control_permissions),
            block_input: Self::permission(keys::OPTION_ENABLE_BLOCK_INPUT, &control_permissions),
            privacy_mode: privacy_mode::is_privacy_mode_supported()
                && Self::permission(keys::OPTION_ENABLE_PRIVACY_MODE, &control_permissions),
            #[cfg(windows)]
            privacy_preparation: None,
            control_permissions,
            last_test_delay: None,
            pending_test_delay_id: None,
            network_delay: 0,
            lock_after_session_end: false,
            show_remote_cursor: false,
            follow_remote_cursor: false,
            follow_remote_window: false,
            multi_ui_session: false,
            ip: "".to_owned(),
            disable_audio: false,
            disable_video: false,
            enable_file_transfer: false,
            disable_clipboard: false,
            disable_keyboard: false,
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            show_my_cursor: false,
            tx_input,
            video_ack_required: false,
            server_audit_conn: "".to_owned(),
            server_audit_file: "".to_owned(),
            controlled_context,
            lr: Default::default(),
            login_scope: None,
            peer_argb: 0u32,
            session_last_recv_time: None,
            chat_unanswered: false,
            file_transferred: false,
            #[cfg(windows)]
            portable: Default::default(),
            from_switch: false,
            audio_sender: None,
            voice_call_request_timestamp: None,
            voice_calling: false,
            options_in_login: None,
            #[cfg(not(any(target_os = "ios")))]
            pressed_modifiers: Default::default(),
            closed: false,
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            start_cm_ipc_para: Some(StartCmIpcPara {
                rx_to_cm,
                tx_from_cm,
            }),
            auto_disconnect_timer: None,
            authed_conn_id: None,
            file_remove_log_control: FileRemoveLogControl::new(id),
            last_supported_encoding: None,
            services_subed: false,
            delayed_read_dir: None,
            #[cfg(target_os = "macos")]
            retina: Retina::default(),
            tx_from_authed,
            printer_data: Vec::new(),
            tx_post_seq,
            cm_read_job_ids: HashSet::new(),
            terminal_service_id: "".to_owned(),
            terminal_persistent: false,
            scope_violation_messages: HashSet::new(),
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            terminal_user_token: None,
            terminal_generic_service: None,
            conn_audit_primary_auth: ConnAuditPrimaryAuth::None,
            conn_audit_two_factor: ConnAuditTwoFactor::None,
            hot_swap_rx: None,
            hot_swap_guard: None,
            is_relay,
        };
        let addr = hbb_common::try_into_v4(addr);
        if !conn.on_open(addr).await {
            conn.closed = true;
            // sleep to ensure msg got received.
            sleep(1.).await;
            return;
        }
        #[cfg(target_os = "android")]
        start_channel(rx_to_cm, tx_from_cm);
        #[cfg(target_os = "android")]
        conn.send_permission(Permission::Keyboard, conn.keyboard)
            .await;
        #[cfg(not(target_os = "android"))]
        if !conn.keyboard {
            conn.send_permission(Permission::Keyboard, false).await;
        }
        if !conn.clipboard {
            conn.send_permission(Permission::Clipboard, false).await;
        }
        if !conn.audio {
            conn.send_permission(Permission::Audio, false).await;
        }
        if !conn.file {
            conn.send_permission(Permission::File, false).await;
        }
        if !conn.restart {
            conn.send_permission(Permission::Restart, false).await;
        }
        if !conn.recording {
            conn.send_permission(Permission::Recording, false).await;
        }
        if !conn.block_input {
            conn.send_permission(Permission::BlockInput, false).await;
        }
        if !conn.privacy_mode {
            conn.send_permission(Permission::PrivacyMode, false).await;
        }
        let mut test_delay_timer =
            crate::rustdesk_interval(time::interval_at(Instant::now(), TEST_DELAY_TIMEOUT));
        let mut last_recv_time = Instant::now();
        let started = Instant::now();

        // The connection type is not known until the login request arrives;
        // `on_message` picks the type-specific timeout then.
        conn.stream.set_send_timeout(SEND_TIMEOUT_VIDEO);

        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        std::thread::spawn(move || Self::handle_input(id, _rx_input, tx_cloned));
        let mut second_timer = crate::rustdesk_interval(time::interval(Duration::from_secs(1)));

        #[cfg(feature = "unix-file-copy-paste")]
        let rx_clip_holder;
        let mut rx_clip;
        let _tx_clip: mpsc::UnboundedSender<i32>;
        #[cfg(feature = "unix-file-copy-paste")]
        {
            rx_clip_holder = (
                clipboard::get_rx_cliprdr_server(id),
                crate::SimpleCallOnReturn {
                    b: true,
                    f: Box::new(move || {
                        clipboard::remove_channel_by_conn_id(id);
                    }),
                },
            );
            rx_clip = rx_clip_holder.0.lock().await;
        }
        #[cfg(not(feature = "unix-file-copy-paste"))]
        {
            (_tx_clip, rx_clip) = mpsc::unbounded_channel::<i32>();
        }
        let mut clip_closed = false;
        let mut video_closed = false;
        let mut video_queue = VideoOutboundQueue::new(conn.is_relay);

        let mut active_kcp: Option<crate::kcp_stream::KcpStream> = initial_kcp;
        let mut fast_input_rx: Option<mpsc::Receiver<Message>> =
            active_kcp.as_mut().and_then(|k| k.take_fast_input_rx());
        let mut video_events_rx: Option<
            crate::vibe_p2p::video_channel::VideoChannelEventRx,
        > = active_kcp.as_mut().and_then(|k| k.take_video_events_rx());
        let mut next_test_delay_id: i64 = 1;
        let mut vri1_path_rtt = Vri1PathRttTracker::default();
        let mut tx_queue_ring = crate::vibe_p2p::telemetry::StageRing::<128>::new();
        let mut last_video_display: Option<usize> = None;
        let mut last_decoupled_send = false;

        async fn recv_hot_swap(
            rx: &mut Option<mpsc::Receiver<crate::vibe_p2p::upgrade::HotSwapInbound>>,
        ) -> Option<crate::vibe_p2p::upgrade::HotSwapInbound> {
            match rx.as_mut() {
                Some(rx) => rx.recv().await,
                None => std::future::pending().await,
            }
        }

        async fn recv_fast_input(
            rx: &mut Option<mpsc::Receiver<Message>>,
        ) -> Option<Message> {
            match rx.as_mut() {
                Some(rx) => rx.recv().await,
                None => std::future::pending().await,
            }
        }

        async fn recv_video_event(
            rx: &mut Option<crate::vibe_p2p::video_channel::VideoChannelEventRx>,
        ) -> crate::vibe_p2p::video_channel::VideoChannelEvent {
            loop {
                match rx.as_mut() {
                    Some(inner) => match inner.recv().await {
                        Some(ev) => return ev,
                        None => *rx = None,
                    },
                    None => return std::future::pending().await,
                }
            }
        }

        async fn wait_video_ready(
            rx_video: &mut mpsc::UnboundedReceiver<(Instant, Arc<Message>)>,
            has_buffered: bool,
        ) -> Option<Option<(Instant, Arc<Message>)>> {
            if has_buffered {
                return Some(None);
            }
            rx_video.recv().await.map(Some)
        }

        loop {
            tokio::select! {
                biased;

                Some(swap) = recv_hot_swap(&mut conn.hot_swap_rx) => {
                    // `handle_controlled_hot_swap_with_registry` already completed the 3-way
                    // Prepare -> ACK -> Commit handshake outside `Connection::start`, so we swap
                    // synchronously without blocking the live video/input loop on network I/O.
                    let old_stream = std::mem::replace(&mut conn.stream, swap.stream);
                    let old_kcp = std::mem::replace(&mut active_kcp, swap.kcp);
                    if let Some(ref old) = old_kcp {
                        old.deactivate_fast_input();
                        old.deactivate_video_channel();
                    }
                    fast_input_rx = active_kcp.as_mut().and_then(|k| k.take_fast_input_rx());
                    video_events_rx = active_kcp.as_mut().and_then(|k| k.take_video_events_rx());
                    conn.is_relay = false;
                    let dropped_on_swap = video_queue.reset_on_hot_swap(false, Instant::now());
                    for dropped in &dropped_on_swap {
                        video_service::notify_video_frame_fetched(
                            dropped.display,
                            id,
                            Some(dropped.instant.into()),
                        );
                    }
                    conn.pending_test_delay_id = None;
                    vri1_path_rtt.reset();
                    conn.stream.set_send_timeout(SEND_TIMEOUT_VIDEO);
                    // Discard any in-flight TestDelay sent on the old Relay so `test_delay_timer`
                    // immediately probes the new P2P transport instead of starving VIDEO_QOS to
                    // 5 fps or tripping the 30s idle timeout.
                    reset_transport_keepalive_on_hot_swap(
                        &mut conn.last_test_delay,
                        &mut last_recv_time,
                        conn.session_last_recv_time.as_ref(),
                    );
                    if (conn.is_authed_remote_conn() && !conn.disable_video) || conn.view_camera {
                        let video_udp_active = active_kcp
                            .as_ref()
                            .is_some_and(|k| k.is_video_channel_active());
                        let vrv1_srtt_ms = active_kcp.as_ref().and_then(|k| k.video_srtt_ms());
                        let vrv1_target_kbps = active_kcp
                            .as_ref()
                            .and_then(|k| k.video_target_bitrate_kbps());
                        let (target_bitrate, max_bitrate_cap) = {
                            let mut qos = video_service::VIDEO_QOS.lock().unwrap();
                            qos.reset_user_on_hot_swap(id);
                            qos.user_video_ack_required(id, conn.video_ack_required);
                            qos.user_vrv1_link_state(
                                id,
                                video_udp_active,
                                vrv1_srtt_ms,
                                vrv1_target_kbps,
                            );
                            (
                                qos.bitrate(),
                                qos.max_bitrate_kbps()
                                    .unwrap_or(super::video_qos::MAX_MAX_BITRATE_KBPS),
                            )
                        };
                        let decoupled_send = video_udp_active
                            && !conn.video_ack_required
                            && video_service::vibe_decouple_capture_send_enabled();
                        if decoupled_send && !last_decoupled_send {
                            video_service::notify_video_frame_fetched_by_conn_id(id, None);
                        }
                        last_decoupled_send = decoupled_send;
                        #[cfg(target_os = "macos")]
                        if conn.is_authed_remote_conn() {
                            sync_macos_retina_capture_state(true);
                        }
                        if let Some(ref kcp) = active_kcp {
                            kcp.set_pacing_bitrate_kbps(target_bitrate);
                            kcp.set_video_max_bitrate_kbps(max_bitrate_cap);
                        }
                    }
                    crate::vibe_p2p::upgrade::delayed_drop_transport(old_stream, old_kcp);
                    if !conn.disable_video {
                        conn.refresh_video_display(None);
                    }
                    log::info!(
                        "#{} vibe_p2p controlled hot-swap committed epoch={}",
                        id,
                        swap.epoch
                    );
                }

                // Both end an unauthorized connection at once, not on the next timer tick:
                // told to go to make room, or past the grace for its authorization. Neither
                // fires once the connection has authorized.
                _ = unauthorized_evicted(&conn.unauthorized_id) => {
                    conn.on_close("Timeout", true).await;
                    break;
                }
                _ = login_deadline(conn.authorized, started) => {
                    conn.on_close("Timeout", true).await;
                    break;
                }

                Some(msg_in) = recv_fast_input(&mut fast_input_rx) => {
                    if !handle_fast_input_message(
                        &mut conn,
                        msg_in,
                        &active_kcp,
                        &mut last_recv_time,
                        &mut vri1_path_rtt,
                    )
                    .await
                    {
                        break;
                    }
                }
                video_ev = recv_video_event(&mut video_events_rx) => {
                    match video_ev {
                        crate::vibe_p2p::video_channel::VideoChannelEvent::Pli { display_id } => {
                            if (conn.is_authed_remote_conn() && !conn.disable_video)
                                || conn.view_camera
                            {
                                conn.refresh_video_display(Some(display_id as usize));
                            }
                        }
                        crate::vibe_p2p::video_channel::VideoChannelEvent::GccBitrateUpdate {
                            target_bitrate_kbps,
                        } => {
                            if (conn.is_authed_remote_conn() && !conn.disable_video)
                                || conn.view_camera
                            {
                                let video_udp_active = active_kcp
                                    .as_ref()
                                    .is_some_and(|k| k.is_video_channel_active());
                                let vrv1_srtt_ms =
                                    active_kcp.as_ref().and_then(|k| k.video_srtt_ms());
                                let max_cap = {
                                    let mut qos = video_service::VIDEO_QOS.lock().unwrap();
                                    qos.user_vrv1_target_bitrate_kbps(id, target_bitrate_kbps);
                                    qos.user_video_ack_required(id, conn.video_ack_required);
                                    qos.user_vrv1_link_state(
                                        id,
                                        video_udp_active,
                                        vrv1_srtt_ms,
                                        Some(target_bitrate_kbps),
                                    );
                                    qos.max_bitrate_kbps()
                                        .unwrap_or(super::video_qos::MAX_MAX_BITRATE_KBPS)
                                };
                                let decoupled_send = video_udp_active
                                    && !conn.video_ack_required
                                    && video_service::vibe_decouple_capture_send_enabled();
                                if decoupled_send && !last_decoupled_send {
                                    video_service::notify_video_frame_fetched_by_conn_id(id, None);
                                }
                                last_decoupled_send = decoupled_send;
                                if let Some(ref kcp) = active_kcp {
                                    kcp.set_video_max_bitrate_kbps(max_cap);
                                }
                            }
                        }
                    }
                }
                res = conn.stream.next() => {
                    if let Some(res) = res {
                        match res {
                            Err(err) => {
                                conn.on_close(&err.to_string(), true).await;
                                break;
                            }
                            Ok(bytes) => {
                                if !handle_inbound_stream_bytes(
                                    &mut conn,
                                    bytes,
                                    &mut fast_input_rx,
                                    &active_kcp,
                                    &mut last_recv_time,
                                )
                                .await
                                {
                                    break;
                                }
                            }
                        }
                    } else {
                        conn.on_close("Reset by the peer", true).await;
                        break;
                    }
                }
                _ = test_delay_timer.tick() => {
                    let now = Instant::now();
                    let kcp_peer_silent = active_kcp.as_ref().and_then(|k| k.peer_silent_for());
                    let pending_test_delay_elapsed = conn
                        .last_test_delay
                        .map(|sent_at| now.saturating_duration_since(sent_at));
                    if let Some(reason) = server_dead_link_timeout_reason(
                        kcp_peer_silent,
                        now.saturating_duration_since(last_recv_time),
                        pending_test_delay_elapsed,
                        conn.authorized,
                        conn.is_port_forward(),
                    ) {
                        conn.on_close(reason, true).await;
                        break;
                    }
                    let is_vibe_p2p = active_kcp.as_ref().is_some_and(|k| k.is_vibe_p2p());
                    let fast_active = active_kcp
                        .as_ref()
                        .is_some_and(|k| k.is_fast_input_active());
                    let video_udp_active = active_kcp
                        .as_ref()
                        .is_some_and(|k| k.is_video_channel_active());
                    let authed_video = (conn.is_authed_remote_conn() && !conn.disable_video)
                        || conn.view_camera;

                    // Feed real KCP send-queue backlog (`waitsnd` + oldest unacked age + post-FEC
                    // residual retransmits) into VideoQoS on legacy KCP video streams; when VRV1
                    // is active, GCC drives VideoQoS every 50-100ms and we only sync the user's
                    // configured max-bitrate cap.
                    let target_bitrate = if video_udp_active && authed_video {
                        let vrv1_srtt_ms = active_kcp.as_ref().and_then(|k| k.video_srtt_ms());
                        let vrv1_target_kbps = active_kcp
                            .as_ref()
                            .and_then(|k| k.video_target_bitrate_kbps());
                        let (bitrate, max_cap) = {
                            let mut qos = video_service::VIDEO_QOS.lock().unwrap();
                            qos.user_video_ack_required(id, conn.video_ack_required);
                            qos.user_vrv1_link_state(id, true, vrv1_srtt_ms, vrv1_target_kbps);
                            (
                                qos.bitrate(),
                                qos.max_bitrate_kbps()
                                    .unwrap_or(super::video_qos::MAX_MAX_BITRATE_KBPS),
                            )
                        };
                        if let Some(ref kcp) = active_kcp {
                            kcp.set_video_max_bitrate_kbps(max_cap);
                        }
                        bitrate
                    } else if is_vibe_p2p && authed_video {
                        let snap = active_kcp
                            .as_ref()
                            .map(|k| k.take_send_congestion_snapshot())
                            .unwrap_or_default();
                        let bitrate = {
                            let mut qos = video_service::VIDEO_QOS.lock().unwrap();
                            qos.user_vrv1_link_state(id, false, None, None);
                            qos.user_kcp_congestion(
                                id,
                                super::video_qos::KcpCongestionSignal {
                                    waitsnd_segs: snap.waitsnd_segs,
                                    oldest_unacked_ms: snap.oldest_unacked_ms,
                                    pacer_queue_len: snap.pacer_queue_len,
                                    tx_residual_loss_pct: snap.tx_residual_loss_pct,
                                },
                            );
                            qos.bitrate()
                        };
                        if let Some(ref kcp) = active_kcp {
                            kcp.set_pacing_bitrate_kbps(bitrate);
                        }
                        bitrate
                    } else {
                        let mut qos = video_service::VIDEO_QOS.lock().unwrap();
                        if authed_video {
                            qos.user_vrv1_link_state(id, false, None, None);
                        }
                        qos.bitrate()
                    };
                    if authed_video {
                        let decoupled_send = video_udp_active
                            && !conn.video_ack_required
                            && video_service::vibe_decouple_capture_send_enabled();
                        if decoupled_send && !last_decoupled_send {
                            video_service::notify_video_frame_fetched_by_conn_id(id, None);
                        }
                        last_decoupled_send = decoupled_send;
                    }

                    let hud_delay = vri1_path_rtt.fresh_rtt_ms(now).unwrap_or(conn.network_delay);

                    // Always probe in-band on the reliable stream so VideoQoS measures real video
                    // queue delay behind queued frames (never blinded by out-of-band VRI1).
                    // The control end will jump out of the loop after receiving LoginResponse and will not reply to the TestDelay
                    if conn.last_test_delay.is_none() && !(conn.port_forward_socket.is_some() && conn.authorized) {
                        conn.last_test_delay = Some(now);
                        let mut msg_out = Message::new();
                        let tx_queue = tx_queue_ring.take_p50_p95_us();
                        let display_stages = last_video_display.and_then(|d| {
                            crate::vibe_p2p::telemetry::get_fresh_server_display_stages(
                                d,
                                crate::vibe_p2p::telemetry::SERVER_STAGE_MAX_AGE,
                            )
                        });
                        let mut td = if is_vibe_p2p {
                            let probe_id = next_test_delay_id;
                            next_test_delay_id = next_test_delay_id.wrapping_add(1);
                            if next_test_delay_id <= 0 {
                                next_test_delay_id = 1;
                            }
                            conn.pending_test_delay_id = Some(probe_id);
                            TestDelay {
                                time: probe_id,
                                last_delay: hud_delay,
                                target_bitrate,
                                ..Default::default()
                            }
                        } else {
                            conn.pending_test_delay_id = None;
                            TestDelay {
                                last_delay: hud_delay,
                                target_bitrate,
                                ..Default::default()
                            }
                        };
                        crate::vibe_p2p::telemetry::attach_server_stages_to_test_delay(
                            &mut td,
                            display_stages,
                            tx_queue,
                        );
                        msg_out.set_test_delay(td);
                        conn.send(msg_out.into()).await;
                    }
                    if (conn.is_authed_remote_conn() && !conn.disable_video) || conn.view_camera {
                        if let Some(last_test_delay) = conn.last_test_delay {
                            video_service::VIDEO_QOS.lock().unwrap().user_delay_response_elapsed(id, last_test_delay.elapsed().as_millis());
                        }
                    }

                    // Independent out-of-band VRI1 bare-path RTT probe (negative probe_id):
                    // updates HUD physical path RTT & keepalive only, decoupled from VideoQoS.
                    if conn.is_authed_remote_conn() && fast_active {
                        if let Some(vri1_probe_id) = vri1_path_rtt.next_probe_id(now) {
                            let mut msg_out = Message::new();
                            msg_out.set_test_delay(TestDelay {
                                time: vri1_probe_id,
                                last_delay: hud_delay,
                                target_bitrate,
                                ..Default::default()
                            });
                            if active_kcp
                                .as_ref()
                                .and_then(|k| k.try_send_fast_input(&msg_out))
                                .is_some()
                            {
                                vri1_path_rtt.on_sent(vri1_probe_id, now);
                            }
                        }
                    }
                }
                _ = second_timer.tick() => {
                    #[cfg(windows)]
                    conn.portable_check();
                    #[cfg(windows)]
                    if let Some((impl_key, _)) = conn.privacy_preparation.as_ref() {
                        let impl_key = impl_key.clone();
                        conn.turn_on_privacy(impl_key).await;
                    }
                    raii::AuthedConnID::check_wake_lock_on_setting_changed();
                    #[cfg(target_os = "macos")]
                    if conn.is_authed_remote_conn() && !conn.disable_video {
                        sync_macos_retina_capture_state(true);
                    }
                    if let Some((instant, minute)) = conn.auto_disconnect_timer.as_ref() {
                        if instant.elapsed().as_secs() > minute * 60 {
                            conn.send_close_reason_no_retry("Connection failed due to inactivity").await;
                            conn.on_close("auto disconnect", true).await;
                            break;
                        }
                    }
                    conn.file_remove_log_control.on_timer().drain(..).map(|x| conn.send_to_cm(x)).count();
                    #[cfg(feature = "hwcodec")]
                    if !conn.disable_video {
                        conn.update_supported_encoding();
                    }
                }
                Some(data) = rx_from_cm.recv() => {
                    match data {
                        ipc::Data::Authorize => {
                            conn.set_conn_audit_primary_auth(ConnAuditPrimaryAuth::Click);
                            conn.trusted_device = None;
                            conn.require_2fa.take();
                            if !conn.send_logon_response_and_keep_alive().await {
                                break;
                            }
                            if conn.port_forward_socket.is_some() {
                                break;
                            }
                        }
                        ipc::Data::Close => {
                            conn.chat_unanswered = false; // seen
                            conn.file_transferred = false; //seen
                            conn.send_close_reason_no_retry("").await;
                            conn.on_close("connection manager", true).await;
                            break;
                        }
                        // The connection manager's window went away rather than a person
                        // disconnecting this peer. End the session exactly as above, but do not
                        // send the manual close reason: it is the one thing that stops the peer
                        // from retrying, and on a logout the retry is the whole point - it is
                        // what puts the peer back on the login screen a moment later.
                        #[cfg(target_os = "linux")]
                        ipc::Data::CmWindowClosed => {
                            conn.chat_unanswered = false; // seen
                            conn.file_transferred = false; //seen
                            conn.on_close("connection manager window closed", true).await;
                            break;
                        }
                        ipc::Data::CmErr(e) => {
                            if e != "expected" {
                                // cm closed before connection
                                conn.on_close(&format!("connection manager error: {}", e), false).await;
                                break;
                            }
                        }
                        ipc::Data::ChatMessage{text} => {
                            let mut misc = Misc::new();
                            misc.set_chat_message(ChatMessage {
                                text,
                                ..Default::default()
                            });
                            let mut msg_out = Message::new();
                            msg_out.set_misc(misc);
                            conn.send(msg_out).await;
                            conn.chat_unanswered = false;
                        }
                        ipc::Data::SwitchPermission{name, enabled} => {
                            log::info!("Change permission {} -> {}", name, enabled);
                            // Android broadcasts these to every connection; only remote sessions use them.
                            if (&name == "keyboard" || &name == "clipboard") && !conn.is_remote() {
                                continue;
                            }
                            if &name == "keyboard" {
                                conn.keyboard = enabled;
                                conn.send_permission(Permission::Keyboard, enabled).await;
                                // Until authorized, only record the value; try_sub_monitor_services subscribes from it.
                                if let Some(s) = conn.server.upgrade().filter(|_| conn.authorized) {
                                    s.write().unwrap().subscribe(
                                        super::clipboard_service::NAME,
                                        conn.inner.clone(), conn.can_sub_clipboard_service());
                                    #[cfg(feature = "unix-file-copy-paste")]
                                    s.write().unwrap().subscribe(
                                        super::clipboard_service::FILE_NAME,
                                        conn.inner.clone(),
                                        conn.can_sub_file_clipboard_service(),
                                    );
                                    s.write().unwrap().subscribe(
                                        NAME_CURSOR,
                                        conn.inner.clone(), enabled || conn.show_remote_cursor);
                                }
                            } else if &name == "clipboard" {
                                conn.clipboard = enabled;
                                conn.send_permission(Permission::Clipboard, enabled).await;
                                if let Some(s) = conn.server.upgrade().filter(|_| conn.authorized) {
                                    s.write().unwrap().subscribe(
                                        super::clipboard_service::NAME,
                                        conn.inner.clone(), conn.can_sub_clipboard_service());
                                }
                            } else if &name == "audio" {
                                conn.audio = enabled;
                                conn.send_permission(Permission::Audio, enabled).await;
                                if conn.authorized {
                                    if let Some(s) = conn.server.upgrade() {
                                        if conn.is_authed_view_camera_conn() {
                                            if conn.voice_calling || !conn.audio_enabled() {
                                                s.write().unwrap().subscribe(
                                                    super::audio_service::NAME,
                                                    conn.inner.clone(), conn.audio_enabled());
                                            }
                                        } else {
                                            s.write().unwrap().subscribe(
                                                super::audio_service::NAME,
                                                conn.inner.clone(), conn.audio_enabled());
                                        }
                                    }
                                }
                            } else if &name == "file" {
                                conn.file = enabled;
                                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                                if conn.disable_video {
                                    crate::vibe_kvm::host::set_file_transfer_allowed(
                                        conn.inner.id(),
                                        conn.file_transfer_enabled(),
                                    );
                                }
                                conn.send_permission(Permission::File, enabled).await;
                                #[cfg(feature = "unix-file-copy-paste")]
                                if !enabled {
                                    conn.try_empty_file_clipboard();
                                }
                                #[cfg(feature = "unix-file-copy-paste")]
                                if let Some(s) = conn.server.upgrade().filter(|_| conn.authorized) {
                                    s.write().unwrap().subscribe(
                                        super::clipboard_service::FILE_NAME,
                                        conn.inner.clone(),
                                        conn.can_sub_file_clipboard_service(),
                                    );
                                }
                            } else if &name == "restart" {
                                conn.restart = enabled;
                                conn.send_permission(Permission::Restart, enabled).await;
                            } else if &name == "recording" {
                                conn.recording = enabled;
                                conn.send_permission(Permission::Recording, enabled).await;
                            } else if &name == "block_input" {
                                conn.block_input = enabled;
                                conn.send_permission(Permission::BlockInput, enabled).await;
                            } else if &name == "privacy_mode" {
                                #[cfg(windows)]
                                if !enabled {
                                    conn.privacy_preparation = None;
                                }
                                // Keep permission state and runtime state consistent:
                                // when revoking the permission, try to leave privacy mode first.
                                // Otherwise we could end up in an inconsistent state where
                                // permission looks disabled while privacy mode is still active.
                                if !enabled && privacy_mode::is_in_privacy_mode() {
                                    if let Some(conn_id) = privacy_mode::get_privacy_mode_conn_id() {
                                        if conn_id == conn.inner.id() {
                                            let impl_key =
                                                privacy_mode::get_cur_impl_key().unwrap_or_default();
                                            let turn_off_res =
                                                privacy_mode::turn_off_privacy(conn_id, None);
                                            match turn_off_res {
                                                Some(Ok(_)) => {
                                                    let msg_out = crate::common::make_privacy_mode_msg(
                                                        back_notification::PrivacyModeState::PrvOffByPeer,
                                                        impl_key.clone(),
                                                    );
                                                    conn.send(msg_out).await;
                                                }
                                                _ => {
                                                    let msg_out = Self::turn_off_privacy_result_to_msg(
                                                        turn_off_res,
                                                        impl_key,
                                                    );
                                                    conn.send(msg_out).await;
                                                    // Turn-off failed, so revert CM's optimistic toggle
                                                    // and keep the previous permission value.
                                                    conn.send_to_cm(ipc::Data::SwitchPermission {
                                                        name: "privacy_mode".to_owned(),
                                                        enabled: conn.privacy_mode,
                                                    });
                                                    continue;
                                                }
                                            }
                                        }
                                    }
                                }
                                conn.privacy_mode = enabled;
                                conn.send_permission(Permission::PrivacyMode, enabled).await;
                            }
                        }
                        ipc::Data::RawMessage(bytes) => {
                            allow_err!(conn.stream.send_raw(bytes).await);
                        }
                        #[cfg(target_os = "windows")]
                        ipc::Data::ClipboardFile(clip) => {
                            if !conn.is_remote() {
                                continue;
                            }
                            // The CM can send MonitorReady before this connection is authorized.
                            if !conn.authorized {
                                log::debug!("Discarding file clipboard message before authorization");
                                continue;
                            }
                            match clip {
                                clipboard::ClipboardFile::Files { files } => {
                                    let files = files.into_iter().map(|(f, s)| {
                                        (f, s as i64)
                                    }).collect::<Vec<_>>();
                                    conn.post_file_audit(
                                        FileAuditType::RemoteSend,
                                        "",
                                        files,
                                        json!({}),
                                    );
                                }
                                _ => {
                                    allow_err!(conn.stream.send(&clip_2_msg(clip)).await);
                                }
                            }
                        }
                        ipc::Data::PrivacyModeState((_, state, impl_key)) => {
                            #[cfg(windows)]
                            conn.privacy_preparation.take();
                            let msg_out = match state {
                                privacy_mode::PrivacyModeState::OffSucceeded => {
                                    crate::common::make_privacy_mode_msg(
                                        back_notification::PrivacyModeState::PrvOffSucceeded,
                                        impl_key,
                                    )
                                }
                                privacy_mode::PrivacyModeState::OffByPeer => {
                                    crate::common::make_privacy_mode_msg(
                                        back_notification::PrivacyModeState::PrvOffByPeer,
                                        impl_key,
                                    )
                                }
                                privacy_mode::PrivacyModeState::OffUnknown => {
                                     crate::common::make_privacy_mode_msg(
                                        back_notification::PrivacyModeState::PrvOffUnknown,
                                        impl_key,
                                    )
                                }
                            };
                            conn.send(msg_out).await;
                        }
                        #[cfg(windows)]
                        ipc::Data::DataPortableService(ipc::DataPortableService::RequestStart) => {
                            if let Err(e) = portable_client::start_portable_service(portable_client::StartPara::Direct) {
                                log::error!("Failed to start portable service from cm: {:?}", e);
                            }
                        }
                        #[cfg(feature = "flutter")]
                        #[cfg(not(any(target_os = "android", target_os = "ios")))]
                        ipc::Data::SwitchSidesBack => {
                            let mut misc = Misc::new();
                            misc.set_switch_back(SwitchBack::default());
                            let mut msg = Message::new();
                            msg.set_misc(misc);
                            conn.send(msg).await;
                        }
                        ipc::Data::VoiceCallResponse(accepted) => {
                            conn.handle_voice_call(accepted).await;
                        }
                        ipc::Data::CloseVoiceCall(_reason) => {
                            log::debug!("Close the voice call from the ipc.");
                            conn.close_voice_call().await;
                            // Notify the peer that we closed the voice call.
                            let msg = new_voice_call_request(false);
                            conn.send(msg).await;
                        }
                        ipc::Data::ReadJobInitResult { id, file_num, include_hidden, conn_id, result } => {
                            if conn_id == conn.inner.id() {
                                conn.handle_read_job_init_result(id, file_num, include_hidden, result).await;
                            }
                        }
                        ipc::Data::FileBlockFromCM { id, file_num, data, compressed, conn_id } => {
                            if conn_id == conn.inner.id() {
                                conn.handle_file_block_from_cm(id, file_num, data, compressed).await;
                            }
                        }
                        ipc::Data::FileReadDone { id, file_num, conn_id } => {
                            if conn_id == conn.inner.id() {
                                conn.handle_file_read_done(id, file_num).await;
                            }
                        }
                        ipc::Data::FileReadError { id, file_num, err, conn_id } => {
                            if conn_id == conn.inner.id() {
                                conn.handle_file_read_error(id, file_num, err).await;
                            }
                        }
                        ipc::Data::FileDigestFromCM { id, file_num, last_modified, file_size, is_resume, conn_id } => {
                            if conn_id == conn.inner.id() {
                                conn.handle_file_digest_from_cm(id, file_num, last_modified, file_size, is_resume).await;
                            }
                        }
                        ipc::Data::AllFilesResult { id, conn_id, path, result } => {
                            if conn_id == conn.inner.id() {
                                conn.handle_all_files_result(id, path, result).await;
                            }
                        }
                        _ => {}
                    }
                },
                Ok(conns) = hbbs_rx.recv() => {
                    if conns.contains(&id) {
                        conn.send_close_reason_no_retry_timeout(
                            crate::client::VIBE_DISCONNECTED_BY_OWNER,
                            TAKEOVER_CLOSE_SEND_TIMEOUT_MS,
                        ).await;
                        conn.on_close("disconnected remotely by owner", true).await;
                        break;
                    }
                }
                Some(data) = rx_from_authed.recv() => {
                    match data {
                        ipc::Data::Close => {
                            conn.send(crate::common::make_privacy_mode_msg(
                                back_notification::PrivacyModeState::PrvOnByOther,
                                String::new(),
                            )).await;
                            conn.on_close("privacy mode", false).await;
                            break;
                        }
                        ipc::Data::CloseSuperseded => {
                            conn.on_close("superseded by reconnect", false).await;
                            break;
                        }
                        ipc::Data::CloseTakenOver { by_name, by_platform } => {
                            let reason = format_taken_over_close_reason(&by_name, &by_platform);
                            conn.send_close_reason_no_retry_timeout(
                                &reason,
                                TAKEOVER_CLOSE_SEND_TIMEOUT_MS,
                            ).await;
                            #[cfg(not(any(target_os = "android", target_os = "ios")))]
                            if conn.peer_keyboard_enabled() {
                                input_service::release_device_modifiers();
                            }
                            conn.on_close("taken over by another device", false).await;
                            break;
                        }
                        #[cfg(windows)]
                        ipc::Data::PrivacyModeState((_, privacy_mode::PrivacyModeState::OffUnknown, impl_key)) => {
                            if privacy_mode::get_cur_impl_key().as_deref() == Some(impl_key.as_str()) {
                                conn.privacy_preparation = None;
                                conn.send(crate::common::make_privacy_mode_msg(
                                    back_notification::PrivacyModeState::PrvOffUnknown,
                                    impl_key,
                                )).await;
                            }
                        }
                        #[cfg(target_os = "macos")]
                        ipc::Data::PrivacyModeState((_, state, impl_key)) => {
                            let proto_state = match state {
                                privacy_mode::PrivacyModeState::OffSucceeded => {
                                    Some(back_notification::PrivacyModeState::PrvOffSucceeded)
                                }
                                privacy_mode::PrivacyModeState::OffByPeer => {
                                    Some(back_notification::PrivacyModeState::PrvOffByPeer)
                                }
                                privacy_mode::PrivacyModeState::OffUnknown => {
                                    Some(back_notification::PrivacyModeState::PrvOffUnknown)
                                }
                            };
                            if let Some(proto_state) = proto_state {
                                if privacy_mode::get_cur_impl_key().as_deref()
                                    == Some(impl_key.as_str())
                                {
                                    conn.send(crate::common::make_privacy_mode_msg(
                                        proto_state,
                                        impl_key,
                                    ))
                                    .await;
                                }
                            }
                        }
                        #[cfg(all(target_os = "windows", feature = "flutter"))]
                        ipc::Data::PrinterData(data) => {
                            if Self::permission(keys::OPTION_ENABLE_REMOTE_PRINTER, &conn.control_permissions) {
                                conn.send_printer_request(data).await;
                            } else {
                                conn.send_remote_printing_disallowed().await;
                            }
                        }
                        _ => {}
                    }
                }
                Some((instant, value)) = rx.recv() => {
                    let latency = instant.elapsed().as_millis() as i64;
                    #[allow(unused_mut)]
                    let mut msg = value;

                    if latency > 1000 {
                        match &msg.union {
                            Some(message::Union::AudioFrame(_)) => {
                                // log::info!("audio frame latency {}", instant.elapsed().as_secs_f32());
                                continue;
                            }
                            _ => {}
                        }
                    }
                    match &msg.union {
                        Some(message::Union::Misc(m)) => {
                            match &m.union {
                                Some(misc::Union::StopService(_)) => {
                                    conn.send_close_reason_no_retry("").await;
                                    conn.on_close("stop service", false).await;
                                    break;
                                }
                                _ => {},
                            }
                        }
                        Some(message::Union::PeerInfo(_pi)) => {
                            if conn.disable_video {
                                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                                {
                                    let snapshot_msg =
                                        crate::vibe_kvm::host::on_displays_changed(conn.inner.id());
                                    if let Err(err) = conn.stream.send(&snapshot_msg).await {
                                        conn.on_close(&err.to_string(), false).await;
                                        break;
                                    }
                                }
                                continue;
                            } else {
                                conn.refresh_video_display(None);
                                #[cfg(target_os = "macos")]
                                conn.retina.set_displays(&_pi.displays);
                            }
                        }
                        Some(message::Union::CursorPosition(pos)) => {
                            #[cfg(not(any(target_os = "android", target_os = "ios")))]
                            {
                                if conn.follow_remote_cursor {
                                    conn.handle_cursor_switch_display(pos.clone()).await;
                                }
                            }
                            #[cfg(target_os = "macos")]
                            if let Some(new_msg) = conn.retina.on_cursor_pos(&pos, conn.display_idx) {
                                msg = Arc::new(new_msg);
                            }
                        }
                        Some(message::Union::MultiClipboards(_multi_clipboards)) => {
                            #[cfg(not(target_os = "ios"))]
                            if let Some(msg_out) = crate::clipboard::get_msg_if_not_support_multi_clip(&conn.lr.version, &conn.lr.my_platform, _multi_clipboards) {
                                if let Err(err) = conn.stream.send(&msg_out).await {
                                    conn.on_close(&err.to_string(), false).await;
                                    break;
                                }
                                continue;
                            }
                        }
                        _ => {}
                    }

                    let msg: &Message = &msg;
                    let send_res = conn.stream.send(msg).await;
                    crate::vibe_kvm::drag::notify_drag_chunk_written(msg, send_res.is_ok());
                    if let Err(err) = send_res {
                        conn.on_close(&err.to_string(), false).await;
                        break;
                    }
                },
                clip_file = rx_clip.recv(), if !clip_closed => {
                    if let Some(_clip) = consume_clip_recv(&mut clip_closed, clip_file) {
                        #[cfg(feature = "unix-file-copy-paste")]
                        if crate::is_support_file_copy_paste(&conn.lr.version)
                        {
                            conn.handle_file_clip(_clip).await;
                        }
                    }
                }
                video_ready = wait_video_ready(&mut rx_video, !video_queue.is_empty()), if !video_closed => {
                    match video_ready {
                        None => {
                            video_closed = true;
                        }
                        Some(first_opt) => {
                            let now = Instant::now();
                            let authed_video = (conn.is_authed_remote_conn() && !conn.disable_video)
                                || conn.view_camera;
                            let video_udp_active = active_kcp
                                .as_ref()
                                .is_some_and(|k| k.is_video_channel_active());
                            let decoupled_send = authed_video
                                && video_udp_active
                                && !conn.video_ack_required
                                && video_service::vibe_decouple_capture_send_enabled();
                            if authed_video && decoupled_send != last_decoupled_send {
                                let vrv1_srtt_ms =
                                    active_kcp.as_ref().and_then(|k| k.video_srtt_ms());
                                let vrv1_target_kbps = active_kcp
                                    .as_ref()
                                    .and_then(|k| k.video_target_bitrate_kbps());
                                {
                                    let mut qos = video_service::VIDEO_QOS.lock().unwrap();
                                    qos.user_video_ack_required(id, conn.video_ack_required);
                                    qos.user_vrv1_link_state(
                                        id,
                                        video_udp_active,
                                        vrv1_srtt_ms,
                                        vrv1_target_kbps,
                                    );
                                }
                                if decoupled_send && !last_decoupled_send {
                                    video_service::notify_video_frame_fetched_by_conn_id(id, None);
                                }
                                last_decoupled_send = decoupled_send;
                            }
                            let mut outcome = VideoQueueDrainOutcome::default();
                            if let Some((instant, msg)) = first_opt {
                                video_queue.push(instant, msg, now, &mut outcome);
                            }
                            while let Ok((instant, msg)) = rx_video.try_recv() {
                                video_queue.push(instant, msg, now, &mut outcome);
                            }
                            let next_item = video_queue.pop_next(now, &mut outcome);
                            if !conn.video_ack_required && !decoupled_send {
                                for dropped in &outcome.dropped {
                                    video_service::notify_video_frame_fetched(
                                        dropped.display,
                                        id,
                                        Some(dropped.instant.into()),
                                    );
                                }
                            }
                            for display in outcome.refresh_displays {
                                conn.refresh_video_display(Some(display));
                            }
                            if let Some((instant, value)) = next_item {
                                use crate::vibe_p2p::video_channel::VideoSendOutcome;
                                let vrv1_outcome =
                                    if matches!(value.union, Some(message::Union::VideoFrame(_))) {
                                        active_kcp
                                            .as_ref()
                                            .map(|k| k.try_send_video_frame(&value as &Message))
                                            .unwrap_or(VideoSendOutcome::Inactive)
                                    } else {
                                        VideoSendOutcome::Inactive
                                    };
                                match vrv1_outcome {
                                    VideoSendOutcome::Queued(_) => {
                                        if let Some(message::Union::VideoFrame(vf)) = &value.union {
                                            let vrv1_queued_ms = active_kcp
                                                .as_ref()
                                                .map_or(0, |k| k.video_oldest_queued_ms());
                                            tx_queue_ring.push_duration(
                                                instant.elapsed()
                                                    + Duration::from_millis(vrv1_queued_ms as u64),
                                            );
                                            last_video_display = usize::try_from(vf.display).ok();
                                            if !conn.video_ack_required && !decoupled_send {
                                                video_service::notify_video_frame_fetched(
                                                    vf.display as usize,
                                                    id,
                                                    Some(instant.into()),
                                                );
                                            }
                                        }
                                    }
                                    VideoSendOutcome::Congested => {
                                        if let Some(message::Union::VideoFrame(vf)) = &value.union {
                                            let display = vf.display as usize;
                                            if !conn.video_ack_required && !decoupled_send {
                                                video_service::notify_video_frame_fetched(
                                                    display,
                                                    id,
                                                    Some(instant.into()),
                                                );
                                            }
                                            if video_queue
                                                .on_external_video_drop(display, Instant::now())
                                            {
                                                conn.refresh_video_display(Some(display));
                                            }
                                        }
                                    }
                                    VideoSendOutcome::Oversize | VideoSendOutcome::Inactive => {
                                        let send_res = send_video_frame_while_reading(
                                            &mut conn,
                                            &value as &Message,
                                            &mut fast_input_rx,
                                            &active_kcp,
                                            &mut last_recv_time,
                                            &mut vri1_path_rtt,
                                        )
                                        .await;
                                        match send_res {
                                            Ok(true) => {
                                                if let Some(message::Union::VideoFrame(vf)) =
                                                    &value.union
                                                {
                                                    tx_queue_ring.push_duration(instant.elapsed());
                                                    last_video_display =
                                                        usize::try_from(vf.display).ok();
                                                    if !conn.video_ack_required && !decoupled_send {
                                                        video_service::notify_video_frame_fetched(
                                                            vf.display as usize,
                                                            id,
                                                            Some(instant.into()),
                                                        );
                                                    }
                                                }
                                            }
                                            Ok(false) => break,
                                            Err(err) => {
                                                conn.on_close(&err.to_string(), false).await;
                                                break;
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                _ = conn.file_timer.tick() => {
                    if !conn.read_jobs.is_empty() {
                        conn.send_to_cm(ipc::Data::FileTransferLog(("transfer".to_string(), fs::serialize_transfer_jobs(&conn.read_jobs))));
                        match fs::handle_read_jobs(&mut conn.read_jobs, &mut conn.stream).await {
                            Ok(log) => {
                                if !log.is_empty() {
                                    conn.send_to_cm(ipc::Data::FileTransferLog(("transfer".to_string(), log)));
                                }
                            }
                            Err(err) =>  {
                                conn.on_close(&err.to_string(), false).await;
                                break;
                            }
                        }
                    } else {
                        conn.file_timer = crate::rustdesk_interval(time::interval_at(Instant::now() + SEC30, SEC30));
                    }
                }
            }
        }

        #[cfg(feature = "unix-file-copy-paste")]
        {
            conn.try_empty_file_clipboard();
        }

        if let Some(video_privacy_conn_id) = privacy_mode::get_privacy_mode_conn_id() {
            if video_privacy_conn_id == id {
                let _ = Self::turn_off_privacy_to_msg(id, String::new());
            }
        }
        video_service::notify_video_frame_fetched_by_conn_id(id, None);
        if let Err(err) = conn.try_port_forward_loop(&mut rx_from_cm).await {
            conn.on_close(&err.to_string(), false).await;
            raii::AuthedConnID::check_remove_session(conn.inner.id(), conn.session_key());
        }

        conn.post_conn_audit(json!({
            "action": "close",
        }));
        if let Some(s) = conn.server.upgrade() {
            let mut s = s.write().unwrap();
            s.remove_connection(&conn.inner);
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            try_stop_record_cursor_pos();
        }
        conn.on_close("End", true).await;
        log::info!("#{} connection loop exited", id);
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn handle_input(#[allow(unused)] conn_id: i32, receiver: std_mpsc::Receiver<MessageInput>, tx: Sender) {
        let mut block_input_mode = false;
        #[cfg(any(target_os = "windows", target_os = "macos"))]
        {
            rdev::set_mouse_extra_info(enigo::ENIGO_INPUT_EXTRA_VALUE);
            rdev::set_keyboard_extra_info(enigo::ENIGO_INPUT_EXTRA_VALUE);
        }
        #[cfg(target_os = "macos")]
        reset_input_ondisconn();
        loop {
            match receiver.recv_timeout(std::time::Duration::from_millis(500)) {
                Ok(v) => match v {
                    MessageInput::Mouse(mouse_input) => {
                        #[cfg(all(target_os = "macos", not(test)))]
                        {
                            let _ = crate::vibe_desk_sync::native::report_remote_input_activity();
                        }
                        handle_mouse(
                            &mouse_input.msg,
                            mouse_input.conn_id,
                            mouse_input.username,
                            mouse_input.argb,
                            mouse_input.simulate,
                            mouse_input.show_cursor,
                        );
                    }
                    MessageInput::Key((mut msg, press)) => {
                        #[cfg(all(target_os = "macos", not(test)))]
                        {
                            let _ = crate::vibe_desk_sync::native::report_remote_input_activity();
                        }
                        // Set the press state to false, use `down` only in `handle_key()`.
                        msg.press = false;
                        if press {
                            msg.down = true;
                        }
                        CLICK_TIME.store(get_time(), Ordering::SeqCst);
                        #[cfg(target_os = "macos")]
                        let legacy_press_mods =
                            collect_macos_legacy_press_modifiers(&msg, press);
                        #[cfg(target_os = "macos")]
                        {
                            let mut active_mods = Vec::with_capacity(legacy_press_mods.len());
                            for &mod_ck in &legacy_press_mods {
                                let mut m_evt = KeyEvent::new();
                                m_evt.mode = KeyboardMode::Legacy.into();
                                m_evt.set_control_key(mod_ck);
                                m_evt.modifiers = active_mods.clone();
                                m_evt.down = true;
                                handle_key(&m_evt);
                                active_mods.push(mod_ck.into());
                            }
                        }
                        handle_key(&msg);
                        if press {
                            msg.down = false;
                            handle_key(&msg);
                        }
                        #[cfg(target_os = "macos")]
                        for &mod_ck in legacy_press_mods.iter().rev() {
                            let mut m_evt = KeyEvent::new();
                            m_evt.mode = KeyboardMode::Legacy.into();
                            m_evt.set_control_key(mod_ck);
                            m_evt.down = false;
                            handle_key(&m_evt);
                        }
                    }
                    MessageInput::Pointer((msg, id)) => {
                        handle_pointer(&msg, id);
                    }
                    MessageInput::BlockOn => {
                        let (ok, msg) = crate::platform::block_input(true);
                        if ok {
                            block_input_mode = true;
                        } else {
                            Self::send_block_input_error(
                                &tx,
                                back_notification::BlockInputState::BlkOnFailed,
                                msg,
                            );
                        }
                    }
                    MessageInput::BlockOff => {
                        let (ok, msg) = crate::platform::block_input(false);
                        if ok {
                            block_input_mode = false;
                        } else {
                            Self::send_block_input_error(
                                &tx,
                                back_notification::BlockInputState::BlkOffFailed,
                                msg,
                            );
                        }
                    }
                },
                Err(err) => {
                    if block_input_mode {
                        let _ = crate::platform::block_input(true);
                    }
                    if std_mpsc::RecvTimeoutError::Disconnected == err {
                        break;
                    }
                }
            }
        }
        #[cfg(target_os = "macos")]
        input_service::release_remote_mouse_buttons_for_conn(conn_id);
        #[cfg(target_os = "linux")]
        clear_remapped_keycode();
        log::debug!("Input thread exited");
    }

    async fn post_seq_loop(mut rx: mpsc::UnboundedReceiver<(String, Value)>) {
        while let Some((url, v)) = rx.recv().await {
            allow_err!(Self::post_audit_async(url, v).await);
        }
        log::debug!("post_seq_loop exited");
    }

    async fn try_port_forward_loop(
        &mut self,
        rx_from_cm: &mut mpsc::UnboundedReceiver<Data>,
    ) -> ResultType<()> {
        let mut last_recv_time = Instant::now();
        if let Some(mut forward) = self.port_forward_socket.take() {
            log::info!("Running port forwarding loop");
            self.stream.set_raw();
            let mut hbbs_rx = crate::hbbs_http::sync::signal_receiver();
            loop {
                tokio::select! {
                    Some(data) = rx_from_cm.recv() => {
                        match data {
                            ipc::Data::Close => {
                                bail!("Close requested from connection manager");
                            }
                            // Same end as above: a tunnel must not outlive the window either.
                            // Only the reason differs, and a port forward carries none - the
                            // peer sees the tunnel drop and decides for itself.
                            #[cfg(target_os = "linux")]
                            ipc::Data::CmWindowClosed => {
                                bail!("Connection manager window closed");
                            }
                            ipc::Data::CmErr(e) => {
                                log::error!("Connection manager error: {e}");
                                bail!("{e}");
                            }
                            _ => {}
                        }
                    }
                    res = forward.next() => {
                        if let Some(res) = res {
                            last_recv_time = Instant::now();
                            self.stream.send_bytes(res?.into()).await?;
                        } else {
                            bail!("Forward reset by the peer");
                        }
                    },
                    res = self.stream.next() => {
                        if let Some(res) = res {
                            last_recv_time = Instant::now();
                            timeout(SEND_TIMEOUT_OTHER, forward.send(res?)).await??;
                        } else {
                            bail!("Stream reset by the peer");
                        }
                    },
                    _ = self.timer.tick() => {
                        if last_recv_time.elapsed() >= H1 {
                            bail!("Timeout");
                        }
                    }
                    Ok(conns) = hbbs_rx.recv() => {
                        if conns.contains(&self.inner.id) {
                            // todo: check reconnect
                            bail!("Closed manually by the web console");
                        }
                    }
                }
            }
        }
        Ok(())
    }

    async fn send_permission(&mut self, permission: Permission, enabled: bool) {
        let mut misc = Misc::new();
        misc.set_permission_info(PermissionInfo {
            permission: permission.into(),
            enabled,
            ..Default::default()
        });
        let mut msg_out = Message::new();
        msg_out.set_misc(misc);
        self.send(msg_out).await;
    }

    #[inline]
    fn requested_disable_video(&self) -> bool {
        self.disable_video
            || self
                .options_in_login
                .as_ref()
                .or(self.lr.option.as_ref())
                .is_some_and(|o| o.disable_video.enum_value() == Ok(BoolOption::Yes))
    }

    #[inline]
    fn requested_takeover_active_session(&self) -> BoolOption {
        self.options_in_login
            .as_ref()
            .or(self.lr.option.as_ref())
            .and_then(|o| o.takeover_active_session.enum_value().ok())
            .unwrap_or(BoolOption::NotSet)
    }

    async fn check_whitelist(&mut self, addr: &SocketAddr) -> bool {
        let whitelist = ip_whitelist_entries(&Config::get_option("whitelist"));
        if !whitelist.is_empty()
            && whitelist
                .iter()
                .filter(|x| x == &"0.0.0.0")
                .next()
                .is_none()
            && whitelist
                .iter()
                .filter(|x| IpCidr::from_str(x).map_or(false, |y| y.contains(addr.ip())))
                .next()
                .is_none()
        {
            self.send_login_error("Your ip is blocked by the peer")
                .await;
            self.post_alarm_audit(
                AlarmAuditType::IpWhitelist, //"ip whitelist",
                json!({ "ip":addr.ip() }),
            );
            return false;
        }
        true
    }

    async fn check_id_whitelist(&mut self) -> bool {
        let id_whitelist: Vec<String> = Config::get_option(keys::OPTION_ID_WHITELIST)
            .split(',')
            .map(|x| x.trim().to_owned())
            .filter(|x| !x.is_empty())
            .collect();
        if id_whitelist.is_empty() {
            return true;
        }
        // Limit before matching, or a match returning early would never touch the counter and
        // leave enumeration unthrottled. Not cleared here: `my_id` is self-reported, so that
        // would let anyone holding one allowed id reset the budget between probes.
        self.decay_id_whitelist_failures();
        let (failure, res) = self.check_failure(FAILURE_IDX_ID_WHITELIST).await;
        if !res {
            return false;
        }
        if id_whitelist_allows(&id_whitelist, &self.lr.my_id) {
            return true;
        }
        self.update_failure(failure, false, FAILURE_IDX_ID_WHITELIST);
        self.send_login_error("Your ID is blocked by the peer")
            .await;
        self.post_alarm_audit(
            AlarmAuditType::IdWhitelist,
            json!({ "id": self.lr.my_id.clone(), "ip": self.ip.clone(), "name": self.lr.my_name.clone() }),
        );
        false
    }

    // What `check_failure` consults: the source address, plus shared IPv6 prefixes.
    fn failure_keys(&self) -> Vec<String> {
        let mut keys = vec![self.ip.clone()];
        if let Some((p64, p56, p48)) = self.get_ipv6_prefixes() {
            keys.extend([p64, p56, p48]);
        }
        keys
    }

    // Only this connection's own keys, so it stays O(1) instead of scanning the map.
    fn decay_id_whitelist_failures(&self) {
        decay_stale_failures(
            &mut LOGIN_FAILURES[FAILURE_IDX_ID_WHITELIST].lock().unwrap(),
            &self.failure_keys(),
            (get_time() / 60_000) as i32,
            ID_WHITELIST_FAILURE_DECAY_MINUTES,
        );
    }

    // Not `update_failure(.., true, ..)`: it no-ops when the peer's own address has no entry,
    // normal on IPv6, leaving the shared prefixes that are what actually block it.
    fn clear_id_whitelist_failures(&self) {
        clear_failures(
            &mut LOGIN_FAILURES[FAILURE_IDX_ID_WHITELIST].lock().unwrap(),
            &self.failure_keys(),
        );
    }

    async fn on_open(&mut self, addr: SocketAddr) -> bool {
        log::debug!("#{} Connection opened from {}.", self.inner.id, addr);
        if !self.check_whitelist(&addr).await {
            return false;
        }
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if crate::is_server() && Config::get_option("allow-only-conn-window-open") == "Y" {
            if !crate::check_process("", !crate::platform::is_root()) {
                self.send_login_error("The main window is not open").await;
                return false;
            }
        }
        self.ip = addr.ip().to_string();
        let mut msg_out = Message::new();
        msg_out.set_hash(self.hash.clone());
        self.send(msg_out).await;
        self.get_api_server();
        let mut audit = json!({
            "ip": addr.ip(),
            "action": "new",
        });
        if let Some(audit_ref) = self.conn_audit_ref() {
            audit["conn_audit_ref"] = json!(audit_ref);
        }
        self.post_conn_audit(audit);
        true
    }

    fn get_api_server(&mut self) {
        self.server_audit_conn = crate::get_audit_server(
            Config::get_option("api-server"),
            Config::get_option("custom-rendezvous-server"),
            "conn".to_owned(),
        );
        self.server_audit_file = crate::get_audit_server(
            Config::get_option("api-server"),
            Config::get_option("custom-rendezvous-server"),
            "file".to_owned(),
        );
    }

    fn conn_audit_ref(&self) -> Option<&str> {
        let audit_ref = self
            .controlled_context
            .as_ref()
            .map(|c| c.conn_audit_ref.as_str())?;
        if audit_ref.is_empty() {
            None
        } else {
            Some(audit_ref)
        }
    }

    fn post_conn_audit(&self, v: Value) {
        if self.server_audit_conn.is_empty() {
            return;
        }
        let url = self.server_audit_conn.clone();
        let mut v = v;
        v["id"] = json!(Config::get_id());
        v["uuid"] = json!(crate::encode64(hbb_common::get_uuid()));
        v["conn_id"] = json!(self.inner.id);
        v["session_id"] = json!(self.lr.session_id);
        // Unique per record; the api server dedups retried posts by it.
        v["nonce"] = json!(uuid::Uuid::new_v4().to_string());
        allow_err!(self.tx_post_seq.send((url, v)));
    }

    fn get_files_for_audit(job_type: fs::JobType, mut files: Vec<FileEntry>) -> Vec<(String, i64)> {
        files
            .drain(..)
            .map(|f| {
                (
                    if job_type == fs::JobType::Printer {
                        "Remote print".to_owned()
                    } else {
                        f.name
                    },
                    f.size as _,
                )
            })
            .collect()
    }

    fn post_file_audit(
        &self,
        r#type: FileAuditType,
        path: &str,
        files: Vec<(String, i64)>,
        info: Value,
    ) {
        if self.server_audit_file.is_empty() {
            return;
        }
        let url = self.server_audit_file.clone();
        let file_num = files.len();
        let mut files = files;
        files.sort_by(|a, b| b.1.cmp(&a.1));
        files.truncate(10);
        let is_file = files.len() == 1 && files[0].0.is_empty();
        let mut info = info;
        info["ip"] = json!(self.ip.clone());
        info["name"] = json!(self.lr.my_name.clone());
        info["num"] = json!(file_num);
        info["files"] = json!(files);
        let v = json!({
            "id":json!(Config::get_id()),
            "uuid":json!(crate::encode64(hbb_common::get_uuid())),
            "peer_id":json!(self.lr.my_id),
            "conn_id":json!(self.inner.id()),
            "type": r#type as i8,
            "path":path,
            "is_file":is_file,
            "info":json!(info).to_string(),
            "nonce": uuid::Uuid::new_v4().to_string(),
        });
        tokio::spawn(async move {
            allow_err!(Self::post_audit_async(url, v).await);
        });
    }

    fn post_alarm_audit(&self, typ: AlarmAuditType, info: Value) {
        let url = crate::get_audit_server(
            Config::get_option("api-server"),
            Config::get_option("custom-rendezvous-server"),
            "alarm".to_owned(),
        );
        if url.is_empty() {
            return;
        }
        let mut v = Value::default();
        v["id"] = json!(Config::get_id());
        v["uuid"] = json!(crate::encode64(hbb_common::get_uuid()));
        v["typ"] = json!(typ as i8);
        v["info"] = serde_json::Value::String(info.to_string());
        v["conn_id"] = json!(self.inner.id());
        v["nonce"] = json!(uuid::Uuid::new_v4().to_string());
        if typ == AlarmAuditType::IpWhitelist || typ == AlarmAuditType::IdWhitelist {
            if let Some(audit_ref) = self.conn_audit_ref() {
                v["conn_audit_ref"] = json!(audit_ref);
            }
        }
        tokio::spawn(async move {
            allow_err!(Self::post_audit_async(url, v).await);
        });
    }

    fn post_session_scope_violation_alarm(&self, message: &'static str) {
        let conn_type = self
            .authed_conn_type()
            .map(AuthConnType::as_str)
            .unwrap_or("unknown");
        self.post_alarm_audit(
            AlarmAuditType::SessionScopeViolation,
            json!({
                "id": self.lr.my_id.clone(),
                "name": self.lr.my_name.clone(),
                "ip": &self.ip,
                "conn_type": conn_type,
                "message": message,
            }),
        );
    }

    async fn post_audit_async(url: String, v: Value) -> ResultType<String> {
        // Audit records are compliance evidence; retry transport errors and
        // 5xx (e.g. a reverse proxy answering while the api server restarts)
        // so transient failures don't silently drop them. A 4xx is a
        // deterministic rejection and fails immediately.
        //
        // The delays, not the attempt count, are what cover the case this exists
        // for: a proxy answering 502 during a restart fails fast, so without them
        // every attempt lands within a few seconds and none outlives the restart.
        //
        // The window is bounded on the other side: the api server only remembers a
        // record's nonce for five minutes, so a retry arriving after that expired
        // would be stored a second time. Counting attempts cannot bound it - one
        // attempt is already up to 84s (post_request_ retries the TLS handshake up
        // to four times at 12s each, then the TCP-proxy fallback adds 36s), and a
        // suspend between attempts stretches the wall clock without limit. So stop
        // by elapsed time instead, early enough that the last attempt still lands
        // inside the server's window.
        const RETRY_DEADLINE: Duration = Duration::from_secs(120);
        // One delay per retry, so the attempt count follows from the table and the
        // two cannot drift apart.
        const RETRY_BACKOFF_SECS: [u64; 2] = [10, 30];
        const ATTEMPTS: usize = RETRY_BACKOFF_SECS.len() + 1;
        let body = v.to_string();
        let started = Instant::now();
        let mut attempt = 0usize;
        loop {
            attempt += 1;
            let (retryable, err) =
                match crate::post_request_with_status(url.clone(), body.clone(), "").await {
                    Ok((status, text)) => {
                        if (200..300).contains(&status) {
                            // Success is an empty body. hbbs reports handler
                            // failures (e.g. a db write error) as 200 with an
                            // {"error": ...} body - retryable: the server
                            // releases the record's nonce when its write fails,
                            // so trying again is what stores the record. Any
                            // other nonempty body did not come from the audit
                            // handler (a proxy interposing a 2xx maintenance
                            // page, a malformed error) and must not be mistaken
                            // for storage, so it is retried rather than dropped.
                            if text.trim().is_empty() {
                                return Ok(text);
                            }
                            let server_err = serde_json::from_str::<Value>(&text)
                                .ok()
                                .and_then(|v| v.get("error")?.as_str().map(|s| s.to_owned()))
                                .filter(|e| !e.is_empty());
                            let (label, detail) = match &server_err {
                                Some(e) => ("server error", e.as_str()),
                                None => ("unexpected response body", text.as_str()),
                            };
                            let brief: String = detail.chars().take(128).collect();
                            (true, format!("{}: {}", label, brief))
                        } else {
                            let brief: String = text.chars().take(128).collect();
                            // 408 and 429 are the transient 4xx: the request timed
                            // out upstream, or a proxy is shedding load. Every other
                            // 4xx is a deterministic rejection and retrying it would
                            // only delay the log line.
                            let transient = status >= 500 || status == 408 || status == 429;
                            (transient, format!("status {}: {}", status, brief))
                        }
                    }
                    Err(e) => (true, e.to_string()),
                };
            let elapsed = started.elapsed();
            if !retryable || attempt >= ATTEMPTS || elapsed >= RETRY_DEADLINE {
                log::error!(
                    "Audit post dropped (attempt {}/{}, {:?} elapsed): {}",
                    attempt,
                    ATTEMPTS,
                    elapsed,
                    err
                );
                bail!("{}", err);
            }
            log::warn!(
                "Audit post failed (attempt {}/{}): {}",
                attempt,
                ATTEMPTS,
                err
            );
            // In range by construction: the guard above returns at ATTEMPTS.
            time::sleep(Duration::from_secs(RETRY_BACKOFF_SECS[attempt - 1])).await;
            // Re-checked after the delay so no attempt starts past the deadline;
            // the check above alone would let one begin up to a backoff later.
            if started.elapsed() >= RETRY_DEADLINE {
                log::error!(
                    "Audit post dropped (attempt {}/{}, deadline passed during backoff): {}",
                    attempt,
                    ATTEMPTS,
                    err
                );
                bail!("{}", err);
            }
        }
    }

    fn set_conn_audit_primary_auth(&mut self, method: ConnAuditPrimaryAuth) {
        self.conn_audit_primary_auth = method;
    }

    fn set_conn_audit_two_factor(&mut self, two_factor: ConnAuditTwoFactor) {
        self.conn_audit_two_factor = two_factor;
    }

    fn normalize_conn_audit_auth_fields(&mut self) {
        if matches!(
            self.conn_audit_primary_auth,
            ConnAuditPrimaryAuth::Click | ConnAuditPrimaryAuth::SwitchSides
        ) {
            self.conn_audit_two_factor = ConnAuditTwoFactor::None;
        }
    }

    pub(super) fn normalize_port_forward_target(pf: &mut PortForward) -> (String, bool) {
        let mut is_rdp = false;
        if pf.host == "RDP" && pf.port == 0 {
            pf.host = "localhost".to_owned();
            pf.port = 3389;
            is_rdp = true;
        }
        if pf.host.is_empty() {
            pf.host = "localhost".to_owned();
        }
        (format!("{}:{}", pf.host, pf.port), is_rdp)
    }

    async fn connect_port_forward_if_needed(&mut self) -> bool {
        if self.is_port_forward() {
            return true;
        }
        let Some(login_request::Union::PortForward(pf)) = self.lr.union.as_ref() else {
            return true;
        };
        if pf.multiplex {
            crate::port_forward_mux::cap_packet_size(&mut self.stream);
            // `inner.tx` is set for the connection's whole life; `None` here is
            // unreachable, and refusing the login is the only honest answer.
            self.port_forward_mux = self.inner.tx.clone().map(|tx| {
                super::port_forward_mux::PortForwardMux::new(tx, self.port_forward_address.clone())
            });
            return self.port_forward_mux.is_some();
        }
        let mut pf = pf.clone();
        let (mut addr, is_rdp) = Self::normalize_port_forward_target(&mut pf);
        self.port_forward_address = addr.clone();
        match timeout(3000, TcpStream::connect(&addr)).await {
            Ok(Ok(sock)) => {
                self.port_forward_socket = Some(Framed::new(sock, BytesCodec::new()));
                true
            }
            Ok(Err(e)) => {
                log::warn!("Port forward connect failed for {}: {}", addr, e);
                if is_rdp {
                    addr = "RDP".to_owned();
                }
                self.send_login_error(format!(
                    "Failed to access remote {}. Please make sure it is reachable/open.",
                    addr
                ))
                .await;
                false
            }
            Err(e) => {
                log::warn!("Port forward connect timed out for {}: {}", addr, e);
                if is_rdp {
                    addr = "RDP".to_owned();
                }
                self.send_login_error(format!(
                    "Failed to access remote {}. Please make sure it is reachable/open.",
                    addr
                ))
                .await;
                false
            }
        }
    }

    // Returns whether this connection should be kept alive.
    // `true` does not necessarily mean authorization succeeded (e.g. REQUIRE_2FA case).
    async fn send_logon_response_and_keep_alive(&mut self) -> bool {
        if self.authorized {
            return true;
        }
        if self.require_2fa.is_some() && !self.is_recent_session(true) && !self.from_switch {
            self.require_2fa.as_ref().map(|totp| {
                let bot = crate::auth_2fa::TelegramBot::get();
                let bot = match bot {
                    Ok(Some(bot)) => bot,
                    Err(err) => {
                        log::error!("Failed to get telegram bot: {}", err);
                        return;
                    }
                    _ => return,
                };
                let code = totp.generate_current();
                if let Ok(code) = code {
                    let text = format!(
                        "2FA code: {}\n\nA new connection has been established to your device with ID {}. The source IP address is {}.",
                        code,
                        Config::get_id(),
                        self.ip,
                    );
                    tokio::spawn(async move {
                        if let Err(err) =
                            crate::auth_2fa::send_2fa_code_to_telegram(&text, bot).await
                        {
                            log::error!("Failed to send 2fa code to telegram bot: {}", err);
                        }
                    });
                }
            });
            self.awaiting_2fa = true;
            self.send_login_error(crate::client::REQUIRE_2FA).await;
            // Keep the connection alive so the client can continue with 2FA.
            return true;
        }
        self.awaiting_2fa = false;
        // The later check also covers revocation while connection setup awaits.
        if !self.check_trusted_device().await {
            return false;
        }
        if let Some(keep_alive) = self.prepare_terminal_login_for_authorization().await {
            return keep_alive;
        }
        // Lifted here rather than below with the rest of authorization: a multiplexed tunnel
        // narrows it again for its own framing (`port_forward_mux::cap_packet_size`), so that
        // call has to come after this one, not before.
        self.stream.set_max_packet_length(usize::MAX);
        if !self.connect_port_forward_if_needed().await {
            return false;
        }
        if !self.check_trusted_device().await {
            return false;
        }
        self.lr.trusted_device_v2_token.clear();
        let (conn_type, auth_conn_type) = if self.file_transfer.is_some() {
            (1, AuthConnType::FileTransfer)
        } else if self.is_port_forward() {
            (2, AuthConnType::PortForward)
        } else if self.view_camera {
            (3, AuthConnType::ViewCamera)
        } else if self.terminal {
            (4, AuthConnType::Terminal)
        } else {
            (0, AuthConnType::Remote)
        };
        if auth_conn_type == AuthConnType::Remote && self.requested_disable_video() {
            self.disable_video = true;
        }
        let my_id = self.inner.id();
        // Unified single-control exclusivity and privacy mode admission under a single
        // PRIVACY_MODE -> AUTHED_CONNS lock order. Only strongly authenticated (non-Click)
        // video-remote sessions may learn active controller details or take over control
        // (silently for same-device reconnects, or with explicit `takeover_active_session == Yes`
        // for another device).
        let is_strong_auth = self.conn_audit_primary_auth != ConnAuditPrimaryAuth::Click;
        let takeover_intent = self.requested_takeover_active_session();
        let by_name =
            privacy_mode::sanitize_peer_field(&self.lr.my_name, privacy_mode::PEER_NAME_MAX_CHARS);
        let by_platform = privacy_mode::sanitize_peer_field(
            &self.lr.my_platform,
            privacy_mode::PEER_PLATFORM_MAX_CHARS,
        );
        #[cfg(target_os = "macos")]
        let prefer_adopt_orphan = !self.disable_video
            && is_strong_auth
            && self.privacy_mode
            && self.keyboard
            && Self::host_auto_privacy_on_incoming();
        #[cfg(not(target_os = "macos"))]
        let prefer_adopt_orphan = false;
        if auth_conn_type == AuthConnType::Remote {
            let pre_check = privacy_mode::admit_or_transfer_remote_session(
                my_id,
                &self.lr.my_id,
                self.disable_video,
                is_strong_auth,
                takeover_intent,
                prefer_adopt_orphan,
                false,
            );
            match pre_check {
                privacy_mode::RemoteSessionAdmission::RejectOccupied(payload) => {
                    self.send_login_error(payload.to_login_error()).await;
                    return false;
                }
                privacy_mode::RemoteSessionAdmission::RejectLegacyPrivacyOccupied => {
                    self.send_login_error(PRIVACY_MODE_OCCUPIED_LOGIN_ERROR)
                        .await;
                    return false;
                }
                privacy_mode::RemoteSessionAdmission::RejectUnauthorizedOccupied => {
                    self.send_login_error(REMOTE_OCCUPIED_UNAUTHORIZED_LOGIN_ERROR)
                        .await;
                    return false;
                }
                _ => {}
            }
        }
        self.authorized = true;
        self.unauthorized_id = None;
        // One-time means gone once it has let a peer in, not once that peer
        // leaves. This session's later logins come in on the password the
        // session remembers, so they are not affected.
        password::update_temporary_password();
        // Releases the budget `check_id_whitelist` charges against this address: only a peer
        // that got this far proved more than a self-reported id.
        self.clear_id_whitelist_failures();
        let register_video_qos = (auth_conn_type == AuthConnType::Remote && !self.disable_video)
            || auth_conn_type == AuthConnType::ViewCamera;
        self.authed_conn_id = Some(self::raii::AuthedConnID::new(
            my_id,
            auth_conn_type,
            register_video_qos,
            self.session_key(),
            self.tx_from_authed.clone(),
            self.lr.clone(),
        ));
        let mut privacy_taken_over_impl_key: Option<String> = None;
        if auth_conn_type == AuthConnType::Remote {
            let dispatch_evictions =
                |evict_superseded: Vec<mpsc::UnboundedSender<ipc::Data>>,
                 evict_taken_over: Vec<mpsc::UnboundedSender<ipc::Data>>| {
                    for sender in evict_superseded {
                        let _ = sender.send(ipc::Data::CloseSuperseded);
                    }
                    for sender in evict_taken_over {
                        let _ = sender.send(ipc::Data::CloseTakenOver {
                            by_name: by_name.clone(),
                            by_platform: by_platform.clone(),
                        });
                    }
                };
            match privacy_mode::admit_or_transfer_remote_session(
                my_id,
                &self.lr.my_id,
                self.disable_video,
                is_strong_auth,
                takeover_intent,
                prefer_adopt_orphan,
                true,
            ) {
                privacy_mode::RemoteSessionAdmission::AllowNormal => {}
                privacy_mode::RemoteSessionAdmission::Evict {
                    evict_superseded,
                    evict_taken_over,
                } => {
                    let taken_count = evict_taken_over.len();
                    let sup_count = evict_superseded.len();
                    dispatch_evictions(evict_superseded, evict_taken_over);
                    log::info!(
                        "#{} took exclusive desktop control (superseded={}, taken_over={})",
                        my_id,
                        sup_count,
                        taken_count
                    );
                }
                privacy_mode::RemoteSessionAdmission::TransferredPrivacy {
                    owner_id,
                    impl_key,
                    evict_superseded,
                    evict_taken_over,
                } => {
                    let taken_count = evict_taken_over.len();
                    dispatch_evictions(evict_superseded, evict_taken_over);
                    privacy_taken_over_impl_key = Some(impl_key);
                    log::info!(
                        "#{} atomically took over privacy mode from #{} (taken_over={})",
                        my_id,
                        owner_id,
                        taken_count
                    );
                }
                privacy_mode::RemoteSessionAdmission::AdoptedOrphanPrivacy {
                    owner_id,
                    impl_key,
                    evict_superseded,
                    evict_taken_over,
                } => {
                    dispatch_evictions(evict_superseded, evict_taken_over);
                    privacy_taken_over_impl_key = Some(impl_key);
                    log::info!(
                        "#{} adopted orphaned privacy mode from #{}",
                        my_id,
                        owner_id
                    );
                }
                privacy_mode::RemoteSessionAdmission::RejectOccupied(payload) => {
                    self.authed_conn_id = None;
                    self.authorized = false;
                    self.send_login_error(payload.to_login_error()).await;
                    return false;
                }
                privacy_mode::RemoteSessionAdmission::RejectLegacyPrivacyOccupied => {
                    self.authed_conn_id = None;
                    self.authorized = false;
                    self.send_login_error(PRIVACY_MODE_OCCUPIED_LOGIN_ERROR)
                        .await;
                    return false;
                }
                privacy_mode::RemoteSessionAdmission::RejectUnauthorizedOccupied => {
                    self.authed_conn_id = None;
                    self.authorized = false;
                    self.send_login_error(REMOTE_OCCUPIED_UNAUTHORIZED_LOGIN_ERROR)
                        .await;
                    return false;
                }
            }
        }
        if register_video_qos {
            #[cfg(target_os = "macos")]
            wake_macos_display_for_video_session();
            {
                let mut qos = video_service::VIDEO_QOS.lock().unwrap();
                qos.user_set_relay(self.inner.id(), self.is_relay);
                qos.user_video_ack_required(self.inner.id(), self.video_ack_required);
            }
            #[cfg(target_os = "macos")]
            if auth_conn_type == AuthConnType::Remote {
                sync_macos_retina_capture_state(true);
            }
        }
        if self.is_remote() && self.hot_swap_guard.is_none() {
            if let Some((swap_rx, swap_guard)) = crate::vibe_p2p::upgrade::register_controlled_hot_swap(
                &self.lr.my_id,
                self.lr.session_id,
                &self.hash.salt,
                &self.hash.challenge,
            ) {
                self.hot_swap_rx = Some(swap_rx);
                self.hot_swap_guard = Some(swap_guard);
            }
        }
        self.session_last_recv_time = SESSIONS
            .lock()
            .unwrap()
            .get(&self.session_key())
            .map(|s| s.last_recv_time.clone());
        self.normalize_conn_audit_auth_fields();
        let mut audit = json!({"peer": ((&self.lr.my_id, &self.lr.my_name)), "type": conn_type});
        if self.conn_audit_primary_auth != ConnAuditPrimaryAuth::None {
            audit["primary_auth"] = json!(self.conn_audit_primary_auth.as_i64());
        }
        if self.conn_audit_two_factor != ConnAuditTwoFactor::None {
            audit["two_factor"] = json!(self.conn_audit_two_factor.as_i64());
        }
        self.post_conn_audit(audit);
        #[allow(unused_mut)]
        let mut username = crate::platform::get_active_username();
        let mut res = LoginResponse::new();
        let mut pi = PeerInfo {
            username: username.clone(),
            version: VERSION.to_owned(),
            ..Default::default()
        };

        #[cfg(not(target_os = "android"))]
        {
            pi.hostname = crate::whoami_hostname();
            pi.platform = hbb_common::whoami::platform().to_string();
        }
        #[cfg(target_os = "android")]
        {
            pi.hostname = DEVICE_NAME.lock().unwrap().clone();
            pi.platform = "Android".into();
        }
        #[cfg(not(target_os = "ios"))]
        let mut platform_additions = serde_json::Map::new();
        #[cfg(target_os = "linux")]
        {
            if crate::platform::current_is_wayland() {
                platform_additions.insert("is_wayland".into(), json!(true));
            }
        }
        #[cfg(target_os = "windows")]
        {
            platform_additions.insert(
                "is_installed".into(),
                json!(crate::platform::is_installed()),
            );
            if crate::platform::is_installed() {
                platform_additions.extend(virtual_display_manager::get_platform_additions());
            }
            platform_additions.insert(
                "supported_privacy_mode_impl".into(),
                json!(privacy_mode::get_supported_privacy_mode_impl()),
            );
        }
        #[cfg(target_os = "macos")]
        {
            platform_additions.insert(
                "supported_privacy_mode_impl".into(),
                json!(privacy_mode::get_supported_privacy_mode_impl()),
            );
            let display_hidpi_flags: Vec<bool> = scrap::Display::all()
                .map(|displays| displays.iter().map(|d| d.backing_scale() > 1.0).collect())
                .unwrap_or_default();
            let has_retina_display = display_hidpi_flags.iter().any(|&v| v);
            platform_additions.insert("has_retina_display".into(), json!(has_retina_display));
            platform_additions.insert("display_hidpi_flags".into(), json!(display_hidpi_flags));
            platform_additions.insert("cursor_pixel_scale".into(), json!(2.0));
            platform_additions.extend(virtual_display_manager::get_platform_additions());
        }

        #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
        {
            let is_both_windows = cfg!(target_os = "windows")
                && self.lr.my_platform == hbb_common::whoami::Platform::Windows.to_string();
            #[cfg(feature = "unix-file-copy-paste")]
            let is_unix_and_peer_supported = crate::is_support_file_copy_paste(&self.lr.version);
            #[cfg(not(feature = "unix-file-copy-paste"))]
            let is_unix_and_peer_supported = false;
            let is_both_macos = cfg!(target_os = "macos")
                && self.lr.my_platform == hbb_common::whoami::Platform::MacOS.to_string();
            let is_peer_support_paste_if_macos =
                crate::is_support_file_paste_if_macos(&self.lr.version);
            let has_file_clipboard = is_both_windows
                || (is_unix_and_peer_supported
                    && (!is_both_macos || is_peer_support_paste_if_macos));
            platform_additions.insert("has_file_clipboard".into(), json!(has_file_clipboard));
        }

        #[cfg(any(target_os = "windows", target_os = "linux"))]
        {
            platform_additions.insert("support_view_camera".into(), json!(true));
        }
        #[cfg(target_os = "macos")]
        if camera::is_camera_supported() {
            platform_additions.insert("support_view_camera".into(), json!(true));
        }

        #[cfg(not(target_os = "ios"))]
        crate::vibe_p2p::tailscale::connect::insert_server_tailscale_platform_additions(
            &mut platform_additions,
        );

        #[cfg(not(target_os = "ios"))]
        if !platform_additions.is_empty() {
            pi.platform_additions = serde_json::to_string(&platform_additions).unwrap_or("".into());
        }

        if self.is_port_forward() {
            pi.features = Some(Features {
                port_forward_mux: self.port_forward_mux.is_some(),
                ..Default::default()
            })
            .into();
            let mut msg_out = Message::new();
            res.set_peer_info(pi);
            if !self.enroll_trusted_device(&mut res).await {
                return false;
            }
            msg_out.set_login_response(res);
            self.send(msg_out).await;
            return true;
        }
        #[cfg(target_os = "linux")]
        if self.is_remote() {
            let mut msg = "".to_string();
            #[cfg(feature = "drm")]
            if crate::platform::linux::drm_capture_enabled()
                && !crate::platform::linux::is_x11_for_drm()
            {
                super::drm_capturer::settle_unknown_availability().await;
            }
            // Refuse only while nothing can capture a Wayland greeter: the DRM path can.
            if crate::platform::linux::is_login_screen_wayland() && !drm_can_serve_login_screen() {
                msg = crate::client::LOGIN_SCREEN_WAYLAND.to_owned()
            } else {
                let dtype = crate::platform::linux::get_display_server();
                if dtype != crate::platform::linux::DISPLAY_SERVER_X11
                    && dtype != crate::platform::linux::DISPLAY_SERVER_WAYLAND
                {
                    msg = format!(
                        "Unsupported display server type \"{}\", x11 or wayland expected",
                        dtype
                    );
                }
            }
            if !msg.is_empty() {
                res.set_error(msg);
                let mut msg_out = Message::new();
                msg_out.set_login_response(res);
                self.send(msg_out).await;
                return true;
            }
        }
        #[allow(unused_mut)]
        let mut sas_enabled = false;
        #[cfg(windows)]
        if crate::platform::is_root() {
            sas_enabled = true;
        }
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if self.file_transfer.is_some() {
            if crate::platform::is_prelogin() {
                // }|| self.tx_to_cm.send(ipc::Data::Test).is_err() {
                username = "".to_owned();
            }
        }
        // Terminal feature is supported on desktop only
        #[allow(unused_mut)]
        let mut terminal = cfg!(not(any(target_os = "android", target_os = "ios")));
        #[cfg(target_os = "windows")]
        {
            terminal = terminal && portable_pty::win::check_support().is_ok();
        }
        pi.username = username;
        pi.sas_enabled = sas_enabled;
        pi.features = Some(Features {
            privacy_mode: privacy_mode::is_privacy_mode_supported(),
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            terminal,
            ..Default::default()
        })
        .into();

        let mut sub_service = false;
        #[allow(unused_mut)]
        let mut wait_session_id_confirm = false;
        #[cfg(windows)]
        if !self.terminal {
            self.handle_windows_specific_session(&mut pi, &mut wait_session_id_confirm);
        }
        if self.file_transfer.is_some() || self.terminal {
            res.set_peer_info(pi);
        } else if self.view_camera {
            let supported_encoding = scrap::codec::Encoder::supported_encoding();
            self.last_supported_encoding = Some(supported_encoding.clone());
            log::info!("peer info supported_encoding: {:?}", supported_encoding);
            pi.encoding = Some(supported_encoding).into();

            // On macOS this can block for up to 30s waiting on the camera permission prompt, so
            // keep it off the Tokio worker.
            #[cfg(target_os = "macos")]
            {
                pi.displays = tokio::task::spawn_blocking(camera::Cameras::all_info)
                    .await
                    .unwrap_or_else(|e| {
                        log::error!("camera all_info task panicked: {}", e);
                        Ok(Vec::new())
                    })
                    .unwrap_or_else(|e| {
                        log::error!("camera all_info error: {}", e);
                        Vec::new()
                    });
            }
            #[cfg(not(target_os = "macos"))]
            {
                pi.displays = camera::Cameras::all_info().unwrap_or(Vec::new());
            }
            pi.current_display = camera::PRIMARY_CAMERA_IDX as _;
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            {
                pi.resolutions = Some(SupportedResolutions {
                    resolutions: camera::Cameras::get_camera_resolution(
                        pi.current_display as usize,
                    )
                    .ok()
                    .into_iter()
                    .collect(),
                    ..Default::default()
                })
                .into();
            }
            res.set_peer_info(pi);
            self.update_codec_on_login();
        } else if self.disable_video {
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            {
                let logical_displays = crate::vibe_kvm::host::query_logical_displays();
                let (display_infos, primary_display_idx) =
                    crate::vibe_kvm::host::logical_displays_to_display_infos(&logical_displays);
                crate::vibe_kvm::host::register_connection(
                    self.inner.id(),
                    self.inner.clone(),
                    logical_displays,
                );
                crate::vibe_kvm::host::set_file_transfer_allowed(
                    self.inner.id(),
                    self.file_transfer_enabled(),
                );
                self.display_idx = primary_display_idx;
                pi.displays = display_infos;
                pi.current_display = self.display_idx as _;
            }
            res.set_peer_info(pi);
            sub_service = true;
        } else {
            let supported_encoding = scrap::codec::Encoder::supported_encoding();
            self.last_supported_encoding = Some(supported_encoding.clone());
            log::info!("peer info supported_encoding: {:?}", supported_encoding);
            pi.encoding = Some(supported_encoding).into();
            let select_screen_msg = super::display_service::is_inited_msg();

            try_activate_screen();

            #[cfg(target_os = "macos")]
            {
                let (image_quality, capture_scale_mode) = self
                    .options_in_login
                    .as_ref()
                    .map(|o| (Self::extract_image_quality(o), o.capture_scale_mode))
                    .unwrap_or((None, None));
                let (policy, prefer_1x_over_4k, prefer_1x_constrained) = video_service::VIDEO_QOS
                    .lock()
                    .unwrap()
                    .preview_macos_retina_capture_state(
                        image_quality,
                        capture_scale_mode,
                        self.is_relay,
                    );
                let _ = scrap::quartz::set_retina_capture_state_with_constrained(
                    policy,
                    prefer_1x_over_4k,
                    prefer_1x_constrained,
                );
            }

            let displays_on_login = match select_screen_msg {
                Some(msg_out) => {
                    super::display_service::update_get_sync_displays_on_login_with_msg(
                        self.send(msg_out),
                    )
                    .await
                }
                None => {
                    #[cfg(target_os = "macos")]
                    {
                        let (preferred_w, preferred_h) = self
                            .options_in_login
                            .as_ref()
                            .or(self.lr.option.as_ref())
                            .map(|o| (o.preferred_virtual_width, o.preferred_virtual_height))
                            .unwrap_or((None, None));
                        super::display_service::update_get_sync_displays_on_login_with_preferred(
                            preferred_w,
                            preferred_h,
                        )
                        .await
                    }
                    #[cfg(not(target_os = "macos"))]
                    {
                        super::display_service::update_get_sync_displays_on_login().await
                    }
                }
            };
            match displays_on_login {
                Err(err) => {
                    #[cfg(target_os = "macos")]
                    sync_macos_retina_capture_state(true);
                    res.set_error(format!("{}", err));
                }
                Ok((displays, primary_display_idx)) => {
                    // For compatibility with old versions, we need to send the displays to the peer.
                    // But the displays may be updated later, before creating the video capturer.
                    #[cfg(target_os = "macos")]
                    {
                        self.retina.set_displays(&displays);
                        // Refresh platform_additions after login display discovery in case a
                        // headless virtual display was created during update_get_sync_displays_on_login.
                        let display_hidpi_flags =
                            super::display_service::get_sync_display_hidpi_flags();
                        let has_retina_display = display_hidpi_flags.iter().any(|&v| v);
                        platform_additions
                            .insert("has_retina_display".into(), json!(has_retina_display));
                        platform_additions
                            .insert("display_hidpi_flags".into(), json!(display_hidpi_flags));
                        platform_additions
                            .extend(virtual_display_manager::get_platform_additions());
                        pi.platform_additions =
                            serde_json::to_string(&platform_additions).unwrap_or("".into());
                    }
                    // A separate primary lookup here could race with display hot-plug.
                    self.display_idx = primary_display_idx;
                    pi.displays = displays;
                    pi.current_display = self.display_idx as _;
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    {
                        pi.resolutions = Some(SupportedResolutions {
                            resolutions: pi
                                .displays
                                .get(self.display_idx)
                                .map(|d| crate::platform::resolutions(&d.name))
                                .unwrap_or(vec![]),
                            ..Default::default()
                        })
                        .into();
                    }
                    res.set_peer_info(pi);
                    sub_service = true;

                    #[cfg(target_os = "linux")]
                    {
                        // use rdp_input when uinput is not available in wayland. Ex: flatpak
                        if input_service::wayland_use_rdp_input() {
                            let _ = setup_rdp_input().await;
                        }
                    }
                }
            }
            self.on_remote_authorized();
        }
        if !self.enroll_trusted_device(&mut res).await {
            return false;
        }
        let mut msg_out = Message::new();
        msg_out.set_login_response(res);
        self.send(msg_out).await;
        #[cfg(target_os = "macos")]
        if self.authed_conn_type() == Some(AuthConnType::Remote) && !self.disable_video {
            self.lock_after_session_end = Self::host_auto_lock_on_disconnect();
        }
        self.update_scoped_login_options().await;
        if let Some((dir, show_hidden)) = self.file_transfer.clone() {
            self.keyboard = false;
            let is_existing_dir = !dir.is_empty() && std::path::Path::new(&dir).is_dir();
            #[cfg(target_os = "android")]
            let is_existing_dir = is_existing_dir || fs::android::is_path(std::path::Path::new(&dir));
            #[cfg(target_os = "android")]
            let is_allowed_dir =
                is_existing_dir && crate::common::is_peer_path_allowed_async(&dir, false).await;
            #[cfg(not(target_os = "android"))]
            let is_allowed_dir =
                is_existing_dir && crate::common::is_peer_path_allowed(&dir, false);
            #[cfg(target_os = "android")]
            if is_existing_dir && !is_allowed_dir {
                log::warn!(
                    "Use the default file-transfer location because access to the initial directory was denied: {}",
                    dir
                );
            }
            let dir = if is_allowed_dir { &dir } else { "" };
            if !wait_session_id_confirm {
                self.read_dir(dir, show_hidden);
            } else {
                self.delayed_read_dir = Some((dir.to_owned(), show_hidden));
            }
        } else if self.terminal {
            self.keyboard = false;
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            self.init_terminal_service().await;
        } else if self.view_camera {
            if !wait_session_id_confirm {
                self.try_sub_camera_displays();
            }
            self.keyboard = false;
            self.send_permission(Permission::Keyboard, false).await;
        } else if sub_service {
            if !wait_session_id_confirm {
                self.try_sub_monitor_services();
            }
            if let Some(impl_key) = privacy_taken_over_impl_key {
                self.send(crate::common::make_privacy_mode_msg(
                    back_notification::PrivacyModeState::PrvOnSucceeded,
                    impl_key,
                ))
                .await;
            } else {
                #[cfg(target_os = "macos")]
                if !wait_session_id_confirm
                    && !self.disable_video
                    && self.is_remote()
                    && self.privacy_mode
                    && self.keyboard
                    && !privacy_mode::is_in_privacy_mode()
                    && Self::host_auto_privacy_on_incoming()
                {
                    self.turn_on_privacy(privacy_mode::DEFAULT_PRIVACY_MODE_IMPL.to_owned())
                        .await;
                }
            }
            #[cfg(target_os = "macos")]
            if self.disable_video && self.peer_keyboard_enabled() {
                crate::vibe_desk_sync::on_host_peer_connected(
                    self.inner.id(),
                    self.inner.clone(),
                    &self.lr.my_name,
                );
            }
        }
        true
    }

    fn try_sub_camera_displays(&mut self) {
        if let Some(s) = self.server.upgrade() {
            let mut s = s.write().unwrap();

            s.try_add_primary_camera_service();
            s.add_camera_connection(self.inner.clone());
        }
    }

    #[inline]
    fn is_remote(&self) -> bool {
        self.file_transfer.is_none()
            && !self.is_port_forward()
            && !self.view_camera
            && !self.terminal
    }

    #[inline]
    fn is_port_forward(&self) -> bool {
        self.port_forward_socket.is_some() || self.port_forward_mux.is_some()
    }

    fn try_sub_monitor_services(&mut self) {
        let is_remote = self.is_remote();
        if is_remote && !self.services_subed {
            self.services_subed = true;
            if let Some(s) = self.server.upgrade() {
                let mut noperms = Vec::new();
                if self.disable_video || (!self.peer_keyboard_enabled() && !self.show_remote_cursor)
                {
                    noperms.push(NAME_CURSOR);
                }
                if self.disable_video || !self.show_remote_cursor {
                    noperms.push(NAME_POS);
                }
                if self.disable_video || !self.follow_remote_window {
                    noperms.push(NAME_WINDOW_FOCUS);
                }
                if !self.can_sub_clipboard_service() {
                    noperms.push(super::clipboard_service::NAME);
                }
                #[cfg(feature = "unix-file-copy-paste")]
                if !self.can_sub_file_clipboard_service() {
                    noperms.push(super::clipboard_service::FILE_NAME);
                }
                if !self.audio_enabled() {
                    noperms.push(super::audio_service::NAME);
                }
                let mut s = s.write().unwrap();
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                let _h = try_start_record_cursor_pos();
                self.auto_disconnect_timer = Self::get_auto_disconenct_timer();
                if self.disable_video {
                    s.add_kvm_monitor_connection(self.inner.clone(), &noperms);
                } else {
                    s.try_add_monitor_service(self.display_idx);
                    s.add_monitor_connection(self.inner.clone(), &noperms, self.display_idx);
                }
            }
        }
    }

    #[cfg(windows)]
    fn handle_windows_specific_session(
        &mut self,
        pi: &mut PeerInfo,
        wait_session_id_confirm: &mut bool,
    ) {
        let sessions = crate::platform::get_available_sessions(true);
        if let Some(current_sid) = crate::platform::get_current_process_session_id() {
            if crate::platform::is_installed()
                && crate::platform::is_share_rdp()
                && raii::AuthedConnID::non_port_forward_conn_count() == 1
                && sessions.len() > 1
                && sessions.iter().any(|e| e.sid == current_sid)
                && get_version_number(&self.lr.version) >= get_version_number("1.2.4")
            {
                pi.windows_sessions = Some(WindowsSessions {
                    sessions,
                    current_sid,
                    ..Default::default()
                })
                .into();
                *wait_session_id_confirm = true;
            }
        }
    }

    fn on_remote_authorized(&self) {
        self.update_codec_on_login();
        #[cfg(any(target_os = "windows", target_os = "linux"))]
        if config::option2bool(
            "allow-remove-wallpaper",
            &Config::get_option("allow-remove-wallpaper"),
        ) {
            // multi connections set once
            let mut wallpaper = WALLPAPER_REMOVER.lock().unwrap();
            if wallpaper.is_none() {
                match crate::platform::WallPaperRemover::new() {
                    Ok(remover) => {
                        *wallpaper = Some(remover);
                    }
                    Err(e) => {
                        log::info!("create wallpaper remover failed: {:?}", e);
                    }
                }
            }
        }
    }

    fn peer_keyboard_enabled(&self) -> bool {
        self.keyboard && !self.disable_keyboard
    }

    fn clipboard_enabled(&self) -> bool {
        self.clipboard && !self.disable_clipboard
    }

    #[inline]
    fn can_sub_clipboard_service(&self) -> bool {
        self.clipboard_enabled()
            && self.peer_keyboard_enabled()
            && crate::get_builtin_option(keys::OPTION_ONE_WAY_CLIPBOARD_REDIRECTION) != "Y"
    }

    fn audio_enabled(&self) -> bool {
        self.audio && !self.disable_audio && !self.disable_video
    }

    fn file_transfer_enabled(&self) -> bool {
        self.file && self.enable_file_transfer
    }

    #[cfg(feature = "unix-file-copy-paste")]
    fn can_sub_file_clipboard_service(&self) -> bool {
        self.clipboard_enabled()
            && self.file_transfer_enabled()
            && crate::get_builtin_option(keys::OPTION_ONE_WAY_FILE_TRANSFER) != "Y"
    }

    fn try_start_cm(&mut self, peer_id: String, name: String, authorized: bool) {
        self.send_to_cm(ipc::Data::Login {
            id: self.inner.id(),
            is_file_transfer: self.file_transfer.is_some(),
            is_view_camera: self.view_camera,
            is_terminal: self.terminal,
            port_forward: self.port_forward_address.clone(),
            peer_id,
            name,
            avatar: self.lr.avatar.clone(),
            authorized,
            keyboard: self.keyboard,
            clipboard: self.clipboard,
            audio: self.audio,
            file: self.file,
            file_transfer_enabled: self.file,
            restart: self.restart,
            recording: self.recording,
            block_input: self.block_input,
            privacy_mode: self.privacy_mode,
            from_switch: self.from_switch,
        });
    }

    #[inline]
    fn send_to_cm(&mut self, data: ipc::Data) {
        self.tx_to_cm.send(data).ok();
    }

    fn handle_port_forward_channel(&mut self, ch: PortForwardChannel) {
        let Some(mux) = self.port_forward_mux.as_mut() else {
            log::debug!("port forward channel frame on a non-multiplexed connection");
            return;
        };
        mux.handle(ch, || {
            Self::permission(keys::OPTION_ENABLE_TUNNEL, &self.control_permissions)
        });
    }

    #[inline]
    fn send_fs(&mut self, data: ipc::FS) {
        self.send_to_cm(ipc::Data::FS(data));
    }

    async fn send_login_error<T: std::string::ToString>(&mut self, err: T) {
        let mut msg_out = Message::new();
        let mut res = LoginResponse::new();
        res.set_error(err.to_string());
        res.trusted_device_v2_supported =
            self.lr.trusted_device_v2_supported && self.trusted_device.is_some();
        msg_out.set_login_response(res);
        self.send(msg_out).await;
    }

    #[inline]
    pub fn send_block_input_error(
        s: &Sender,
        state: back_notification::BlockInputState,
        details: String,
    ) {
        let mut misc = Misc::new();
        let mut back_notification = BackNotification {
            details,
            ..Default::default()
        };
        back_notification.set_block_input_state(state);
        misc.set_back_notification(back_notification);
        let mut msg_out = Message::new();
        msg_out.set_misc(misc);
        s.send((Instant::now(), Arc::new(msg_out))).ok();
    }

    #[inline]
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn input_mouse(
        &self,
        msg: MouseEvent,
        conn_id: i32,
        username: String,
        argb: u32,
        simulate: bool,
        show_cursor: bool,
    ) {
        self.tx_input
            .send(MessageInput::Mouse(InputMouse {
                msg,
                conn_id,
                username,
                argb,
                simulate,
                show_cursor,
            }))
            .ok();
    }

    #[inline]
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn input_pointer(&self, msg: PointerDeviceEvent, conn_id: i32) {
        self.tx_input
            .send(MessageInput::Pointer((msg, conn_id)))
            .ok();
    }

    #[inline]
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn input_key(&self, msg: KeyEvent, press: bool) {
        // to-do: if is the legacy mode, and the key is function key "LockScreen".
        // Switch to the primary display.
        self.tx_input.send(MessageInput::Key((msg, press))).ok();
    }

    // Auto Login: the password and Return the client would otherwise type itself, typed only if a
    // check right before finds the logon or lock screen.
    #[cfg(any(target_os = "windows", target_os = "macos"))]
    async fn type_auto_login_password(&self, password: String) {
        // A peer can send this at any rate, hence the throttled logs.
        let at_logon_screen = tokio::task::spawn_blocking(crate::platform::is_logon_screen)
            .await
            .unwrap_or_else(|e| {
                hbb_common::throttled_log!(
                    Duration::from_secs(60),
                    error,
                    "Failed to check the logon screen: {}",
                    e
                );
                false
            });
        if !at_logon_screen {
            hbb_common::throttled_log!(
                Duration::from_secs(60),
                info,
                "Auto login dropped, not at the logon or lock screen"
            );
            return;
        }
        let mut key_event = KeyEvent::new();
        key_event.mode = KeyboardMode::Legacy.into();
        key_event.press = true;
        key_event.set_seq(password);
        self.input_key(key_event.clone(), false);
        key_event.set_control_key(ControlKey::Return);
        CLICK_TIME.store(get_time(), Ordering::SeqCst);
        MOUSE_MOVE_TIME.store(get_time(), Ordering::SeqCst);
        self.input_key(key_event, true);
    }

    fn verify_h1(&self, h1: &[u8]) -> bool {
        let mut hasher2 = Sha256::new();
        hasher2.update(h1);
        hasher2.update(self.hash.challenge.as_bytes());
        // A normal `==` on slices may short-circuit on the first mismatch, which can leak how many leading
        // bytes matched via timing. In typical remote scenarios this is difficult to exploit due to network
        // jitter, changing challenges, and login attempt throttling, but a constant-time comparison here is
        // low-cost defensive programming.
        constant_time_eq(&hasher2.finalize()[..], &self.lr.password[..])
    }

    fn validate_password_plain(&self, password: &str) -> bool {
        if password.is_empty() {
            return false;
        }

        let mut hasher = Sha256::new();
        hasher.update(password.as_bytes());
        hasher.update(self.hash.salt.as_bytes());
        let h1_plain = hasher.finalize();
        self.verify_h1(&h1_plain[..])
    }

    fn validate_password_storage(&self, storage: &str) -> bool {
        if storage.is_empty() {
            return false;
        }

        // Use strict decode success to detect hashed storage.
        // If decode fails, treat as legacy plaintext storage for compatibility.
        if let Some(h1) = decode_permanent_password_h1_from_storage(storage) {
            return self.verify_h1(&h1[..]);
        }

        // Legacy plaintext storage path.
        self.validate_password_plain(storage)
    }

    fn validate_preset_password_storage(&self, storage: &str, salt: &str) -> bool {
        if salt.is_empty() {
            return self.validate_password_plain(storage);
        }
        let Some(h1) = decode_preset_password_h1_from_storage(storage) else {
            return false;
        };
        self.verify_h1(&h1[..])
    }

    // This is coarse brute-force protection for the current temporary password value.
    // We only care whether the active temporary password itself was presented correctly,
    // not whether later authorization steps succeed. A successful temporary-password
    // match clears this state immediately, and the counter also resets whenever the
    // temporary password changes or is rotated.
    fn check_update_temporary_password(&self, temporary_password_success: bool) {
        const MAX_CONSECUTIVE_FAILURES: i32 = 10;
        #[derive(Default)]
        struct State {
            password: String,
            failures: i32,
        }
        lazy_static::lazy_static! {
            static ref TEMPORARY_PASSWORD_FAILURES: Mutex<State> =
                Mutex::new(State::default());
        }

        if !password::temporary_enabled() {
            return;
        }

        let mut state = TEMPORARY_PASSWORD_FAILURES.lock().unwrap();
        let current_password = password::temporary_password();
        if current_password.is_empty() {
            return;
        }
        if state.password != current_password {
            state.password = current_password;
            state.failures = 0;
        }

        if temporary_password_success {
            state.failures = 0;
            return;
        }
        state.failures += 1;

        if state.failures < MAX_CONSECUTIVE_FAILURES {
            return;
        }

        password::update_temporary_password();
        let new_password = password::temporary_password();
        log::warn!(
            "Temporary password rotated after too many consecutive wrong attempts: failures={}, ip={}",
            state.failures,
            self.ip,
        );
        state.password = new_password;
        state.failures = 0;
    }

    fn validate_password(&mut self, allow_permanent_password: bool) -> bool {
        if password::temporary_enabled() {
            let password = password::temporary_password();
            if self.validate_password_plain(&password) {
                self.set_conn_audit_primary_auth(ConnAuditPrimaryAuth::TemporaryPassword);
                raii::AuthedConnID::update_or_insert_session(
                    self.session_key(),
                    Some(password),
                    Some(false),
                );
                self.check_update_temporary_password(true);
                return true;
            }
        }
        if password::permanent_enabled() || allow_permanent_password {
            let print_fallback = || {
                if allow_permanent_password && !password::permanent_enabled() {
                    log::info!("Permanent password accepted via logon-screen fallback");
                }
            };
            // Strictly check storage usability before auth so malformed encrypted/hash storage
            // cannot fall back to being accepted as legacy plaintext.
            let (local_storage, local_salt) =
                Config::get_local_permanent_password_storage_and_salt();
            if !local_storage.is_empty() {
                if local_permanent_password_storage_is_usable_for_auth(&local_storage, &local_salt)
                    && self.validate_password_storage(&local_storage)
                {
                    self.set_conn_audit_primary_auth(ConnAuditPrimaryAuth::PermanentPassword);
                    print_fallback();
                    return true;
                }
            } else {
                let (hard, salt) = Config::get_preset_password_storage_and_salt();
                if preset_permanent_password_storage_is_usable_for_auth(&hard, &salt)
                    && self.validate_preset_password_storage(&hard, &salt)
                {
                    self.set_conn_audit_primary_auth(ConnAuditPrimaryAuth::PermanentPassword);
                    print_fallback();
                    return true;
                }
            }
        }
        false
    }

    fn is_recent_session(&mut self, tfa: bool) -> bool {
        SESSIONS
            .lock()
            .unwrap()
            .retain(|_, s| s.last_recv_time.lock().unwrap().elapsed() < SESSION_TIMEOUT);
        let session = SESSIONS
            .lock()
            .unwrap()
            .get(&self.session_key())
            .map(|s| s.to_owned());
        // last_recv_time is a mutex variable shared with connection, can be updated lively.
        if let Some(session) = session {
            if !self.lr.password.is_empty()
                && (tfa && session.tfa
                    || !tfa && self.validate_password_plain(&session.random_password))
            {
                if tfa {
                    self.set_conn_audit_two_factor(ConnAuditTwoFactor::Totp);
                } else {
                    self.set_conn_audit_primary_auth(ConnAuditPrimaryAuth::TemporaryPassword);
                }
                log::info!("is recent session");
                return true;
            }
        }
        false
    }

    #[inline]
    pub fn is_permission_enabled_locally(enable_prefix_option: &str) -> bool {
        #[cfg(feature = "flutter")]
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        {
            let access_mode = Config::get_option("access-mode");
            if access_mode == "full" {
                return true;
            } else if access_mode == "view" {
                return false;
            }
        }
        config::option2bool(
            enable_prefix_option,
            &Config::get_option(enable_prefix_option),
        )
    }

    fn permission(
        enable_prefix_option: &str,
        control_permissions: &Option<ControlPermissions>,
    ) -> bool {
        use hbb_common::rendezvous_proto::control_permissions::Permission;
        if let Some(control_permissions) = control_permissions {
            let permission = match enable_prefix_option {
                keys::OPTION_ENABLE_KEYBOARD => Some(Permission::keyboard),
                keys::OPTION_ENABLE_REMOTE_PRINTER => Some(Permission::remote_printer),
                keys::OPTION_ENABLE_CLIPBOARD => Some(Permission::clipboard),
                keys::OPTION_ENABLE_FILE_TRANSFER => Some(Permission::file),
                keys::OPTION_ENABLE_AUDIO => Some(Permission::audio),
                keys::OPTION_ENABLE_CAMERA => Some(Permission::camera),
                keys::OPTION_ENABLE_TERMINAL => Some(Permission::terminal),
                keys::OPTION_ENABLE_TUNNEL => Some(Permission::tunnel),
                keys::OPTION_ENABLE_REMOTE_RESTART => Some(Permission::restart),
                keys::OPTION_ENABLE_RECORD_SESSION => Some(Permission::recording),
                keys::OPTION_ENABLE_BLOCK_INPUT => Some(Permission::block_input),
                keys::OPTION_ENABLE_PRIVACY_MODE => Some(Permission::privacy_mode),
                _ => None,
            };
            if let Some(permission) = permission {
                if let Some(enabled) =
                    crate::get_control_permission(control_permissions.permissions, permission)
                {
                    return enabled;
                }
            }
        }
        Self::is_permission_enabled_locally(enable_prefix_option)
    }

    fn update_codec_on_login(&self) {
        use scrap::codec::{Encoder, EncodingUpdate::*};
        if let Some(o) = self.lr.clone().option.as_ref() {
            if let Some(q) = o.supported_decoding.clone().take() {
                Encoder::update(Update(self.inner.id(), q));
            } else {
                Encoder::update(NewOnlyVP9(self.inner.id()));
            }
        } else {
            Encoder::update(NewOnlyVP9(self.inner.id()));
        }
    }

    fn reset_session_scope_for_login(&mut self) {
        self.file_transfer = None;
        self.view_camera = false;
        self.terminal = false;
        self.disable_video = false;
        self.port_forward_address.clear();
        self.terminal_persistent = false;
    }

    // Approval and whitelist decisions must stay bound to the same controller identity and
    // session scope across authentication retries.
    fn login_scope_digest(lr: &LoginRequest) -> [u8; 32] {
        let mut hasher = Sha256::new();
        // Length-prefixed so adjacent fields cannot alias.
        let mut push = |bytes: &[u8]| {
            hasher.update((bytes.len() as u64).to_le_bytes());
            hasher.update(bytes);
        };
        push(lr.my_id.as_bytes());
        // Payloads are destructured exhaustively: a new field fails to compile until it is
        // either latched here or deliberately ignored.
        match lr.union.as_ref() {
            Some(login_request::Union::FileTransfer(ft)) => {
                let FileTransfer {
                    dir,
                    show_hidden,
                    special_fields: _,
                } = ft;
                push(b"file_transfer");
                push(dir.as_bytes());
                push(&[*show_hidden as u8]);
            }
            Some(login_request::Union::ViewCamera(vc)) => {
                let ViewCamera { special_fields: _ } = vc;
                push(b"view_camera");
            }
            Some(login_request::Union::Terminal(t)) => {
                let Terminal {
                    service_id,
                    special_fields: _,
                } = t;
                push(b"terminal");
                push(service_id.as_bytes());
            }
            Some(login_request::Union::PortForward(pf)) => {
                let PortForward {
                    host,
                    port,
                    multiplex,
                    special_fields: _,
                } = pf;
                push(b"port_forward");
                push(host.as_bytes());
                push(&port.to_le_bytes());
                push(&[*multiplex as u8]);
            }
            // Variants this build does not know execute as remote, so they latch as remote.
            None | Some(_) => push(b"remote"),
        }
        hasher.finalize().into()
    }

    // Logging only; security decisions compare digests.
    fn login_scope_kind(lr: &LoginRequest) -> &'static str {
        match lr.union.as_ref() {
            Some(login_request::Union::FileTransfer(_)) => "file_transfer",
            Some(login_request::Union::ViewCamera(_)) => "view_camera",
            Some(login_request::Union::Terminal(_)) => "terminal",
            Some(login_request::Union::PortForward(_)) => "port_forward",
            _ => "remote",
        }
    }

    async fn check_login_scope(&mut self, lr: &LoginRequest) -> bool {
        let requested = Self::login_scope_digest(lr);
        match self.login_scope {
            Some(initial) if initial != requested => {
                // self.lr still holds the first accepted request, whose scope is the latched one.
                log::warn!(
                    "Rejected login scope change: conn_id={}, initial={}, requested={}",
                    self.inner.id(),
                    Self::login_scope_kind(&self.lr),
                    Self::login_scope_kind(lr),
                );
                self.send_login_error("Connection not allowed").await;
                false
            }
            Some(_) => true,
            None => {
                self.login_scope = Some(requested);
                true
            }
        }
    }

    async fn handle_login_request_without_validation(&mut self, lr: &LoginRequest) {
        self.lr = lr.clone();
        self.peer_argb = crate::str2color(&format!("{}{}", &lr.my_id, &lr.my_platform), 0xff);
        if let Some(o) = lr.option.as_ref() {
            self.options_in_login = Some(o.clone());
        }
        self.video_ack_required = lr.video_ack_required;
        video_service::VIDEO_QOS
            .lock()
            .unwrap()
            .user_video_ack_required(self.inner.id(), self.video_ack_required);
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn try_start_cm_ipc(&mut self) {
        if let Some(p) = self.start_cm_ipc_para.take() {
            tokio::spawn(async move {
                #[cfg(windows)]
                let tx_from_cm_clone = p.tx_from_cm.clone();
                if let Err(err) = start_ipc(p.rx_to_cm, p.tx_from_cm).await {
                    log::warn!("ipc to connection manager exit: {}", err);
                    // https://github.com/rustdesk/rustdesk-server-pro/discussions/382#discussioncomment-10525725, cm may start failed
                    #[cfg(windows)]
                    if !crate::platform::is_prelogin()
                        && !err.to_string().contains(crate::platform::EXPLORER_EXE)
                        && !crate::hbbs_http::sync::is_pro()
                    {
                        allow_err!(tx_from_cm_clone.send(Data::CmErr(err.to_string())));
                    }
                }
            });
            #[cfg(all(windows, feature = "flutter"))]
            std::thread::spawn(move || {
                if crate::is_server() && !crate::check_process("--tray", false) {
                    crate::platform::run_as_user(vec!["--tray"]).ok();
                }
            });
        }
    }

    async fn on_message(&mut self, msg: Message) -> bool {
        if let Some(message::Union::Misc(misc)) = &msg.union {
            // Move the CloseReason forward, as this message needs to be received when unauthorized, especially for kcp.
            if let Some(misc::Union::CloseReason(s)) = &misc.union {
                log::info!("receive close reason: {}", s);
                self.on_close("Peer close", true).await;
                raii::AuthedConnID::check_remove_session(self.inner.id(), self.session_key());
                return false;
            }
        }
        if self.authorized {
            if matches!(msg.union.as_ref(), Some(message::Union::LoginRequest(_))) {
                return true;
            }
            if let Some(message) = self.authorized_scope_violation(&msg) {
                return self.handle_authorized_scope_violation(message).await;
            }
        }
        // After handling CloseReason messages, proceed to process other message types
        if let Some(message::Union::LoginRequest(lr)) = msg.union {
            if !self.check_login_scope(&lr).await {
                return false;
            }
            self.awaiting_2fa = false;
            self.trusted_device = None;
            if !self.authorized {
                self.require_2fa = crate::auth_2fa::get_2fa(None);
            }
            self.handle_login_request_without_validation(&lr).await;
            if self.authorized {
                return true;
            }
            self.reset_session_scope_for_login();
            if !self.check_id_whitelist().await {
                return false;
            }
            match lr.union {
                Some(login_request::Union::FileTransfer(ft)) => {
                    if !Self::permission(
                        keys::OPTION_ENABLE_FILE_TRANSFER,
                        &self.control_permissions,
                    ) {
                        self.send_login_error("No permission of file transfer")
                            .await;
                        sleep(1.).await;
                        return false;
                    }
                    self.file_transfer = Some((ft.dir, ft.show_hidden));
                }
                Some(login_request::Union::ViewCamera(_vc)) => {
                    if !Self::permission(keys::OPTION_ENABLE_CAMERA, &self.control_permissions) {
                        self.send_login_error("No permission of viewing camera")
                            .await;
                        sleep(1.).await;
                        return false;
                    }
                    self.view_camera = true;
                }
                Some(login_request::Union::Terminal(terminal)) => {
                    if !Self::permission(keys::OPTION_ENABLE_TERMINAL, &self.control_permissions) {
                        self.send_login_error("No permission of terminal").await;
                        sleep(1.).await;
                        return false;
                    }
                    #[cfg(target_os = "windows")]
                    if !lr.os_login.username.is_empty() && !crate::platform::is_installed() {
                        self.send_login_error("Supported only in the installed version.")
                            .await;
                        sleep(1.).await;
                        return false;
                    }

                    self.terminal = true;
                    if let Some(o) = self.options_in_login.as_ref() {
                        self.terminal_persistent =
                            o.terminal_persistent.enum_value() == Ok(BoolOption::Yes);
                    }
                    self.terminal_service_id = terminal.service_id;
                }
                Some(login_request::Union::PortForward(mut pf)) => {
                    if !Self::permission(keys::OPTION_ENABLE_TUNNEL, &self.control_permissions) {
                        self.send_login_error("No permission of IP tunneling").await;
                        sleep(1.).await;
                        return false;
                    }
                    let (addr, _is_rdp) = Self::normalize_port_forward_target(&mut pf);
                    self.port_forward_address = addr;
                }
                _ => {}
            }

            self.stream.set_send_timeout(
                if self.file_transfer.is_some()
                    || self.terminal
                    || matches!(self.lr.union, Some(login_request::Union::PortForward(_)))
                {
                    SEND_TIMEOUT_OTHER
                } else {
                    SEND_TIMEOUT_VIDEO
                },
            );

            if !crate::common::is_direct_ip_access(&lr.username) && lr.username != Config::get_id()
            {
                self.send_login_error(crate::client::LOGIN_MSG_OFFLINE)
                    .await;
                return false;
            }

            #[cfg(target_os = "windows")]
            if self.terminal
                && lr.os_login.username.trim().is_empty()
                && crate::platform::is_prelogin()
            {
                self.send_login_error(
                    "No active console user logged on, please connect and logon first.",
                )
                .await;
                sleep(1.).await;
                return false;
            }

            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            if !should_use_terminal_os_login_scope(self.terminal, &lr.os_login.username) {
                self.try_start_cm_ipc();
            }

            // https://github.com/rustdesk/rustdesk-server-pro/discussions/646
            // `is_logon` is used to check login with `OPTION_ALLOW_LOGON_SCREEN_PASSWORD` == "Y".
            // `is_logon_ui()` is a fallback for logon UI detection on Windows.
            #[cfg(target_os = "windows")]
            let is_logon = || {
                crate::platform::is_prelogin() || crate::platform::is_locked() || {
                    match crate::platform::is_logon_ui() {
                        Ok(result) => result,
                        Err(e) => {
                            log::error!("Failed to detect logon UI: {:?}", e);
                            false
                        }
                    }
                }
            };
            #[cfg(any(target_os = "linux", target_os = "macos"))]
            let is_logon = || crate::platform::is_prelogin() || crate::platform::is_locked();
            #[cfg(any(target_os = "android", target_os = "ios"))]
            let is_logon = || crate::platform::is_prelogin();

            let allow_logon_screen_password =
                crate::get_builtin_option(keys::OPTION_ALLOW_LOGON_SCREEN_PASSWORD) == "Y"
                    && is_logon();
            let is_remote_login = self.is_remote() && self.port_forward_address.is_empty();
            let suppress_unauthed_cm_for_privacy =
                is_remote_login && privacy_mode::is_in_privacy_mode();

            if !(password::approve_mode() == ApproveMode::Click && !allow_logon_screen_password) {
                if let Some(vr_ticket) = crate::vibe_auth::decode_connect_ticket(&lr.password) {
                    let (failure, res) = self.check_failure(0).await;
                    if !res {
                        return true;
                    }
                    let verified = self.stream.is_secured()
                        && !crate::common::is_direct_ip_access(&lr.username)
                        && crate::vibe_auth::verify_connect_ticket(
                            &vr_ticket,
                            &lr.my_id,
                            &Config::get_id(),
                        )
                        .await;
                    if !verified {
                        self.update_failure_with_scope(failure, false, 0, FailureScope::Default);
                        self.send_login_error(crate::client::LOGIN_MSG_PASSWORD_WRONG)
                            .await;
                        if !suppress_unauthed_cm_for_privacy {
                            self.try_start_cm(lr.my_id, lr.my_name, false);
                        }
                    } else {
                        self.update_failure_with_scope(failure, true, 0, FailureScope::Default);
                        self.set_conn_audit_primary_auth(ConnAuditPrimaryAuth::SameAccountTicket);
                        if !self.send_logon_response_and_keep_alive().await {
                            return false;
                        }
                        self.try_start_cm(lr.my_id, lr.my_name, self.authorized);
                    }
                    return true;
                }
            }

            if (password::approve_mode() == ApproveMode::Click && !allow_logon_screen_password)
                || password::approve_mode() == ApproveMode::Both && !password::has_valid_password()
            {
                if should_reject_unauthed_click_approve_in_privacy_mode(
                    is_remote_login,
                    privacy_mode::is_in_privacy_mode(),
                    password::approve_mode(),
                    allow_logon_screen_password,
                    password::has_valid_password(),
                ) {
                    self.send_login_error(PRIVACY_MODE_OCCUPIED_LOGIN_ERROR)
                        .await;
                    return false;
                }
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                if should_use_terminal_os_login_scope(self.terminal, &lr.os_login.username) {
                    if let Some(keep_alive) = self.prepare_terminal_login_for_authorization().await
                    {
                        return keep_alive;
                    }
                }
                self.try_start_cm(lr.my_id, lr.my_name, false);
                if hbb_common::get_version_number(&lr.version)
                    >= hbb_common::get_version_number("1.2.0")
                {
                    self.send_login_error(crate::client::LOGIN_MSG_NO_PASSWORD_ACCESS)
                        .await;
                }
                return true;
            } else if self.is_recent_session(false) {
                if !self.send_logon_response_and_keep_alive().await {
                    return false;
                }
                self.try_start_cm(lr.my_id.clone(), lr.my_name.clone(), self.authorized);
            } else if lr.password.is_empty() {
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                if should_use_terminal_os_login_scope(self.terminal, &lr.os_login.username) {
                    if let Some(keep_alive) = self.prepare_terminal_login_for_authorization().await
                    {
                        return keep_alive;
                    }
                }
                if !suppress_unauthed_cm_for_privacy {
                    self.try_start_cm(lr.my_id, lr.my_name, false);
                }
            } else {
                let (failure, res) = self.check_failure(0).await;
                if !res {
                    return true;
                }
                if !self.validate_password(allow_logon_screen_password) {
                    self.update_failure_with_scope(failure, false, 0, FailureScope::Default);
                    self.check_update_temporary_password(false);
                    self.send_login_error(crate::client::LOGIN_MSG_PASSWORD_WRONG)
                        .await;
                    if !suppress_unauthed_cm_for_privacy {
                        self.try_start_cm(lr.my_id, lr.my_name, false);
                    }
                } else {
                    self.update_failure_with_scope(failure, true, 0, FailureScope::Default);
                    if !self.begin_trusted_device().await {
                        return false;
                    }
                    if !self.send_logon_response_and_keep_alive().await {
                        return false;
                    }
                    self.try_start_cm(lr.my_id, lr.my_name, self.authorized);
                }
            }
        } else if let Some(message::Union::Auth2fa(tfa)) = msg.union {
            // A 2FA response may arrive after click authorization has completed.
            // Ignore it unless this connection is still waiting for the response.
            if !self.awaiting_2fa {
                return true;
            }
            let (failure, res) = self.check_failure(1).await;
            if !res {
                return true;
            }
            if let Some(totp) = self.require_2fa.as_ref() {
                if let Ok(res) = totp.check_current(&tfa.code) {
                    if res {
                        self.update_failure(failure, true, 1);
                        self.require_2fa.take();
                        self.set_conn_audit_two_factor(ConnAuditTwoFactor::Totp);
                        if let Some(attempt) = self.trusted_device.as_mut() {
                            attempt.enroll = tfa.trust_this_device;
                        }
                        raii::AuthedConnID::set_session_2fa(self.session_key());
                        if !self.send_logon_response_and_keep_alive().await {
                            return false;
                        }
                        self.try_start_cm(
                            self.lr.my_id.to_owned(),
                            self.lr.my_name.to_owned(),
                            self.authorized,
                        );
                    } else {
                        self.update_failure(failure, false, 1);
                        self.send_login_error(crate::client::LOGIN_MSG_2FA_WRONG)
                            .await;
                    }
                }
            }
        } else if let Some(message::Union::TestDelay(t)) = msg.union {
            if t.from_client {
                let mut msg_out = Message::new();
                msg_out.set_test_delay(t);
                self.inner.send(msg_out.into());
            } else if t.time >= 0 {
                if let Some(tm) = self.last_test_delay {
                    if self.pending_test_delay_id.is_none()
                        || self.pending_test_delay_id == Some(t.time)
                    {
                        self.last_test_delay = None;
                        self.pending_test_delay_id = None;
                        let new_delay = tm.elapsed().as_millis() as u32;
                        if !self.disable_video {
                            video_service::VIDEO_QOS
                                .lock()
                                .unwrap()
                                .user_network_delay(self.inner.id(), new_delay);
                        }
                        self.network_delay = new_delay;
                    }
                }
            }
        } else if let Some(message::Union::SwitchSidesResponse(_s)) = msg.union {
            #[cfg(feature = "flutter")]
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            if let Some(lr) = _s.lr.clone().take() {
                SWITCH_SIDES_UUID
                    .lock()
                    .unwrap()
                    .retain(|_, v| v.0.elapsed() < SWITCH_SIDES_UUID_TTL);
                let uuid_old = SWITCH_SIDES_UUID.lock().unwrap().remove(&lr.my_id);
                if let Ok(uuid) = uuid::Uuid::from_slice(_s.uuid.to_vec().as_ref()) {
                    if let Some((_instant, uuid_old)) = uuid_old {
                        if uuid == uuid_old {
                            if lr.union.is_some() {
                                log::warn!(
                                    "Rejected switch sides response for non-remote-desktop session; closing connection"
                                );
                                self.send_login_error("Connection not allowed").await;
                                return false;
                            }
                            self.reset_session_scope_for_login();
                            self.handle_login_request_without_validation(&lr).await;
                            // Switching sides authorizes without a password, so it must not bypass
                            // the whitelist, which can be a locked policy pushed by the server.
                            if !self.check_id_whitelist().await {
                                return false;
                            }
                            self.from_switch = true;
                            self.trusted_device = None;
                            self.set_conn_audit_primary_auth(ConnAuditPrimaryAuth::SwitchSides);
                            if !self.send_logon_response_and_keep_alive().await {
                                return false;
                            }
                            self.try_start_cm(
                                lr.my_id.clone(),
                                lr.my_name.clone(),
                                self.authorized,
                            );
                            #[cfg(not(any(target_os = "android", target_os = "ios")))]
                            self.try_start_cm_ipc();
                        }
                    }
                }
            }
        } else if self.authorized {
            if self.port_forward_socket.is_some() {
                return true;
            }
            match msg.union {
                #[allow(unused_mut)]
                Some(message::Union::MouseEvent(mut me)) => {
                    if self.is_authed_view_camera_conn() {
                        return true;
                    }
                    #[cfg(target_os = "android")]
                    if !self.peer_keyboard_enabled() {
                        self.update_auto_disconnect_timer();
                        return true;
                    }
                    #[cfg(any(target_os = "android", target_os = "ios"))]
                    if let Err(e) = call_main_service_pointer_input("mouse", me.mask, me.x, me.y) {
                        log::debug!("call_main_service_pointer_input fail:{}", e);
                    }
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    if self.peer_keyboard_enabled() {
                        if is_left_up(&me) {
                            CLICK_TIME.store(get_time(), Ordering::SeqCst);
                        } else {
                            MOUSE_MOVE_TIME.store(get_time(), Ordering::SeqCst);
                        }
                        #[cfg(target_os = "macos")]
                        {
                            let raw_x = me.x;
                            let raw_y = me.y;
                            self.retina.on_mouse_event(&mut me, self.display_idx);
                            if self.retina.is_mouse_move_out_of_logical_bounds(&me) {
                                hbb_common::throttled_log!(
                                    std::time::Duration::from_secs(5),
                                    warn,
                                    "macos input: MouseEvent MOVE outside logical display bounds (conn_id={}, display_idx={}, raw=({},{}), scaled=({},{}), displays={})",
                                    self.inner.id(),
                                    self.display_idx,
                                    raw_x,
                                    raw_y,
                                    me.x,
                                    me.y,
                                    self.retina.displays.len(),
                                );
                            }
                        }
                        self.input_mouse(
                            me,
                            self.inner.id(),
                            self.lr.my_name.clone(),
                            self.peer_argb,
                            true,
                            self.show_my_cursor,
                        );
                    } else if self.show_my_cursor {
                        #[cfg(target_os = "macos")]
                        self.retina.on_mouse_event(&mut me, self.display_idx);
                        self.input_mouse(
                            me,
                            self.inner.id(),
                            self.lr.my_name.clone(),
                            self.peer_argb,
                            false,
                            true,
                        );
                    } else if should_warn_dropped_mouse_event(
                        self.peer_keyboard_enabled(),
                        self.show_my_cursor,
                    ) {
                        hbb_common::throttled_log!(
                            std::time::Duration::from_secs(5),
                            warn,
                            "input: dropped MouseEvent due to disabled keyboard/mouse permission (conn_id={}, evt_type={}, keyboard={}, disable_keyboard={})",
                            self.inner.id(),
                            me.mask & crate::input::MOUSE_TYPE_MASK,
                            self.keyboard,
                            self.disable_keyboard,
                        );
                    }
                    self.update_auto_disconnect_timer();
                }
                Some(message::Union::PointerDeviceEvent(pde)) => {
                    if self.is_authed_view_camera_conn() {
                        return true;
                    }
                    #[cfg(target_os = "android")]
                    if !self.peer_keyboard_enabled() {
                        self.update_auto_disconnect_timer();
                        return true;
                    }
                    #[cfg(any(target_os = "android", target_os = "ios"))]
                    if let Err(e) = match pde.union {
                        Some(pointer_device_event::Union::TouchEvent(touch)) => match touch.union {
                            Some(touch_event::Union::PanStart(pan_start)) => {
                                call_main_service_pointer_input(
                                    "touch",
                                    4,
                                    pan_start.x,
                                    pan_start.y,
                                )
                            }
                            Some(touch_event::Union::PanUpdate(pan_update)) => {
                                call_main_service_pointer_input(
                                    "touch",
                                    5,
                                    pan_update.x,
                                    pan_update.y,
                                )
                            }
                            Some(touch_event::Union::PanEnd(pan_end)) => {
                                call_main_service_pointer_input("touch", 6, pan_end.x, pan_end.y)
                            }
                            _ => Ok(()),
                        },
                        _ => Ok(()),
                    } {
                        log::debug!("call_main_service_pointer_input fail:{}", e);
                    }
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    if self.peer_keyboard_enabled() {
                        MOUSE_MOVE_TIME.store(get_time(), Ordering::SeqCst);
                        self.input_pointer(pde, self.inner.id());
                    }
                    self.update_auto_disconnect_timer();
                }
                #[cfg(any(target_os = "ios"))]
                Some(message::Union::KeyEvent(..)) => {}
                #[cfg(any(target_os = "android"))]
                Some(message::Union::KeyEvent(mut me)) => {
                    if self.is_authed_view_camera_conn() {
                        return true;
                    }
                    if !self.peer_keyboard_enabled() {
                        return true;
                    }
                    let key = match me.mode.enum_value() {
                        Ok(KeyboardMode::Map) => {
                            Some(crate::keyboard::keycode_to_rdev_key(me.chr()))
                        }
                        Ok(KeyboardMode::Translate) => {
                            if let Some(key_event::Union::Chr(code)) = me.union {
                                Some(crate::keyboard::keycode_to_rdev_key(code & 0x0000FFFF))
                            } else {
                                None
                            }
                        }
                        _ => None,
                    }
                    .filter(crate::keyboard::is_modifier);

                    let is_press =
                        (me.press || me.down) && !(crate::is_modifier(&me) || key.is_some());

                    if let Some(key) = key {
                        if is_press {
                            self.pressed_modifiers.insert(key);
                        } else {
                            self.pressed_modifiers.remove(&key);
                        }
                    }

                    let mut modifiers = vec![];

                    for key in self.pressed_modifiers.iter() {
                        if let Some(control_key) = map_key_to_control_key(key) {
                            modifiers.push(EnumOrUnknown::new(control_key));
                        }
                    }

                    me.modifiers = modifiers;

                    if let Err(e) = call_main_service_key_event(&me) {
                        log::debug!("call_main_service_key_event fail: {}", e);
                    }
                }
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                Some(message::Union::KeyEvent(me)) => {
                    if self.is_authed_view_camera_conn() {
                        return true;
                    }
                    if self.peer_keyboard_enabled() {
                        // https://github.com/rustdesk/rustdesk/issues/8633
                        MOUSE_MOVE_TIME.store(get_time(), Ordering::SeqCst);

                        let key = match me.mode.enum_value() {
                            Ok(KeyboardMode::Map) => {
                                Some(crate::keyboard::keycode_to_rdev_key(me.chr()))
                            }
                            Ok(KeyboardMode::Translate) => {
                                if let Some(key_event::Union::Chr(code)) = me.union {
                                    Some(crate::keyboard::keycode_to_rdev_key(code & 0x0000FFFF))
                                } else {
                                    None
                                }
                            }
                            _ => None,
                        }
                        .filter(crate::keyboard::is_modifier);

                        // handle all down as press
                        // fix unexpected repeating key on remote linux, seems also fix abnormal alt/shift, which
                        // make sure all key are released
                        // https://github.com/rustdesk/rustdesk/issues/6793
                        let is_press = if cfg!(target_os = "linux") {
                            (me.press || me.down) && !(crate::is_modifier(&me) || key.is_some())
                        } else {
                            me.press
                        };

                        if let Some(key) = key {
                            if is_press {
                                self.pressed_modifiers.insert(key);
                            } else {
                                self.pressed_modifiers.remove(&key);
                            }
                        }

                        if is_press {
                            match me.union {
                                Some(key_event::Union::Unicode(_))
                                | Some(key_event::Union::Seq(_)) => {
                                    self.input_key(me, false);
                                }
                                _ => {
                                    self.input_key(me, true);
                                }
                            }
                        } else {
                            self.input_key(me, false);
                        }
                    }
                    self.update_auto_disconnect_timer();
                }
                #[cfg(any(target_os = "windows", target_os = "macos"))]
                Some(message::Union::OsLogin(login)) => {
                    if self.peer_keyboard_enabled() {
                        self.type_auto_login_password(login.password).await;
                    }
                    self.update_auto_disconnect_timer();
                }
                Some(message::Union::Clipboard(cb)) => {
                    if self.should_handle_text_clipboard_message() && self.clipboard_enabled() {
                        #[cfg(not(any(target_os = "android", target_os = "ios")))]
                        update_clipboard(vec![cb], ClipboardSide::Host);
                        // ios as the controlled side is actually not supported for now.
                        // The following code is only used to preserve the logic of handling text clipboard on mobile.
                        #[cfg(target_os = "ios")]
                        {
                            let content = if cb.compress {
                                hbb_common::compress::decompress(&cb.content)
                            } else {
                                cb.content.into()
                            };
                            if let Ok(content) = String::from_utf8(content) {
                                let data =
                                    HashMap::from([("name", "clipboard"), ("content", &content)]);
                                if let Ok(data) = serde_json::to_string(&data) {
                                    let _ = crate::flutter::push_global_event(
                                        crate::flutter::APP_TYPE_MAIN,
                                        data,
                                    );
                                }
                            }
                        }
                        #[cfg(target_os = "android")]
                        crate::clipboard::handle_msg_clipboard(cb);
                    }
                }
                Some(message::Union::MultiClipboards(_mcb)) => {
                    if self.should_handle_text_clipboard_message() && self.clipboard_enabled() {
                        #[cfg(not(any(target_os = "android", target_os = "ios")))]
                        update_clipboard(_mcb.clipboards, ClipboardSide::Host);
                        #[cfg(target_os = "android")]
                        crate::clipboard::handle_msg_multi_clipboards(_mcb);
                    }
                }
                #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
                Some(message::Union::Cliprdr(clip)) => {
                    if let Some(cliprdr::Union::Files(files)) = &clip.union {
                        self.post_file_audit(
                            FileAuditType::RemoteReceive,
                            "",
                            files
                                .files
                                .iter()
                                .map(|f| (f.name.clone(), f.size as i64))
                                .collect::<Vec<(String, i64)>>(),
                            json!({}),
                        );
                    } else if is_file_data_request(&clip)
                        && crate::get_builtin_option(keys::OPTION_ONE_WAY_FILE_TRANSFER) == "Y"
                    {
                        // One-way file transfer: never serve this side's clipboard files to the peer.
                    } else if let Some(clip) = msg_2_clip(clip) {
                        #[cfg(target_os = "windows")]
                        {
                            self.send_to_cm(ipc::Data::ClipboardFile(clip));
                        }
                        #[cfg(feature = "unix-file-copy-paste")]
                        if crate::is_support_file_copy_paste(&self.lr.version)
                            && self.file_transfer_enabled()
                        {
                            let mut out_msgs = vec![];

                            #[cfg(target_os = "macos")]
                            if clipboard::platform::unix::macos::should_handle_msg(&clip) {
                                if let Err(e) = clipboard::ContextSend::make_sure_enabled() {
                                    log::error!("failed to restart clipboard context: {}", e);
                                } else {
                                    let _ =
                                        clipboard::ContextSend::proc(|context| -> ResultType<()> {
                                            context
                                                .server_clip_file(self.inner.id(), clip)
                                                .map_err(|e| e.into())
                                        });
                                }
                            } else {
                                out_msgs = unix_file_clip::serve_clip_messages(
                                    ClipboardSide::Host,
                                    clip,
                                    self.inner.id(),
                                );
                            }

                            #[cfg(not(target_os = "macos"))]
                            {
                                out_msgs = unix_file_clip::serve_clip_messages(
                                    ClipboardSide::Host,
                                    clip,
                                    self.inner.id(),
                                );
                            }

                            for msg in out_msgs.into_iter() {
                                if let Some(message::Union::Cliprdr(cliprdr)) = msg.union.as_ref() {
                                    if let Some(cliprdr::Union::Files(files)) =
                                        cliprdr.union.as_ref()
                                    {
                                        self.post_file_audit(
                                            FileAuditType::RemoteSend,
                                            "",
                                            files
                                                .files
                                                .iter()
                                                .map(|f| (f.name.clone(), f.size as i64))
                                                .collect::<Vec<(String, i64)>>(),
                                            json!({}),
                                        );
                                        continue;
                                    }
                                }
                                self.send(msg).await;
                            }
                        }
                    }
                }
                Some(message::Union::FileAction(fa)) => {
                    let mut handle_fa = self.file_transfer.is_some();
                    if !handle_fa {
                        if let Some(file_action::Union::Send(s)) = fa.union.as_ref() {
                            if JobType::from_proto(s.file_type) == JobType::Printer {
                                handle_fa = true;
                            }
                        }
                    }
                    if handle_fa {
                        if self.delayed_read_dir.is_some() {
                            if let Some(file_action::Union::ReadDir(rd)) = fa.union {
                                self.delayed_read_dir = Some((rd.path, rd.include_hidden));
                            }
                            return true;
                        }
                        if crate::get_builtin_option(keys::OPTION_ONE_WAY_FILE_TRANSFER) == "Y" {
                            let mut job_id = None;
                            match &fa.union {
                                Some(file_action::Union::Send(s)) => {
                                    job_id = Some(s.id);
                                }
                                Some(file_action::Union::RemoveFile(rf)) => {
                                    job_id = Some(rf.id);
                                }
                                Some(file_action::Union::Rename(r)) => {
                                    job_id = Some(r.id);
                                }
                                Some(file_action::Union::Create(c)) => {
                                    job_id = Some(c.id);
                                }
                                Some(file_action::Union::RemoveDir(rd)) => {
                                    job_id = Some(rd.id);
                                }
                                _ => {}
                            }
                            if let Some(job_id) = job_id {
                                self.send(fs::new_error(job_id, "one-way-file-transfer-tip", 0))
                                    .await;
                                return true;
                            }
                        }
                        // Android is scoped-storage only: reject any peer supplied path that
                        // escapes the app workspace before it reaches the filesystem.
                        #[cfg(target_os = "android")]
                        {
                            // (path, job id, allow empty) of the peer supplied path this action
                            // operates on.
                            let checked: Option<(&str, i32, bool)> = match &fa.union {
                                Some(file_action::Union::ReadEmptyDirs(rd)) => {
                                    Some((rd.path.as_str(), -1, false))
                                }
                                Some(file_action::Union::ReadDir(rd)) => {
                                    Some((rd.path.as_str(), 0, true))
                                }
                                Some(file_action::Union::AllFiles(f)) => {
                                    Some((f.path.as_str(), f.id, false))
                                }
                                Some(file_action::Union::Send(s)) => {
                                    // Printer jobs read from memory, `path` is only a lookup key.
                                    if JobType::from_proto(s.file_type) == JobType::Generic {
                                        Some((s.path.as_str(), s.id, false))
                                    } else {
                                        None
                                    }
                                }
                                Some(file_action::Union::Receive(r)) => {
                                    Some((r.path.as_str(), r.id, false))
                                }
                                Some(file_action::Union::RemoveDir(d)) => {
                                    Some((d.path.as_str(), d.id, false))
                                }
                                Some(file_action::Union::RemoveFile(f)) => {
                                    Some((f.path.as_str(), f.id, false))
                                }
                                Some(file_action::Union::Create(c)) => {
                                    Some((c.path.as_str(), c.id, false))
                                }
                                Some(file_action::Union::Rename(r)) => {
                                    Some((r.path.as_str(), r.id, false))
                                }
                                _ => None,
                            };
                            if let Some((path, job_id, allow_empty)) = checked {
                                if !crate::common::is_peer_path_allowed_async(path, allow_empty)
                                    .await
                                {
                                    log::warn!(
                                        "Reject file action outside the app workspace: {}",
                                        path
                                    );
                                    if job_id >= 0 {
                                        self.send(fs::new_error(job_id, "Permission denied", -1))
                                            .await;
                                    }
                                    return true;
                                }
                            }
                            if let Some(file_action::Union::Rename(r)) = &fa.union {
                                let destination = std::path::Path::new(&r.path)
                                    .parent()
                                    .map(|parent| parent.join(&r.new_name));
                                let allowed = match destination
                                    .as_deref()
                                    .and_then(std::path::Path::to_str)
                                {
                                    Some(path) => {
                                        crate::common::is_peer_path_allowed_async(path, false).await
                                    }
                                    None => false,
                                };
                                if !allowed {
                                    log::warn!(
                                        "Reject rename destination outside the app workspace: {:?}",
                                        destination
                                    );
                                    self.send(fs::new_error(r.id, "Permission denied", -1))
                                        .await;
                                    return true;
                                }
                            }
                        }
                        match fa.union {
                            Some(file_action::Union::ReadEmptyDirs(rd)) => {
                                self.read_empty_dirs(&rd.path, rd.include_hidden);
                            }
                            Some(file_action::Union::ReadDir(rd)) => {
                                self.read_dir(&rd.path, rd.include_hidden);
                            }
                            Some(file_action::Union::AllFiles(f)) => {
                                #[cfg(target_os = "android")]
                                if fs::android::is_path(std::path::Path::new(&f.path)) {
                                    self.send_fs(ipc::FS::ReadAllFiles {
                                        path: f.path,
                                        id: f.id,
                                        include_hidden: f.include_hidden,
                                        conn_id: self.inner.id(),
                                    });
                                    return true;
                                }
                                if crate::common::need_fs_cm_send_files() {
                                    self.send_fs(ipc::FS::ReadAllFiles {
                                        path: f.path,
                                        id: f.id,
                                        include_hidden: f.include_hidden,
                                        conn_id: self.inner.id(),
                                    });
                                } else {
                                    match fs::get_recursive_files(&f.path, f.include_hidden) {
                                        Err(err) => {
                                            log::error!(
                                                "Failed to get recursive files for {}: {}",
                                                f.path,
                                                err
                                            );
                                            self.send(fs::new_error(f.id, err, -1)).await;
                                        }
                                        Ok(files) => {
                                            if let Err(msg) =
                                                crate::ui_cm_interface::check_file_count_limit(
                                                    files.len(),
                                                )
                                            {
                                                self.send(fs::new_error(f.id, msg, -1)).await;
                                            } else {
                                                self.send(fs::new_dir(f.id, f.path, files)).await;
                                            }
                                        }
                                    }
                                }
                            }
                            Some(file_action::Union::Send(s)) => {
                                // server to client
                                let id = s.id;
                                let path = s.path.clone();
                                let job_type = JobType::from_proto(s.file_type);
                                match job_type {
                                    JobType::Generic => {
                                        let od = can_enable_overwrite_detection(
                                            get_version_number(&self.lr.version),
                                        );
                                        if crate::common::need_fs_cm_send_files() {
                                            // Delegate file reading to CM on Windows
                                            self.cm_read_job_ids.insert(id);
                                            self.send_fs(ipc::FS::ReadFile {
                                                path,
                                                id,
                                                file_num: s.file_num,
                                                include_hidden: s.include_hidden,
                                                conn_id: self.inner.id(),
                                                overwrite_detection: od,
                                            });
                                        } else {
                                            // Handle file reading in Connection on non-Windows
                                            let data_source =
                                                fs::DataSource::FilePath(PathBuf::from(&path));
                                            self.create_and_start_read_job(
                                                id,
                                                job_type,
                                                data_source,
                                                s.file_num,
                                                s.include_hidden,
                                                od,
                                                path,
                                                true, // check file count limit
                                            )
                                            .await;
                                        }
                                    }
                                    JobType::Printer => {
                                        if let Some((_, _, data)) = self
                                            .printer_data
                                            .iter()
                                            .position(|(_, p, _)| *p == path)
                                            .map(|index| self.printer_data.remove(index))
                                        {
                                            let data_source = fs::DataSource::MemoryCursor(
                                                std::io::Cursor::new(data),
                                            );
                                            // Printer jobs don't need file count limit check
                                            self.create_and_start_read_job(
                                                id,
                                                job_type,
                                                data_source,
                                                s.file_num,
                                                s.include_hidden,
                                                true, // always enable overwrite detection for printer
                                                path,
                                                false, // no file count limit for printer
                                            )
                                            .await;
                                        } else {
                                            // Ignore this message if the printer data is not found
                                            return true;
                                        }
                                    }
                                }
                                self.file_transferred = true;
                            }
                            Some(file_action::Union::Receive(r)) => {
                                // client to server
                                // note: 1.1.10 introduced identical file detection, which breaks original logic of send/recv files
                                // whenever got send/recv request, check peer version to ensure old version of rustdesk
                                let od = can_enable_overwrite_detection(get_version_number(
                                    &self.lr.version,
                                ));
                                self.send_fs(ipc::FS::NewWrite {
                                    path: r.path.clone(),
                                    id: r.id,
                                    file_num: r.file_num,
                                    files: r
                                        .files
                                        .to_vec()
                                        .drain(..)
                                        .map(|f| (f.name, f.modified_time))
                                        .collect(),
                                    overwrite_detection: od,
                                    total_size: r.total_size,
                                    conn_id: self.inner.id(),
                                });
                                self.post_file_audit(
                                    FileAuditType::RemoteReceive,
                                    &r.path,
                                    Self::get_files_for_audit(fs::JobType::Generic, r.files),
                                    json!({}),
                                );
                                self.file_transferred = true;
                            }
                            Some(file_action::Union::RemoveDir(d)) => {
                                self.send_fs(ipc::FS::RemoveDir {
                                    path: d.path.clone(),
                                    id: d.id,
                                    recursive: d.recursive,
                                });
                                self.file_remove_log_control.on_remove_dir(d);
                            }
                            Some(file_action::Union::RemoveFile(f)) => {
                                self.send_fs(ipc::FS::RemoveFile {
                                    path: f.path.clone(),
                                    id: f.id,
                                    file_num: f.file_num,
                                });
                                self.file_remove_log_control.on_remove_file(f);
                            }
                            Some(file_action::Union::Create(c)) => {
                                self.send_fs(ipc::FS::CreateDir {
                                    path: c.path.clone(),
                                    id: c.id,
                                });
                                self.send_to_cm(ipc::Data::FileTransferLog((
                                    "create_dir".to_string(),
                                    serde_json::to_string(&FileActionLog {
                                        id: c.id,
                                        conn_id: self.inner.id(),
                                        path: c.path,
                                        dir: true,
                                    })
                                    .unwrap_or_default(),
                                )));
                            }
                            Some(file_action::Union::Cancel(c)) => {
                                self.send_fs(ipc::FS::CancelWrite { id: c.id });
                                let _ = self.cm_read_job_ids.remove(&c.id);
                                self.send_fs(ipc::FS::CancelRead {
                                    id: c.id,
                                    conn_id: self.inner.id(),
                                });
                                if let Some(job) = fs::remove_job(c.id, &mut self.read_jobs) {
                                    self.send_to_cm(ipc::Data::FileTransferLog((
                                        "transfer".to_string(),
                                        fs::serialize_transfer_job(&job, false, true, ""),
                                    )));
                                }
                            }
                            Some(file_action::Union::SendConfirm(r)) => {
                                if let Some(job) = fs::get_job(r.id, &mut self.read_jobs) {
                                    job.confirm(&r).await;
                                } else if self.cm_read_job_ids.contains(&r.id) {
                                    // Forward to CM for CM-read jobs
                                    self.send_fs(ipc::FS::SendConfirmForRead {
                                        id: r.id,
                                        file_num: r.file_num,
                                        skip: r.skip(),
                                        offset_blk: r.offset_blk(),
                                        conn_id: self.inner.id(),
                                    });
                                } else {
                                    if let Ok(sc) = r.write_to_bytes() {
                                        self.send_fs(ipc::FS::SendConfirm(sc));
                                    }
                                }
                            }
                            Some(file_action::Union::Rename(r)) => {
                                self.send_fs(ipc::FS::Rename {
                                    id: r.id,
                                    path: r.path.clone(),
                                    new_name: r.new_name.clone(),
                                });
                                self.send_to_cm(ipc::Data::FileTransferLog((
                                    "rename".to_string(),
                                    serde_json::to_string(&FileRenameLog {
                                        conn_id: self.inner.id(),
                                        path: r.path,
                                        new_name: r.new_name,
                                    })
                                    .unwrap_or_default(),
                                )));
                            }
                            _ => {}
                        }
                    }
                }
                Some(message::Union::FileResponse(fr)) => match fr.union {
                    Some(file_response::Union::Block(block)) => {
                        self.send_fs(ipc::FS::WriteBlock {
                            id: block.id,
                            file_num: block.file_num,
                            data: block.data,
                            compressed: block.compressed,
                        });
                    }
                    Some(file_response::Union::Done(d)) => {
                        self.send_fs(ipc::FS::WriteDone {
                            id: d.id,
                            file_num: d.file_num,
                        });
                    }
                    Some(file_response::Union::Digest(d)) => self.send_fs(ipc::FS::CheckDigest {
                        id: d.id,
                        file_num: d.file_num,
                        file_size: d.file_size,
                        last_modified: d.last_modified,
                        is_upload: true,
                        is_resume: d.is_resume,
                    }),
                    Some(file_response::Union::Error(e)) => {
                        self.send_fs(ipc::FS::WriteError {
                            id: e.id,
                            file_num: e.file_num,
                            err: e.error,
                        });
                    }
                    _ => {}
                },
                Some(message::Union::Misc(misc)) => match misc.union {
                    Some(misc::Union::SwitchDisplay(s)) => {
                        if !self.disable_video {
                            self.handle_switch_display(s).await;
                        }
                    }
                    Some(misc::Union::CaptureDisplays(displays)) => {
                        if !self.disable_video {
                            let add = displays.add.iter().map(|d| *d as usize).collect::<Vec<_>>();
                            let sub = displays.sub.iter().map(|d| *d as usize).collect::<Vec<_>>();
                            let set = displays.set.iter().map(|d| *d as usize).collect::<Vec<_>>();
                            self.capture_displays(&add, &sub, &set).await;
                        }
                    }
                    #[cfg(any(windows, target_os = "macos"))]
                    Some(misc::Union::ToggleVirtualDisplay(t)) => {
                        if !self.view_camera {
                            self.toggle_virtual_display(t).await;
                        }
                    }
                    Some(misc::Union::TogglePrivacyMode(t)) => {
                        if !self.view_camera {
                            self.toggle_privacy_mode(t).await;
                        }
                    }
                    Some(misc::Union::ChatMessage(c)) => {
                        self.send_to_cm(ipc::Data::ChatMessage { text: c.text });
                        self.chat_unanswered = true;
                        self.update_auto_disconnect_timer();
                    }
                    Some(misc::Union::Option(o)) => {
                        if self.authed_conn_type() == Some(AuthConnType::Remote) {
                            self.update_options(&o).await;
                        } else if let Some(option) = self.scoped_update_option_message(&o) {
                            self.update_options(&option).await;
                        }
                    }
                    Some(misc::Union::RefreshVideo(r)) => {
                        if !self.disable_video && self.should_handle_render_broadcast_message() {
                            if r {
                                // Refresh all videos.
                                // Compatibility with old versions and sciter(remote).
                                self.refresh_video_display(None);
                            }
                            self.update_auto_disconnect_timer();
                        }
                    }
                    Some(misc::Union::RefreshVideoDisplay(display)) => {
                        if !self.disable_video && self.should_handle_render_broadcast_message() {
                            self.refresh_video_display(Some(display as usize));
                            self.update_auto_disconnect_timer();
                        }
                    }
                    Some(misc::Union::VideoReceived(_)) => {
                        if !self.disable_video {
                            video_service::notify_video_frame_fetched_by_conn_id(
                                self.inner.id,
                                Some(Instant::now().into()),
                            );
                        }
                    }
                    Some(misc::Union::RestartRemoteDevice(_)) => {
                        #[cfg(not(any(target_os = "android", target_os = "ios")))]
                        if self.restart {
                            // force_reboot, not work on linux vm and macos 14
                            #[cfg(any(target_os = "linux", target_os = "windows"))]
                            match system_shutdown::force_reboot() {
                                Ok(_) => log::info!("Restart by the peer"),
                                Err(e) => log::error!("Failed to restart: {}", e),
                            }
                            #[cfg(any(target_os = "linux", target_os = "macos"))]
                            match system_shutdown::reboot() {
                                Ok(_) => log::info!("Restart by the peer"),
                                Err(e) => log::error!("Failed to restart: {}", e),
                            }
                        }
                    }
                    #[cfg(windows)]
                    Some(misc::Union::ElevationRequest(r)) => match r.union {
                        Some(elevation_request::Union::Direct(_)) => {
                            self.handle_elevation_request(portable_client::StartPara::Direct)
                                .await;
                        }
                        Some(elevation_request::Union::Logon(r)) => {
                            self.handle_elevation_request(portable_client::StartPara::Logon(
                                r.username, r.password,
                            ))
                            .await;
                        }
                        _ => {}
                    },
                    Some(misc::Union::AudioFormat(format)) => {
                        if !self.disable_audio {
                            // Drop the audio sender previously.
                            drop(std::mem::replace(&mut self.audio_sender, None));
                            self.audio_sender = Some(start_audio_thread());
                            self.audio_sender
                                .as_ref()
                                .map(|a| allow_err!(a.send(MediaData::AudioFormat(format))));
                        }
                    }
                    #[cfg(feature = "flutter")]
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    Some(misc::Union::SwitchSidesRequest(s)) => {
                        if let Ok(uuid) = uuid::Uuid::from_slice(&s.uuid.to_vec()[..]) {
                            if crate::server::insert_pending_switch_sides_uuid(
                                self.lr.my_id.clone(),
                                uuid.clone(),
                            ) {
                                crate::run_me(vec![
                                    "--connect",
                                    &self.lr.my_id,
                                    "--switch_uuid",
                                    uuid.to_string().as_ref(),
                                ])
                                .ok();
                            }
                            self.on_close("switch sides", false).await;
                            return false;
                        }
                    }
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    Some(misc::Union::ChangeResolution(r)) => {
                        if !self.view_camera {
                            self.change_resolution(None, &r);
                        }
                    }
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    Some(misc::Union::ChangeDisplayResolution(dr)) => {
                        if !self.view_camera {
                            self.change_resolution(Some(dr.display as _), &dr.resolution);
                        }
                    }
                    Some(misc::Union::AutoAdjustFps(fps)) => {
                        if !self.disable_video {
                            video_service::VIDEO_QOS
                                .lock()
                                .unwrap()
                                .user_auto_adjust_fps(self.inner.id(), fps);
                        }
                    }
                    Some(misc::Union::ClientRecordStatus(status)) => {
                        if !self.disable_video {
                            video_service::VIDEO_QOS
                                .lock()
                                .unwrap()
                                .user_record(self.inner.id(), status);
                        }
                    }
                    #[cfg(windows)]
                    Some(misc::Union::SelectedSid(sid)) => {
                        if let Some(current_process_sid) =
                            crate::platform::get_current_process_session_id()
                        {
                            let sessions = crate::platform::get_available_sessions(false);
                            if crate::platform::is_installed()
                                && crate::platform::is_share_rdp()
                                && raii::AuthedConnID::non_port_forward_conn_count() == 1
                                && sessions.len() > 1
                                && current_process_sid != sid
                                && sessions.iter().any(|e| e.sid == sid)
                            {
                                std::thread::spawn(move || {
                                    let _ = ipc::connect_to_user_session(Some(sid));
                                });
                                return false;
                            }
                            if self.file_transfer.is_some() {
                                if let Some((dir, show_hidden)) = self.delayed_read_dir.take() {
                                    self.read_dir(&dir, show_hidden);
                                }
                            } else if self.view_camera {
                                self.try_sub_camera_displays();
                            } else if !self.terminal {
                                self.try_sub_monitor_services();
                            }
                        }
                    }
                    Some(misc::Union::MessageQuery(mq)) => {
                        if let Some(msg_out) = video_service::make_display_changed_msg(
                            mq.switch_display as _,
                            None,
                            self.video_source(),
                        ) {
                            self.send(msg_out).await;
                        }
                    }
                    // Only to a connection the cursor service would send the shape to.
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    Some(misc::Union::RequestCursorData(id)) => {
                        if !self.disable_video
                            && self.is_remote()
                            && (self.peer_keyboard_enabled() || self.show_remote_cursor)
                        {
                            if let Some(msg) = input_service::cursor_data_message(id) {
                                self.send((*msg).clone()).await;
                            }
                        }
                    }
                    Some(misc::Union::KvmControl(ctrl)) => {
                        #[cfg(any(target_os = "android", target_os = "ios"))]
                        let _ = ctrl;
                        #[cfg(not(any(target_os = "android", target_os = "ios")))]
                        match ctrl.union {
                            Some(kvm_control::Union::EnterRemote(enter)) => {
                                if self.disable_video && self.peer_keyboard_enabled() {
                                    crate::vibe_kvm::host::handle_enter_remote(
                                        self.inner.id(),
                                        self.inner.clone(),
                                        &enter,
                                    );
                                    crate::vibe_kvm::host::set_file_transfer_allowed(
                                        self.inner.id(),
                                        self.file_transfer_enabled(),
                                    );
                                }
                                self.update_auto_disconnect_timer();
                            }
                            Some(kvm_control::Union::LeaveRemote(true)) => {
                                crate::vibe_kvm::host::handle_leave_remote(self.inner.id());
                                if self.peer_keyboard_enabled() {
                                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                                    input_service::release_device_modifiers();
                                }
                            }
                            Some(kvm_control::Union::DragStart(start)) => {
                                if self.disable_video
                                    && self.peer_keyboard_enabled()
                                    && self.file_transfer_enabled()
                                {
                                    crate::vibe_kvm::host::handle_drag_start(
                                        self.inner.id(),
                                        self.inner.clone(),
                                        start,
                                    );
                                } else if self.disable_video {
                                    let cancel = crate::vibe_kvm::drag::make_drag_cancel_msg(
                                        &start.drag_id,
                                        "drag_permission_denied",
                                    );
                                    self.inner.send(Arc::new(cancel));
                                }
                            }
                            Some(kvm_control::Union::DragChunk(chunk)) => {
                                if self.disable_video
                                    && self.peer_keyboard_enabled()
                                    && self.file_transfer_enabled()
                                {
                                    crate::vibe_kvm::host::handle_drag_chunk(
                                        self.inner.id(),
                                        chunk,
                                    );
                                }
                            }
                            Some(kvm_control::Union::DragCancel(cancel)) => {
                                if self.disable_video
                                    && self.peer_keyboard_enabled()
                                    && self.file_transfer_enabled()
                                {
                                    crate::vibe_kvm::host::handle_drag_cancel(
                                        self.inner.id(),
                                        &cancel.drag_id,
                                        &cancel.reason,
                                    );
                                }
                            }
                            Some(kvm_control::Union::DragReadyId(drag_id)) => {
                                if self.disable_video
                                    && self.peer_keyboard_enabled()
                                    && self.file_transfer_enabled()
                                {
                                    crate::vibe_kvm::host::handle_drag_ready(
                                        self.inner.id(),
                                        &drag_id,
                                    );
                                }
                            }
                            Some(kvm_control::Union::DockSwipe(swipe)) => {
                                if self.disable_video && self.peer_keyboard_enabled() {
                                    crate::vibe_kvm::host::handle_dock_swipe(
                                        self.inner.id(),
                                        &swipe,
                                    );
                                }
                            }
                            Some(kvm_control::Union::DeskSync(payload)) => {
                                #[cfg(target_os = "macos")]
                                if self.disable_video && self.peer_keyboard_enabled() {
                                    crate::vibe_desk_sync::handle_host_desk_sync_payload(
                                        self.inner.id(),
                                        self.inner.clone(),
                                        &self.lr.my_name,
                                        payload,
                                    );
                                }
                                #[cfg(not(target_os = "macos"))]
                                let _ = payload;
                            }
                            Some(kvm_control::Union::DisplaysSnapshot(_))
                            | Some(kvm_control::Union::EdgeReturn(_)) => {
                                log::trace!(
                                    "#{} KvmControl variant received on controlled side",
                                    self.inner.id()
                                );
                            }
                            _ => {}
                        }
                    }
                    _ => {}
                },
                Some(message::Union::AudioFrame(frame)) => {
                    if !self.disable_audio {
                        if let Some(sender) = &self.audio_sender {
                            allow_err!(sender.send(MediaData::AudioFrame(Box::new(frame))));
                        } else {
                            log::warn!(
                                "Processing audio frame without the voice call audio sender."
                            );
                        }
                    }
                }
                Some(message::Union::VoiceCallRequest(request)) => {
                    if request.is_connect {
                        self.voice_call_request_timestamp = Some(
                            NonZeroI64::new(request.req_timestamp)
                                .unwrap_or(NonZeroI64::new(get_time()).unwrap()),
                        );
                        // Notify the connection manager.
                        self.send_to_cm(Data::VoiceCallIncoming);
                    } else {
                        self.close_voice_call().await;
                    }
                }
                Some(message::Union::VoiceCallResponse(_response)) => {
                    // TODO: Maybe we can do a voice call from cm directly.
                }
                Some(message::Union::ScreenshotRequest(request)) => {
                    if !self.disable_video {
                        if let Some(tx) = self.inner.tx.clone() {
                            crate::video_service::set_take_screenshot(
                                self.video_source(),
                                request.display as _,
                                request.sid.clone(),
                                tx,
                            );
                            self.refresh_video_display(Some(request.display as usize));
                        }
                    }
                }
                Some(message::Union::PortForwardChannel(ch)) => self.handle_port_forward_channel(ch),
                Some(message::Union::TerminalAction(action)) => {
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    allow_err!(self.handle_terminal_action(action).await);
                    #[cfg(any(target_os = "android", target_os = "ios"))]
                    log::warn!("Terminal action received but not supported on this platform");
                }
                _ => {}
            }
        }
        true
    }

    #[cfg(any(target_os = "linux", target_os = "macos"))]
    fn fill_terminal_user_token(
        &mut self,
        _username: &str,
        _password: &str,
    ) -> Option<&'static str> {
        self.terminal_user_token = Some(TerminalUserToken::SelfUser);
        None
    }

    // Try to fill user token for terminal connection.
    // If username is empty, use the user token of the current session.
    // If username is not empty, try to logon and check if the user is an administrator.
    //    If the user is an administrator, use the user token of current process (SYSTEM).
    //    If the user is not an administrator, return an error message.
    // Note: Only local and domain users are supported, Microsoft account (online account) not supported for now.
    #[cfg(target_os = "windows")]
    fn fill_terminal_user_token(&mut self, username: &str, password: &str) -> Option<&'static str> {
        // No need to check if the password is empty.
        if !username.is_empty() {
            return self.handle_administrator_check(username, password);
        }

        if crate::platform::is_prelogin() {
            self.terminal_user_token = None;
            return Some("No active console user logged on, please connect and logon first.");
        }

        if crate::platform::is_installed() {
            return self.handle_installed_user();
        }

        self.terminal_user_token = Some(TerminalUserToken::SelfUser);
        None
    }

    #[cfg(target_os = "windows")]
    fn handle_administrator_check(
        &mut self,
        username: &str,
        password: &str,
    ) -> Option<&'static str> {
        let check_admin_res =
            crate::platform::get_logon_user_token(username, password).map(|token| {
                let is_token_admin = crate::platform::is_user_token_admin(token);
                unsafe {
                    hbb_common::allow_err!(CloseHandle(HANDLE(token as _)));
                };
                is_token_admin
            });
        match check_admin_res {
            Ok(Ok(b)) => {
                if b {
                    self.terminal_user_token = Some(TerminalUserToken::SelfUser);
                    None
                } else {
                    Some(TERMINAL_OS_LOGIN_FAILED_MSG)
                }
            }
            Ok(Err(e)) => {
                log::error!("Failed to check if the user is an administrator: {}", e);
                Some(TERMINAL_OS_LOGIN_FAILED_MSG)
            }
            Err(e) => {
                log::error!("Failed to get logon user token: {}", e);
                Some(TERMINAL_OS_LOGIN_FAILED_MSG)
            }
        }
    }

    #[cfg(target_os = "windows")]
    fn handle_installed_user(&mut self) -> Option<&'static str> {
        let session_id = crate::platform::get_current_session_id(true);
        if session_id == 0xFFFFFFFF {
            return Some("Failed to get current session id.");
        }
        let token = crate::platform::get_user_token(session_id, true);
        if !token.is_null() {
            match crate::platform::ensure_primary_token(token) {
                Ok(t) => {
                    self.terminal_user_token = Some(TerminalUserToken::CurrentLogonUser(
                        crate::terminal_service::UserToken::new(t as usize),
                    ));
                }
                Err(e) => {
                    log::error!("Failed to ensure primary token: {}", e);
                    self.terminal_user_token = Some(TerminalUserToken::CurrentLogonUser(
                        crate::terminal_service::UserToken::new(token as usize),
                    ));
                }
            }
            None
        } else {
            log::error!(
                "Failed to get user token for terminal action, {}",
                std::io::Error::last_os_error()
            );
            Some("Failed to get user token.")
        }
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    async fn prepare_terminal_login_for_authorization(&mut self) -> Option<bool> {
        if !self.terminal || self.terminal_user_token.is_some() {
            return None;
        }

        #[derive(Copy, Clone)]
        enum TerminalAuthorizationMode {
            OsLogin {
                failure: ((i32, i32, i32), i32),
                scope: FailureScope,
            },
            SessionUser,
        }

        let normalized_username = self.lr.os_login.username.trim().to_owned();
        let auth_mode = if should_use_terminal_os_login_scope(self.terminal, &normalized_username) {
            // Check failure state
            let failure_scope = FailureScope::TerminalOsLogin;
            let (failure, res) = self.check_failure_with_scope(0, failure_scope).await;
            if !res {
                log::warn!(
                    "OS credential login blocked by failure policy: ip={} conn_id={} scope={:?}",
                    self.ip,
                    self.inner.id(),
                    failure_scope
                );
                // Terminal OS login is sensitive. Close this connection instead of keeping it
                // alive for retries on the same socket after a rate-limit block.
                return Some(false);
            }
            TerminalAuthorizationMode::OsLogin {
                failure,
                scope: failure_scope,
            }
        } else {
            TerminalAuthorizationMode::SessionUser
        };

        let is_terminal_os_login = matches!(auth_mode, TerminalAuthorizationMode::OsLogin { .. });
        let failure_scope = match auth_mode {
            TerminalAuthorizationMode::OsLogin { scope, .. } => scope,
            TerminalAuthorizationMode::SessionUser => FailureScope::Default,
        };

        let username = normalized_username;
        let password = self.lr.os_login.password.clone();
        let terminal_login_error = {
            #[cfg(target_os = "windows")]
            {
                // Concurrency gate for terminal OS login with credentials, to prevent brute-force attacks.
                let _os_login_concurrency_guard = if is_terminal_os_login {
                    let guard = try_acquire_os_credential_login_gate();
                    if guard.is_err() {
                        log::warn!(
                            "OS credential login blocked by concurrency gate: ip={} conn_id={} scope={:?}",
                            self.ip,
                            self.inner.id(),
                            failure_scope
                        );
                        self.send_login_error("Please try 1 minute later").await;
                        sleep(1.).await;
                        self.post_alarm_audit(
                            AlarmAuditType::TerminalOsLoginConcurrency,
                            json!({
                                "ip": self.ip,
                                "id": self.lr.my_id.clone(),
                                "name": self.lr.my_name.clone(),
                            }),
                        );
                        return Some(false);
                    }
                    guard.ok()
                } else {
                    None
                };
                self.fill_terminal_user_token(&username, &password)
            }
            #[cfg(not(target_os = "windows"))]
            {
                self.fill_terminal_user_token(&username, &password)
            }
        };
        if let Some(msg) = terminal_login_error {
            if let TerminalAuthorizationMode::OsLogin { failure, scope } = auth_mode {
                self.update_failure_with_scope(failure, false, 0, scope);
            }
            let auth_context = if is_terminal_os_login {
                "OS credential login verification"
            } else {
                "Terminal session-user authorization"
            };
            log::warn!(
                "{} failed: ip={} conn_id={} scope={:?} msg='{}'",
                auth_context,
                self.ip,
                self.inner.id(),
                failure_scope,
                msg
            );
            self.send_login_error(msg).await;
            sleep(1.).await;
            return Some(false);
        }
        if let TerminalAuthorizationMode::OsLogin { failure, scope } = auth_mode {
            self.update_failure_with_scope(failure, true, 0, scope);
        }

        if let Some(is_user) =
            terminal_service::is_service_specified_user(&self.terminal_service_id)
        {
            if let Some(user_token) = &self.terminal_user_token {
                let has_service_token = user_token.to_terminal_service_token().is_some();
                if is_user != has_service_token {
                    log::error!(
                        "Terminal service user mismatch: ip={} conn_id={} service_is_user={} has_service_token={}. The service ID may have been manually changed in the configuration, causing validation to fail.",
                        self.ip,
                        self.inner.id(),
                        is_user,
                        has_service_token
                    );
                    // No need to translate the following message, because it is in an abnormal case.
                    self.send_login_error("Terminal service user mismatch detected.")
                        .await;
                    sleep(1.).await;
                    return Some(false);
                }
            }
        }
        if is_terminal_os_login {
            self.try_start_cm_ipc();
        }
        None
    }

    #[cfg(any(target_os = "android", target_os = "ios"))]
    async fn prepare_terminal_login_for_authorization(&mut self) -> Option<bool> {
        None
    }

    // Try to parse connection IP as IPv6 address, returning /64, /56, and /48 prefixes.
    // Parsing an IPv4 address just returns None.
    // note: we specifically don't use hbb_common::is_ipv6_str to avoid divergence issues
    // between its regex and the system std::net::Ipv6Addr implementation.
    fn get_ipv6_prefixes(&self) -> Option<(String, String, String)> {
        fn mask_u128(addr: u128, prefix: u8) -> u128 {
            let mask = if prefix == 0 || prefix > 128 {
                0
            } else {
                (!0u128) << (128 - prefix)
            };
            addr & mask
        }
        // eliminate zone-ids like "fe80::1%eth0"
        let ip_only = self.ip.split('%').next().unwrap_or(&self.ip).trim();
        let ip = Ipv6Addr::from_str(ip_only).ok()?;

        let as_u128 = u128::from_be_bytes(ip.octets());

        let p64 = Ipv6Addr::from(mask_u128(as_u128, 64).to_be_bytes()).to_string() + "/64";
        let p56 = Ipv6Addr::from(mask_u128(as_u128, 56).to_be_bytes()).to_string() + "/56";
        let p48 = Ipv6Addr::from(mask_u128(as_u128, 48).to_be_bytes()).to_string() + "/48";

        Some((p64, p56, p48))
    }

    fn bump_failure_entry(mut cur: (i32, i32, i32), time: i32) -> (i32, i32, i32) {
        if cur.0 == time {
            cur.1 += 1;
            cur.2 += 1;
        } else {
            cur.0 = time;
            cur.1 = 1;
            cur.2 += 1;
        }
        cur
    }

    fn update_failure(&self, failure: ((i32, i32, i32), i32), remove: bool, i: usize) {
        self.update_failure_with_scope(failure, remove, i, FailureScope::Default);
    }

    fn update_failure_with_scope(
        &self,
        (failure, time): ((i32, i32, i32), i32),
        remove: bool,
        i: usize,
        scope: FailureScope,
    ) {
        let os_credential_scope = matches!(scope, FailureScope::TerminalOsLogin);
        if os_credential_scope {
            if !remove {
                record_os_credential_failure(scope);
            }
            return;
        }

        let map_mutex = &LOGIN_FAILURES[i];
        if remove {
            if failure.0 != 0 {
                if let Some((p64, p56, p48)) = self.get_ipv6_prefixes() {
                    let mut m = map_mutex.lock().unwrap();
                    m.remove(&p64);
                    m.remove(&p56);
                    m.remove(&p48);
                    m.remove(&self.ip);
                } else {
                    map_mutex.lock().unwrap().remove(&self.ip);
                }
            }
            return;
        }
        // Bump the prefixes, fetching existing values
        if let Some((p64, p56, p48)) = self.get_ipv6_prefixes() {
            let mut m = map_mutex.lock().unwrap();
            for key in [p64, p56, p48] {
                let cur = m.get(&key).copied().unwrap_or((0, 0, 0));
                m.insert(key, Self::bump_failure_entry(cur, time));
            }
            let current_ip = m.get(&self.ip).copied().unwrap_or((0, 0, 0));
            m.insert(self.ip.clone(), Self::bump_failure_entry(current_ip, time));
        } else {
            // Re-read the full IP bucket in case another failed attempt updated it.
            let mut m = map_mutex.lock().unwrap();
            let current_ip = m.get(&self.ip).copied().unwrap_or((0, 0, 0));
            m.insert(self.ip.clone(), Self::bump_failure_entry(current_ip, time));
        }
    }

    async fn check_failure_ipv6_prefix(
        &mut self,
        i: usize,
        time: i32,
        prefix: &str,
        prefix_num: i8,
        thresh: i32,
    ) -> Option<(((i32, i32, i32), i32), bool)> {
        let failure_prefix = LOGIN_FAILURES[i]
            .lock()
            .unwrap()
            .get(prefix)
            .copied()
            .unwrap_or((0, 0, 0));

        if failure_prefix.2 > thresh {
            self.send_login_error(format!(
                "Too many wrong attempts for IPv6 prefix /{}",
                prefix_num
            ))
            .await;
            self.post_alarm_audit(
                AlarmAuditType::ExceedIPv6PrefixAttempts,
                json!({
                            "ip": self.ip,
                            "id": self.lr.my_id.clone(),
                            "name": self.lr.my_name.clone(),
                }),
            );
            Some(((failure_prefix, time), false))
        } else {
            None
        }
    }

    async fn check_failure(&mut self, i: usize) -> (((i32, i32, i32), i32), bool) {
        self.check_failure_with_scope(i, FailureScope::Default)
            .await
    }

    async fn check_failure_with_scope(
        &mut self,
        i: usize,
        scope: FailureScope,
    ) -> (((i32, i32, i32), i32), bool) {
        let time = (get_time() / 60_000) as i32;

        if matches!(scope, FailureScope::TerminalOsLogin) {
            let decision = evaluate_os_credential_policy(scope, get_time());
            let res = if decision.allowed {
                true
            } else {
                log::warn!(
                    "OS credential login blocked by policy: ip={} conn_id={} i={} msg='{}'",
                    self.ip,
                    self.inner.id(),
                    i,
                    decision.login_error.as_deref().unwrap_or("")
                );
                if let Some(login_error) = decision.login_error {
                    // Rare branch and currently temporary response copy; translation can be added later if needed.
                    self.send_login_error(login_error).await;
                }
                if let Some(audit) = decision.audit {
                    // For OS blocked/backoff events, we currently emit one alarm report per blocked attempt.
                    // TODO: Add unified cumulative/aggregation fields across alarm producers.
                    self.post_alarm_audit(
                        audit,
                        json!({
                                    "ip": self.ip,
                                    "id": self.lr.my_id.clone(),
                                    "name": self.lr.my_name.clone(),
                        }),
                    );
                }
                false
            };
            return (((0, 0, 0), time), res);
        }

        // IPv6 addresses are cheap to make so we check prefix/netblock as well
        if let Some((p64, p56, p48)) = self.get_ipv6_prefixes() {
            if let Some(res) = self.check_failure_ipv6_prefix(i, time, &p64, 64, 60).await {
                return res;
            }
            if let Some(res) = self.check_failure_ipv6_prefix(i, time, &p56, 56, 80).await {
                return res;
            }
            if let Some(res) = self.check_failure_ipv6_prefix(i, time, &p48, 48, 100).await {
                return res;
            }
        }

        // checks IPv6 and IPv4 direct addresses
        let failure = LOGIN_FAILURES[i]
            .lock()
            .unwrap()
            .get(&self.ip)
            .copied()
            .unwrap_or((0, 0, 0));

        let res = if failure.2 > 30 {
            self.send_login_error("Too many wrong attempts").await;
            self.post_alarm_audit(
                AlarmAuditType::ExceedThirtyAttempts,
                json!({
                            "ip": self.ip,
                            "id": self.lr.my_id.clone(),
                            "name": self.lr.my_name.clone(),
                }),
            );
            false
        } else if time == failure.0 && failure.1 > 6 {
            self.send_login_error("Please try 1 minute later").await;
            self.post_alarm_audit(
                AlarmAuditType::SixAttemptsWithinOneMinute,
                json!({
                            "ip": self.ip,
                            "id": self.lr.my_id.clone(),
                            "name": self.lr.my_name.clone(),
                }),
            );
            false
        } else {
            true
        };
        ((failure, time), res)
    }

    fn refresh_video_display(&self, display: Option<usize>) {
        video_service::refresh();
        self.server.upgrade().map(|s| {
            s.read().unwrap().set_video_service_opt(
                display.map(|d| (self.video_source(), d)),
                video_service::OPTION_REFRESH,
                super::service::SERVICE_OPTION_VALUE_TRUE,
            );
        });
    }

    async fn handle_switch_display(&mut self, s: SwitchDisplay) {
        let display_idx = s.display as usize;
        if self.display_idx != display_idx {
            if let Some(server) = self.server.upgrade() {
                if !self.switch_display_to(display_idx, server.clone()) {
                    return;
                }

                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                if !self.view_camera && s.width != 0 && s.height != 0 {
                    self.change_resolution(
                        None,
                        &Resolution {
                            width: s.width,
                            height: s.height,
                            ..Default::default()
                        },
                    );
                }
            }

            // Send display changed message.
            // 1. For compatibility with old versions ( < 1.2.4 ).
            // 2. Sciter version.
            // 3. Update `SupportedResolutions`.
            if let Some(msg_out) =
                video_service::make_display_changed_msg(self.display_idx, None, self.video_source())
            {
                self.send(msg_out).await;
            }
        }
    }

    fn video_source_count(video_source: VideoSource) -> usize {
        match video_source {
            VideoSource::Monitor => display_service::get_sync_displays().len(),
            VideoSource::Camera => camera::Cameras::get_sync_cameras().len(),
        }
    }

    fn video_source(&self) -> VideoSource {
        if self.view_camera {
            VideoSource::Camera
        } else {
            VideoSource::Monitor
        }
    }

    fn switch_display_to(&mut self, display_idx: usize, server: Arc<RwLock<Server>>) -> bool {
        let source_count = Self::video_source_count(self.video_source());
        if display_idx >= source_count {
            // Do not remap an explicit switch: its resolution belongs to the requested source.
            log::warn!(
                "Ignore switch to invalid {:?} index {}, available source count: {}",
                self.video_source(),
                display_idx,
                source_count
            );
            return false;
        }

        let new_service_name = video_service::get_service_name(self.video_source(), display_idx);
        let old_service_name =
            video_service::get_service_name(self.video_source(), self.display_idx);
        let mut lock = server.write().unwrap();
        if !lock.contains(&new_service_name) {
            lock.add_service(Box::new(video_service::new(
                self.video_source(),
                display_idx,
            )));
        }
        // For versions greater than 1.2.4, a `CaptureDisplays` message will be sent immediately.
        // Unnecessary capturers will be removed then.
        if !crate::common::is_support_multi_ui_session(&self.lr.version) {
            lock.subscribe(&old_service_name, self.inner.clone(), false);
        }
        lock.subscribe(&new_service_name, self.inner.clone(), true);
        self.display_idx = display_idx;
        true
    }

    #[cfg(windows)]
    async fn handle_elevation_request(&mut self, para: portable_client::StartPara) {
        let mut err;
        if !self.keyboard {
            err = "No permission".to_string();
        } else {
            err = "No need to elevate".to_string();
            if !crate::platform::is_installed() && !portable_client::running() {
                err = portable_client::start_portable_service(para)
                    .err()
                    .map_or("".to_string(), |e| e.to_string());
            }
        }

        let mut misc = Misc::new();
        misc.set_elevation_response(err);
        let mut msg = Message::new();
        msg.set_misc(misc);
        self.send(msg).await;
        self.update_auto_disconnect_timer();
    }

    async fn capture_displays(&mut self, add: &[usize], sub: &[usize], set: &[usize]) {
        let video_source = self.video_source();
        let source_count = Self::video_source_count(video_source);
        // Only add/set can create services; sub only narrows existing subscriptions.
        let valid_add = add
            .iter()
            .copied()
            .filter(|display| *display < source_count)
            .collect::<Vec<_>>();
        let valid_sub = sub
            .iter()
            .copied()
            .filter(|display| *display < source_count)
            .collect::<Vec<_>>();
        let valid_set = set
            .iter()
            .copied()
            .filter(|display| *display < source_count)
            .collect::<Vec<_>>();
        let invalid_count =
            add.len() + sub.len() + set.len() - valid_add.len() - valid_sub.len() - valid_set.len();
        if invalid_count != 0 {
            log::warn!(
                "Ignore {} invalid {:?} indices, available source count: {}",
                invalid_count,
                video_source,
                source_count
            );
        }
        // Passing an invalid sub request as an empty exclude list would unsubscribe all services.
        if (!add.is_empty() && valid_add.is_empty())
            || (add.is_empty() && !sub.is_empty() && valid_sub.is_empty())
            || (add.is_empty() && sub.is_empty() && !set.is_empty() && valid_set.is_empty())
        {
            return;
        }

        if let Some(server) = self.server.upgrade() {
            let mut lock = server.write().unwrap();
            for display in valid_add.iter() {
                let service_name = video_service::get_service_name(video_source, *display);
                if !lock.contains(&service_name) {
                    lock.add_service(Box::new(video_service::new(video_source, *display)));
                }
            }
            for display in valid_set.iter() {
                let service_name = video_service::get_service_name(video_source, *display);
                if !lock.contains(&service_name) {
                    lock.add_service(Box::new(video_service::new(video_source, *display)));
                }
            }
            if !add.is_empty() {
                lock.capture_displays(self.inner.clone(), video_source, &valid_add, true, false);
            } else if !sub.is_empty() {
                lock.capture_displays(self.inner.clone(), video_source, &valid_sub, false, true);
            } else {
                lock.capture_displays(self.inner.clone(), video_source, &valid_set, true, true);
            }
            self.multi_ui_session = lock.get_subbed_displays_count(self.inner.id()) > 1;
            if self.follow_remote_window {
                lock.subscribe(
                    NAME_WINDOW_FOCUS,
                    self.inner.clone(),
                    !self.multi_ui_session,
                );
            }
            drop(lock);
        }
    }

    #[cfg(windows)]
    async fn toggle_virtual_display(&mut self, t: ToggleVirtualDisplay) {
        let make_msg = |text: String| {
            let mut msg_out = Message::new();
            let res = MessageBox {
                msgtype: "nook-nocancel-hasclose".to_owned(),
                title: "Virtual display".to_owned(),
                text,
                link: "".to_owned(),
                ..Default::default()
            };
            msg_out.set_message_box(res);
            msg_out
        };

        if t.on {
            if !virtual_display_manager::is_virtual_display_supported() {
                self.send(make_msg("idd_not_support_under_win10_2004_tip".to_string()))
                    .await;
            } else {
                if let Err(e) = virtual_display_manager::plug_in_monitor(t.display as _, Vec::new())
                {
                    log::error!("Failed to plug in virtual display: {}", e);
                    self.send(make_msg(format!(
                        "Failed to plug in virtual display: {}",
                        e
                    )))
                    .await;
                }
            }
        } else {
            if let Err(e) = virtual_display_manager::plug_out_monitor(t.display, false, true) {
                log::error!("Failed to plug out virtual display {}: {}", t.display, e);
                self.send(make_msg(format!(
                    "Failed to plug out virtual displays: {}",
                    e
                )))
                .await;
            }
        }
    }

    #[cfg(target_os = "macos")]
    async fn toggle_virtual_display(&mut self, t: ToggleVirtualDisplay) {
        if self.authed_conn_type() != Some(AuthConnType::Remote)
            || self.view_camera
            || !self.keyboard
        {
            return;
        }
        let make_msg = |text: String| {
            let mut msg_out = Message::new();
            let res = MessageBox {
                msgtype: "nook-nocancel-hasclose".to_owned(),
                title: "Virtual display".to_owned(),
                text,
                link: "".to_owned(),
                ..Default::default()
            };
            msg_out.set_message_box(res);
            msg_out
        };

        if t.on {
            let slot = t.display;
            let width = t.width;
            let height = t.height;
            let hidpi = if width == 0 && height == 0 {
                true
            } else {
                t.hidpi
            };
            let res = tokio::task::spawn_blocking(move || {
                virtual_display_manager::macos::plug_in_manual(slot, width, height, hidpi)
            })
            .await;
            match res {
                Ok(Ok(_)) => {
                    display_service::notify_displays_changed();
                }
                Ok(Err(e)) => {
                    log::error!("Failed to plug in macOS virtual display: {}", e);
                    self.send(make_msg(format!(
                        "Failed to plug in virtual display: {}",
                        e
                    )))
                    .await;
                }
                Err(e) => {
                    log::error!("Failed to join macOS virtual display create task: {}", e);
                    self.send(make_msg(format!(
                        "Failed to plug in virtual display: {}",
                        e
                    )))
                    .await;
                }
            }
        } else {
            let slot = t.display;
            let res = tokio::task::spawn_blocking(move || {
                let has_physical_displays = scrap::Display::all()
                    .map(|displays| {
                        displays
                            .iter()
                            .any(|d| !virtual_display_manager::macos::is_virtual_display(&d.name()))
                    })
                    .unwrap_or(false);
                virtual_display_manager::macos::plug_out_slot(slot, has_physical_displays)
            })
            .await;
            match res {
                Ok(Ok(changed)) => {
                    if changed {
                        display_service::notify_displays_changed();
                    }
                }
                Ok(Err(e)) => {
                    log::error!("Failed to plug out macOS virtual display {}: {}", slot, e);
                    self.send(make_msg(format!(
                        "Failed to plug out virtual display: {}",
                        e
                    )))
                    .await;
                }
                Err(e) => {
                    log::error!("Failed to join macOS virtual display remove task: {}", e);
                    self.send(make_msg(format!(
                        "Failed to plug out virtual display: {}",
                        e
                    )))
                    .await;
                }
            }
        }
    }

    async fn toggle_privacy_mode(&mut self, t: TogglePrivacyMode) {
        if t.on {
            self.turn_on_privacy(t.impl_key).await;
        } else {
            self.turn_off_privacy(t.impl_key).await;
        }
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn change_resolution(&mut self, d: Option<usize>, r: &Resolution) {
        if !self.keyboard || r.width <= 0 || r.height <= 0 {
            return;
        }
        if let Ok(displays) = display_service::try_get_displays() {
            let display_idx = d.unwrap_or(self.display_idx);
            if let Some(display) = displays.get(display_idx) {
                let name = display.name();
                #[cfg(windows)]
                if let Some(_ok) =
                    virtual_display_manager::rustdesk_idd::change_resolution_if_is_virtual_display(
                        &name,
                        r.width as _,
                        r.height as _,
                    )
                {
                    return;
                }
                #[allow(unused_mut)]
                let mut record_changed = true;
                #[cfg(windows)]
                if virtual_display_manager::amyuni_idd::is_my_display(&name) {
                    record_changed = false;
                }
                #[cfg(target_os = "macos")]
                {
                    if let Some(res) = virtual_display_manager::macos::change_resolution(
                        &name,
                        r.width as _,
                        r.height as _,
                    ) {
                        match res {
                            Ok(()) => display_service::notify_displays_changed(),
                            Err(e) => log::error!(
                                "Failed to change virtual display '{}' resolution to ({},{}): {:?}",
                                &name,
                                r.width,
                                r.height,
                                e
                            ),
                        }
                        return;
                    }
                    let scale = display.scale();
                    let safe_scale = if scale > 0.0 { scale } else { 1.0 };
                    let fallback_mode = crate::platform::macos::DisplayModeSnapshot {
                        width: ((display.width() as f64) / safe_scale).round() as u32,
                        height: ((display.height() as f64) / safe_scale).round() as u32,
                        is_hidpi: display.backing_scale() > 1.0,
                        refresh_rate: 0.0,
                    };
                    if let Err(e) = display_service::change_resolution_macos(
                        &name,
                        r.width,
                        r.height,
                        record_changed,
                        fallback_mode,
                    ) {
                        log::error!(
                            "Failed to change resolution '{}' to ({},{}): {:?}",
                            &name,
                            r.width,
                            r.height,
                            e
                        );
                    }
                    return;
                }
                #[cfg(not(target_os = "macos"))]
                {
                    let original = (display.width() as i32, display.height() as i32);
                    if let Err(e) =
                        crate::platform::change_resolution(&name, r.width as _, r.height as _)
                    {
                        log::error!(
                            "Failed to change resolution '{}' to ({},{}): {:?}",
                            &name,
                            r.width,
                            r.height,
                            e
                        );
                    } else if record_changed {
                        display_service::set_last_changed_resolution(
                            &name,
                            original,
                            (r.width, r.height),
                        );
                    }
                }
            }
        }
    }

    pub async fn handle_voice_call(&mut self, accepted: bool) {
        if let Some(ts) = self.voice_call_request_timestamp.take() {
            let msg = new_voice_call_response(ts.get(), accepted);
            if accepted {
                crate::audio_service::set_voice_call_input_device(
                    crate::get_default_sound_input(),
                    false,
                );
                self.send_to_cm(Data::StartVoiceCall);
            } else {
                self.send_to_cm(Data::CloseVoiceCall("".to_owned()));
            }
            self.send(msg).await;
            self.voice_calling = accepted;
            if self.is_authed_view_camera_conn() {
                if let Some(s) = self.server.upgrade() {
                    s.write().unwrap().subscribe(
                        super::audio_service::NAME,
                        self.inner.clone(),
                        self.audio_enabled() && accepted,
                    );
                }
            }
        } else {
            log::warn!("Possible a voice call attack.");
        }
    }

    pub async fn close_voice_call(&mut self) {
        crate::audio_service::set_voice_call_input_device(None, true);
        // Notify the connection manager that the voice call has been closed.
        self.send_to_cm(Data::CloseVoiceCall("".to_owned()));
        self.voice_calling = false;
        if self.is_authed_view_camera_conn() {
            if let Some(s) = self.server.upgrade() {
                s.write()
                    .unwrap()
                    .subscribe(super::audio_service::NAME, self.inner.clone(), false);
            }
        }
    }

    fn extract_image_quality(o: &OptionMessage) -> Option<i32> {
        let q = o.image_quality.enum_value().ok()?;
        let image_quality = if let ImageQuality::NotSet = q {
            if o.custom_image_quality > 0 {
                o.custom_image_quality
            } else {
                -1
            }
        } else {
            q.value()
        };
        (image_quality > 0).then_some(image_quality)
    }

    async fn update_options(&mut self, o: &OptionMessage) {
        log::info!("Option update: {:?}", o);
        if let Ok(q) = o.disable_video.enum_value() {
            if q != BoolOption::NotSet {
                let next = q == BoolOption::Yes;
                if next && !self.disable_video {
                    self.disable_video = true;
                    self.lock_after_session_end = false;
                    if let Some(authed) = self.authed_conn_id.as_mut() {
                        authed.unregister_video_qos();
                        authed.set_disable_video(true);
                    }
                    if let Some(s) = self.server.upgrade() {
                        s.write()
                            .unwrap()
                            .unsubscribe_video_and_audio(self.inner.id());
                    }
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    {
                        let logical_displays = crate::vibe_kvm::host::query_logical_displays();
                        crate::vibe_kvm::host::register_connection(
                            self.inner.id(),
                            self.inner.clone(),
                            logical_displays,
                        );
                        crate::vibe_kvm::host::set_file_transfer_allowed(
                            self.inner.id(),
                            self.file_transfer_enabled(),
                        );
                    }
                    #[cfg(target_os = "macos")]
                    if self.peer_keyboard_enabled() {
                        crate::vibe_desk_sync::on_host_peer_connected(
                            self.inner.id(),
                            self.inner.clone(),
                            &self.lr.my_name,
                        );
                    }
                } else if !next && self.disable_video {
                    if !privacy_mode::try_enable_video_for_remote(self.inner.id()) {
                        log::warn!(
                            "#{} rejected disable_video=No while privacy mode or single-control desktop is owned by another connection",
                            self.inner.id()
                        );
                    } else {
                        self.disable_video = false;
                        #[cfg(target_os = "macos")]
                        if self.authed_conn_type() == Some(AuthConnType::Remote) {
                            self.lock_after_session_end = Self::host_auto_lock_on_disconnect();
                        }
                        if let Some(authed) = self.authed_conn_id.as_mut() {
                            authed.ensure_video_qos_registered();
                            authed.notify_video_state_changed();
                        }
                        #[cfg(target_os = "macos")]
                        wake_macos_display_for_video_session();
                        {
                            let mut qos = video_service::VIDEO_QOS.lock().unwrap();
                            qos.user_set_relay(self.inner.id(), self.is_relay);
                            qos.user_video_ack_required(self.inner.id(), self.video_ack_required);
                        }
                        #[cfg(not(any(target_os = "android", target_os = "ios")))]
                        crate::vibe_kvm::host::unregister_connection(self.inner.id());
                        #[cfg(target_os = "macos")]
                        crate::vibe_desk_sync::on_host_peer_disconnected(self.inner.id());
                    }
                }
            }
        }
        #[allow(unused_mut)]
        let mut retina_option_updated = false;
        if !self.disable_video {
            if let Some(image_quality) = Self::extract_image_quality(o) {
                video_service::VIDEO_QOS
                    .lock()
                    .unwrap()
                    .user_image_quality(self.inner.id(), image_quality);
                retina_option_updated = true;
            }
            if o.custom_fps > 0 {
                video_service::VIDEO_QOS
                    .lock()
                    .unwrap()
                    .user_custom_fps(self.inner.id(), o.custom_fps as _);
            }
            if let Some(kbps) = o.max_bitrate_kbps {
                video_service::VIDEO_QOS
                    .lock()
                    .unwrap()
                    .user_max_bitrate_kbps(self.inner.id(), (kbps > 0).then_some(kbps));
            }
            if let Some(mode) = o.capture_scale_mode {
                if mode <= 2 {
                    video_service::VIDEO_QOS
                        .lock()
                        .unwrap()
                        .user_capture_scale_mode(self.inner.id(), mode);
                    retina_option_updated = true;
                }
            }
            #[cfg(target_os = "macos")]
            if retina_option_updated && self.authed_conn_type() == Some(AuthConnType::Remote) {
                sync_macos_retina_capture_state(true);
            }
            if let Some(q) = o.supported_decoding.clone().take() {
                scrap::codec::Encoder::update(scrap::codec::EncodingUpdate::Update(
                    self.inner.id(),
                    q,
                ));
            }
        }
        if !self.disable_video {
            if let Ok(q) = o.lock_after_session_end.enum_value() {
                if q != BoolOption::NotSet {
                    self.lock_after_session_end = q == BoolOption::Yes;
                }
            }
        }
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if let Ok(q) = o.show_remote_cursor.enum_value() {
            if q != BoolOption::NotSet {
                self.show_remote_cursor = q == BoolOption::Yes;
                if !self.disable_video {
                    if let Some(s) = self.server.upgrade() {
                        s.write().unwrap().subscribe(
                            NAME_CURSOR,
                            self.inner.clone(),
                            self.peer_keyboard_enabled() || self.show_remote_cursor,
                        );
                        s.write().unwrap().subscribe(
                            NAME_POS,
                            self.inner.clone(),
                            self.show_remote_cursor,
                        );
                    }
                }
            }
        }
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if let Ok(q) = o.follow_remote_cursor.enum_value() {
            if q != BoolOption::NotSet {
                self.follow_remote_cursor = q == BoolOption::Yes;
            }
        }
        if let Ok(q) = o.follow_remote_window.enum_value() {
            if q != BoolOption::NotSet {
                self.follow_remote_window = q == BoolOption::Yes;
                if !self.disable_video {
                    if let Some(s) = self.server.upgrade() {
                        s.write().unwrap().subscribe(
                            NAME_WINDOW_FOCUS,
                            self.inner.clone(),
                            self.follow_remote_window,
                        );
                    }
                }
            }
        }
        if let Ok(q) = o.disable_audio.enum_value() {
            if q != BoolOption::NotSet {
                self.disable_audio = q == BoolOption::Yes;
                if let Some(s) = self.server.upgrade() {
                    if self.is_authed_view_camera_conn() {
                        if self.voice_calling || !self.audio_enabled() {
                            s.write().unwrap().subscribe(
                                super::audio_service::NAME,
                                self.inner.clone(),
                                self.audio_enabled(),
                            );
                        }
                    } else {
                        s.write().unwrap().subscribe(
                            super::audio_service::NAME,
                            self.inner.clone(),
                            self.audio_enabled(),
                        );
                    }
                }
            }
        }
        if let Ok(q) = o.enable_file_transfer.enum_value() {
            if q != BoolOption::NotSet {
                self.enable_file_transfer = q == BoolOption::Yes;
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                if self.disable_video {
                    crate::vibe_kvm::host::set_file_transfer_allowed(
                        self.inner.id(),
                        self.file_transfer_enabled(),
                    );
                }
                #[cfg(target_os = "windows")]
                self.send_to_cm(ipc::Data::ClipboardFileEnabled(
                    self.file_transfer_enabled(),
                ));
                #[cfg(feature = "unix-file-copy-paste")]
                if !self.enable_file_transfer {
                    self.try_empty_file_clipboard();
                }
                #[cfg(feature = "unix-file-copy-paste")]
                if let Some(s) = self.server.upgrade() {
                    s.write().unwrap().subscribe(
                        super::clipboard_service::FILE_NAME,
                        self.inner.clone(),
                        self.can_sub_file_clipboard_service(),
                    );
                }
            }
        }
        if let Ok(q) = o.disable_clipboard.enum_value() {
            if q != BoolOption::NotSet {
                self.disable_clipboard = q == BoolOption::Yes;
                if let Some(s) = self.server.upgrade() {
                    s.write().unwrap().subscribe(
                        super::clipboard_service::NAME,
                        self.inner.clone(),
                        self.can_sub_clipboard_service(),
                    );
                }
            }
        }
        if let Ok(q) = o.disable_keyboard.enum_value() {
            if q != BoolOption::NotSet {
                self.disable_keyboard = q == BoolOption::Yes;
                if let Some(s) = self.server.upgrade() {
                    s.write().unwrap().subscribe(
                        super::clipboard_service::NAME,
                        self.inner.clone(),
                        self.can_sub_clipboard_service(),
                    );
                    #[cfg(feature = "unix-file-copy-paste")]
                    s.write().unwrap().subscribe(
                        super::clipboard_service::FILE_NAME,
                        self.inner.clone(),
                        self.can_sub_file_clipboard_service(),
                    );
                    if !self.disable_video {
                        s.write().unwrap().subscribe(
                            NAME_CURSOR,
                            self.inner.clone(),
                            self.peer_keyboard_enabled() || self.show_remote_cursor,
                        );
                    }
                }
            }
        }
        // For compatibility with old versions ( < 1.2.4 ).
        if hbb_common::get_version_number(&self.lr.version)
            < hbb_common::get_version_number("1.2.4")
        {
            if let Ok(q) = o.privacy_mode.enum_value() {
                if self.keyboard {
                    match q {
                        BoolOption::Yes => {
                            self.turn_on_privacy("".to_owned()).await;
                        }
                        BoolOption::No => {
                            self.turn_off_privacy("".to_owned()).await;
                        }
                        _ => {}
                    }
                }
            }
        }
        if let Ok(q) = o.block_input.enum_value() {
            if self.keyboard && self.block_input {
                match q {
                    BoolOption::Yes => {
                        self.tx_input.send(MessageInput::BlockOn).ok();
                    }
                    BoolOption::No => {
                        self.tx_input.send(MessageInput::BlockOff).ok();
                    }
                    _ => {}
                }
            } else {
                if q != BoolOption::NotSet {
                    let state = if q == BoolOption::Yes {
                        back_notification::BlockInputState::BlkOnFailed
                    } else {
                        back_notification::BlockInputState::BlkOffFailed
                    };
                    if let Some(tx) = &self.inner.tx {
                        Self::send_block_input_error(tx, state, "No permission".to_string());
                    }
                }
            }
        }
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if let Ok(q) = o.terminal_persistent.enum_value() {
            if q != BoolOption::NotSet {
                self.update_terminal_persistence(q == BoolOption::Yes).await;
            }
        }
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if let Ok(q) = o.show_my_cursor.enum_value() {
            if q != BoolOption::NotSet {
                use crate::whiteboard;
                self.show_my_cursor = q == BoolOption::Yes;
                #[cfg(target_os = "windows")]
                let is_lower_win10 = !crate::platform::windows::is_win_10_or_greater();
                #[cfg(not(target_os = "windows"))]
                let is_lower_win10 = false;
                #[cfg(target_os = "linux")]
                let is_linux_supported = crate::whiteboard::is_supported();
                #[cfg(not(target_os = "linux"))]
                let is_linux_supported = false;
                let not_support_msg = if is_lower_win10 {
                    "Windows 10 or greater is required."
                } else if cfg!(target_os = "linux") && !is_linux_supported {
                    "This feature is not supported on native Wayland, please install XWayland or switch to X11."
                } else {
                    ""
                };
                if q == BoolOption::Yes {
                    if not_support_msg.is_empty() {
                        whiteboard::register_whiteboard(whiteboard::get_key_cursor(self.inner.id));
                    } else {
                        let mut msg_out = Message::new();
                        let res = MessageBox {
                            msgtype: "nook-nocancel-hasclose".to_owned(),
                            title: "Show my cursor".to_owned(),
                            text: not_support_msg.to_owned(),
                            link: "".to_owned(),
                            ..Default::default()
                        };
                        msg_out.set_message_box(res);
                        self.send(msg_out).await;
                    }
                } else {
                    if not_support_msg.is_empty() {
                        whiteboard::unregister_whiteboard(whiteboard::get_key_cursor(
                            self.inner.id,
                        ));
                    }
                }
            }
        }
    }

    // Return while pending instead of awaiting here: the connection must keep
    // processing remote input and video while its timer polls for completion.
    #[cfg(windows)]
    fn poll_privacy_preparation(
        &mut self,
        impl_key: &str,
    ) -> ResultType<std::task::Poll<Option<u32>>> {
        use hbb_common::tokio::sync::oneshot::error::TryRecvError;
        use std::task::Poll;
        if matches!(&self.privacy_preparation, Some((key, _)) if key != impl_key) {
            self.privacy_preparation = None;
        }
        if let Some((_, receiver)) = self.privacy_preparation.as_mut() {
            let result = match receiver.try_recv() {
                Ok(result) => result,
                Err(TryRecvError::Empty) => return Ok(Poll::Pending),
                Err(error) => Err(error.into()),
            };
            self.privacy_preparation = None;
            return result.map(Poll::Ready);
        }
        self.privacy_preparation = privacy_mode::prepare_virtual_display(impl_key, self.inner.id)?
            .map(|receiver| (impl_key.to_owned(), receiver));
        Ok(if self.privacy_preparation.is_some() {
            Poll::Pending
        } else {
            Poll::Ready(None)
        })
    }

    async fn turn_on_privacy(&mut self, impl_key: String) {
        if !self.is_authed_remote_conn() || !self.privacy_mode {
            #[cfg(windows)]
            self.privacy_preparation.take();
            let msg_out = crate::common::make_privacy_mode_msg(
                back_notification::PrivacyModeState::PrvOnFailedDenied,
                impl_key,
            );
            self.send(msg_out).await;
            return;
        }

        #[cfg(windows)]
        let prepared_display = match self.poll_privacy_preparation(&impl_key) {
            Ok(std::task::Poll::Pending) => return,
            Ok(std::task::Poll::Ready(display)) => display,
            Err(error) => {
                const LOG_INTERVAL: Duration = Duration::from_secs(1);
                hbb_common::throttled_log!(
                    LOG_INTERVAL,
                    error,
                    "Failed to prepare privacy mode: {}",
                    error
                );
                self.send(crate::common::make_privacy_mode_msg_with_details(
                    back_notification::PrivacyModeState::PrvOnFailed,
                    error.to_string(),
                    impl_key,
                ))
                .await;
                return;
            }
        };

        let msg_out = if !privacy_mode::is_privacy_mode_supported() {
            crate::common::make_privacy_mode_msg_with_details(
                back_notification::PrivacyModeState::PrvNotSupported,
                "Unsupported. 1 Multi-screen is not supported. 2 Please confirm the license is activated.".to_string(),
                impl_key,
            )
        } else {
            let is_pre_privacy_on = privacy_mode::is_in_privacy_mode();
            let pre_impl_key = privacy_mode::get_cur_impl_key();

            if is_pre_privacy_on {
                if let Some(pre_impl_key) = pre_impl_key {
                    if !privacy_mode::is_current_privacy_mode_impl(&pre_impl_key) {
                        let off_msg = crate::common::make_privacy_mode_msg(
                            back_notification::PrivacyModeState::PrvOffSucceeded,
                            pre_impl_key,
                        );
                        self.send(off_msg).await;
                    }
                }
            }

            let turn_on_res = privacy_mode::turn_on_privacy(
                &impl_key,
                self.inner.id,
                #[cfg(windows)]
                prepared_display,
            )
            .await;
            match turn_on_res {
                Some(Ok(res)) => {
                    if res {
                        let err_msg = privacy_mode::check_privacy_mode_err(
                            self.inner.id,
                            self.display_idx,
                            5_000,
                        );
                        if err_msg.is_empty() {
                            privacy_mode::close_other_remote_connections_for_privacy(self.inner.id);
                            crate::common::make_privacy_mode_msg(
                                back_notification::PrivacyModeState::PrvOnSucceeded,
                                impl_key,
                            )
                        } else {
                            log::error!(
                                "Check privacy mode failed: {}, turn off privacy mode.",
                                &err_msg
                            );
                            let _ = Self::turn_off_privacy_to_msg(self.inner.id, String::new());
                            crate::common::make_privacy_mode_msg_with_details(
                                back_notification::PrivacyModeState::PrvOnFailed,
                                err_msg,
                                impl_key,
                            )
                        }
                    } else {
                        crate::common::make_privacy_mode_msg(
                            back_notification::PrivacyModeState::PrvOnFailed,
                            impl_key,
                        )
                    }
                }
                Some(Err(e)) => {
                    log::error!("Failed to turn on privacy mode. {}", e);
                    if privacy_mode::is_in_privacy_mode() {
                        // Use this connection's ID so a failed request cannot disable another
                        // connection's privacy mode: INVALID_PRIVACY_MODE_CONN_ID would bypass
                        // the ownership check (see `check_off_conn_id`).
                        let _ = Self::turn_off_privacy_to_msg(self.inner.id, String::new());
                    }
                    crate::common::make_privacy_mode_msg_with_details(
                        back_notification::PrivacyModeState::PrvOnFailed,
                        e.to_string(),
                        impl_key,
                    )
                }
                None => crate::common::make_privacy_mode_msg_with_details(
                    back_notification::PrivacyModeState::PrvOffFailed,
                    "Not supported".to_string(),
                    impl_key,
                ),
            }
        };
        self.send(msg_out).await;
    }

    async fn turn_off_privacy(&mut self, impl_key: String) {
        #[cfg(windows)]
        if self.privacy_preparation.take().is_some() && !privacy_mode::is_in_privacy_mode() {
            // The worker cleans up preparation. Restoring an inactive Mode 2 here
            // would unplug all virtual displays and race that cleanup.
            self.send(crate::common::make_privacy_mode_msg(
                back_notification::PrivacyModeState::PrvOffSucceeded,
                impl_key,
            ))
            .await;
            return;
        }
        let msg_out = if !privacy_mode::is_privacy_mode_supported() {
            crate::common::make_privacy_mode_msg_with_details(
                back_notification::PrivacyModeState::PrvNotSupported,
                // This error message is used for magnifier. It is ok to use it here.
                "Unsupported. 1 Multi-screen is not supported. 2 Please confirm the license is activated.".to_string(),
                impl_key,
            )
        } else {
            Self::turn_off_privacy_to_msg(self.inner.id, impl_key)
        };
        self.send(msg_out).await;
    }

    pub fn turn_off_privacy_to_msg(_conn_id: i32, impl_key: String) -> Message {
        Self::turn_off_privacy_result_to_msg(
            privacy_mode::turn_off_privacy(_conn_id, None),
            impl_key,
        )
    }

    fn turn_off_privacy_result_to_msg(
        turn_off_res: Option<hbb_common::ResultType<()>>,
        impl_key: String,
    ) -> Message {
        match turn_off_res {
            Some(Ok(_)) => crate::common::make_privacy_mode_msg(
                back_notification::PrivacyModeState::PrvOffSucceeded,
                impl_key,
            ),
            Some(Err(e)) => {
                log::error!("Failed to turn off privacy mode {}", e);
                crate::common::make_privacy_mode_msg_with_details(
                    back_notification::PrivacyModeState::PrvOffFailed,
                    e.to_string(),
                    impl_key,
                )
            }
            None => crate::common::make_privacy_mode_msg_with_details(
                back_notification::PrivacyModeState::PrvOffFailed,
                "Not supported".to_string(),
                impl_key,
            ),
        }
    }

    #[cfg(any(target_os = "macos", test))]
    fn resolve_host_opt_in_with_fallback(
        option_key: &str,
        host_opt_raw: &str,
        legacy_user_default_raw: &str,
    ) -> bool {
        if !host_opt_raw.is_empty() {
            config::option2bool(option_key, host_opt_raw)
        } else {
            legacy_user_default_raw == "Y"
        }
    }

    #[cfg(target_os = "macos")]
    fn host_auto_privacy_on_incoming() -> bool {
        let host_opt = Config::get_option(keys::OPTION_ALLOW_AUTO_PRIVACY_ON_INCOMING);
        let legacy = if host_opt.is_empty() {
            config::UserDefaultConfig::load().get(keys::OPTION_PRIVACY_MODE)
        } else {
            String::new()
        };
        Self::resolve_host_opt_in_with_fallback(
            keys::OPTION_ALLOW_AUTO_PRIVACY_ON_INCOMING,
            &host_opt,
            &legacy,
        )
    }

    #[cfg(target_os = "macos")]
    fn host_auto_lock_on_disconnect() -> bool {
        let host_opt = Config::get_option(keys::OPTION_ALLOW_AUTO_LOCK_ON_DISCONNECT);
        let legacy = if host_opt.is_empty() {
            config::UserDefaultConfig::load().get(keys::OPTION_LOCK_AFTER_SESSION_END)
        } else {
            String::new()
        };
        Self::resolve_host_opt_in_with_fallback(
            keys::OPTION_ALLOW_AUTO_LOCK_ON_DISCONNECT,
            &host_opt,
            &legacy,
        )
    }

    #[inline]
    fn count_other_video_remote_conns(conns: &[AuthedConn], my_id: i32) -> usize {
        conns
            .iter()
            .filter(|c| {
                c.conn_type == AuthConnType::Remote && !c.disable_video && c.conn_id != my_id
            })
            .count()
    }

    #[inline]
    fn should_lock_on_close(
        lock: bool,
        authorized: bool,
        lock_after_session_end: bool,
        keyboard: bool,
        is_remote: bool,
        disable_video: bool,
        session_reconnected: bool,
        other_video_remote_count: usize,
    ) -> bool {
        lock && authorized
            && lock_after_session_end
            && keyboard
            && is_remote
            && !disable_video
            && !session_reconnected
            && other_video_remote_count == 0
    }

    async fn on_close(&mut self, reason: &str, lock: bool) {
        if self.closed {
            return;
        }
        self.closed = true;
        #[cfg(target_os = "macos")]
        input_service::release_remote_mouse_buttons_for_conn(self.inner.id());
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if crate::vibe_kvm::host::unregister_connection(self.inner.id())
            && self.peer_keyboard_enabled()
        {
            input_service::release_device_modifiers();
        }
        #[cfg(target_os = "macos")]
        crate::vibe_desk_sync::on_host_peer_disconnected(self.inner.id());
        #[cfg(windows)]
        self.privacy_preparation.take();
        // If voice A,B -> C, and A,B has voice call
        // B disconnects, C will reset the voice call input.
        //
        // It may be acceptable, because it's not a common case,
        // and it's immediately known when the input device changes.
        // C can change the input device manually in cm interface.
        //
        // We can add a (Vec<conn_id>, input device) to avoid this.
        // But it's not necessary now and we have to consider two audio services(client, server).
        crate::audio_service::set_voice_call_input_device(None, true);
        log::info!("#{} Connection closed: {}", self.inner.id(), reason);
        let my_id = self.inner.id();
        // Release privacy mode immediately at on_close entry (before lock_screen and
        // virtual_display_manager::reset_all) so the host never lingers blacked out and
        // lock shortcuts / display resets never race an active EventTap or gamma table.
        if privacy_mode::get_privacy_mode_conn_id() == Some(my_id) {
            if let Some(Err(e)) = privacy_mode::turn_off_privacy(my_id, None) {
                log::error!("Failed to turn off privacy mode on close: {}", e);
            }
        }
        let other_video_remote_count =
            Self::count_other_video_remote_conns(&AUTHED_CONNS.lock().unwrap(), my_id);
        if Self::should_lock_on_close(
            lock,
            self.authorized,
            self.lock_after_session_end,
            self.keyboard,
            self.is_remote(),
            self.disable_video,
            raii::AuthedConnID::session_reconnected(my_id, &self.session_key()),
            other_video_remote_count,
        ) {
            #[cfg(target_os = "macos")]
            privacy_mode::macos::turn_off_before_lock(my_id);
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            lock_screen().await;
        }
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        let data = if self.chat_unanswered || self.file_transferred && cfg!(feature = "flutter") {
            ipc::Data::Disconnected
        } else {
            ipc::Data::Close
        };
        #[cfg(any(target_os = "android", target_os = "ios"))]
        let data = ipc::Data::Close;
        self.tx_to_cm.send(data).ok();
        self.port_forward_socket.take();
        if let Some(mut mux) = self.port_forward_mux.take() {
            mux.close_all();
        }
        #[cfg(target_os = "macos")]
        {
            if self.authorized
                && self.is_remote()
                && !self.disable_video
                && other_video_remote_count == 0
                && virtual_display_manager::macos::has_any_active()
            {
                let _ = tokio::task::spawn_blocking(virtual_display_manager::reset_all).await;
            }
        }
    }

    // The `reason` should be consistent with `check_if_retry` if not empty
    async fn send_close_reason_no_retry(&mut self, reason: &str) {
        let mut misc = Misc::new();
        if reason.is_empty() {
            misc.set_close_reason("Closed manually by the peer".to_string());
        } else {
            misc.set_close_reason(reason.to_string());
        }
        let mut msg_out = Message::new();
        msg_out.set_misc(misc);
        self.send(msg_out).await;
        raii::AuthedConnID::check_remove_session(self.inner.id(), self.session_key());
    }

    async fn send_close_reason_no_retry_timeout(&mut self, reason: &str, timeout_ms: u64) {
        let mut misc = Misc::new();
        if reason.is_empty() {
            misc.set_close_reason("Closed manually by the peer".to_string());
        } else {
            misc.set_close_reason(reason.to_string());
        }
        let mut msg_out = Message::new();
        msg_out.set_misc(misc);
        let _ = hbb_common::timeout(timeout_ms, self.stream.send(&msg_out)).await;
        raii::AuthedConnID::check_remove_session(self.inner.id(), self.session_key());
    }

    async fn handle_read_job_init_result(
        &mut self,
        id: i32,
        _file_num: i32,
        _include_hidden: bool,
        result: Result<Vec<u8>, String>,
    ) {
        // Check if this response is still expected (not stale/cancelled)
        if !self.cm_read_job_ids.contains(&id) {
            log::warn!(
                "Received ReadJobInitResult for unknown or stale job id={}, ignoring",
                id
            );
            return;
        }

        match result {
            Err(error) => {
                self.cm_read_job_ids.remove(&id);
                self.send(fs::new_error(id, error, 0)).await;
            }
            Ok(dir_bytes) => {
                // Deserialize FileDirectory from protobuf bytes
                let dir = match FileDirectory::parse_from_bytes(&dir_bytes) {
                    Ok(d) => d,
                    Err(e) => {
                        log::error!("Failed to parse FileDirectory: {}", e);
                        self.cm_read_job_ids.remove(&id);
                        self.send(fs::new_error(id, "internal error".to_string(), 0))
                            .await;
                        return;
                    }
                };

                let path_str = dir.path.clone();
                let file_entries: Vec<FileEntry> = dir.entries.into();

                // Send file directory to client
                self.send(fs::new_dir(id, path_str.clone(), file_entries.clone()))
                    .await;

                // Post audit for file transfer
                self.post_file_audit(
                    FileAuditType::RemoteSend,
                    &path_str,
                    Self::get_files_for_audit(fs::JobType::Generic, file_entries),
                    json!({}),
                );

                // CM will handle the actual file reading and send blocks via IPC
                self.file_transferred = true;
            }
        }
    }

    async fn handle_file_block_from_cm(
        &mut self,
        id: i32,
        file_num: i32,
        data: bytes::Bytes,
        compressed: bool,
    ) {
        // Check if the job is still valid (not cancelled)
        if !self.cm_read_job_ids.contains(&id) {
            log::debug!(
                "Dropping file block for cancelled/unknown job id={}, file_num={}",
                id,
                file_num
            );
            return;
        }

        // Forward file block to client
        let mut block = FileTransferBlock::new();
        block.id = id;
        block.file_num = file_num;
        block.data = data.to_vec().into();
        block.compressed = compressed;

        let mut msg = Message::new();
        let mut fr = FileResponse::new();
        fr.set_block(block);
        msg.set_file_response(fr);
        self.send(msg).await;
    }

    async fn handle_file_read_done(&mut self, id: i32, file_num: i32) {
        // Drop stale completions for cancelled/unknown jobs
        if !self.cm_read_job_ids.remove(&id) {
            log::debug!(
                "Dropping FileReadDone for cancelled/unknown job id={}, file_num={}",
                id,
                file_num
            );
            return;
        }

        // Forward done message to client
        let mut done = FileTransferDone::new();
        done.id = id;
        done.file_num = file_num;

        let mut msg = Message::new();
        let mut fr = FileResponse::new();
        fr.set_done(done);
        msg.set_file_response(fr);
        self.send(msg).await;
    }

    async fn handle_file_read_error(&mut self, id: i32, file_num: i32, err: String) {
        // Drop stale errors for cancelled/unknown jobs
        if !self.cm_read_job_ids.remove(&id) {
            log::debug!(
                "Dropping FileReadError for cancelled/unknown job id={}, file_num={}",
                id,
                file_num
            );
            return;
        }

        // Forward error to client
        self.send(fs::new_error(id, err, file_num)).await;
    }

    async fn handle_file_digest_from_cm(
        &mut self,
        id: i32,
        file_num: i32,
        last_modified: u64,
        file_size: u64,
        is_resume: bool,
    ) {
        // Check if the job is still valid (not cancelled)
        if !self.cm_read_job_ids.contains(&id) {
            log::debug!(
                "Dropping digest for cancelled/unknown job id={}, file_num={}",
                id,
                file_num
            );
            return;
        }

        // Forward digest to client for overwrite detection
        let mut digest = FileTransferDigest::new();
        digest.id = id;
        digest.file_num = file_num;
        digest.last_modified = last_modified;
        digest.file_size = file_size;
        digest.is_upload = false; // Server sending to client
        digest.is_resume = is_resume;

        let mut msg = Message::new();
        let mut fr = FileResponse::new();
        fr.set_digest(digest);
        msg.set_file_response(fr);
        self.send(msg).await;
    }

    async fn process_new_read_job(&mut self, mut job: fs::TransferJob, path: String) {
        let files = job.files().to_owned();
        let job_type = job.r#type;
        self.send(fs::new_dir(job.id, path.clone(), files.clone()))
            .await;
        job.is_remote = true;
        job.conn_id = self.inner.id();
        self.read_jobs.push(job);
        self.file_timer = crate::rustdesk_interval(time::interval(MILLI1));
        let audit_path = if job_type == fs::JobType::Printer {
            "Remote print".to_owned()
        } else {
            path
        };
        self.post_file_audit(
            FileAuditType::RemoteSend,
            &audit_path,
            Self::get_files_for_audit(job_type, files),
            json!({}),
        );
    }

    async fn handle_all_files_result(
        &mut self,
        id: i32,
        path: String,
        result: Result<Vec<u8>, String>,
    ) {
        match result {
            Err(err) => {
                self.send(fs::new_error(id, err, -1)).await;
            }
            Ok(bytes) => {
                // Deserialize FileDirectory from protobuf bytes and send as FileResponse
                match FileDirectory::parse_from_bytes(&bytes) {
                    Ok(fd) => {
                        let mut msg = Message::new();
                        let mut fr = FileResponse::new();
                        fr.set_dir(fd);
                        msg.set_file_response(fr);
                        self.send(msg).await;
                    }
                    Err(e) => {
                        self.send(fs::new_error(
                            id,
                            format!("deserialize failed for {}: {}", path, e),
                            -1,
                        ))
                        .await;
                    }
                }
            }
        }
    }

    fn read_empty_dirs(&mut self, dir: &str, include_hidden: bool) {
        let dir = dir.to_string();
        self.send_fs(ipc::FS::ReadEmptyDirs {
            dir,
            include_hidden,
        });
    }

    fn read_dir(&mut self, dir: &str, include_hidden: bool) {
        let dir = dir.to_string();
        self.send_fs(ipc::FS::ReadDir {
            dir,
            include_hidden,
        });
    }

    /// Create a new read job and start processing it (Connection-side).
    ///
    /// This is a generic Connection-side read job creation helper used for:
    /// - Generic file transfers on non-Windows platforms
    /// - Printer jobs on all platforms (including Windows)
    ///
    /// On Windows, generic file reads are delegated to CM via `start_read_job()` in
    /// `src/ui_cm_interface.rs` for elevated access. Printer jobs bypass this delegation
    /// since they read from in-memory data (`MemoryCursor`), not the filesystem.
    ///
    /// Both Connection-side and CM-side implementations use `TransferJob::new_read()`
    /// with similar parameters. When modifying job creation logic, ensure both paths
    /// stay in sync.
    async fn create_and_start_read_job(
        &mut self,
        id: i32,
        job_type: fs::JobType,
        data_source: fs::DataSource,
        file_num: i32,
        include_hidden: bool,
        overwrite_detection: bool,
        path: String,
        check_file_limit: bool,
    ) {
        #[cfg(target_os = "android")]
        let result = {
            let is_document = matches!(&data_source, fs::DataSource::FilePath(path) if fs::android::is_path(path));
            let read = move || {
                fs::TransferJob::new_read(
                    id,
                    job_type,
                    "".to_string(),
                    data_source,
                    file_num,
                    include_hidden,
                    false,
                    overwrite_detection,
                )
            };
            if is_document {
                tokio::task::spawn_blocking(read)
                    .await
                    .map_err(hbb_common::anyhow::Error::from)
                    .and_then(|result| result)
            } else {
                read()
            }
        };
        #[cfg(not(target_os = "android"))]
        let result = fs::TransferJob::new_read(
            id,
            job_type,
            "".to_string(),
            data_source,
            file_num,
            include_hidden,
            false,
            overwrite_detection,
        );
        match result {
            Err(err) => {
                self.send(fs::new_error(id, err, 0)).await;
            }
            Ok(job) => {
                if check_file_limit {
                    if let Err(msg) =
                        crate::ui_cm_interface::check_file_count_limit(job.files().len())
                    {
                        self.send(fs::new_error(id, msg, -1)).await;
                        return;
                    }
                }
                self.process_new_read_job(job, path).await;
            }
        }
    }

    #[inline]
    async fn send(&mut self, msg: Message) {
        allow_err!(self.stream.send(&msg).await);
    }

    pub fn alive_conns() -> Vec<i32> {
        ALIVE_CONNS.lock().unwrap().clone()
    }

    #[cfg(windows)]
    fn portable_check(&mut self) {
        if self.portable.is_installed || !self.is_remote() || !self.keyboard {
            return;
        }
        let running = portable_client::running();
        let show_elevation = !running;
        self.send_to_cm(ipc::Data::DataPortableService(
            ipc::DataPortableService::CmShowElevation(show_elevation),
        ));
        if self.authorized {
            let p = &mut self.portable;
            if Some(running) != p.last_running {
                p.last_running = Some(running);
                let mut misc = Misc::new();
                misc.set_portable_service_running(running);
                let mut msg = Message::new();
                msg.set_misc(misc);
                self.inner.send(msg.into());
            }
            let uac = crate::video_service::IS_UAC_RUNNING.lock().unwrap().clone();
            if p.last_uac != uac {
                p.last_uac = uac;
                if !uac || !running {
                    let mut misc = Misc::new();
                    misc.set_uac(uac);
                    let mut msg = Message::new();
                    msg.set_misc(misc);
                    self.inner.send(msg.into());
                }
            }
            let foreground_window_elevated = crate::video_service::IS_FOREGROUND_WINDOW_ELEVATED
                .lock()
                .unwrap()
                .clone();
            if p.last_foreground_window_elevated != foreground_window_elevated {
                p.last_foreground_window_elevated = foreground_window_elevated;
                if !foreground_window_elevated || !running {
                    let mut misc = Misc::new();
                    misc.set_foreground_window_elevated(foreground_window_elevated);
                    let mut msg = Message::new();
                    msg.set_misc(misc);
                    self.inner.send(msg.into());
                }
            }
        }
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn release_pressed_modifiers(&mut self) {
        for modifier in self.pressed_modifiers.iter() {
            rdev::simulate(&rdev::EventType::KeyRelease(*modifier)).ok();
        }
        self.pressed_modifiers.clear();
    }

    fn get_auto_disconenct_timer() -> Option<(Instant, u64)> {
        if Config::get_option("allow-auto-disconnect") == "Y" {
            let mut minute: u64 = Config::get_option("auto-disconnect-timeout")
                .parse()
                .unwrap_or(10);
            if minute == 0 {
                minute = 10;
            }
            Some((Instant::now(), minute))
        } else {
            None
        }
    }

    fn update_auto_disconnect_timer(&mut self) {
        self.auto_disconnect_timer
            .as_mut()
            .map(|t| t.0 = Instant::now());
    }

    #[cfg(feature = "hwcodec")]
    fn update_supported_encoding(&mut self) {
        let Some(last) = &self.last_supported_encoding else {
            return;
        };
        let usable = scrap::codec::Encoder::usable_encoding();
        let Some(usable) = usable else {
            return;
        };
        if usable.vp8 != last.vp8
            || usable.av1 != last.av1
            || usable.h264 != last.h264
            || usable.h265 != last.h265
        {
            let mut misc: Misc = Misc::new();
            let supported_encoding = SupportedEncoding {
                vp8: usable.vp8,
                av1: usable.av1,
                h264: usable.h264,
                h265: usable.h265,
                ..last.clone()
            };
            log::info!("update supported encoding: {:?}", supported_encoding);
            self.last_supported_encoding = Some(supported_encoding.clone());
            misc.set_supported_encoding(supported_encoding);
            let mut msg = Message::new();
            msg.set_misc(misc);
            self.inner.send(msg.into());
        };
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    async fn handle_cursor_switch_display(&mut self, pos: CursorPosition) {
        if self.multi_ui_session {
            return;
        }
        let displays = super::display_service::get_sync_displays();
        let d_index = displays.iter().position(|d| {
            let scale = d.scale;
            pos.x >= d.x
                && pos.y >= d.y
                && (pos.x - d.x) as f64 * scale < d.width as f64
                && (pos.y - d.y) as f64 * scale < d.height as f64
        });
        if let Some(d_index) = d_index {
            if self.display_idx != d_index {
                let mut misc = Misc::new();
                misc.set_follow_current_display(d_index as i32);
                let mut msg_out = Message::new();
                msg_out.set_misc(misc);
                self.send(msg_out).await;
            }
        }
    }

    #[inline]
    fn session_key(&self) -> SessionKey {
        SessionKey {
            peer_id: self.lr.my_id.clone(),
            name: self.lr.my_name.clone(),
            session_id: self.lr.session_id,
        }
    }

    fn is_authed_remote_conn(&self) -> bool {
        if let Some(id) = self.authed_conn_id.as_ref() {
            return id.conn_type() == AuthConnType::Remote;
        }
        false
    }

    fn is_authed_view_camera_conn(&self) -> bool {
        if let Some(id) = self.authed_conn_id.as_ref() {
            return id.conn_type() == AuthConnType::ViewCamera;
        }
        false
    }

    fn should_handle_render_broadcast_message(&self) -> bool {
        matches!(
            self.authed_conn_type(),
            Some(AuthConnType::Remote | AuthConnType::ViewCamera)
        )
    }

    fn should_handle_text_clipboard_message(&self) -> bool {
        matches!(self.authed_conn_type(), Some(AuthConnType::Remote))
    }

    fn scoped_update_option_message(&self, option: &OptionMessage) -> Option<OptionMessage> {
        match self.authed_conn_type() {
            Some(AuthConnType::ViewCamera) => Self::scoped_view_camera_option(option).0,
            Some(AuthConnType::Terminal) => Self::scoped_terminal_login_option(option).0,
            Some(AuthConnType::Remote | AuthConnType::FileTransfer | AuthConnType::PortForward)
            | None => None,
        }
    }

    fn authed_conn_type(&self) -> Option<AuthConnType> {
        self.authed_conn_id.as_ref().map(|id| id.conn_type())
    }

    async fn handle_authorized_scope_violation(&mut self, message: &'static str) -> bool {
        let conn_type = self
            .authed_conn_type()
            .map(AuthConnType::as_str)
            .unwrap_or("unknown");
        let is_first = self.scope_violation_messages.insert(message);
        if is_first {
            log::warn!(
                "Received out-of-scope message in {} session: {}",
                conn_type,
                message
            );
        } else {
            log::debug!(
                "Received repeated out-of-scope message in {} session: {}",
                conn_type,
                message
            );
        }
        if is_first && Config::get_bool_option(keys::OPTION_ALLOW_SCOPE_VIOLATION_ALARM) {
            self.post_session_scope_violation_alarm(message);
        }
        if Config::get_bool_option(keys::OPTION_ALLOW_SCOPE_VIOLATION_CLOSE) {
            self.send_close_reason_no_retry("Connection not allowed")
                .await;
            self.on_close("Session scope violation", true).await;
            return false;
        }
        true
    }

    fn authorized_scope_violation(&self, msg: &Message) -> Option<&'static str> {
        let Some(conn_type) = self.authed_conn_type() else {
            return (!Self::is_connection_housekeeping_message(msg)).then_some("session.auth_type");
        };
        Self::authorized_message_scope_violation(conn_type, msg)
    }

    async fn update_scoped_login_options(&mut self) {
        let Some(option) = self.options_in_login.take() else {
            #[cfg(target_os = "macos")]
            if self.authed_conn_type() == Some(AuthConnType::Remote) && !self.disable_video {
                sync_macos_retina_capture_state(true);
            }
            return;
        };
        let Some(conn_type) = self.authed_conn_type() else {
            // Unreachable, but just in case, we drop the options if the connection type is unknown.
            log::warn!(
                "Dropping scoped login options because authorized connection type is unknown"
            );
            return;
        };
        let (scoped, violation) = Self::scoped_login_option(conn_type, &option);
        if let Some(message) = violation {
            log::debug!(
                "Filtering {} session login options outside scope: {}",
                conn_type.as_str(),
                message
            );
        }
        if let Some(option) = scoped {
            self.update_options(&option).await;
        }
        #[cfg(target_os = "macos")]
        if conn_type == AuthConnType::Remote && !self.disable_video {
            sync_macos_retina_capture_state(true);
        }
    }

    fn scoped_login_option(
        conn_type: AuthConnType,
        option: &OptionMessage,
    ) -> (Option<OptionMessage>, Option<&'static str>) {
        match conn_type {
            AuthConnType::Remote => (Some(option.clone()), None),
            AuthConnType::ViewCamera => Self::scoped_view_camera_option(option),
            AuthConnType::Terminal => Self::scoped_terminal_login_option(option),
            AuthConnType::FileTransfer | AuthConnType::PortForward => {
                let violation = Self::option_has_any_field(option).then_some("login.option");
                (None, violation)
            }
        }
    }

    fn scoped_terminal_login_option(
        option: &OptionMessage,
    ) -> (Option<OptionMessage>, Option<&'static str>) {
        let mut scoped = OptionMessage::new();
        let mut violation = false;
        match option.terminal_persistent.enum_value() {
            Ok(value) => scoped.terminal_persistent = value.into(),
            Err(_) => violation = true,
        }
        if Self::option_has_non_terminal_login_field(option) {
            violation = true;
        }
        let scoped = Self::option_has_any_field(&scoped).then_some(scoped);
        (scoped, violation.then_some("login.option"))
    }

    fn authorized_message_scope_violation(
        conn_type: AuthConnType,
        msg: &Message,
    ) -> Option<&'static str> {
        if Self::is_connection_housekeeping_message(msg) {
            return None;
        }
        // Legacy clients can broadcast render-refresh messages to all opened sessions.
        // Clipboard messages may also be broadcast to FileTransfer/Terminal sessions while
        // the client still considers text clipboard sync required, and handlers ignore them.
        let noop_compat = match conn_type {
            AuthConnType::FileTransfer | AuthConnType::Terminal => {
                Self::is_render_broadcast_noop_compat_message(msg)
                    || Self::is_text_clipboard_noop_compat_message(msg)
            }
            AuthConnType::PortForward => Self::is_render_broadcast_noop_compat_message(msg),
            AuthConnType::ViewCamera => Self::is_text_clipboard_noop_compat_message(msg),
            _ => false,
        };
        if noop_compat {
            return None;
        }
        let allowed = match conn_type {
            AuthConnType::Remote => true,
            AuthConnType::FileTransfer => Self::is_file_transfer_scoped_message(msg),
            AuthConnType::PortForward => Self::is_port_forward_scoped_message(msg),
            AuthConnType::ViewCamera => Self::is_view_camera_scoped_message(msg),
            AuthConnType::Terminal => Self::is_terminal_scoped_message(msg),
        };
        (!allowed).then(|| Self::message_family(msg))
    }

    fn is_render_broadcast_noop_compat_message(msg: &Message) -> bool {
        let Some(message::Union::Misc(misc)) = msg.union.as_ref() else {
            return false;
        };
        match misc.union.as_ref() {
            Some(misc::Union::RefreshVideo(_)) | Some(misc::Union::RefreshVideoDisplay(_)) => true,
            Some(misc::Union::Option(option)) => Self::is_supported_decoding_only_option(option),
            _ => false,
        }
    }

    fn is_text_clipboard_noop_compat_message(msg: &Message) -> bool {
        matches!(
            msg.union.as_ref(),
            Some(message::Union::Clipboard(_)) | Some(message::Union::MultiClipboards(_))
        )
    }

    fn is_supported_decoding_only_option(option: &OptionMessage) -> bool {
        option.supported_decoding.is_some()
            && option.image_quality.enum_value() == Ok(ImageQuality::NotSet)
            && option.custom_image_quality == 0
            && option.custom_fps == 0
            && option.max_bitrate_kbps.is_none()
            && option.capture_scale_mode.is_none()
            && option.preferred_virtual_width.is_none()
            && option.preferred_virtual_height.is_none()
            && Self::is_bool_option_not_set(option.lock_after_session_end)
            && Self::is_bool_option_not_set(option.show_remote_cursor)
            && Self::is_bool_option_not_set(option.privacy_mode)
            && Self::is_bool_option_not_set(option.block_input)
            && Self::is_bool_option_not_set(option.disable_audio)
            && Self::is_bool_option_not_set(option.disable_clipboard)
            && Self::is_bool_option_not_set(option.enable_file_transfer)
            && Self::is_bool_option_not_set(option.disable_keyboard)
            && Self::is_bool_option_not_set(option.follow_remote_cursor)
            && Self::is_bool_option_not_set(option.follow_remote_window)
            && Self::is_bool_option_not_set(option.disable_camera)
            && Self::is_bool_option_not_set(option.terminal_persistent)
            && Self::is_bool_option_not_set(option.show_my_cursor)
            && Self::is_bool_option_not_set(option.disable_video)
            && Self::is_bool_option_not_set(option.takeover_active_session)
    }

    fn is_connection_housekeeping_message(msg: &Message) -> bool {
        match msg.union.as_ref() {
            Some(message::Union::LoginRequest(_)) => true,
            Some(message::Union::TestDelay(_)) => true,
            Some(message::Union::Misc(misc)) => {
                matches!(misc.union.as_ref(), Some(misc::Union::CloseReason(_)))
            }
            _ => false,
        }
    }

    fn is_file_transfer_scoped_message(msg: &Message) -> bool {
        match msg.union.as_ref() {
            Some(message::Union::FileAction(_)) | Some(message::Union::FileResponse(_)) => true,
            Some(message::Union::Misc(misc)) => Self::is_file_transfer_scoped_misc(misc),
            _ => false,
        }
    }

    fn is_file_transfer_scoped_misc(misc: &Misc) -> bool {
        #[cfg(windows)]
        if matches!(misc.union.as_ref(), Some(misc::Union::SelectedSid(_))) {
            return true;
        }
        #[cfg(not(windows))]
        let _ = misc;
        false
    }

    fn is_port_forward_scoped_message(msg: &Message) -> bool {
        matches!(
            msg.union.as_ref(),
            Some(message::Union::PortForwardChannel(_))
        )
    }

    fn is_terminal_scoped_message(msg: &Message) -> bool {
        match msg.union.as_ref() {
            Some(message::Union::TerminalAction(_)) => true,
            Some(message::Union::Misc(misc)) => Self::is_terminal_scoped_misc(misc),
            _ => false,
        }
    }

    fn is_terminal_scoped_misc(misc: &Misc) -> bool {
        match misc.union.as_ref() {
            Some(misc::Union::ChatMessage(_)) => true,
            Some(misc::Union::Option(option)) => Self::is_terminal_scoped_option(option),
            _ => false,
        }
    }

    fn is_terminal_scoped_option(option: &OptionMessage) -> bool {
        Self::scoped_terminal_login_option(option).1.is_none()
    }

    fn is_view_camera_scoped_message(msg: &Message) -> bool {
        match msg.union.as_ref() {
            Some(message::Union::ScreenshotRequest(_)) => true,
            Some(message::Union::Misc(misc)) => Self::is_view_camera_scoped_misc(misc),
            // Legacy clients may send auto-login input during view-camera connect.
            // The handlers intentionally ignore these messages for view-camera sessions.
            Some(message::Union::MouseEvent(_))
            | Some(message::Union::PointerDeviceEvent(_))
            | Some(message::Union::KeyEvent(_)) => true,
            Some(message::Union::AudioFrame(_))
            | Some(message::Union::VoiceCallRequest(_))
            | Some(message::Union::VoiceCallResponse(_)) => true,
            _ => false,
        }
    }

    fn is_view_camera_scoped_misc(misc: &Misc) -> bool {
        match misc.union.as_ref() {
            Some(misc::Union::SwitchDisplay(_))
            | Some(misc::Union::CaptureDisplays(_))
            | Some(misc::Union::RefreshVideo(_))
            | Some(misc::Union::RefreshVideoDisplay(_))
            | Some(misc::Union::VideoReceived(_))
            | Some(misc::Union::ChatMessage(_))
            | Some(misc::Union::AudioFormat(_))
            | Some(misc::Union::ClientRecordStatus(_))
            // Though these messages are not expected in normal view-camera sessions,
            // keep them allowed to avoid breaking existing clients that may send them.
            | Some(misc::Union::MessageQuery(_))
            | Some(misc::Union::TogglePrivacyMode(_))
            | Some(misc::Union::ToggleVirtualDisplay(_))
            | Some(misc::Union::ChangeResolution(_))
            | Some(misc::Union::ChangeDisplayResolution(_)) => true,
            Some(misc::Union::Option(option)) => Self::is_view_camera_scoped_option(option),
            #[cfg(windows)]
            Some(misc::Union::SelectedSid(_)) => true,
            _ => false,
        }
    }

    fn is_view_camera_scoped_option(option: &OptionMessage) -> bool {
        Self::scoped_view_camera_option(option).1.is_none()
    }

    // Keep these OptionMessage field lists in sync with message.proto and update_options().
    // New fields must be classified here before limited session types can receive them.
    fn scoped_view_camera_option(
        option: &OptionMessage,
    ) -> (Option<OptionMessage>, Option<&'static str>) {
        let mut scoped = OptionMessage::new();
        let mut violation = false;
        if option.image_quality.enum_value().is_ok() {
            scoped.image_quality = option.image_quality;
        }
        if option.custom_image_quality >= 0 {
            scoped.custom_image_quality = option.custom_image_quality;
        }
        if option.custom_fps >= 0 {
            scoped.custom_fps = option.custom_fps;
        }
        scoped.max_bitrate_kbps = option.max_bitrate_kbps;
        scoped.supported_decoding = option.supported_decoding.clone();
        if let Ok(value) = option.disable_audio.enum_value() {
            scoped.disable_audio = value.into();
        }
        if Self::option_has_non_view_camera_login_field(option) {
            violation = true;
        }
        let scoped = Self::option_has_any_field(&scoped).then_some(scoped);
        (scoped, violation.then_some("login.option"))
    }

    fn option_has_non_view_camera_login_field(option: &OptionMessage) -> bool {
        !(option.capture_scale_mode.is_none()
            && option.preferred_virtual_width.is_none()
            && option.preferred_virtual_height.is_none()
            && Self::is_bool_option_not_set(option.lock_after_session_end)
            && Self::is_bool_option_not_set(option.show_remote_cursor)
            && Self::is_bool_option_not_set(option.privacy_mode)
            && Self::is_bool_option_not_set(option.block_input)
            && Self::is_bool_option_not_set(option.disable_clipboard)
            && Self::is_bool_option_not_set(option.enable_file_transfer)
            && Self::is_bool_option_not_set(option.disable_keyboard)
            && Self::is_bool_option_not_set(option.follow_remote_cursor)
            && Self::is_bool_option_not_set(option.follow_remote_window)
            && Self::is_bool_option_not_set(option.disable_camera)
            && Self::is_bool_option_not_set(option.terminal_persistent)
            && Self::is_bool_option_not_set(option.show_my_cursor)
            && Self::is_bool_option_not_set(option.disable_video)
            && Self::is_bool_option_not_set(option.takeover_active_session))
    }

    fn option_has_non_terminal_login_field(option: &OptionMessage) -> bool {
        option.image_quality.enum_value() != Ok(ImageQuality::NotSet)
            || option.custom_image_quality != 0
            || option.custom_fps != 0
            || option.max_bitrate_kbps.is_some()
            || option.capture_scale_mode.is_some()
            || option.preferred_virtual_width.is_some()
            || option.preferred_virtual_height.is_some()
            || option.supported_decoding.is_some()
            || !Self::is_bool_option_not_set(option.lock_after_session_end)
            || !Self::is_bool_option_not_set(option.show_remote_cursor)
            || !Self::is_bool_option_not_set(option.privacy_mode)
            || !Self::is_bool_option_not_set(option.block_input)
            || !Self::is_bool_option_not_set(option.disable_audio)
            || !Self::is_bool_option_not_set(option.disable_clipboard)
            || !Self::is_bool_option_not_set(option.enable_file_transfer)
            || !Self::is_bool_option_not_set(option.disable_keyboard)
            || !Self::is_bool_option_not_set(option.follow_remote_cursor)
            || !Self::is_bool_option_not_set(option.follow_remote_window)
            || !Self::is_bool_option_not_set(option.disable_camera)
            || !Self::is_bool_option_not_set(option.show_my_cursor)
            || !Self::is_bool_option_not_set(option.disable_video)
            || !Self::is_bool_option_not_set(option.takeover_active_session)
    }

    fn option_has_any_field(option: &OptionMessage) -> bool {
        Self::option_has_non_terminal_login_field(option)
            || !Self::is_bool_option_not_set(option.terminal_persistent)
    }

    fn is_bool_option_not_set(option: hbb_common::protobuf::EnumOrUnknown<BoolOption>) -> bool {
        option.enum_value() == Ok(BoolOption::NotSet)
    }

    fn message_family(msg: &Message) -> &'static str {
        match msg.union.as_ref() {
            Some(message::Union::MouseEvent(_)) => "mouse_event",
            Some(message::Union::AudioFrame(_)) => "audio_frame",
            Some(message::Union::PointerDeviceEvent(_)) => "pointer_device_event",
            Some(message::Union::KeyEvent(_)) => "key_event",
            Some(message::Union::Clipboard(_)) => "clipboard",
            Some(message::Union::FileAction(_)) => "file_action",
            Some(message::Union::FileResponse(_)) => "file_response",
            Some(message::Union::VoiceCallRequest(_)) => "voice_call_request",
            Some(message::Union::VoiceCallResponse(_)) => "voice_call_response",
            Some(message::Union::MultiClipboards(_)) => "multi_clipboards",
            Some(message::Union::ScreenshotRequest(_)) => "screenshot_request",
            Some(message::Union::ScreenshotResponse(_)) => "screenshot_response",
            Some(message::Union::TerminalAction(_)) => "terminal_action",
            Some(message::Union::TerminalResponse(_)) => "terminal_response",
            Some(message::Union::PortForwardChannel(_)) => "port_forward_channel",
            Some(message::Union::OsLogin(_)) => "os_login",
            Some(message::Union::Misc(misc)) => Self::misc_message_family(misc),
            Some(_) => "message.other",
            None => "empty",
        }
    }

    fn misc_message_family(misc: &Misc) -> &'static str {
        match misc.union.as_ref() {
            Some(misc::Union::ChatMessage(_)) => "misc.chat_message",
            Some(misc::Union::SwitchDisplay(_)) => "misc.switch_display",
            Some(misc::Union::Option(_)) => "misc.option",
            Some(misc::Union::AudioFormat(_)) => "misc.audio_format",
            Some(misc::Union::CaptureDisplays(_)) => "misc.capture_displays",
            Some(misc::Union::ClientRecordStatus(_)) => "misc.client_record_status",
            Some(misc::Union::TogglePrivacyMode(_)) => "misc.toggle_privacy_mode",
            Some(misc::Union::ToggleVirtualDisplay(_)) => "misc.toggle_virtual_display",
            Some(misc::Union::SelectedSid(_)) => "misc.selected_sid",
            Some(misc::Union::ChangeResolution(_)) => "misc.change_resolution",
            Some(misc::Union::ChangeDisplayResolution(_)) => "misc.change_display_resolution",
            Some(misc::Union::MessageQuery(_)) => "misc.message_query",
            Some(misc::Union::FollowCurrentDisplay(_)) => "misc.follow_current_display",
            Some(misc::Union::SwitchSidesRequest(_)) => "misc.switch_sides_request",
            Some(misc::Union::KvmControl(_)) => "misc.kvm_control",
            Some(_) => "misc.other",
            None => "misc.empty",
        }
    }

    #[cfg(feature = "unix-file-copy-paste")]
    async fn handle_file_clip(&mut self, clip: clipboard::ClipboardFile) {
        if !self.authorized {
            log::debug!("Discarding file clipboard message before authorization");
            return;
        }
        let is_stopping_allowed = clip.is_stopping_allowed();
        let file_transfer_enabled = self.file_transfer_enabled();
        let stop = is_stopping_allowed && !file_transfer_enabled;
        log::debug!(
            "Process clipboard message from clip, stop: {}, is_stopping_allowed: {}, file_transfer_enabled: {}",
            stop, is_stopping_allowed, file_transfer_enabled);
        if !stop {
            use base::config::keys::OPTION_ONE_WAY_FILE_TRANSFER;
            // Note: Code will not reach here if `crate::get_builtin_option(OPTION_ONE_WAY_FILE_TRANSFER) == "Y"` is true.
            // Because `file-clipboard` service will not be subscribed.
            // But we still check it here to keep the same logic to windows version in `ui_cm_interface.rs`.
            if clip.is_beginning_message()
                && crate::get_builtin_option(OPTION_ONE_WAY_FILE_TRANSFER) == "Y"
            {
                // If one way file transfer is enabled, don't send clipboard file to client
            } else {
                // Maybe we should end the connection, because copy&paste files causes everything to wait.
                allow_err!(
                    self.stream
                        .send(&crate::clipboard_file::clip_2_msg(clip))
                        .await
                );
            }
        }
    }

    #[inline]
    #[cfg(feature = "unix-file-copy-paste")]
    fn try_empty_file_clipboard(&mut self) {
        try_empty_clipboard_files(ClipboardSide::Host, self.inner.id());
    }

    #[cfg(all(target_os = "windows", feature = "flutter"))]
    async fn send_printer_request(&mut self, data: Vec<u8>) {
        // This path is only used to identify the printer job.
        let path = format!("RustDesk://FsJob//Printer/{}", get_time());

        let msg = fs::new_send(0, fs::JobType::Printer, path.clone(), 1, false);
        self.send(msg).await;
        self.printer_data
            .retain(|(t, _, _)| t.elapsed().as_secs() < 60);
        self.printer_data.push((Instant::now(), path, data));
    }

    #[cfg(all(target_os = "windows", feature = "flutter"))]
    async fn send_remote_printing_disallowed(&mut self) {
        let mut msg_out = Message::new();
        let res = MessageBox {
            msgtype: "custom-nook-nocancel-hasclose".to_owned(),
            title: "remote-printing-disallowed-tile-tip".to_owned(),
            text: "remote-printing-disallowed-text-tip".to_owned(),
            link: "".to_owned(),
            ..Default::default()
        };
        msg_out.set_message_box(res);
        self.send(msg_out).await;
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    async fn update_terminal_persistence(&mut self, persistent: bool) {
        self.terminal_persistent = persistent;
        terminal_service::set_persistent(&self.terminal_service_id, persistent).ok();
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    async fn init_terminal_service(&mut self) {
        debug_assert!(self.terminal_user_token.is_some());
        let Some(user_token) = self.terminal_user_token.clone() else {
            // unreachable, but keep it for safety
            log::error!("Terminal user token is not set.");
            return;
        };
        if self.terminal_service_id.is_empty() {
            self.terminal_service_id = terminal_service::generate_service_id();
        }
        let s = Box::new(terminal_service::new(
            self.terminal_service_id.clone(),
            self.terminal_persistent,
            user_token.to_terminal_service_token(),
        ));
        s.on_subscribe(self.inner.clone());
        self.terminal_generic_service = Some(s);
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    async fn handle_terminal_action(&mut self, action: TerminalAction) -> ResultType<()> {
        debug_assert!(self.terminal_user_token.is_some());
        let Some(user_token) = self.terminal_user_token.clone() else {
            // unreacheable, but keep it for safety
            bail!("Terminal user token is not set.");
        };
        let mut proxy = terminal_service::TerminalServiceProxy::new(
            self.terminal_service_id.clone(),
            Some(self.terminal_persistent),
            user_token.to_terminal_service_token(),
        );

        match proxy.handle_action(&action) {
            Ok(Some(response)) => {
                let mut msg_out = Message::new();
                msg_out.set_terminal_response(response);
                self.send(msg_out).await;
            }
            Ok(None) => {
                // No response needed
            }
            Err(err) => {
                let mut response = TerminalResponse::new();
                let mut error = TerminalError::new();
                error.message = format!("Failed to handle action: {}", err);
                response.set_error(error);
                let mut msg_out = Message::new();
                msg_out.set_terminal_response(response);
                self.send(msg_out).await;
            }
        }

        Ok(())
    }
}

#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn insert_switch_sides_uuid(id: String, uuid: uuid::Uuid) {
    SWITCH_SIDES_UUID
        .lock()
        .unwrap()
        .insert(id, (tokio::time::Instant::now(), uuid));
}

#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn insert_pending_switch_sides_uuid(id: String, uuid: uuid::Uuid) -> bool {
    let mut uuids = PENDING_SWITCH_SIDES_UUID.lock().unwrap();
    uuids.retain(|_, (instant, _, _)| instant.elapsed() < SWITCH_SIDES_UUID_TTL);
    if uuids.get(&id).map(|(_, stored_uuid, _)| stored_uuid) == Some(&uuid) {
        return false;
    }
    uuids.insert(id, (tokio::time::Instant::now(), uuid, false));
    true
}

#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn has_pending_switch_sides_uuid(id: &str, uuid: &uuid::Uuid) -> bool {
    let mut uuids = PENDING_SWITCH_SIDES_UUID.lock().unwrap();
    uuids.retain(|_, (instant, _, _)| instant.elapsed() < SWITCH_SIDES_UUID_TTL);
    uuids
        .get(id)
        .map(|(_, stored_uuid, claimed)| stored_uuid == uuid && !*claimed)
        == Some(true)
}

#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn claim_pending_switch_sides_uuid(id: &str, uuid: &uuid::Uuid) -> bool {
    let mut uuids = PENDING_SWITCH_SIDES_UUID.lock().unwrap();
    uuids.retain(|_, (instant, _, _)| instant.elapsed() < SWITCH_SIDES_UUID_TTL);
    // Keep claimed entries until expiry so replaying a request cannot launch another connection.
    if let Some((_, stored_uuid, claimed)) = uuids.get_mut(id) {
        if stored_uuid == uuid && !*claimed {
            *claimed = true;
            return true;
        }
    }
    false
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
// IPC bootstrap summary:
// - Start CM when missing, then bridge bidirectional messages between this task and CM IPC.
async fn start_ipc(
    mut rx_to_cm: mpsc::UnboundedReceiver<ipc::Data>,
    tx_from_cm: mpsc::UnboundedSender<ipc::Data>,
) -> ResultType<()> {
    use hbb_common::anyhow::anyhow;

    loop {
        if !crate::platform::is_prelogin() {
            break;
        }
        sleep(1.).await;
    }
    let mut stream = None;
    if let Ok(s) = crate::ipc::connect(1000, "_cm").await {
        stream = Some(s);
    }
    if stream.is_none() {
        let args = vec!["--cm"];
        let run_done;
        if crate::platform::is_root() {
            let mut res = Ok(None);
            for _ in 0..10 {
                #[cfg(not(any(target_os = "linux")))]
                {
                    log::debug!("Start cm");
                    res = crate::platform::run_as_user(args.clone());
                }
                #[cfg(target_os = "linux")]
                {
                    log::debug!("Start cm");
                    res = crate::platform::run_as_user(args.clone(), None, None::<(&str, &str)>);
                }
                if res.is_ok() {
                    break;
                }
                log::error!("Failed to run cm: {res:?}");
                sleep(1.).await;
            }
            if let Some(task) = res? {
                super::CHILD_PROCESS.lock().unwrap().push(task);
            }
            run_done = true;
        } else {
            run_done = false;
        }
        if !run_done {
            log::debug!("Start cm");
            super::CHILD_PROCESS
                .lock()
                .unwrap()
                .push(crate::run_me(args)?);
        }
        for _ in 0..20 {
            sleep(0.3).await;
            if let Ok(s) = crate::ipc::connect(1000, "_cm").await {
                stream = Some(s);
                break;
            }
        }
    }
    if stream.is_none() {
        bail!("Failed to connect to connection manager");
    }

    let mut stream = stream.ok_or(anyhow!("none stream"))?;
    loop {
        tokio::select! {
            res = stream.next() => {
                match res {
                    Err(err) => {
                        return Err(err.into());
                    }
                    Ok(Some(data)) => {
                        match data {
                            ipc::Data::ClickTime(_)=> {
                                let ct = CLICK_TIME.load(Ordering::SeqCst);
                                let data = ipc::Data::ClickTime(ct);
                                stream.send(&data).await?;
                            }
                            // FileBlockFromCM: data is always sent separately via send_raw.
                            // The data field has #[serde(skip)], so it's empty after deserialization.
                            // Read the raw data bytes following this message.
                            //
                            // Note: Empty data (for empty files) is correctly handled. BytesCodec with
                            // raw=false adds a length prefix, so next_raw() returns empty BytesMut for
                            // zero-length frames. This mirrors the WriteBlock pattern below.
                            ipc::Data::FileBlockFromCM { id, file_num, data: _, compressed, conn_id } => {
                                let raw_data = stream.next_raw().await?;
                                tx_from_cm.send(ipc::Data::FileBlockFromCM {
                                    id,
                                    file_num,
                                    data: raw_data.into(),
                                    compressed,
                                    conn_id,
                                })?;
                            }
                            _ => {
                                tx_from_cm.send(data)?;
                            }
                        }
                    }
                    _ => {}
                }
            }
            res = rx_to_cm.recv() => {
                match res {
                    Some(data) => {
                        if let Data::FS(ipc::FS::WriteBlock{id,
                            file_num,
                            data,
                            compressed}) = data {
                                stream.send(&Data::FS(ipc::FS::WriteBlock{id, file_num, data: Bytes::new(), compressed})).await?;
                                stream.send_raw(data).await?;
                        } else {
                            stream.send(&data).await?;
                        }
                    }
                    None => {
                        bail!("expected");
                    }
                }
            }
        }
    }
}

// in case screen is sleep and blank, here to activate it
fn try_activate_screen() {
    #[cfg(windows)]
    std::thread::spawn(|| {
        mouse_move_relative(-6, -6);
        std::thread::sleep(std::time::Duration::from_millis(30));
        mouse_move_relative(6, 6);
    });
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum AlarmAuditType {
    IpWhitelist = 0,
    ExceedThirtyAttempts = 1,
    SixAttemptsWithinOneMinute = 2,
    // ExceedThirtyLoginAttempts = 3,
    // MultipleLoginsAttemptsWithinOneMinute = 4,
    // MultipleLoginsAttemptsWithinOneHour = 5,
    ExceedIPv6PrefixAttempts = 6,
    TerminalOsLoginBackoff = 7,
    TerminalOsLoginConcurrency = 8,
    SessionScopeViolation = 9,
    IdWhitelist = 10,
}

pub enum FileAuditType {
    RemoteSend = 0,
    RemoteReceive = 1,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct FileActionLog {
    id: i32,
    conn_id: i32,
    path: String,
    dir: bool,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct FileRenameLog {
    conn_id: i32,
    path: String,
    new_name: String,
}

struct FileRemoveLogControl {
    conn_id: i32,
    instant: Instant,
    removed_files: Vec<FileRemoveFile>,
    removed_dirs: Vec<FileRemoveDir>,
}

impl FileRemoveLogControl {
    fn new(conn_id: i32) -> Self {
        FileRemoveLogControl {
            conn_id,
            instant: Instant::now(),
            removed_files: vec![],
            removed_dirs: vec![],
        }
    }

    fn on_remove_file(&mut self, f: FileRemoveFile) -> Option<ipc::Data> {
        self.instant = Instant::now();
        self.removed_files.push(f.clone());
        Some(ipc::Data::FileTransferLog((
            "remove".to_string(),
            serde_json::to_string(&FileActionLog {
                id: f.id,
                conn_id: self.conn_id,
                path: f.path,
                dir: false,
            })
            .unwrap_or_default(),
        )))
    }

    fn on_remove_dir(&mut self, d: FileRemoveDir) -> Option<ipc::Data> {
        self.instant = Instant::now();
        let direct_child = |parent: &str, child: &str| {
            PathBuf::from(child).parent().map(|x| x.to_path_buf()) == Some(PathBuf::from(parent))
        };
        self.removed_files
            .retain(|f| !direct_child(&f.path, &d.path));
        self.removed_dirs
            .retain(|x| !direct_child(&d.path, &x.path));
        if !self
            .removed_dirs
            .iter()
            .any(|x| direct_child(&x.path, &d.path))
        {
            self.removed_dirs.push(d.clone());
        }
        Some(ipc::Data::FileTransferLog((
            "remove".to_string(),
            serde_json::to_string(&FileActionLog {
                id: d.id,
                conn_id: self.conn_id,
                path: d.path,
                dir: true,
            })
            .unwrap_or_default(),
        )))
    }

    fn on_timer(&mut self) -> Vec<ipc::Data> {
        if self.instant.elapsed().as_secs() < 1 {
            return vec![];
        }
        let mut v: Vec<ipc::Data> = vec![];
        self.removed_files
            .drain(..)
            .map(|f| {
                v.push(ipc::Data::FileTransferLog((
                    "remove".to_string(),
                    serde_json::to_string(&FileActionLog {
                        id: f.id,
                        conn_id: self.conn_id,
                        path: f.path,
                        dir: false,
                    })
                    .unwrap_or_default(),
                )));
            })
            .count();
        self.removed_dirs
            .drain(..)
            .map(|d| {
                v.push(ipc::Data::FileTransferLog((
                    "remove".to_string(),
                    serde_json::to_string(&FileActionLog {
                        id: d.id,
                        conn_id: self.conn_id,
                        path: d.path,
                        dir: true,
                    })
                    .unwrap_or_default(),
                )));
            })
            .count();
        v
    }
}

fn start_wakelock_thread() -> std::sync::mpsc::Sender<(usize, usize)> {
    // Check if we should keep awake during incoming sessions or while idle on macOS
    use crate::platform::{get_wakelock, WakeLock};
    let (tx, rx) = std::sync::mpsc::channel::<(usize, usize)>();
    std::thread::spawn(move || {
        let mut wakelock: Option<WakeLock> = None;
        let mut last_display = false;
        loop {
            match rx.recv() {
                Ok((conn_count, remote_count)) => {
                    let policy = WakeLockPolicy::current();
                    *WAKELOCK_POLICY_CACHE.lock().unwrap() = Some(policy);
                    match compute_wakelock_state(
                        conn_count,
                        remote_count,
                        policy.keep_awake_incoming,
                        policy.keep_awake_when_idle,
                        policy.service_stopped,
                    ) {
                        None => {
                            if wakelock.is_some() {
                                wakelock = None;
                                log::info!("drop wakelock");
                            }
                        }
                        Some(display) => {
                            if let Some(_w) = wakelock.as_mut() {
                                if display != last_display {
                                    #[cfg(any(target_os = "windows", target_os = "macos"))]
                                    {
                                        log::info!("set wakelock display to {display}");
                                        if let Err(e) = _w.set_display(display) {
                                            log::error!(
                                                "failed to set wakelock display to {display}: {e:?}"
                                            );
                                        }
                                    }
                                }
                            } else {
                                wakelock = Some(get_wakelock(display));
                            }
                            last_display = display;
                        }
                    }
                }
                Err(e) => {
                    log::error!("wakelock receive error: {e:?}");
                    break;
                }
            }
        }
    });
    tx
}

#[cfg(all(target_os = "windows", feature = "flutter"))]
pub fn on_printer_data(data: Vec<u8>) {
    crate::server::AUTHED_CONNS
        .lock()
        .unwrap()
        .iter()
        .filter(|c| c.printer)
        .next()
        .map(|c| {
            c.sender.send(Data::PrinterData(data)).ok();
        });
}

#[cfg(windows)]
pub struct PortableState {
    pub last_uac: bool,
    pub last_foreground_window_elevated: bool,
    pub last_running: Option<bool>,
    pub is_installed: bool,
}

#[cfg(windows)]
impl Default for PortableState {
    fn default() -> Self {
        Self {
            is_installed: crate::platform::is_installed(),
            last_uac: Default::default(),
            last_foreground_window_elevated: Default::default(),
            last_running: Default::default(),
        }
    }
}

impl Drop for Connection {
    fn drop(&mut self) {
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        self.release_pressed_modifiers();

        if let Some(s) = self.terminal_generic_service.as_ref() {
            s.join();
        }

        #[cfg(target_os = "windows")]
        if let Some(TerminalUserToken::CurrentLogonUser(token)) = self.terminal_user_token.take() {
            if token.as_raw() != 0 {
                unsafe {
                    hbb_common::allow_err!(CloseHandle(HANDLE(token.as_raw() as _)));
                };
            }
        }
    }
}

extern "C" fn connection_shutdown_hook() {
    // https://stackoverflow.com/questions/35980148/why-does-an-atexit-handler-panic-when-it-accesses-stdout
    // Please make sure there is no print in the call stack
    #[cfg(any(target_os = "windows", target_os = "linux"))]
    {
        *WALLPAPER_REMOVER.lock().unwrap() = None;
    }
    #[cfg(target_os = "macos")]
    {
        display_service::restore_resolutions_silent();
        privacy_mode::macos::restore_privacy_mode_silent();
        virtual_display_manager::reset_all_silent();
    }
}

#[cfg(target_os = "macos")]
fn sync_macos_retina_capture_state(notify: bool) {
    let (policy, prefer_1x_over_4k, prefer_1x_constrained) = video_service::VIDEO_QOS
        .lock()
        .unwrap()
        .macos_retina_capture_state();
    if scrap::quartz::set_retina_capture_state_with_constrained(
        policy,
        prefer_1x_over_4k,
        prefer_1x_constrained,
    ) && notify
    {
        display_service::notify_displays_changed();
    }
}

#[cfg(target_os = "macos")]
#[derive(Debug, Default)]
struct Retina {
    displays: Vec<DisplayInfo>,
}

#[cfg(target_os = "macos")]
impl Retina {
    #[inline]
    fn set_displays(&mut self, displays: &Vec<DisplayInfo>) {
        self.displays = displays.clone();
    }

    #[inline]
    fn on_mouse_event(&mut self, e: &mut MouseEvent, current: usize) {
        let evt_type = e.mask & crate::input::MOUSE_TYPE_MASK;
        // Delta-based events do not contain absolute coordinates.
        // Avoid applying Retina coordinate scaling to them.
        if evt_type == crate::input::MOUSE_TYPE_WHEEL
            || evt_type == crate::input::MOUSE_TYPE_TRACKPAD
            || evt_type == crate::input::MOUSE_TYPE_MOVE_RELATIVE
            || evt_type == crate::input::MOUSE_TYPE_KVM_RELATIVE
        {
            return;
        }
        let Some(d) = self.displays.get(current) else {
            return;
        };
        let s = d.scale;
        if s > 1.0 && e.x >= d.x && e.y >= d.y && e.x < d.x + d.width && e.y < d.y + d.height {
            e.x = d.x + ((e.x - d.x) as f64 / s) as i32;
            e.y = d.y + ((e.y - d.y) as f64 / s) as i32;
        }
    }

    #[inline]
    fn is_logical_point_in_display(x: i32, y: i32, d: &DisplayInfo) -> bool {
        if d.width <= 0 || d.height <= 0 {
            return false;
        }
        let scale = if d.scale.is_finite() && d.scale > 1.0 {
            d.scale
        } else {
            1.0
        };
        let logical_w = (d.width as f64 / scale).round() as i64;
        let logical_h = (d.height as f64 / scale).round() as i64;
        let x64 = x as i64;
        let y64 = y as i64;
        let dx = d.x as i64;
        let dy = d.y as i64;
        x64 >= dx && x64 < dx + logical_w && y64 >= dy && y64 < dy + logical_h
    }

    #[inline]
    fn is_mouse_move_out_of_logical_bounds(&self, me: &MouseEvent) -> bool {
        let evt_type = me.mask & crate::input::MOUSE_TYPE_MASK;
        if evt_type != crate::input::MOUSE_TYPE_MOVE || self.displays.is_empty() {
            return false;
        }
        !self
            .displays
            .iter()
            .any(|d| Self::is_logical_point_in_display(me.x, me.y, d))
    }

    #[inline]
    fn on_cursor_pos(&mut self, pos: &CursorPosition, current: usize) -> Option<Message> {
        let Some(d) = self.displays.get(current) else {
            return None;
        };
        let s = d.scale;
        if s > 1.0
            && pos.x >= d.x
            && pos.y >= d.y
            && (pos.x - d.x) as f64 * s < d.width as f64
            && (pos.y - d.y) as f64 * s < d.height as f64
        {
            let mut pos = pos.clone();
            pos.x = d.x + ((pos.x - d.x) as f64 * s) as i32;
            pos.y = d.y + ((pos.y - d.y) as f64 * s) as i32;
            let mut msg = Message::new();
            msg.set_cursor_position(pos);
            return Some(msg);
        }
        None
    }
}

/// Get control permission state from CONTROL_PERMISSIONS_ARRAY.
/// Returns: Some(false) if any disable, Some(true) if any enable (and no disable), None if not set.
pub fn get_control_permission_state(
    permission: hbb_common::rendezvous_proto::control_permissions::Permission,
    disable_if_has_disabled: bool,
) -> Option<bool> {
    let control_permissions = CONTROL_PERMISSIONS_ARRAY.lock().unwrap();
    let mut has_enable = false;
    let mut has_disable = false;
    for (_, cp) in control_permissions.iter() {
        match crate::get_control_permission(cp.permissions, permission) {
            Some(false) => has_disable = true,
            Some(true) => has_enable = true,
            None => {}
        }
    }
    if disable_if_has_disabled {
        if has_disable {
            Some(false)
        } else if has_enable {
            Some(true)
        } else {
            None
        }
    } else {
        if has_enable {
            Some(true)
        } else if has_disable {
            Some(false)
        } else {
            None
        }
    }
}

pub struct AuthedConn {
    pub conn_id: i32,
    pub conn_type: AuthConnType,
    pub disable_video: bool,
    pub session_key: SessionKey,
    pub peer_name: String,
    pub platform: String,
    pub connected_at: i64,
    pub sender: mpsc::UnboundedSender<Data>,
    pub printer: bool,
}

pub mod raii {
    // ALIVE_CONNS: all connections, including unauthorized connections
    // AUTHED_CONNS: all authorized connections
    // CONTROL_PERMISSIONS_ARRAY: all non-None control permissions

    use super::*;
    pub struct ConnectionID(i32);

    impl ConnectionID {
        pub fn new(id: i32) -> Self {
            ALIVE_CONNS.lock().unwrap().push(id);
            Self(id)
        }
    }

    impl Drop for ConnectionID {
        fn drop(&mut self) {
            let mut active_conns_lock = ALIVE_CONNS.lock().unwrap();
            active_conns_lock.retain(|&c| c != self.0);
        }
    }

    pub struct AuthedConnID(i32, AuthConnType, bool);

    impl AuthedConnID {
        pub(super) fn is_newer_session_remote(c: &AuthedConn, id: i32, key: &SessionKey) -> bool {
            c.conn_id > id && c.conn_type == AuthConnType::Remote && &c.session_key == key
        }

        /// Whether a newer remote control connection of this session has replaced this one. A
        /// controlling peer whose link dies reconnects while the connection it left behind runs
        /// on here until its own timeout; locking for that one would lock a session that has
        /// already resumed on its replacement.
        pub fn session_reconnected(id: i32, key: &SessionKey) -> bool {
            let conns = AUTHED_CONNS.lock().unwrap();
            conns
                .iter()
                .any(|c| Self::is_newer_session_remote(c, id, key))
        }

        pub fn new(
            conn_id: i32,
            conn_type: AuthConnType,
            register_video_qos: bool,
            session_key: SessionKey,
            sender: mpsc::UnboundedSender<Data>,
            lr: LoginRequest,
        ) -> Self {
            let printer = conn_type == crate::server::AuthConnType::Remote
                && crate::is_support_remote_print(&lr.version)
                && lr.my_platform == hbb_common::whoami::Platform::Windows.to_string();
            let disable_video =
                conn_type == crate::server::AuthConnType::Remote && !register_video_qos;
            let peer_name = privacy_mode::sanitize_peer_field(
                &lr.my_name,
                privacy_mode::PEER_NAME_MAX_CHARS,
            );
            let platform = privacy_mode::sanitize_peer_field(
                &lr.my_platform,
                privacy_mode::PEER_PLATFORM_MAX_CHARS,
            );
            let connected_at = hbb_common::get_time() / 1000;
            AUTHED_CONNS.lock().unwrap().push(AuthedConn {
                conn_id,
                conn_type,
                disable_video,
                session_key,
                peer_name,
                platform,
                connected_at,
                sender,
                printer,
            });
            Self::check_wake_lock();
            if conn_type == crate::server::AuthConnType::Remote && !disable_video {
                crate::hbbs_http::sync::notify_sessions_changed();
            }
            use std::sync::Once;
            static _ONCE: Once = Once::new();
            _ONCE.call_once(|| {
                shutdown_hooks::add_shutdown_hook(connection_shutdown_hook);
            });
            if register_video_qos {
                video_service::VIDEO_QOS
                    .lock()
                    .unwrap()
                    .on_connection_open(conn_id);
            }
            Self(conn_id, conn_type, register_video_qos)
        }

        pub fn unregister_video_qos(&mut self) {
            if self.2 {
                self.2 = false;
                scrap::codec::Encoder::update(scrap::codec::EncodingUpdate::Remove(self.0));
                video_service::VIDEO_QOS
                    .lock()
                    .unwrap()
                    .on_connection_close(self.0);
                #[cfg(target_os = "macos")]
                super::sync_macos_retina_capture_state(true);
            }
        }

        pub fn ensure_video_qos_registered(&mut self) {
            if !self.2
                && (self.1 == AuthConnType::Remote || self.1 == AuthConnType::ViewCamera)
            {
                self.2 = true;
                video_service::VIDEO_QOS
                    .lock()
                    .unwrap()
                    .on_connection_open(self.0);
            }
        }

        pub fn set_disable_video(&mut self, disable_video: bool) {
            if self.1 != AuthConnType::Remote {
                return;
            }
            let mut changed = false;
            {
                let mut conns = AUTHED_CONNS.lock().unwrap();
                if let Some(c) = conns.iter_mut().find(|c| c.conn_id == self.0) {
                    if c.disable_video != disable_video {
                        c.disable_video = disable_video;
                        changed = true;
                    }
                }
            }
            if changed {
                Self::check_wake_lock();
                crate::hbbs_http::sync::notify_sessions_changed();
            }
        }

        pub fn notify_video_state_changed(&self) {
            if self.1 == AuthConnType::Remote {
                Self::check_wake_lock();
                crate::hbbs_http::sync::notify_sessions_changed();
            }
        }

        fn check_wake_lock() {
            WAKELOCK_THREAD_STARTED.store(true, Ordering::Release);
            let (conn_count, remote_count) = {
                let conns = AUTHED_CONNS.lock().unwrap();
                wakelock_conn_counts(&conns)
            };
            allow_err!(WAKELOCK_SENDER
                .lock()
                .unwrap()
                .send((conn_count, remote_count)));
        }

        pub fn check_wake_lock_on_setting_changed() {
            let current = WakeLockPolicy::current();
            let cached = *WAKELOCK_POLICY_CACHE.lock().unwrap();
            if cached == Some(current) {
                return;
            }
            if !WAKELOCK_THREAD_STARTED.load(Ordering::Acquire)
                && (!current.keep_awake_when_idle || current.service_stopped)
                && AUTHED_CONNS.lock().unwrap().is_empty()
            {
                return;
            }
            Self::check_wake_lock();
        }

        #[cfg(windows)]
        pub fn non_port_forward_conn_count() -> usize {
            AUTHED_CONNS
                .lock()
                .unwrap()
                .iter()
                .filter(|c| c.conn_type != AuthConnType::PortForward)
                .count()
        }

        pub fn check_remove_session(conn_id: i32, key: SessionKey) {
            let mut lock = SESSIONS.lock().unwrap();
            let contains = lock.contains_key(&key);
            if contains {
                // No two remote connections with the same session key, just for ensure.
                let is_remote = AUTHED_CONNS
                    .lock()
                    .unwrap()
                    .iter()
                    .any(|c| c.conn_id == conn_id && c.conn_type == AuthConnType::Remote);
                // If there are 2 connections with the same peer_id and session_id, a remote connection and a file transfer or port forward connection,
                // If any of the connections is closed allowing retry, this will not be called;
                // If the file transfer/port forward connection is closed with no retry, the session should be kept for remote control menu action;
                // If the remote connection is closed with no retry, keep the session is not reasonable in case there is a retry button in the remote side, and ignore network fluctuations.
                let another_remote = AUTHED_CONNS.lock().unwrap().iter().any(|c| {
                    c.conn_id != conn_id
                        && c.session_key == key
                        && c.conn_type == AuthConnType::Remote
                });
                if is_remote || !another_remote {
                    lock.remove(&key);
                    log::info!("remove session");
                } else {
                    // Keep the session if there is another remote connection with same peer_id and session_id.
                    log::info!("skip remove session");
                }
            }
        }

        pub fn update_or_insert_session(
            key: SessionKey,
            password: Option<String>,
            tfa: Option<bool>,
        ) {
            let mut lock = SESSIONS.lock().unwrap();
            let session = lock.get_mut(&key);
            if let Some(session) = session {
                if let Some(password) = password {
                    session.random_password = password;
                }
                if let Some(tfa) = tfa {
                    session.tfa = tfa;
                }
            } else {
                lock.insert(
                    key,
                    Session {
                        random_password: password.unwrap_or_default(),
                        tfa: tfa.unwrap_or_default(),
                        last_recv_time: Arc::new(Mutex::new(Instant::now())),
                    },
                );
            }
        }

        pub fn set_session_2fa(key: SessionKey) {
            let mut lock = SESSIONS.lock().unwrap();
            let session = lock.get_mut(&key);
            if let Some(session) = session {
                session.tfa = true;
            } else {
                lock.insert(
                    key,
                    Session {
                        last_recv_time: Arc::new(Mutex::new(Instant::now())),
                        random_password: "".to_owned(),
                        tfa: true,
                    },
                );
            }
        }

        pub fn conn_type(&self) -> AuthConnType {
            self.1
        }
    }

    impl Drop for AuthedConnID {
        fn drop(&mut self) {
            let was_video_remote = self.1 == AuthConnType::Remote && self.2;
            self.unregister_video_qos();
            // Clear per-connection state to avoid stale behavior if conn ids are reused.
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            clear_relative_mouse_active(self.0);
            AUTHED_CONNS.lock().unwrap().retain(|c| c.conn_id != self.0);
            if was_video_remote {
                crate::hbbs_http::sync::notify_sessions_changed();
            }
            let remote_count = AUTHED_CONNS
                .lock()
                .unwrap()
                .iter()
                .filter(|c| c.conn_type == AuthConnType::Remote)
                .count();
            if remote_count == 0 {
                #[cfg(any(target_os = "windows", target_os = "linux"))]
                {
                    *WALLPAPER_REMOVER.lock().unwrap() = None;
                }
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                display_service::restore_resolutions();
                #[cfg(windows)]
                let _ = virtual_display_manager::reset_all();
                #[cfg(target_os = "macos")]
                if virtual_display_manager::macos::has_any_active() {
                    let _ = virtual_display_manager::reset_all();
                }
                #[cfg(target_os = "linux")]
                if self.1 == AuthConnType::Remote || self.1 == AuthConnType::ViewCamera {
                    wayland::try_close_portal_session();
                }
            }
            Self::check_wake_lock();
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            {
                use crate::whiteboard;
                whiteboard::unregister_whiteboard(whiteboard::get_key_cursor(self.0));
            }
        }
    }

    pub struct ControlPermissionsID {
        id: i32,
        control_permissions: Option<ControlPermissions>,
    }

    impl Drop for ControlPermissionsID {
        fn drop(&mut self) {
            if self.control_permissions.is_some() {
                let mut lock = CONTROL_PERMISSIONS_ARRAY.lock().unwrap();
                lock.retain(|(conn_id, _)| *conn_id != self.id);
            }
        }
    }
    impl ControlPermissionsID {
        pub fn new(id: i32, control_permissions: &Option<ControlPermissions>) -> Self {
            if let Some(s) = control_permissions {
                CONTROL_PERMISSIONS_ARRAY
                    .lock()
                    .unwrap()
                    .push((id, s.clone()));
            }
            Self {
                id,
                control_permissions: control_permissions.clone(),
            }
        }
    }
}

// An empty whitelist allows everyone.
//
// A peer connecting across servers reports `<its id>@<its own server>` (see
// `create_login_msg`), so the bare id is matched as well. That suffix is self-asserted and
// unsigned, so matching only the full form would reject the honest cross-server peer while
// an attacker just reports the bare id: it can produce false rejects but no true ones.
fn id_whitelist_allows(id_whitelist: &[String], my_id: &str) -> bool {
    if id_whitelist.is_empty() {
        return true;
    }
    let bare_id = my_id.split('@').next().unwrap_or(my_id);
    id_whitelist
        .iter()
        .any(|x| wildcard_match(x, my_id) || wildcard_match(x, bare_id))
}

// Drop `keys` whose last failure (`.0`, in minutes) is at least `window` old. A backwards
// clock gives a negative age and keeps the entry, so it never widens access.
fn decay_stale_failures(
    failures: &mut HashMap<String, (i32, i32, i32)>,
    keys: &[String],
    now: i32,
    window: i32,
) {
    for key in keys {
        if failures
            .get(key)
            .is_some_and(|v| now.saturating_sub(v.0) >= window)
        {
            failures.remove(key);
        }
    }
}

// Unconditionally forget `keys`, unlike `update_failure`'s remove path which requires the
// per-address entry to exist.
fn clear_failures(failures: &mut HashMap<String, (i32, i32, i32)>, keys: &[String]) {
    for key in keys {
        failures.remove(key);
    }
}

// Simple glob matching for the ID whitelist: '*' matches any sequence of characters
// (including the empty one), '?' matches exactly one character. Case-insensitive.
fn wildcard_match(pattern: &str, text: &str) -> bool {
    let p: Vec<char> = pattern.trim().to_lowercase().chars().collect();
    let t: Vec<char> = text.trim().to_lowercase().chars().collect();
    let (mut pi, mut ti) = (0, 0);
    let mut star: Option<(usize, usize)> = None;
    while ti < t.len() {
        if pi < p.len() && p[pi] == '*' {
            star = Some((pi + 1, ti));
            pi += 1;
        } else if pi < p.len() && (p[pi] == '?' || p[pi] == t[ti]) {
            pi += 1;
            ti += 1;
        } else if let Some((sp, st)) = star {
            pi = sp;
            ti = st + 1;
            star = Some((sp, st + 1));
        } else {
            return false;
        }
    }
    while pi < p.len() && p[pi] == '*' {
        pi += 1;
    }
    pi == p.len()
}

// A space around an entry ("10.0.0.1, 10.0.0.2") is ignored: `IpCidr` rejects " 10.0.0.2", so
// that address was blocked. Entries that are empty after the trim are dropped, so a
// whitespace-only value turns the list off, as in `check_id_whitelist` and the dialogs.
fn ip_whitelist_entries(option: &str) -> Vec<String> {
    option
        .split(',')
        .map(|x| x.trim().to_owned())
        .filter(|x| !x.is_empty())
        .collect()
}

const VRI1_PATH_RTT_FRESH_TTL: Duration = Duration::from_secs(5);
const VRI1_PATH_PROBE_EXPIRE: Duration = Duration::from_millis(1500);

/// Tracks out-of-band `VRI1` bare-path RTT probes strictly for HUD display and keepalive.
/// Uses strictly negative probe IDs (`<= -1`) so replies never collide with in-band reliable
/// `TestDelay` probes (`>= 1`) consumed by `VIDEO_QOS`.
#[derive(Debug, Default)]
struct Vri1PathRttTracker {
    next_id: i64,
    in_flight: Option<(i64, Instant)>,
    last_rtt: Option<(u32, Instant)>,
}

impl Vri1PathRttTracker {
    fn next_probe_id(&mut self, now: Instant) -> Option<i64> {
        if let Some((_, sent_at)) = self.in_flight {
            if now.saturating_duration_since(sent_at) < VRI1_PATH_PROBE_EXPIRE {
                return None;
            }
            self.in_flight = None;
        }
        self.next_id = self.next_id.wrapping_sub(1);
        if self.next_id >= 0 {
            self.next_id = -1;
        }
        Some(self.next_id)
    }

    fn on_sent(&mut self, probe_id: i64, now: Instant) {
        self.in_flight = Some((probe_id, now));
    }

    fn on_reply(&mut self, probe_id: i64, now: Instant) -> Option<u32> {
        let (expected_id, sent_at) = self.in_flight?;
        if expected_id != probe_id {
            return None;
        }
        self.in_flight = None;
        let rtt_ms = now.saturating_duration_since(sent_at).as_millis() as u32;
        self.last_rtt = Some((rtt_ms, now));
        Some(rtt_ms)
    }

    fn fresh_rtt_ms(&self, now: Instant) -> Option<u32> {
        let (rtt, updated_at) = self.last_rtt?;
        (now.saturating_duration_since(updated_at) <= VRI1_PATH_RTT_FRESH_TTL).then_some(rtt)
    }

    fn reset(&mut self) {
        self.in_flight = None;
        self.last_rtt = None;
    }
}

const VIDEO_OUTBOUND_QUEUE_CAP_RELAY: usize = 4;
const VIDEO_OUTBOUND_QUEUE_CAP_DIRECT: usize = 32;
const VIDEO_FRAME_MAX_AGE_RELAY: Duration = Duration::from_millis(250);
const VIDEO_FRAME_MAX_AGE_DIRECT: Duration = Duration::from_millis(2500);
const VIDEO_DROP_REFRESH_MIN_INTERVAL: Duration = Duration::from_millis(500);

fn video_frame_contains_keyframe(vf: &VideoFrame) -> bool {
    use base::message_proto::video_frame::Union::*;
    match &vf.union {
        Some(Vp8s(f)) | Some(Vp9s(f)) | Some(Av1s(f)) | Some(H264s(f)) | Some(H265s(f)) => {
            f.frames.iter().any(|e| e.key)
        }
        _ => false,
    }
}

fn is_switch_display_msg(msg: &Message) -> bool {
    matches!(
        &msg.union,
        Some(message::Union::Misc(misc))
            if matches!(&misc.union, Some(misc::Union::SwitchDisplay(_)))
    )
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct DroppedVideoFrame {
    display: usize,
    instant: Instant,
}

#[derive(Debug, Default)]
struct VideoQueueDrainOutcome {
    dropped: Vec<DroppedVideoFrame>,
    refresh_displays: Vec<usize>,
}

struct VideoOutboundQueue {
    items: VecDeque<(Instant, Arc<Message>)>,
    max_video_frames: usize,
    max_frame_age: Duration,
    awaiting_keyframe: HashSet<usize>,
    last_refresh_requested: HashMap<usize, Instant>,
    require_keyframe_after_swap: bool,
    post_swap_keyframe_seen: HashSet<usize>,
    swap_requested_at: Option<Instant>,
}

impl VideoOutboundQueue {
    fn new(is_relay: bool) -> Self {
        let mut q = Self {
            items: VecDeque::new(),
            max_video_frames: VIDEO_OUTBOUND_QUEUE_CAP_DIRECT,
            max_frame_age: VIDEO_FRAME_MAX_AGE_DIRECT,
            awaiting_keyframe: HashSet::new(),
            last_refresh_requested: HashMap::new(),
            require_keyframe_after_swap: false,
            post_swap_keyframe_seen: HashSet::new(),
            swap_requested_at: None,
        };
        q.set_relay_mode(is_relay);
        q
    }

    fn set_relay_mode(&mut self, is_relay: bool) {
        if is_relay {
            self.max_video_frames = VIDEO_OUTBOUND_QUEUE_CAP_RELAY;
            self.max_frame_age = VIDEO_FRAME_MAX_AGE_RELAY;
        } else {
            self.max_video_frames = VIDEO_OUTBOUND_QUEUE_CAP_DIRECT;
            self.max_frame_age = VIDEO_FRAME_MAX_AGE_DIRECT;
        }
    }

    /// Atomically resets queue state on Stage 2 hot-swap commit:
    /// drains old transport `VideoFrame`s (preserving control messages like `Misc::SwitchDisplay`),
    /// clears stale per-display throttle/awaiting state, and gates each display until its first
    /// post-swap keyframe arrives so the new `VRV1` channel strictly starts from an IDR.
    fn reset_on_hot_swap(&mut self, is_relay: bool, now: Instant) -> Vec<DroppedVideoFrame> {
        self.set_relay_mode(is_relay);
        let mut dropped = Vec::new();
        let mut kept = VecDeque::with_capacity(self.items.len());
        while let Some((inst, msg)) = self.items.pop_front() {
            if let Some(message::Union::VideoFrame(vf)) = &msg.union {
                dropped.push(DroppedVideoFrame {
                    display: vf.display as usize,
                    instant: inst,
                });
            } else {
                kept.push_back((inst, msg));
            }
        }
        self.items = kept;
        self.awaiting_keyframe.clear();
        self.last_refresh_requested.clear();
        self.require_keyframe_after_swap = true;
        self.post_swap_keyframe_seen.clear();
        self.swap_requested_at = Some(now);
        dropped
    }

    fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    fn video_frame_count(&self) -> usize {
        self.items
            .iter()
            .filter(|(_, m)| matches!(m.union, Some(message::Union::VideoFrame(_))))
            .count()
    }

    fn on_external_video_drop(&mut self, display: usize, now: Instant) -> bool {
        self.awaiting_keyframe.insert(display);
        let allowed = self
            .last_refresh_requested
            .get(&display)
            .map_or(true, |prev| {
                now.saturating_duration_since(*prev) >= VIDEO_DROP_REFRESH_MIN_INTERVAL
            });
        if allowed {
            self.last_refresh_requested.insert(display, now);
        }
        allowed
    }

    fn record_throttled_refresh(
        &mut self,
        display: usize,
        now: Instant,
        outcome: &mut VideoQueueDrainOutcome,
    ) {
        let allowed = self
            .last_refresh_requested
            .get(&display)
            .map_or(true, |prev| {
                now.saturating_duration_since(*prev) >= VIDEO_DROP_REFRESH_MIN_INTERVAL
            });
        if allowed {
            self.last_refresh_requested.insert(display, now);
            if !outcome.refresh_displays.contains(&display) {
                outcome.refresh_displays.push(display);
            }
        }
    }

    fn prune_display_video_frames(
        &mut self,
        display: usize,
        outcome: &mut VideoQueueDrainOutcome,
    ) -> usize {
        let mut removed = 0usize;
        let mut kept = VecDeque::with_capacity(self.items.len());
        while let Some((inst, msg)) = self.items.pop_front() {
            let matches_display = matches!(
                &msg.union,
                Some(message::Union::VideoFrame(vf)) if vf.display as usize == display
            );
            if matches_display {
                outcome.dropped.push(DroppedVideoFrame {
                    display,
                    instant: inst,
                });
                removed += 1;
            } else {
                kept.push_back((inst, msg));
            }
        }
        self.items = kept;
        removed
    }

    fn push(
        &mut self,
        instant: Instant,
        msg: Arc<Message>,
        now: Instant,
        outcome: &mut VideoQueueDrainOutcome,
    ) {
        if is_switch_display_msg(&msg) {
            self.items.push_back((instant, msg));
            return;
        }
        let Some(message::Union::VideoFrame(vf)) = &msg.union else {
            self.items.push_back((instant, msg));
            return;
        };
        let display = vf.display as usize;
        if video_frame_contains_keyframe(vf) {
            if self.require_keyframe_after_swap {
                self.post_swap_keyframe_seen.insert(display);
            }
            self.awaiting_keyframe.remove(&display);
            self.prune_display_video_frames(display, outcome);
            self.items.push_back((instant, msg));
            return;
        }

        if self.require_keyframe_after_swap && !self.post_swap_keyframe_seen.contains(&display) {
            outcome.dropped.push(DroppedVideoFrame { display, instant });
            if let Some(swap_at) = self.swap_requested_at {
                self.last_refresh_requested.entry(display).or_insert(swap_at);
            }
            self.record_throttled_refresh(display, now, outcome);
            return;
        }

        if self.awaiting_keyframe.contains(&display) {
            outcome.dropped.push(DroppedVideoFrame { display, instant });
            self.record_throttled_refresh(display, now, outcome);
            return;
        }

        if now.saturating_duration_since(instant) > self.max_frame_age {
            outcome.dropped.push(DroppedVideoFrame { display, instant });
            self.awaiting_keyframe.insert(display);
            self.prune_display_video_frames(display, outcome);
            self.record_throttled_refresh(display, now, outcome);
            return;
        }

        if self.video_frame_count() >= self.max_video_frames {
            let has_same_display = self.items.iter().any(|(_, m)| {
                matches!(
                    &m.union,
                    Some(message::Union::VideoFrame(existing)) if existing.display as usize == display
                )
            });
            if has_same_display {
                self.prune_display_video_frames(display, outcome);
                outcome.dropped.push(DroppedVideoFrame { display, instant });
                self.awaiting_keyframe.insert(display);
                self.record_throttled_refresh(display, now, outcome);
                return;
            }
            if let Some(victim_display) = self.items.iter().find_map(|(_, m)| match &m.union {
                Some(message::Union::VideoFrame(existing))
                    if !video_frame_contains_keyframe(existing) =>
                {
                    Some(existing.display as usize)
                }
                _ => None,
            }) {
                self.prune_display_video_frames(victim_display, outcome);
                self.awaiting_keyframe.insert(victim_display);
                self.record_throttled_refresh(victim_display, now, outcome);
            } else {
                outcome.dropped.push(DroppedVideoFrame { display, instant });
                self.awaiting_keyframe.insert(display);
                self.record_throttled_refresh(display, now, outcome);
                return;
            }
        }

        self.items.push_back((instant, msg));
    }

    fn pop_next(
        &mut self,
        now: Instant,
        outcome: &mut VideoQueueDrainOutcome,
    ) -> Option<(Instant, Arc<Message>)> {
        while let Some((instant, msg)) = self.items.pop_front() {
            if is_switch_display_msg(&msg) {
                return Some((instant, msg));
            }
            let Some(message::Union::VideoFrame(vf)) = &msg.union else {
                return Some((instant, msg));
            };
            let display = vf.display as usize;
            if video_frame_contains_keyframe(vf) {
                return Some((instant, msg));
            }
            if self.awaiting_keyframe.contains(&display) {
                outcome.dropped.push(DroppedVideoFrame { display, instant });
                self.record_throttled_refresh(display, now, outcome);
                continue;
            }
            if now.saturating_duration_since(instant) > self.max_frame_age {
                outcome.dropped.push(DroppedVideoFrame { display, instant });
                self.awaiting_keyframe.insert(display);
                self.record_throttled_refresh(display, now, outcome);
                continue;
            }
            return Some((instant, msg));
        }
        None
    }
}

enum TcpVideoSendStep {
    Done,
    InboundBytes(bytes::BytesMut),
    FastInput(Message),
    PeerClosed,
}

enum TcpVideoSendPhase {
    Ready(Vec<u8>),
    Flushing,
}

async fn step_tcp_video_send(
    tcp: &mut hbb_common::tcp::FramedStream,
    fast_input_rx: &mut Option<mpsc::Receiver<Message>>,
    phase: &mut TcpVideoSendPhase,
    deadline: Option<Instant>,
) -> ResultType<TcpVideoSendStep> {
    if deadline.is_some_and(|d| Instant::now() >= d) {
        bail!("Timeout");
    }
    let sleep_fut = deadline.map(time::sleep_until);
    tokio::pin!(sleep_fut);

    poll_fn(|cx| {
        if let Some(rx) = fast_input_rx.as_mut() {
            if let Poll::Ready(Some(msg)) = rx.poll_recv(cx) {
                return Poll::Ready(Ok(TcpVideoSendStep::FastInput(msg)));
            }
        }

        match FuturesStream::poll_next(Pin::new(&mut tcp.0), cx) {
            Poll::Ready(Some(Ok(mut bytes))) => {
                if let Some(key) = tcp.2.as_mut() {
                    if let Err(err) = key.dec(&mut bytes) {
                        return Poll::Ready(Err(err.into()));
                    }
                }
                return Poll::Ready(Ok(TcpVideoSendStep::InboundBytes(bytes)));
            }
            Poll::Ready(Some(Err(err))) => {
                return Poll::Ready(Err(err.into()));
            }
            Poll::Ready(None) => {
                return Poll::Ready(Ok(TcpVideoSendStep::PeerClosed));
            }
            Poll::Pending => {}
        }

        if deadline.is_some_and(|d| Instant::now() >= d) {
            return Poll::Ready(Err(hbb_common::anyhow::anyhow!("Timeout")));
        }

        loop {
            match phase {
                TcpVideoSendPhase::Ready(_) => {
                    match Sink::poll_ready(Pin::new(&mut tcp.0), cx) {
                        Poll::Ready(Ok(())) => {
                            if let TcpVideoSendPhase::Ready(raw) =
                                std::mem::replace(phase, TcpVideoSendPhase::Flushing)
                            {
                                let wire = if let Some(key) = tcp.2.as_mut() {
                                    key.enc(&raw)
                                } else {
                                    raw
                                };
                                if let Err(err) =
                                    Sink::start_send(Pin::new(&mut tcp.0), Bytes::from(wire))
                                {
                                    return Poll::Ready(Err(err.into()));
                                }
                            }
                        }
                        Poll::Ready(Err(err)) => {
                            return Poll::Ready(Err(err.into()));
                        }
                        Poll::Pending => break,
                    }
                }
                TcpVideoSendPhase::Flushing => match Sink::poll_flush(Pin::new(&mut tcp.0), cx) {
                    Poll::Ready(Ok(())) => {
                        return Poll::Ready(Ok(TcpVideoSendStep::Done));
                    }
                    Poll::Ready(Err(err)) => {
                        return Poll::Ready(Err(err.into()));
                    }
                    Poll::Pending => break,
                },
            }
        }

        if let Some(sleep) = sleep_fut.as_mut().as_pin_mut() {
            if sleep.poll(cx).is_ready() {
                return Poll::Ready(Err(hbb_common::anyhow::anyhow!("Timeout")));
            }
        }

        Poll::Pending
    })
    .await
}

async fn handle_fast_input_message(
    conn: &mut Connection,
    msg_in: Message,
    active_kcp: &Option<crate::kcp_stream::KcpStream>,
    last_recv_time: &mut Instant,
    vri1_path_rtt: &mut Vri1PathRttTracker,
) -> bool {
    let allowed = match msg_in.union.as_ref() {
        Some(message::Union::TestDelay(_)) => conn.is_authed_remote_conn(),
        Some(message::Union::MouseEvent(_) | message::Union::KeyEvent(_)) => {
            conn.is_authed_remote_conn()
        }
        _ => false,
    };
    if !allowed {
        return true;
    }
    let now = Instant::now();
    *last_recv_time = now;
    if let Some(ref t) = conn.session_last_recv_time {
        *t.lock().unwrap_or_else(|e| e.into_inner()) = now;
    }
    if let Some(message::Union::TestDelay(ref t)) = msg_in.union {
        if t.from_client {
            let mut msg_out = Message::new();
            msg_out.set_test_delay(t.clone());
            if active_kcp
                .as_ref()
                .and_then(|k| k.try_send_fast_input(&msg_out))
                .is_none()
            {
                conn.send(msg_out.into()).await;
            }
        } else {
            // Out-of-band VRI1 probe reply measures bare physical path RTT
            // for HUD/keepalive only; never overwrite in-band VideoQoS state.
            vri1_path_rtt.on_reply(t.time, now);
        }
        true
    } else {
        conn.on_message(msg_in).await
    }
}

async fn handle_inbound_stream_bytes(
    conn: &mut Connection,
    bytes: bytes::BytesMut,
    fast_input_rx: &mut Option<mpsc::Receiver<Message>>,
    active_kcp: &Option<crate::kcp_stream::KcpStream>,
    last_recv_time: &mut Instant,
) -> bool {
    let now = Instant::now();
    *last_recv_time = now;
    if let Some(t) = conn.session_last_recv_time.as_mut() {
        *t.lock().unwrap_or_else(|e| e.into_inner()) = now;
    }
    if let Ok(msg_in) = Message::parse_from_bytes(&bytes) {
        if !conn.on_message(msg_in).await {
            return false;
        }
        // Defense-in-depth: once authorized as a non-desktop session
        // (port_forward, file_transfer, terminal, view_camera),
        // immediately tear down any fast-input channel/key material.
        if conn.authorized && !conn.is_authed_remote_conn() {
            if let Some(ref k) = active_kcp {
                if k.is_fast_input_active() {
                    k.deactivate_fast_input();
                }
                if k.is_video_channel_active() {
                    k.deactivate_video_channel();
                }
            }
            *fast_input_rx = None;
        }
        if conn.port_forward_socket.is_some() && conn.authorized {
            log::info!(
                "Port forward, last_test_delay is none: {}",
                conn.last_test_delay.is_none()
            );
            // Avoid TestDelay reply injection into rdp data stream
            if conn.last_test_delay.is_none() {
                return false;
            }
        }
    }
    true
}

async fn send_video_frame_while_reading(
    conn: &mut Connection,
    msg: &Message,
    fast_input_rx: &mut Option<mpsc::Receiver<Message>>,
    active_kcp: &Option<crate::kcp_stream::KcpStream>,
    last_recv_time: &mut Instant,
    vri1_path_rtt: &mut Vri1PathRttTracker,
) -> ResultType<bool> {
    if !matches!(conn.stream, Stream::Tcp(_)) {
        conn.stream.send(msg).await?;
        return Ok(true);
    }
    let raw = msg.write_to_bytes()?;
    let deadline = match &conn.stream {
        Stream::Tcp(tcp) if tcp.3 > 0 => Some(Instant::now() + Duration::from_millis(tcp.3)),
        _ => None,
    };
    let mut phase = TcpVideoSendPhase::Ready(raw);
    loop {
        if deadline.is_some_and(|d| Instant::now() >= d) {
            bail!("Timeout");
        }
        let step = match &mut conn.stream {
            Stream::Tcp(tcp) => {
                step_tcp_video_send(tcp, fast_input_rx, &mut phase, deadline).await?
            }
            _ => return Ok(true),
        };
        match step {
            TcpVideoSendStep::Done => return Ok(true),
            TcpVideoSendStep::PeerClosed => {
                conn.on_close("Reset by the peer", true).await;
                return Ok(false);
            }
            TcpVideoSendStep::FastInput(msg_in) => {
                if !handle_fast_input_message(
                    conn,
                    msg_in,
                    active_kcp,
                    last_recv_time,
                    vri1_path_rtt,
                )
                .await
                {
                    return Ok(false);
                }
            }
            TcpVideoSendStep::InboundBytes(bytes) => {
                if !handle_inbound_stream_bytes(
                    conn,
                    bytes,
                    fast_input_rx,
                    active_kcp,
                    last_recv_time,
                )
                .await
                {
                    return Ok(false);
                }
            }
        }
    }
}

/// Resets transport-bound TestDelay / idle keepalive state upon Stage 2 hot-swap commit so
/// an orphaned probe on the replaced Relay stream never freezes RTT, starves VIDEO_QOS to
/// `MIN_AUTO_FPS`, or triggers a spurious 30s idle disconnect.
fn reset_transport_keepalive_on_hot_swap(
    last_test_delay: &mut Option<Instant>,
    last_recv_time: &mut Instant,
    session_last_recv_time: Option<&Arc<Mutex<Instant>>>,
) {
    *last_test_delay = None;
    let now = Instant::now();
    *last_recv_time = now;
    if let Some(t) = session_last_recv_time {
        *t.lock().unwrap_or_else(|e| e.into_inner()) = now;
    }
}

#[cfg(any(target_os = "macos", test))]
fn collect_macos_legacy_press_modifiers(msg: &KeyEvent, press: bool) -> Vec<ControlKey> {
    if !press {
        return Vec::new();
    }
    if msg.mode.enum_value_or(KeyboardMode::Legacy) != KeyboardMode::Legacy {
        return Vec::new();
    }
    if matches!(
        msg.union,
        Some(key_event::Union::Seq(_)) | Some(key_event::Union::Unicode(_))
    ) {
        return Vec::new();
    }
    let primary_ck = match msg.union {
        Some(key_event::Union::ControlKey(ck)) => ck.enum_value().ok(),
        _ => None,
    };
    let mut mods = Vec::with_capacity(msg.modifiers.len());
    for raw in &msg.modifiers {
        let Ok(ck) = raw.enum_value() else {
            continue;
        };
        let normalized = match ck {
            ControlKey::Control | ControlKey::RControl => ControlKey::Control,
            ControlKey::Shift | ControlKey::RShift => ControlKey::Shift,
            ControlKey::Alt | ControlKey::RAlt | ControlKey::Option | ControlKey::Menu => {
                ControlKey::Alt
            }
            ControlKey::Meta | ControlKey::RWin => ControlKey::Meta,
            _ => continue,
        };
        if primary_ck == Some(ck) || primary_ck == Some(normalized) {
            continue;
        }
        if !mods.contains(&normalized) {
            mods.push(normalized);
        }
    }
    mods
}

#[cfg(test)]
mod test {
    #[allow(unused)]
    use super::*;

    // The registry is process-global and the harness runs tests in parallel threads, so every
    // test that admits connections holds this first; a poisoned lock is still a lock.
    static UNAUTHORIZED_TESTS: std::sync::Mutex<()> = std::sync::Mutex::new(());

    fn unauthorized_count() -> usize {
        UNAUTHORIZED_CONNS.lock().unwrap().len()
    }

    #[test]
    fn test_collect_macos_legacy_press_modifiers_handles_dedup_and_mode_filtering() {
        // Legacy press with Ctrl + Meta on LeftArrow collects both modifiers in order.
        let mut evt = KeyEvent::new();
        evt.mode = KeyboardMode::Legacy.into();
        evt.set_control_key(ControlKey::LeftArrow);
        evt.modifiers.push(ControlKey::Control.into());
        evt.modifiers.push(ControlKey::Meta.into());
        evt.modifiers.push(ControlKey::RControl.into()); // deduped into Control
        assert_eq!(
            collect_macos_legacy_press_modifiers(&evt, true),
            vec![ControlKey::Control, ControlKey::Meta]
        );
        // press == false returns empty.
        assert!(collect_macos_legacy_press_modifiers(&evt, false).is_empty());

        // Map mode returns empty (client sends explicit modifier down/up).
        evt.mode = KeyboardMode::Map.into();
        assert!(collect_macos_legacy_press_modifiers(&evt, true).is_empty());

        // Pure Seq returns empty.
        let mut seq_evt = KeyEvent::new();
        seq_evt.mode = KeyboardMode::Legacy.into();
        seq_evt.set_seq("hello".to_owned());
        seq_evt.modifiers.push(ControlKey::Shift.into());
        assert!(collect_macos_legacy_press_modifiers(&seq_evt, true).is_empty());
    }

    #[test]
    fn test_ip_whitelist_entries_ignore_spaces_around_them() {
        let entries = ip_whitelist_entries("192.168.1.0/24, 10.0.0.1 ");
        assert_eq!(entries, vec!["192.168.1.0/24", "10.0.0.1"]);
        let ip: IpAddr = "10.0.0.1".parse().unwrap();
        assert!(entries
            .iter()
            .any(|x| IpCidr::from_str(x).map_or(false, |y| y.contains(ip))));
    }

    #[test]
    fn test_vri1_path_rtt_tracker_uses_negative_ids_expires_stale_and_resets() {
        let t0 = Instant::now();
        let mut tracker = Vri1PathRttTracker::default();
        assert_eq!(tracker.fresh_rtt_ms(t0), None);

        // Allocates strictly negative probe IDs to stay disjoint from positive in-band QoS probes.
        let id1 = tracker.next_probe_id(t0).unwrap();
        assert!(id1 < 0);
        tracker.on_sent(id1, t0);
        // While in flight (< 1500ms), does not allocate another probe.
        assert_eq!(tracker.next_probe_id(t0 + Duration::from_millis(500)), None);

        // Wrong ID (e.g. positive in-band probe ID) is ignored.
        assert_eq!(tracker.on_reply(1, t0 + Duration::from_millis(40)), None);
        // Matching negative ID records bare-path RTT.
        assert_eq!(
            tracker.on_reply(id1, t0 + Duration::from_millis(42)),
            Some(42)
        );
        assert_eq!(tracker.fresh_rtt_ms(t0 + Duration::from_secs(2)), Some(42));
        // Stale RTT beyond 5s TTL expires cleanly so HUD falls back to in-band delay.
        assert_eq!(tracker.fresh_rtt_ms(t0 + Duration::from_secs(6)), None);

        // Lost UDP probe expires after 1500ms without blocking future probes.
        let t1 = t0 + Duration::from_secs(7);
        let id2 = tracker.next_probe_id(t1).unwrap();
        assert!(id2 < 0 && id2 != id1);
        tracker.on_sent(id2, t1);
        let id3 = tracker
            .next_probe_id(t1 + Duration::from_millis(1600))
            .unwrap();
        assert!(id3 < 0 && id3 != id2);

        tracker.on_sent(id3, t1 + Duration::from_millis(1600));
        tracker.on_reply(id3, t1 + Duration::from_millis(1620));
        assert!(tracker.fresh_rtt_ms(t1 + Duration::from_millis(1625)).is_some());
        tracker.reset();
        assert_eq!(tracker.fresh_rtt_ms(t1 + Duration::from_millis(1625)), None);
    }

    #[test]
    fn test_ip_whitelist_entries_whitespace_only_is_off() {
        for option in ["", ",", " ", " , "] {
            assert!(ip_whitelist_entries(option).is_empty(), "{option:?}");
        }
        assert_eq!(ip_whitelist_entries("10.0.0.1, "), vec!["10.0.0.1"]);
    }

    fn make_test_video_msg(display: i32, key: bool, tag: u8, payload_len: usize) -> Arc<Message> {
        let mut vf = VideoFrame::new();
        vf.display = display;
        vf.set_h265s(EncodedVideoFrames {
            frames: vec![EncodedVideoFrame {
                data: vec![tag; payload_len].into(),
                key,
                ..Default::default()
            }],
            ..Default::default()
        });
        let mut msg = Message::new();
        msg.set_video_frame(vf);
        Arc::new(msg)
    }

    fn make_test_switch_display_msg(display: i32) -> Arc<Message> {
        let mut misc = Misc::new();
        misc.set_switch_display(SwitchDisplay {
            display,
            ..Default::default()
        });
        let mut msg = Message::new();
        msg.set_misc(misc);
        Arc::new(msg)
    }

    #[test]
    fn test_video_outbound_queue_bounds_expiry_keyframe_gating_and_switch_display() {
        let mut q = VideoOutboundQueue::new(true);
        let t0 = Instant::now();
        let mut out = VideoQueueDrainOutcome::default();

        // Fill relay cap (4 frames) on display 0 without drops.
        for i in 0..VIDEO_OUTBOUND_QUEUE_CAP_RELAY {
            q.push(
                t0,
                make_test_video_msg(0, i == 0, i as u8, 32),
                t0,
                &mut out,
            );
        }
        assert!(out.dropped.is_empty());
        assert!(out.refresh_displays.is_empty());
        assert_eq!(q.video_frame_count(), 4);

        // Interleave a SwitchDisplay message — must NEVER be dropped on overflow or keyframe prune.
        q.push(t0, make_test_switch_display_msg(1), t0, &mut out);

        // 5th P-frame overflows relay cap: evicts display 0 frames + drops incoming,
        // arms awaiting_keyframe, requests one throttled refresh, keeps SwitchDisplay!
        q.push(t0, make_test_video_msg(0, false, 5, 32), t0, &mut out);
        assert_eq!(out.dropped.len(), 5);
        assert_eq!(out.refresh_displays, vec![0]);
        assert!(q.awaiting_keyframe.contains(&0));
        assert_eq!(q.video_frame_count(), 0);

        // Subsequent P-frame while awaiting_keyframe is skipped immediately, and refresh is
        // throttled within 500ms.
        let mut out2 = VideoQueueDrainOutcome::default();
        q.push(
            t0 + Duration::from_millis(100),
            make_test_video_msg(0, false, 6, 32),
            t0 + Duration::from_millis(100),
            &mut out2,
        );
        assert_eq!(out2.dropped.len(), 1);
        assert!(out2.refresh_displays.is_empty());

        // Fresh keyframe clears awaiting_keyframe and sits AFTER SwitchDisplay in strict order.
        let mut out3 = VideoQueueDrainOutcome::default();
        q.push(
            t0 + Duration::from_millis(150),
            make_test_video_msg(0, true, 77, 32),
            t0 + Duration::from_millis(150),
            &mut out3,
        );
        assert!(!q.awaiting_keyframe.contains(&0));
        assert!(out3.dropped.is_empty());

        // Pop 1: SwitchDisplay preserved in exact order.
        let (_, first) = q
            .pop_next(t0 + Duration::from_millis(160), &mut out3)
            .unwrap();
        assert!(is_switch_display_msg(&first));
        // Pop 2: Fresh keyframe delivered cleanly.
        let (_, second) = q
            .pop_next(t0 + Duration::from_millis(160), &mut out3)
            .unwrap();
        assert!(matches!(second.union, Some(message::Union::VideoFrame(_))));

        // Expiry check: P-frame older than 250ms on relay is dropped on pop_next and gates
        // subsequent P-frames until a fresh IDR arrives.
        let mut out4 = VideoQueueDrainOutcome::default();
        let t1 = t0 + Duration::from_secs(2);
        q.push(t1, make_test_video_msg(0, false, 10, 32), t1, &mut out4);
        q.push(
            t1 + Duration::from_millis(50),
            make_test_video_msg(0, false, 11, 32),
            t1 + Duration::from_millis(50),
            &mut out4,
        );
        let expired_now = t1 + Duration::from_millis(300);
        assert!(q.pop_next(expired_now, &mut out4).is_none());
        assert_eq!(out4.dropped.len(), 2);
        assert!(q.awaiting_keyframe.contains(&0));
        assert_eq!(out4.refresh_displays, vec![0]);

        // New keyframe prunes older queued frames for the same display while keeping other displays.
        let mut out5 = VideoQueueDrainOutcome::default();
        let t2 = t1 + Duration::from_secs(2);
        q.set_relay_mode(false);
        q.push(t2, make_test_video_msg(0, true, 20, 32), t2, &mut out5);
        q.push(t2, make_test_video_msg(1, true, 21, 32), t2, &mut out5);
        q.push(t2, make_test_video_msg(0, false, 22, 32), t2, &mut out5);
        q.push(t2, make_test_video_msg(0, true, 23, 32), t2, &mut out5);
        assert_eq!(out5.dropped.len(), 2); // display 0's old frames 20 and 22 pruned
        let (_, d1) = q.pop_next(t2, &mut out5).unwrap();
        let (_, d0_new) = q.pop_next(t2, &mut out5).unwrap();
        match (&d1.union, &d0_new.union) {
            (
                Some(message::Union::VideoFrame(vf1)),
                Some(message::Union::VideoFrame(vf0)),
            ) => {
                assert_eq!(vf1.display, 1);
                assert_eq!(vf0.display, 0);
                assert!(video_frame_contains_keyframe(vf0));
            }
            _ => panic!("expected display 1 frame followed by display 0 keyframe"),
        }
    }

    #[test]
    fn test_video_outbound_queue_reset_on_hot_swap_drains_old_frames_and_gates_until_idr() {
        let mut q = VideoOutboundQueue::new(true);
        let t0 = Instant::now();
        let mut out = VideoQueueDrainOutcome::default();

        // Enqueue residual Relay video frames interleaved with Misc::SwitchDisplay.
        q.push(t0, make_test_video_msg(0, true, 1, 32), t0, &mut out);
        q.push(t0, make_test_video_msg(0, false, 2, 32), t0, &mut out);
        q.push(t0, make_test_switch_display_msg(1), t0, &mut out);
        q.push(t0, make_test_video_msg(1, false, 3, 32), t0, &mut out);
        assert!(out.dropped.is_empty());
        assert_eq!(q.video_frame_count(), 3);

        // Stage 2 hot-swap commit: drains all 3 old Relay VideoFrames, preserves SwitchDisplay,
        // switches limits to direct mode, and arms post-swap IDR gating.
        let t_swap = t0 + Duration::from_millis(50);
        let dropped_on_swap = q.reset_on_hot_swap(false, t_swap);
        assert_eq!(dropped_on_swap.len(), 3);
        assert_eq!(q.video_frame_count(), 0);
        assert_eq!(q.max_video_frames, VIDEO_OUTBOUND_QUEUE_CAP_DIRECT);

        // Residual pre-IDR P-frames within 500ms are dropped WITHOUT triggering a duplicate refresh
        // (connection.rs already triggers refresh_video_display(None) at t_swap).
        let mut out_early = VideoQueueDrainOutcome::default();
        let t_early = t_swap + Duration::from_millis(120);
        q.push(t_early, make_test_video_msg(0, false, 4, 32), t_early, &mut out_early);
        assert_eq!(out_early.dropped.len(), 1);
        assert!(
            out_early.refresh_displays.is_empty(),
            "must not double-refresh within 500ms of hot-swap"
        );

        // After 500ms without an IDR, a pre-IDR P-frame still drops AND triggers a throttled refresh.
        let mut out_late = VideoQueueDrainOutcome::default();
        let t_late = t_swap + VIDEO_DROP_REFRESH_MIN_INTERVAL;
        q.push(t_late, make_test_video_msg(0, false, 5, 32), t_late, &mut out_late);
        assert_eq!(out_late.dropped.len(), 1);
        assert_eq!(out_late.refresh_displays, vec![0]);

        // Post-swap IDR arrives for display 0 -> admitted, and subsequent P-frames for display 0 flow!
        let mut out_idr = VideoQueueDrainOutcome::default();
        let t_idr = t_late + Duration::from_millis(30);
        q.push(t_idr, make_test_video_msg(0, true, 6, 32), t_idr, &mut out_idr);
        q.push(t_idr, make_test_video_msg(0, false, 7, 32), t_idr, &mut out_idr);
        assert!(out_idr.dropped.is_empty());
        assert!(out_idr.refresh_displays.is_empty());

        // Display 1 has not received its post-swap IDR yet -> still blocked independently.
        let mut out_d1 = VideoQueueDrainOutcome::default();
        q.push(t_idr, make_test_video_msg(1, false, 8, 32), t_idr, &mut out_d1);
        assert_eq!(out_d1.dropped.len(), 1);
        assert_eq!(out_d1.refresh_displays, vec![1]);

        // Verify dequeue order: preserved SwitchDisplay -> display 0 IDR -> display 0 P-frame.
        let mut out_pop = VideoQueueDrainOutcome::default();
        let (_, first) = q.pop_next(t_idr, &mut out_pop).expect("SwitchDisplay");
        assert!(is_switch_display_msg(&first));
        let (_, second) = q.pop_next(t_idr, &mut out_pop).expect("display 0 IDR");
        match &second.union {
            Some(message::Union::VideoFrame(vf)) => {
                assert_eq!(vf.display, 0);
                assert!(video_frame_contains_keyframe(vf));
            }
            _ => panic!("expected display 0 IDR"),
        }
        let (_, third) = q.pop_next(t_idr, &mut out_pop).expect("display 0 P-frame");
        match &third.union {
            Some(message::Union::VideoFrame(vf)) => {
                assert_eq!(vf.display, 0);
                assert!(!video_frame_contains_keyframe(vf));
            }
            _ => panic!("expected display 0 P-frame"),
        }
        assert!(q.pop_next(t_idr, &mut out_pop).is_none());
    }

    #[tokio::test]
    async fn test_step_tcp_video_send_delivers_inbound_input_while_send_buffer_is_blocked() {
        use hbb_common::{
            sodiumoxide::crypto::secretbox,
            tcp::{Encrypt, FramedStream},
            tokio::net::TcpSocket,
        };

        let listener_sock = TcpSocket::new_v4().unwrap();
        listener_sock.set_reuseaddr(true).ok();
        listener_sock.set_recv_buffer_size(16 * 1024).ok();
        listener_sock
            .bind("127.0.0.1:0".parse().unwrap())
            .unwrap();
        let listener = listener_sock.listen(16).unwrap();
        let addr = listener.local_addr().unwrap();

        let connect_server = async {
            let sock = TcpSocket::new_v4().unwrap();
            sock.set_send_buffer_size(16 * 1024).ok();
            let stream = sock.connect(addr).await.unwrap();
            stream.set_nodelay(true).ok();
            let local = stream.local_addr().unwrap();
            FramedStream::from(stream, local)
        };
        let accept_client = async {
            let (stream, peer) = listener.accept().await.unwrap();
            stream.set_nodelay(true).ok();
            FramedStream::from(stream, peer)
        };
        let (mut server_tcp, mut client_tcp) = tokio::join!(connect_server, accept_client);

        // Enable real NaCl secretbox encryption on both ends so nonce & framing integrity are verified.
        let key = secretbox::gen_key();
        server_tcp.2 = Some(Encrypt::new(key.clone()));
        client_tcp.2 = Some(Encrypt::new(key));
        server_tcp.set_send_timeout(5_000);

        // Fill the server->client TCP buffers while the client is NOT reading until a video frame
        // genuinely blocks inside `step_tcp_video_send`.
        let mut expected_tags: Vec<u8> = Vec::new();
        let mut blocked_phase: Option<TcpVideoSendPhase> = None;
        let mut fast_rx: Option<mpsc::Receiver<Message>> = None;

        for tag in 1u8..=120 {
            let msg = make_test_video_msg(0, tag == 1, tag, 64 * 1024);
            let raw = msg.write_to_bytes().unwrap();
            let mut phase = TcpVideoSendPhase::Ready(raw);
            let probe_deadline = Some(Instant::now() + Duration::from_millis(25));
            match step_tcp_video_send(&mut server_tcp, &mut fast_rx, &mut phase, probe_deadline)
                .await
            {
                Ok(TcpVideoSendStep::Done) => {
                    expected_tags.push(tag);
                }
                Err(_) => {
                    // Kernel send buffer is now saturated and `phase` is mid-flush (or waiting ready).
                    expected_tags.push(tag);
                    blocked_phase = Some(phase);
                    break;
                }
                Ok(_) => panic!("unexpected inbound step before client sent anything"),
            }
        }
        let mut blocked_phase =
            blocked_phase.expect("expected loopback TCP send buffer to saturate while unread");

        // While server video send is blocked (with a long 5s deadline!), client sends encrypted
        // MouseEvent and KeyEvent. Server MUST receive and decrypt them in milliseconds!
        let mut mouse_msg = Message::new();
        mouse_msg.set_mouse_event(MouseEvent {
            x: 321,
            y: 654,
            ..Default::default()
        });
        let mut key_msg = Message::new();
        key_msg.set_key_event(KeyEvent {
            down: true,
            ..Default::default()
        });
        client_tcp.send(&mouse_msg).await.unwrap();
        client_tcp.send(&key_msg).await.unwrap();

        let mut events: Vec<&'static str> = Vec::new();
        let started = Instant::now();
        let long_deadline = Some(Instant::now() + Duration::from_secs(5));

        let step1 =
            step_tcp_video_send(&mut server_tcp, &mut fast_rx, &mut blocked_phase, long_deadline)
                .await
                .unwrap();
        events.push("inbound_mouse");
        let step2 =
            step_tcp_video_send(&mut server_tcp, &mut fast_rx, &mut blocked_phase, long_deadline)
                .await
                .unwrap();
        events.push("inbound_key");
        let input_latency = started.elapsed();
        assert!(
            input_latency < Duration::from_millis(500),
            "inbound input was starved behind blocked video send: {input_latency:?}"
        );
        // Video frame fetch notification MUST NOT fire while the send is still blocked/in-flight.
        assert!(!events.contains(&"video_fetched"));

        match step1 {
            TcpVideoSendStep::InboundBytes(bytes) => {
                let parsed = Message::parse_from_bytes(&bytes).unwrap();
                match parsed.union {
                    Some(message::Union::MouseEvent(me)) => {
                        assert_eq!((me.x, me.y), (321, 654));
                    }
                    other => panic!("expected MouseEvent, got {other:?}"),
                }
            }
            _ => panic!("expected InboundBytes for MouseEvent"),
        }
        match step2 {
            TcpVideoSendStep::InboundBytes(bytes) => {
                let parsed = Message::parse_from_bytes(&bytes).unwrap();
                match parsed.union {
                    Some(message::Union::KeyEvent(ke)) => assert!(ke.down),
                    other => panic!("expected KeyEvent, got {other:?}"),
                }
            }
            _ => panic!("expected InboundBytes for KeyEvent"),
        }

        // Now client drains all frames concurrently while server resumes and finishes the blocked send.
        let expected_count = expected_tags.len();
        let reader_task = tokio::spawn(async move {
            let mut got_tags = Vec::with_capacity(expected_count);
            for _ in 0..expected_count {
                let bytes = client_tcp.next().await.unwrap().unwrap();
                let msg = Message::parse_from_bytes(&bytes).unwrap();
                match msg.union {
                    Some(message::Union::VideoFrame(vf)) => match vf.union {
                        Some(base::message_proto::video_frame::Union::H265s(h)) => {
                            assert_eq!(h.frames.len(), 1);
                            assert_eq!(h.frames[0].data.len(), 64 * 1024);
                            got_tags.push(h.frames[0].data[0]);
                        }
                        other => panic!("unexpected video union: {other:?}"),
                    },
                    other => panic!("unexpected message: {other:?}"),
                }
            }
            got_tags
        });

        let finish_step =
            step_tcp_video_send(&mut server_tcp, &mut fast_rx, &mut blocked_phase, long_deadline)
                .await
                .unwrap();
        assert!(matches!(finish_step, TcpVideoSendStep::Done));
        events.push("send_done");
        events.push("video_fetched");
        assert_eq!(
            events,
            vec!["inbound_mouse", "inbound_key", "send_done", "video_fetched"]
        );

        let received_tags = reader_task.await.unwrap();
        assert_eq!(
            received_tags, expected_tags,
            "all encrypted video frames must arrive 100% lossless in exact order"
        );
    }

    #[tokio::test]
    async fn test_step_tcp_video_send_expired_deadline_returns_timeout_not_done() {
        use hbb_common::{tcp::FramedStream, tokio::net::TcpListener};

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (client_stream, accepted) = tokio::join!(
            hbb_common::tokio::net::TcpStream::connect(addr),
            listener.accept()
        );
        let client_stream = client_stream.unwrap();
        let (server_stream, peer) = accepted.unwrap();
        let _keep_client_alive = client_stream;
        let mut server_tcp = FramedStream::from(server_stream, peer);
        let mut fast_rx: Option<mpsc::Receiver<Message>> = None;

        let expired_deadline = Some(Instant::now() - Duration::from_millis(1));

        // Even when the TCP sink is immediately flushable, an expired deadline must return
        // Timeout rather than Done in both Ready and Flushing phases.
        let mut ready_phase = TcpVideoSendPhase::Ready(vec![1u8; 32]);
        match step_tcp_video_send(
            &mut server_tcp,
            &mut fast_rx,
            &mut ready_phase,
            expired_deadline,
        )
        .await
        {
            Err(err) => assert!(err.to_string().contains("Timeout"), "{err}"),
            Ok(_) => panic!("expected Timeout for expired deadline in Ready phase"),
        }

        let mut flushing_phase = TcpVideoSendPhase::Flushing;
        match step_tcp_video_send(
            &mut server_tcp,
            &mut fast_rx,
            &mut flushing_phase,
            expired_deadline,
        )
        .await
        {
            Err(err) => assert!(err.to_string().contains("Timeout"), "{err}"),
            Ok(_) => panic!("expected Timeout for expired deadline in Flushing phase"),
        }
    }

    #[test]
    fn test_hot_swap_resets_orphaned_test_delay_and_idle_timers() {
        // Simulate an in-flight TestDelay sent 5s ago on the replaced Relay stream and a
        // near-30s idle timestamp right before Stage 2 hot-swap commits.
        let mut last_test_delay = Some(Instant::now() - Duration::from_secs(5));
        let mut last_recv_time = Instant::now() - Duration::from_secs(29);
        let session_last_recv = Arc::new(Mutex::new(Instant::now() - Duration::from_secs(29)));

        reset_transport_keepalive_on_hot_swap(
            &mut last_test_delay,
            &mut last_recv_time,
            Some(&session_last_recv),
        );

        assert!(
            last_test_delay.is_none(),
            "orphaned Relay TestDelay must be cleared so next tick probes the new P2P stream"
        );
        assert!(
            last_recv_time.elapsed() < Duration::from_secs(1),
            "last_recv_time must refresh on hot-swap commit"
        );
        assert!(
            session_last_recv.lock().unwrap().elapsed() < Duration::from_secs(1),
            "session_last_recv_time must refresh on hot-swap commit"
        );
    }

    #[test]
    fn test_unauthorized_admission_is_per_address() {
        let _serial = UNAUTHORIZED_TESTS.lock().unwrap_or_else(|e| e.into_inner());
        let a: IpAddr = "203.0.113.1".parse().unwrap();
        let b: IpAddr = "203.0.113.2".parse().unwrap();
        let held: Vec<_> = (0..MAX_UNAUTHORIZED_CONNS_PER_ADDR as i32)
            .map(|i| admit_unauthorized(1_000_000 + i, a).unwrap())
            .collect();
        assert!(admit_unauthorized(1_000_100, a).is_none());
        assert!(
            held.iter().all(|u| !u.is_evicted()),
            "a refusal evicts nobody"
        );
        let other = admit_unauthorized(1_000_101, b).unwrap();
        assert!(!other.is_evicted());
        drop(held);
        assert!(admit_unauthorized(1_000_102, a).is_some());
    }

    /// A loopback TCP connection as create_tcp_connection sees it, and the controller's end,
    /// which never speaks: the connection stalls in the identity handshake.
    async fn stalled_incoming() -> (Stream, Stream, SocketAddr) {
        let listener = hbb_common::tcp::new_listener("127.0.0.1:0", false)
            .await
            .unwrap();
        let host = listener.local_addr().unwrap().to_string();
        let controller = hbb_common::socket_client::connect_tcp(host, 3000)
            .await
            .unwrap();
        let (accepted, addr) = listener.accept().await.unwrap();
        let served = Stream::Tcp(hbb_common::tcp::FramedStream::from(accepted, addr));
        (served, controller, addr)
    }

    // Live connections, not bookkeeping: with the limit reached by connections stalled in the
    // handshake, one more arrival is refused and the oldest handshake is ended at once, not on
    // a timer tick, so the live count never exceeds the limit and a place opens only then.
    #[tokio::test]
    async fn test_unauthorized_limit_bounds_live_handshakes() {
        let _serial = UNAUTHORIZED_TESTS.lock().unwrap_or_else(|e| e.into_inner());
        let server = crate::server::new_for_test();
        let mut controllers = Vec::new();
        let mut handshakes = Vec::new();
        for i in 0..MAX_UNAUTHORIZED_CONNS {
            let (served, controller, _) = stalled_incoming().await;
            controllers.push(controller);
            // Each from an address of its own, so only the global limit is in play.
            let addr: SocketAddr = format!("192.0.2.{}:1", i + 1).parse().unwrap();
            let server = server.clone();
            handshakes.push(tokio::spawn(async move {
                crate::server::create_tcp_connection(server, served, addr, true, Default::default())
                    .await
            }));
        }
        for _ in 0..200 {
            if unauthorized_count() == MAX_UNAUTHORIZED_CONNS {
                break;
            }
            hbb_common::sleep(0.02).await;
        }
        assert_eq!(unauthorized_count(), MAX_UNAUTHORIZED_CONNS);
        assert!(handshakes.iter().all(|h| !h.is_finished()));

        let (served, _controller, _) = stalled_incoming().await;
        let addr: SocketAddr = "192.0.2.200:1".parse().unwrap();
        let refused = crate::server::create_tcp_connection(
            server.clone(),
            served,
            addr,
            true,
            Default::default(),
        )
        .await;
        assert!(refused.is_err());
        let ended = hbb_common::timeout(2000, handshakes.remove(0)).await;
        assert!(
            matches!(ended, Ok(Ok(Err(_)))),
            "the oldest handshake ends on eviction"
        );
        assert_eq!(unauthorized_count(), MAX_UNAUTHORIZED_CONNS - 1);
        assert!(
            handshakes.iter().all(|h| !h.is_finished()),
            "only the oldest was ended"
        );

        drop(controllers);
        for h in handshakes {
            assert!(
                matches!(hbb_common::timeout(3000, h).await, Ok(Ok(Err(_)))),
                "a stalled handshake ends when its controller goes"
            );
        }
        assert_eq!(unauthorized_count(), 0, "no handshake outlives the test");
    }

    // The cap is on before the identity handshake reads. A header declaring one byte over it,
    // written to the wire as the codec would read it, ends the handshake on the header alone -
    // the payload is neither waited for nor read - and releases the place the connection held.
    #[tokio::test]
    async fn test_unauthorized_frame_is_refused_on_its_header() {
        use hbb_common::tokio::io::AsyncWriteExt;
        let _serial = UNAUTHORIZED_TESTS.lock().unwrap_or_else(|e| e.into_inner());
        let server = crate::server::new_for_test();
        let listener = hbb_common::tcp::new_listener("127.0.0.1:0", false)
            .await
            .unwrap();
        let (controller, accepted) = tokio::join!(
            tokio::net::TcpStream::connect(listener.local_addr().unwrap()),
            listener.accept()
        );
        let (mut controller, (accepted, addr)) = (controller.unwrap(), accepted.unwrap());
        let served = Stream::Tcp(hbb_common::tcp::FramedStream::from(accepted, addr));
        let handshake = tokio::spawn(async move {
            crate::server::create_tcp_connection(server, served, addr, true, Default::default())
                .await
        });
        let n = MAX_UNAUTHORIZED_MESSAGE + 1;
        controller
            .write_all(&(((n << 2) | 0x3) as u32).to_le_bytes())
            .await
            .unwrap();
        match hbb_common::timeout(2000, handshake).await {
            Ok(Ok(Err(e))) => assert!(e.to_string().contains("Too big packet"), "{}", e),
            Ok(Ok(Ok(_))) => panic!("a frame over the cap was accepted"),
            Ok(Err(e)) => panic!("the handshake task panicked: {}", e),
            Err(_) => panic!("the handshake waited for a payload the header should have refused"),
        }
        assert_eq!(unauthorized_count(), 0);
    }

    #[cfg(feature = "flutter")]
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[test]
    fn test_pending_switch_sides_uuid_is_claimed_once() {
        let id = uuid::Uuid::new_v4().to_string();
        let uuid = uuid::Uuid::new_v4();
        let other_uuid = uuid::Uuid::new_v4();
        assert!(insert_pending_switch_sides_uuid(id.clone(), uuid.clone()));

        assert!(!insert_pending_switch_sides_uuid(id.clone(), uuid.clone()));
        assert!(has_pending_switch_sides_uuid(&id, &uuid));
        assert!(!has_pending_switch_sides_uuid(&id, &other_uuid));
        assert!(!claim_pending_switch_sides_uuid("other-peer", &uuid));
        assert!(!claim_pending_switch_sides_uuid(&id, &other_uuid));
        assert!(claim_pending_switch_sides_uuid(&id, &uuid));
        assert!(!has_pending_switch_sides_uuid(&id, &uuid));
        assert!(!claim_pending_switch_sides_uuid(&id, &uuid));
        assert!(!insert_pending_switch_sides_uuid(id, uuid));
    }

    #[test]
    fn login_scope_latches_session_scope_across_login_retries() {
        let port_forward = |host: &str| {
            let mut lr = LoginRequest::new();
            lr.my_id = "peer".to_owned();
            lr.set_port_forward(PortForward {
                host: host.to_owned(),
                port: 3389,
                ..Default::default()
            });
            lr
        };
        let first = port_forward("localhost");
        let scope = |lr: &LoginRequest| Connection::login_scope_digest(lr);

        // A retry may carry new credentials, profile data, options, and unknown fields.
        let mut retry = port_forward("localhost");
        retry.password = "secret".into();
        retry.hwid = "hwid".into();
        retry.os_login = Some(OSLogin {
            username: "admin".to_owned(),
            ..Default::default()
        })
        .into();
        retry.my_name = "New Display Name".to_owned();
        retry.avatar = "data:image/png;base64,AAAA".to_owned();
        retry
            .special_fields
            .mut_unknown_fields()
            .add_varint(9999, 1);
        assert_eq!(scope(&first), scope(&retry));

        // It may not change the controller identity, move the target, or switch type.
        let mut rotated_id = first.clone();
        rotated_id.my_id = "rotated-id".to_owned();
        assert_ne!(scope(&first), scope(&rotated_id));
        assert_ne!(scope(&first), scope(&port_forward("10.0.0.5")));
        let mut moved_port = port_forward("localhost");
        moved_port.mut_port_forward().port = 22;
        assert_ne!(scope(&first), scope(&moved_port));
        let terminal = |service_id: &str| {
            let mut lr = LoginRequest::new();
            lr.my_id = "peer".to_owned();
            lr.set_terminal(Terminal {
                service_id: service_id.to_owned(),
                ..Default::default()
            });
            lr
        };
        assert_ne!(scope(&first), scope(&terminal("")));
        assert_ne!(scope(&terminal("a")), scope(&terminal("b")));
    }

    #[test]
    fn test_wildcard_match() {
        // Exact match.
        assert!(wildcard_match("123456789", "123456789"));
        assert!(!wildcard_match("123456789", "123456780"));
        assert!(!wildcard_match("12345678", "123456789"));
        assert!(!wildcard_match("123456789", "12345678"));
        // Case-insensitive.
        assert!(wildcard_match("MyCustomId", "mycustomid"));
        // '*' matches any sequence.
        assert!(wildcard_match("*", "123456789"));
        assert!(wildcard_match("*", ""));
        assert!(wildcard_match("*", "*abc"));
        assert!(wildcard_match("123*", "123456789"));
        assert!(wildcard_match("123*", "123"));
        assert!(wildcard_match("12*", "12*9"));
        assert!(!wildcard_match("123*", "124456789"));
        assert!(wildcard_match("*789", "123456789"));
        assert!(wildcard_match("1*9", "123456789"));
        assert!(wildcard_match("1*4*9", "123456789"));
        assert!(!wildcard_match("1*4*9", "123456780"));
        assert!(wildcard_match("*456*", "123456789"));
        // '?' matches exactly one character.
        assert!(wildcard_match("12345678?", "123456789"));
        assert!(!wildcard_match("123456789?", "123456789"));
        assert!(wildcard_match("???456???", "123456789"));
        assert!(wildcard_match("1?3*7?9", "123456789"));
        // Whitespace around entries is ignored.
        assert!(wildcard_match(" 123456789 ", "123456789"));
    }

    #[test]
    fn test_id_whitelist_allows() {
        let list = |v: &[&str]| v.iter().map(|x| x.to_string()).collect::<Vec<_>>();

        // An empty whitelist allows everyone.
        assert!(id_whitelist_allows(&[], "123456789"));

        // Same server: the peer reports a bare id.
        assert!(id_whitelist_allows(&list(&["123456789"]), "123456789"));
        assert!(!id_whitelist_allows(&list(&["123456789"]), "987654321"));

        // Cross server: the peer appends its own server, which must not reject it.
        assert!(id_whitelist_allows(
            &list(&["123456789"]),
            "123456789@example.com:21116"
        ));
        // Cross server from web, whose server is a WebSocket URI.
        assert!(id_whitelist_allows(
            &list(&["123456789"]),
            "123456789@wss://example.com:21118/ws/id"
        ));
        // A different id is still rejected, suffix or not.
        assert!(!id_whitelist_allows(
            &list(&["123456789"]),
            "987654321@example.com:21116"
        ));

        // An entry pinned to one server keeps matching that exact form.
        assert!(id_whitelist_allows(
            &list(&["123456789@example.com:21116"]),
            "123456789@example.com:21116"
        ));
        assert!(!id_whitelist_allows(
            &list(&["123456789@example.com:21116"]),
            "123456789@other.com:21116"
        ));
        // ... and no longer matches the bare id, which is the point of pinning.
        assert!(!id_whitelist_allows(
            &list(&["123456789@example.com:21116"]),
            "123456789"
        ));

        // Wildcards keep working on both forms.
        assert!(id_whitelist_allows(&list(&["abc*"]), "abcdef"));
        assert!(id_whitelist_allows(
            &list(&["abc*"]),
            "abcdef@example.com:21116"
        ));
        assert!(id_whitelist_allows(
            &list(&["*"]),
            "123456789@example.com:21116"
        ));

        // Any entry of the list is enough.
        assert!(id_whitelist_allows(
            &list(&["111111111", "123456789", "222222222"]),
            "123456789@example.com:21116"
        ));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn retina() {
        let mut retina = Retina {
            displays: vec![DisplayInfo {
                x: 10,
                y: 10,
                width: 1000,
                height: 1000,
                scale: 2.0,
                ..Default::default()
            }],
        };
        let mut mouse: MouseEvent = MouseEvent {
            x: 510,
            y: 510,
            ..Default::default()
        };
        retina.on_mouse_event(&mut mouse, 0);
        assert_eq!(mouse.x, 260);
        assert_eq!(mouse.y, 260);
        let pos = CursorPosition {
            x: 260,
            y: 260,
            ..Default::default()
        };
        let msg = retina.on_cursor_pos(&pos, 0).unwrap();
        let pos = msg.cursor_position();
        assert_eq!(pos.x, 510);
        assert_eq!(pos.y, 510);
    }

    fn msg(set: impl FnOnce(&mut Message)) -> Message {
        let mut msg = Message::new();
        set(&mut msg);
        msg
    }

    fn misc_msg(set: impl FnOnce(&mut Misc)) -> Message {
        msg(|msg| {
            let mut misc = Misc::new();
            set(&mut misc);
            msg.set_misc(misc);
        })
    }

    fn option_msg(set: impl FnOnce(&mut OptionMessage)) -> Message {
        misc_msg(|misc| {
            let mut option = OptionMessage::new();
            set(&mut option);
            misc.set_option(option);
        })
    }

    fn assert_scopes(
        conn_type: AuthConnType,
        cases: impl IntoIterator<Item = (Message, Option<&'static str>)>,
    ) {
        for (msg, expected) in cases {
            assert_eq!(
                Connection::authorized_message_scope_violation(conn_type, &msg),
                expected
            );
        }
    }

    #[test]
    fn session_scope_allows_only_messages_for_authenticated_session_type() {
        let cases = [
            (
                AuthConnType::FileTransfer,
                vec![
                    (msg(|m| m.set_file_action(FileAction::new())), None),
                    (msg(|m| m.set_file_response(FileResponse::new())), None),
                    (msg(|m| m.set_login_request(LoginRequest::new())), None),
                    (
                        msg(|m| m.set_screenshot_request(ScreenshotRequest::new())),
                        Some("screenshot_request"),
                    ),
                    (
                        misc_msg(|m| m.set_capture_displays(CaptureDisplays::new())),
                        Some("misc.capture_displays"),
                    ),
                    (
                        misc_msg(|m| m.set_switch_sides_request(SwitchSidesRequest::new())),
                        Some("misc.switch_sides_request"),
                    ),
                    (msg(|m| m.set_clipboard(Clipboard::new())), None),
                    (
                        msg(|m| m.set_multi_clipboards(MultiClipboards::new())),
                        None,
                    ),
                    (misc_msg(|m| m.set_refresh_video(true)), None),
                    (misc_msg(|m| m.set_refresh_video_display(0)), None),
                    (
                        option_msg(|o| {
                            o.supported_decoding =
                                hbb_common::protobuf::MessageField::some(Default::default())
                        }),
                        None,
                    ),
                    (
                        option_msg(|o| {
                            o.supported_decoding =
                                hbb_common::protobuf::MessageField::some(Default::default());
                            o.disable_audio = BoolOption::Yes.into();
                        }),
                        Some("misc.option"),
                    ),
                    (
                        msg(|m| m.set_port_forward_channel(PortForwardChannel::new())),
                        Some("port_forward_channel"),
                    ),
                ],
            ),
            (
                AuthConnType::Terminal,
                vec![
                    (msg(|m| m.set_terminal_action(TerminalAction::new())), None),
                    (
                        option_msg(|o| o.terminal_persistent = BoolOption::Yes.into()),
                        None,
                    ),
                    (
                        msg(|m| m.set_screenshot_request(ScreenshotRequest::new())),
                        Some("screenshot_request"),
                    ),
                    (
                        msg(|m| m.set_file_action(FileAction::new())),
                        Some("file_action"),
                    ),
                    (
                        misc_msg(|m| m.set_toggle_privacy_mode(TogglePrivacyMode::new())),
                        Some("misc.toggle_privacy_mode"),
                    ),
                    (
                        misc_msg(|m| m.set_switch_sides_request(SwitchSidesRequest::new())),
                        Some("misc.switch_sides_request"),
                    ),
                    (misc_msg(|m| m.set_chat_message(ChatMessage::new())), None),
                    (msg(|m| m.set_clipboard(Clipboard::new())), None),
                    (
                        msg(|m| m.set_multi_clipboards(MultiClipboards::new())),
                        None,
                    ),
                    (
                        misc_msg(|m| m.set_toggle_virtual_display(ToggleVirtualDisplay::new())),
                        Some("misc.toggle_virtual_display"),
                    ),
                    (
                        misc_msg(|m| m.set_change_resolution(Resolution::new())),
                        Some("misc.change_resolution"),
                    ),
                    (
                        misc_msg(|m| m.set_change_display_resolution(DisplayResolution::new())),
                        Some("misc.change_display_resolution"),
                    ),
                    (misc_msg(|m| m.set_refresh_video(true)), None),
                    (misc_msg(|m| m.set_refresh_video_display(0)), None),
                    (
                        option_msg(|o| {
                            o.supported_decoding =
                                hbb_common::protobuf::MessageField::some(Default::default())
                        }),
                        None,
                    ),
                    (
                        option_msg(|o| {
                            o.supported_decoding =
                                hbb_common::protobuf::MessageField::some(Default::default());
                            o.disable_audio = BoolOption::Yes.into();
                        }),
                        Some("misc.option"),
                    ),
                    (
                        msg(|m| m.set_port_forward_channel(PortForwardChannel::new())),
                        Some("port_forward_channel"),
                    ),
                ],
            ),
            (
                AuthConnType::ViewCamera,
                vec![
                    (
                        misc_msg(|m| m.set_switch_display(SwitchDisplay::new())),
                        None,
                    ),
                    (misc_msg(|m| m.set_chat_message(ChatMessage::new())), None),
                    (
                        msg(|m| m.set_voice_call_request(VoiceCallRequest::new())),
                        None,
                    ),
                    (msg(|m| m.set_audio_frame(AudioFrame::new())), None),
                    (
                        option_msg(|o| o.image_quality = ImageQuality::Balanced.into()),
                        None,
                    ),
                    (
                        misc_msg(|m| m.set_toggle_privacy_mode(TogglePrivacyMode::new())),
                        None,
                    ),
                    (
                        misc_msg(|m| m.set_toggle_virtual_display(ToggleVirtualDisplay::new())),
                        None,
                    ),
                    (
                        misc_msg(|m| m.set_change_resolution(Resolution::new())),
                        None,
                    ),
                    (
                        misc_msg(|m| m.set_change_display_resolution(DisplayResolution::new())),
                        None,
                    ),
                    (msg(|m| m.set_mouse_event(MouseEvent::new())), None),
                    (
                        msg(|m| m.set_pointer_device_event(PointerDeviceEvent::new())),
                        None,
                    ),
                    (msg(|m| m.set_key_event(KeyEvent::new())), None),
                    (misc_msg(|m| m.set_client_record_status(true)), None),
                    (
                        msg(|m| m.set_file_response(FileResponse::new())),
                        Some("file_response"),
                    ),
                    (
                        msg(|m| m.set_terminal_action(TerminalAction::new())),
                        Some("terminal_action"),
                    ),
                    (
                        misc_msg(|m| m.set_switch_sides_request(SwitchSidesRequest::new())),
                        Some("misc.switch_sides_request"),
                    ),
                ],
            ),
            (
                AuthConnType::Remote,
                vec![
                    (
                        msg(|m| m.set_screenshot_request(ScreenshotRequest::new())),
                        None,
                    ),
                    (msg(|m| m.set_terminal_action(TerminalAction::new())), None),
                    (
                        misc_msg(|m| m.set_switch_sides_request(SwitchSidesRequest::new())),
                        None,
                    ),
                ],
            ),
            (
                AuthConnType::PortForward,
                vec![
                    (msg(|m| m.set_test_delay(TestDelay::new())), None),
                    (misc_msg(|m| m.set_close_reason("closed".to_owned())), None),
                    (
                        msg(|m| m.set_file_action(FileAction::new())),
                        Some("file_action"),
                    ),
                    (
                        msg(|m| m.set_terminal_action(TerminalAction::new())),
                        Some("terminal_action"),
                    ),
                    (
                        msg(|m| m.set_screenshot_request(ScreenshotRequest::new())),
                        Some("screenshot_request"),
                    ),
                    (
                        misc_msg(|m| m.set_switch_sides_request(SwitchSidesRequest::new())),
                        Some("misc.switch_sides_request"),
                    ),
                    (misc_msg(|m| m.set_refresh_video(true)), None),
                    (misc_msg(|m| m.set_refresh_video_display(0)), None),
                    (
                        option_msg(|o| {
                            o.supported_decoding =
                                hbb_common::protobuf::MessageField::some(Default::default())
                        }),
                        None,
                    ),
                    (
                        msg(|m| m.set_port_forward_channel(PortForwardChannel::new())),
                        None,
                    ),
                ],
            ),
        ];

        for (conn_type, messages) in cases {
            assert_scopes(conn_type, messages);
        }
    }

    #[test]
    fn session_scope_login_options_are_limited_to_authenticated_session_type() {
        let mut option = OptionMessage::new();
        option.image_quality = ImageQuality::Balanced.into();
        option.disable_audio = BoolOption::Yes.into();
        option.block_input = BoolOption::Yes.into();
        option.privacy_mode = BoolOption::Yes.into();

        let (scoped, violation) =
            Connection::scoped_login_option(AuthConnType::ViewCamera, &option);
        let scoped = scoped.unwrap();
        assert_eq!(violation, Some("login.option"));
        assert_eq!(
            scoped.image_quality.enum_value(),
            Ok(ImageQuality::Balanced)
        );
        assert_eq!(scoped.disable_audio.enum_value(), Ok(BoolOption::Yes));
        assert_eq!(scoped.block_input.enum_value(), Ok(BoolOption::NotSet));
        assert_eq!(scoped.privacy_mode.enum_value(), Ok(BoolOption::NotSet));

        let (scoped, violation) =
            Connection::scoped_login_option(AuthConnType::FileTransfer, &option);
        assert!(scoped.is_none());
        assert_eq!(violation, Some("login.option"));
    }

    #[test]
    fn max_bitrate_kbps_option_scope_checks() {
        let mut decoding_only = OptionMessage::new();
        decoding_only.supported_decoding = Some(SupportedDecoding::new()).into();
        assert!(Connection::is_supported_decoding_only_option(&decoding_only));

        let mut decoding_with_cap = decoding_only.clone();
        decoding_with_cap.max_bitrate_kbps = Some(30_000);
        assert!(!Connection::is_supported_decoding_only_option(
            &decoding_with_cap
        ));

        let mut cap_only = OptionMessage::new();
        cap_only.max_bitrate_kbps = Some(30_000);

        let (scoped, violation) =
            Connection::scoped_login_option(AuthConnType::Remote, &cap_only);
        assert_eq!(violation, None);
        assert_eq!(scoped.unwrap().max_bitrate_kbps, Some(30_000));

        let (scoped, violation) =
            Connection::scoped_login_option(AuthConnType::ViewCamera, &cap_only);
        assert_eq!(violation, None);
        assert_eq!(scoped.unwrap().max_bitrate_kbps, Some(30_000));

        let (scoped, violation) =
            Connection::scoped_login_option(AuthConnType::Terminal, &cap_only);
        assert!(scoped.is_none());
        assert_eq!(violation, Some("login.option"));

        let (scoped, violation) =
            Connection::scoped_login_option(AuthConnType::FileTransfer, &cap_only);
        assert!(scoped.is_none());
        assert_eq!(violation, Some("login.option"));

        let (scoped, violation) =
            Connection::scoped_login_option(AuthConnType::PortForward, &cap_only);
        assert!(scoped.is_none());
        assert_eq!(violation, Some("login.option"));
    }

    #[test]
    fn capture_scale_mode_option_scope_checks() {
        let mut decoding_only = OptionMessage::new();
        decoding_only.supported_decoding = Some(SupportedDecoding::new()).into();
        assert!(Connection::is_supported_decoding_only_option(&decoding_only));

        let mut decoding_with_scale = decoding_only.clone();
        decoding_with_scale.capture_scale_mode = Some(1);
        assert!(!Connection::is_supported_decoding_only_option(
            &decoding_with_scale
        ));

        let mut scale_only = OptionMessage::new();
        scale_only.capture_scale_mode = Some(1);

        let (scoped, violation) =
            Connection::scoped_login_option(AuthConnType::Remote, &scale_only);
        assert_eq!(violation, None);
        assert_eq!(scoped.unwrap().capture_scale_mode, Some(1));

        for limited in [
            AuthConnType::ViewCamera,
            AuthConnType::Terminal,
            AuthConnType::FileTransfer,
            AuthConnType::PortForward,
        ] {
            let (scoped, violation) = Connection::scoped_login_option(limited, &scale_only);
            assert!(scoped.is_none(), "{limited:?} must strip capture_scale_mode");
            assert_eq!(
                violation,
                Some("login.option"),
                "{limited:?} must report scope violation"
            );
        }
        assert!(!Connection::is_view_camera_scoped_option(&scale_only));
        assert!(!Connection::is_terminal_scoped_option(&scale_only));
    }

    #[test]
    fn preferred_virtual_dimensions_option_scope_checks() {
        let mut decoding_only = OptionMessage::new();
        decoding_only.supported_decoding = Some(SupportedDecoding::new()).into();
        assert!(Connection::is_supported_decoding_only_option(&decoding_only));

        let mut decoding_with_vdim = decoding_only.clone();
        decoding_with_vdim.preferred_virtual_width = Some(2560);
        decoding_with_vdim.preferred_virtual_height = Some(1440);
        assert!(!Connection::is_supported_decoding_only_option(
            &decoding_with_vdim
        ));

        let mut vdim_only = OptionMessage::new();
        vdim_only.preferred_virtual_width = Some(2560);
        vdim_only.preferred_virtual_height = Some(1440);

        let (scoped, violation) =
            Connection::scoped_login_option(AuthConnType::Remote, &vdim_only);
        assert_eq!(violation, None);
        let scoped = scoped.unwrap();
        assert_eq!(scoped.preferred_virtual_width, Some(2560));
        assert_eq!(scoped.preferred_virtual_height, Some(1440));

        for limited in [
            AuthConnType::ViewCamera,
            AuthConnType::Terminal,
            AuthConnType::FileTransfer,
            AuthConnType::PortForward,
        ] {
            let (scoped, violation) = Connection::scoped_login_option(limited, &vdim_only);
            assert!(
                scoped.is_none(),
                "{limited:?} must strip preferred_virtual_width/height"
            );
            assert_eq!(
                violation,
                Some("login.option"),
                "{limited:?} must report scope violation"
            );
        }
        assert!(!Connection::is_view_camera_scoped_option(&vdim_only));
        assert!(!Connection::is_terminal_scoped_option(&vdim_only));
    }

    #[test]
    fn disable_video_option_scope_checks() {
        let mut decoding_only = OptionMessage::new();
        decoding_only.supported_decoding = Some(SupportedDecoding::new()).into();
        assert!(Connection::is_supported_decoding_only_option(&decoding_only));

        let mut decoding_with_dv = decoding_only.clone();
        decoding_with_dv.disable_video = BoolOption::Yes.into();
        assert!(!Connection::is_supported_decoding_only_option(
            &decoding_with_dv
        ));

        let mut dv_only = OptionMessage::new();
        dv_only.disable_video = BoolOption::Yes.into();
        assert!(Connection::option_has_any_field(&dv_only));

        let (scoped, violation) = Connection::scoped_login_option(AuthConnType::Remote, &dv_only);
        assert_eq!(violation, None);
        assert_eq!(
            scoped.unwrap().disable_video.enum_value(),
            Ok(BoolOption::Yes)
        );

        for limited in [
            AuthConnType::ViewCamera,
            AuthConnType::Terminal,
            AuthConnType::FileTransfer,
            AuthConnType::PortForward,
        ] {
            let (scoped, violation) = Connection::scoped_login_option(limited, &dv_only);
            assert!(scoped.is_none(), "{limited:?} must strip disable_video");
            assert_eq!(
                violation,
                Some("login.option"),
                "{limited:?} must report scope violation"
            );
        }
        assert!(!Connection::is_view_camera_scoped_option(&dv_only));
        assert!(!Connection::is_terminal_scoped_option(&dv_only));
    }

    #[test]
    fn kvm_monitor_connection_subscribes_zero_video_services() {
        let server_ptr = crate::server::new_for_test();
        let video_name = video_service::get_service_name(VideoSource::Monitor, 0);
        let disp_svc = EmptyExtraFieldService::new(display_service::NAME.to_owned(), false);
        let clip_svc = EmptyExtraFieldService::new(clipboard_service::NAME.to_owned(), false);
        let vid_svc = EmptyExtraFieldService::new(video_name.clone(), false);
        let audio_svc = EmptyExtraFieldService::new(audio_service::NAME.to_owned(), false);
        {
            let mut s = server_ptr.write().unwrap();
            s.add_service(Box::new(disp_svc.sp.clone()));
            s.add_service(Box::new(clip_svc.sp.clone()));
            s.add_service(Box::new(vid_svc.sp.clone()));
            s.add_service(Box::new(audio_svc.sp.clone()));

            let (tx, _rx) = mpsc::unbounded_channel();
            let conn = ConnInner::new(777, Some(tx), None);
            let noperms = vec![audio_service::NAME];
            s.add_kvm_monitor_connection(conn, &noperms);
        }
        assert!(disp_svc.sp.is_subed(777));
        assert!(clip_svc.sp.is_subed(777));
        assert!(!vid_svc.sp.is_subed(777));
        assert!(!audio_svc.sp.is_subed(777));
    }

    #[test]
    fn disable_video_authed_conn_does_not_cap_concurrent_60fps_video_qos() {
        let video_conn_id = 910_101;
        let kvm_conn_id = 910_102;
        let runtime_kvm_id = 910_103;
        let (tx1, _rx1) = mpsc::unbounded_channel();
        let (tx2, _rx2) = mpsc::unbounded_channel();
        let (tx3, _rx3) = mpsc::unbounded_channel();

        let key = |peer: &str, sid: u64| SessionKey {
            peer_id: peer.to_owned(),
            name: peer.to_owned(),
            session_id: sid,
        };
        let _video_guard = raii::AuthedConnID::new(
            video_conn_id,
            AuthConnType::Remote,
            true,
            key("peer-video", 1),
            tx1,
            LoginRequest::new(),
        );
        {
            let mut qos = video_service::VIDEO_QOS.lock().unwrap();
            qos.user_custom_fps(video_conn_id, 60);
        }
        // Wait past VideoQoS's 1s per-viewer startup stability guard.
        std::thread::sleep(Duration::from_millis(1050));
        let fps_before = {
            let mut qos = video_service::VIDEO_QOS.lock().unwrap();
            for _ in 0..18 {
                qos.user_network_delay(video_conn_id, 10);
            }
            qos.fps()
        };
        assert_eq!(
            fps_before, 60,
            "60fps video viewer should reach 60fps before KVM joins"
        );

        // Opening a disable_video=Yes KVM connection (register_video_qos = false) must NOT
        // insert a default 30fps phantom entry into VIDEO_QOS.
        let _kvm_guard = raii::AuthedConnID::new(
            kvm_conn_id,
            AuthConnType::Remote,
            false,
            key("peer-kvm", 2),
            tx2,
            LoginRequest::new(),
        );
        let fps_with_kvm = {
            let mut qos = video_service::VIDEO_QOS.lock().unwrap();
            qos.user_network_delay(video_conn_id, 10);
            qos.fps()
        };
        assert_eq!(
            fps_with_kvm, 60,
            "disable_video=Yes KVM session must not cap concurrent 60fps viewer to 30fps"
        );

        // A runtime switch (false -> true) calls unregister_video_qos() and restores 60fps.
        let mut runtime_guard = raii::AuthedConnID::new(
            runtime_kvm_id,
            AuthConnType::Remote,
            true,
            key("peer-runtime-kvm", 3),
            tx3,
            LoginRequest::new(),
        );
        let fps_capped = {
            let mut qos = video_service::VIDEO_QOS.lock().unwrap();
            qos.user_network_delay(video_conn_id, 10);
            qos.fps()
        };
        assert_eq!(fps_capped, 30);
        runtime_guard.unregister_video_qos();
        let fps_restored = {
            let mut qos = video_service::VIDEO_QOS.lock().unwrap();
            qos.user_network_delay(video_conn_id, 10);
            qos.fps()
        };
        assert_eq!(
            fps_restored, 60,
            "unregister_video_qos should restore concurrent 60fps viewer"
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_retina_mouse_and_cursor_coordinates_preserve_logical_invariants_across_scales() {
        let make_displays = |scale0: f64, scale1: f64| {
            vec![
                DisplayInfo {
                    x: 0,
                    y: 0,
                    width: (2560.0 * scale0).round() as i32,
                    height: (1440.0 * scale0).round() as i32,
                    scale: scale0,
                    ..Default::default()
                },
                DisplayInfo {
                    x: 2560,
                    y: 0,
                    width: (1728.0 * scale1).round() as i32,
                    height: (1117.0 * scale1).round() as i32,
                    scale: scale1,
                    ..Default::default()
                },
            ]
        };

        // Verify DisplayInfo logical invariant (width / scale == logical_w, origin unchanged).
        for (s0, s1) in [(1.0, 2.0), (2.0, 2.0), (1.0, 1.0)] {
            let displays = make_displays(s0, s1);
            assert_eq!(((displays[0].width as f64) / displays[0].scale).round() as i32, 2560);
            assert_eq!(((displays[0].height as f64) / displays[0].scale).round() as i32, 1440);
            assert_eq!((displays[0].x, displays[0].y), (0, 0));
            assert_eq!(((displays[1].width as f64) / displays[1].scale).round() as i32, 1728);
            assert_eq!(((displays[1].height as f64) / displays[1].scale).round() as i32, 1117);
            assert_eq!((displays[1].x, displays[1].y), (2560, 0));

            let mut retina = Retina::default();
            retina.set_displays(&displays);

            // Click at midpoint of primary display (logical 1280, 720) in both 1x and 2x modes.
            let mut me0 = MouseEvent {
                x: (1280.0 * s0) as i32,
                y: (720.0 * s0) as i32,
                mask: 0,
                ..Default::default()
            };
            retina.on_mouse_event(&mut me0, 0);
            assert_eq!((me0.x, me0.y), (1280, 720));

            // Click at offset (500, 400) on secondary display (origin 2560, 0 -> logical 3060, 400).
            let mut me1 = MouseEvent {
                x: 2560 + (500.0 * s1) as i32,
                y: (400.0 * s1) as i32,
                mask: 0,
                ..Default::default()
            };
            retina.on_mouse_event(&mut me1, 1);
            assert_eq!((me1.x, me1.y), (3060, 400));

            // Cursor position on secondary display (logical 3060, 400) scales only when s1 > 1.0.
            let cursor = CursorPosition {
                x: 3060,
                y: 400,
                ..Default::default()
            };
            let mapped = retina.on_cursor_pos(&cursor, 1);
            if s1 > 1.0 {
                let msg = mapped.expect("cursor position should scale on Retina display");
                assert_eq!(msg.cursor_position().x, 2560 + (500.0 * s1) as i32);
                assert_eq!(msg.cursor_position().y, (400.0 * s1) as i32);
            } else {
                assert!(mapped.is_none());
            }
        }
    }

    #[test]
    fn only_a_newer_remote_control_of_the_same_session_keeps_the_screen_unlocked() {
        let replaced_by = super::raii::AuthedConnID::is_newer_session_remote;

        let key = |session_id, peer: &str| SessionKey {
            peer_id: peer.to_owned(),
            name: "".to_owned(),
            session_id,
        };
        let conn = |conn_id, conn_type, session_key| AuthedConn {
            conn_id,
            conn_type,
            disable_video: false,
            session_key,
            peer_name: String::new(),
            platform: String::new(),
            connected_at: 0,
            sender: mpsc::unbounded_channel().0,
            printer: false,
        };
        let mine = key(7, "peer");
        let remote = AuthConnType::Remote;

        assert!(replaced_by(&conn(3, remote, mine.clone()), 2, &mine));
        // An older one, and itself: of connections ending at once only the last still locks.
        assert!(!replaced_by(&conn(1, remote, mine.clone()), 2, &mine));
        assert!(!replaced_by(&conn(2, remote, mine.clone()), 2, &mine));
        // A kind that keeps no screen in use.
        assert!(!replaced_by(
            &conn(3, AuthConnType::Terminal, mine.clone()),
            2,
            &mine
        ));
        // Another session of this peer, and another peer on the same session id: `SessionKey`
        // is all three fields, and either of those is someone else's screen to lock.
        assert!(!replaced_by(&conn(3, remote, key(8, "peer")), 2, &mine));
        assert!(!replaced_by(&conn(3, remote, key(7, "other")), 2, &mine));
    }

    #[test]
    fn compute_wakelock_state_covers_idle_incoming_and_stop_service() {
        // 0 connections, idle keep-awake disabled -> no wakelock.
        assert_eq!(compute_wakelock_state(0, 0, true, false, false), None);
        assert_eq!(compute_wakelock_state(0, 0, false, false, false), None);

        // 0 connections, idle keep-awake enabled -> prevent system sleep, allow display sleep.
        assert_eq!(compute_wakelock_state(0, 0, true, true, false), Some(false));
        assert_eq!(
            compute_wakelock_state(0, 0, false, true, false),
            Some(false)
        );

        // stop-service=Y always releases wakelock regardless of idle or active sessions.
        assert_eq!(compute_wakelock_state(0, 0, true, true, true), None);
        assert_eq!(compute_wakelock_state(1, 1, true, true, true), None);
        assert_eq!(compute_wakelock_state(1, 0, true, false, true), None);

        // Remote desktop session upgrades from Some(false) to Some(true), then drops back to Some(false).
        assert_eq!(compute_wakelock_state(1, 1, true, true, false), Some(true));
        assert_eq!(compute_wakelock_state(1, 1, true, false, false), Some(true));
        assert_eq!(compute_wakelock_state(0, 0, true, true, false), Some(false));

        // File transfer / port forward only (conn_count > 0, remote_count == 0) keeps display off (non-Linux).
        let expected_non_remote = if cfg!(target_os = "linux") {
            Some(true)
        } else {
            Some(false)
        };
        assert_eq!(
            compute_wakelock_state(1, 0, true, true, false),
            expected_non_remote
        );
        assert_eq!(
            compute_wakelock_state(1, 0, true, false, false),
            expected_non_remote
        );

        // Active remote session with keep_awake_incoming=false:
        // - idle keep-awake off -> None
        // - idle keep-awake on  -> Some(false) (system awake, display not forced on)
        assert_eq!(compute_wakelock_state(1, 1, false, false, false), None);
        assert_eq!(
            compute_wakelock_state(1, 1, false, true, false),
            Some(false)
        );
    }

    #[test]
    fn wakelock_conn_counts_excludes_headless_kvm_sessions() {
        let mk = |conn_id, conn_type, disable_video| AuthedConn {
            conn_id,
            conn_type,
            disable_video,
            session_key: SessionKey {
                peer_id: format!("peer-{conn_id}"),
                name: String::new(),
                session_id: conn_id as u64,
            },
            peer_name: String::new(),
            platform: String::new(),
            connected_at: 0,
            sender: mpsc::unbounded_channel().0,
            printer: false,
        };

        let kvm_only = [mk(1, AuthConnType::Remote, true)];
        let (kvm_conns, kvm_remotes) = wakelock_conn_counts(&kvm_only);
        assert_eq!((kvm_conns, kvm_remotes), (0, 0));
        assert_eq!(
            compute_wakelock_state(kvm_conns, kvm_remotes, true, false, false),
            None
        );
        assert_eq!(
            compute_wakelock_state(kvm_conns, kvm_remotes, true, true, false),
            Some(false)
        );

        let kvm_and_video = [
            mk(1, AuthConnType::Remote, true),
            mk(2, AuthConnType::Remote, false),
        ];
        assert_eq!(wakelock_conn_counts(&kvm_and_video), (1, 1));

        let kvm_and_ft = [
            mk(1, AuthConnType::Remote, true),
            mk(3, AuthConnType::FileTransfer, false),
        ];
        assert_eq!(wakelock_conn_counts(&kvm_and_ft), (1, 0));
    }

    #[test]
    fn authed_conn_set_disable_video_toggles_wakelock_eligibility() {
        let conn_id = 910_201;
        let (tx, _rx) = mpsc::unbounded_channel();
        let mut guard = raii::AuthedConnID::new(
            conn_id,
            AuthConnType::Remote,
            true,
            SessionKey {
                peer_id: "peer-kvm-wl".to_owned(),
                name: "peer-kvm-wl".to_owned(),
                session_id: 42,
            },
            tx,
            LoginRequest::new(),
        );
        {
            let conns = AUTHED_CONNS.lock().unwrap();
            let mine: Vec<_> = conns
                .iter()
                .filter(|c| c.conn_id == conn_id)
                .map(|c| c.disable_video)
                .collect();
            assert_eq!(mine, vec![false]);
        }

        guard.set_disable_video(true);
        {
            let conns = AUTHED_CONNS.lock().unwrap();
            let mine: Vec<_> = conns
                .iter()
                .filter(|c| c.conn_id == conn_id)
                .map(|c| c.disable_video)
                .collect();
            assert_eq!(mine, vec![true]);
        }

        guard.set_disable_video(false);
        {
            let conns = AUTHED_CONNS.lock().unwrap();
            let mine: Vec<_> = conns
                .iter()
                .filter(|c| c.conn_id == conn_id)
                .map(|c| c.disable_video)
                .collect();
            assert_eq!(mine, vec![false]);
        }
    }

    #[tokio::test]
    async fn test_rx_clip_closed_guard_prevents_select_busy_spin() {
        let (tx_clip, mut rx_clip) = mpsc::unbounded_channel::<i32>();
        let mut clip_closed = false;

        tx_clip.send(42).unwrap();
        assert_eq!(
            consume_clip_recv(&mut clip_closed, rx_clip.recv().await),
            Some(42)
        );
        assert!(!clip_closed);

        // Dropping the sender closes the channel; once None is observed, clip_closed must
        // latch true so subsequent select! iterations never re-poll the closed receiver.
        drop(tx_clip);

        let (tx_other, mut rx_other) = mpsc::unbounded_channel::<i32>();
        let mut clip_none_hits = 0usize;
        let mut other_received = None;

        for step in 0..3 {
            if step == 1 {
                tx_other.send(99).unwrap();
            }
            tokio::select! {
                clip_file = rx_clip.recv(), if !clip_closed => {
                    if consume_clip_recv(&mut clip_closed, clip_file).is_none() {
                        clip_none_hits += 1;
                    }
                }
                val = rx_other.recv() => {
                    other_received = val;
                    break;
                }
            }
        }

        assert!(clip_closed);
        assert_eq!(clip_none_hits, 1, "closed rx_clip must only fire once");
        assert_eq!(other_received, Some(99));
    }

    #[test]
    fn host_privacy_and_lock_policy_fallback_and_multi_remote_close_guard() {
        // Explicit host Config value takes precedence; empty falls back to legacy UserDefaultConfig.
        assert!(Connection::resolve_host_opt_in_with_fallback(
            keys::OPTION_ALLOW_AUTO_PRIVACY_ON_INCOMING,
            "Y",
            ""
        ));
        assert!(!Connection::resolve_host_opt_in_with_fallback(
            keys::OPTION_ALLOW_AUTO_PRIVACY_ON_INCOMING,
            "N",
            "Y"
        ));
        assert!(Connection::resolve_host_opt_in_with_fallback(
            keys::OPTION_ALLOW_AUTO_LOCK_ON_DISCONNECT,
            "",
            "Y"
        ));
        assert!(!Connection::resolve_host_opt_in_with_fallback(
            keys::OPTION_ALLOW_AUTO_LOCK_ON_DISCONNECT,
            "",
            ""
        ));

        // Lock only when the last active *authorized video* remote session closes cleanly
        // (never for unauthenticated transport-race losers, failed logins, auxiliary sessions,
        // or headless KVM/Input Share sessions).
        assert!(Connection::should_lock_on_close(
            true, true, true, true, true, false, false, 0
        ));
        // Unauthenticated connection (e.g. P2P multi-path race loser dropped before login)
        // must NEVER lock the host screen.
        assert!(!Connection::should_lock_on_close(
            true, false, true, true, true, false, false, 0
        ));
        // Headless KVM (disable_video = true) must NEVER trigger remote-desktop disconnect lock.
        assert!(!Connection::should_lock_on_close(
            true, true, true, true, true, true, false, 0
        ));
        assert!(!Connection::should_lock_on_close(
            true, true, true, true, true, false, false, 1
        ));
        assert!(!Connection::should_lock_on_close(
            true, true, true, true, false, false, false, 0
        ));
        assert!(!Connection::should_lock_on_close(
            true, true, true, true, true, false, true, 0
        ));
        assert!(!Connection::should_lock_on_close(
            true, true, false, true, true, false, false, 0
        ));
        assert!(!Connection::should_lock_on_close(
            false, true, true, true, true, false, false, 0
        ));

        // Only other active video remote sessions count toward multi-window suppression;
        // persistent headless KVM and auxiliary sessions must not count.
        let (tx, _rx) = mpsc::unbounded_channel();
        let mk = |conn_id, conn_type, disable_video| AuthedConn {
            conn_id,
            conn_type,
            disable_video,
            session_key: SessionKey {
                peer_id: format!("peer-{conn_id}"),
                name: String::new(),
                session_id: conn_id as u64,
            },
            peer_name: String::new(),
            platform: String::new(),
            connected_at: 0,
            sender: tx.clone(),
            printer: false,
        };
        let conns = vec![
            mk(1, AuthConnType::Remote, false),
            mk(2, AuthConnType::Remote, true),
            mk(3, AuthConnType::FileTransfer, false),
            mk(4, AuthConnType::Remote, false),
        ];
        assert_eq!(Connection::count_other_video_remote_conns(&conns, 1), 1);
        assert_eq!(Connection::count_other_video_remote_conns(&conns, 2), 2);
        let only_self_and_kvm = vec![
            mk(1, AuthConnType::Remote, false),
            mk(2, AuthConnType::Remote, true),
        ];
        assert_eq!(
            Connection::count_other_video_remote_conns(&only_self_and_kvm, 1),
            0
        );
    }

    #[test]
    fn runtime_enable_video_and_silent_eviction_privacy_guards() {
        // 1. Defense-in-depth: a disable_video=true connection MUST NOT flip back to video
        //    while another connection owns privacy mode; allowed only when inactive or self-owned.
        assert!(can_enable_video_in_privacy_mode(200, None));
        assert!(can_enable_video_in_privacy_mode(
            200,
            Some(privacy_mode::INVALID_PRIVACY_MODE_CONN_ID)
        ));
        assert!(can_enable_video_in_privacy_mode(200, Some(200)));
        assert!(!can_enable_video_in_privacy_mode(200, Some(101)));

        // 2. Silent eviction keeps old zombie connection from locking the screen even if its
        //    session_id changed (e.g. app force-kill + relaunch) because new_conn is already
        //    registered in AUTHED_CONNS before CloseSuperseded is dispatched.
        let (old_tx, mut old_rx) = mpsc::unbounded_channel();
        let (new_tx, _new_rx) = mpsc::unbounded_channel();
        let both_conns = vec![
            AuthedConn {
                conn_id: 101,
                conn_type: AuthConnType::Remote,
                disable_video: false,
                session_key: SessionKey {
                    peer_id: "iphone-device-A".to_owned(),
                    name: "iPhone".to_owned(),
                    session_id: 1001,
                },
                peer_name: "iPhone".to_owned(),
                platform: "iOS".to_owned(),
                connected_at: 1_767_100_000,
                sender: old_tx.clone(),
                printer: false,
            },
            AuthedConn {
                conn_id: 102,
                conn_type: AuthConnType::Remote,
                disable_video: false,
                session_key: SessionKey {
                    peer_id: "iphone-device-A".to_owned(),
                    name: "iPhone".to_owned(),
                    session_id: 2002,
                },
                peer_name: "iPhone".to_owned(),
                platform: "iOS".to_owned(),
                connected_at: 1_767_100_010,
                sender: new_tx,
                printer: false,
            },
        ];
        old_tx.send(ipc::Data::CloseSuperseded).unwrap();
        assert!(matches!(
            old_rx.try_recv(),
            Ok(ipc::Data::CloseSuperseded)
        ));
        let old_other_count = Connection::count_other_video_remote_conns(&both_conns, 101);
        assert_eq!(old_other_count, 1);
        assert!(!Connection::should_lock_on_close(
            false,
            true,
            true,
            true,
            true,
            false,
            false,
            old_other_count,
        ));
        assert!(!Connection::should_lock_on_close(
            true,
            true,
            true,
            true,
            true,
            false,
            false,
            old_other_count,
        ));
    }

    #[test]
    fn takeover_active_session_option_scope_and_close_lock_rules() {
        // 1. OptionMessage.takeover_active_session scope classification.
        let mut decoding_only = OptionMessage::new();
        decoding_only.supported_decoding = Some(SupportedDecoding::new()).into();
        assert!(Connection::is_supported_decoding_only_option(&decoding_only));

        let mut decoding_with_takeover = decoding_only.clone();
        decoding_with_takeover.takeover_active_session = BoolOption::Yes.into();
        assert!(!Connection::is_supported_decoding_only_option(
            &decoding_with_takeover
        ));

        let mut takeover_only = OptionMessage::new();
        takeover_only.takeover_active_session = BoolOption::Yes.into();
        assert!(Connection::option_has_any_field(&takeover_only));

        let (scoped, violation) =
            Connection::scoped_login_option(AuthConnType::Remote, &takeover_only);
        assert_eq!(violation, None);
        assert_eq!(
            scoped.unwrap().takeover_active_session.enum_value(),
            Ok(BoolOption::Yes)
        );

        for limited in [
            AuthConnType::ViewCamera,
            AuthConnType::Terminal,
            AuthConnType::FileTransfer,
            AuthConnType::PortForward,
        ] {
            let (scoped, violation) = Connection::scoped_login_option(limited, &takeover_only);
            assert!(
                scoped.is_none(),
                "{limited:?} must strip takeover_active_session"
            );
            assert_eq!(
                violation,
                Some("login.option"),
                "{limited:?} must report scope violation"
            );
        }
        assert!(!Connection::is_view_camera_scoped_option(&takeover_only));
        assert!(!Connection::is_terminal_scoped_option(&takeover_only));

        // 2. VIBE_TAKEN_OVER structured CloseReason formatting.
        assert_eq!(
            format_taken_over_close_reason("iPhone 16 Pro", "iOS"),
            r#"VIBE_TAKEN_OVER:{"by_name":"iPhone 16 Pro","by_platform":"iOS"}"#
        );

        // 3. CloseTakenOver exits with lock=false (and new conn already registered -> other_count=1)
        //    so host MUST NOT lock screen; hbbs_rx remote disconnect exits with lock=true and
        //    other_count=0 so host DOES lock screen when lock_after_session_end is enabled.
        assert!(!Connection::should_lock_on_close(
            false, true, true, true, true, false, false, 1
        ));
        assert!(!Connection::should_lock_on_close(
            false, true, true, true, true, false, false, 0
        ));
        assert!(Connection::should_lock_on_close(
            true, true, true, true, true, false, false, 0
        ));
    }

    #[test]
    fn unauthed_click_approve_rejects_early_when_privacy_mode_active() {
        // ApproveMode::Click without logon-screen password -> reject early for ALL remote logins
        // (including clients that set disable_video=Yes).
        assert!(should_reject_unauthed_click_approve_in_privacy_mode(
            true,
            true,
            ApproveMode::Click,
            false,
            true,
        ));
        // ApproveMode::Click with logon-screen password -> allow password validation path.
        assert!(!should_reject_unauthed_click_approve_in_privacy_mode(
            true,
            true,
            ApproveMode::Click,
            true,
            true,
        ));
        // ApproveMode::Both without valid password -> reject early.
        assert!(should_reject_unauthed_click_approve_in_privacy_mode(
            true,
            true,
            ApproveMode::Both,
            false,
            false,
        ));
        // ApproveMode::Both with valid password -> allow password validation path.
        assert!(!should_reject_unauthed_click_approve_in_privacy_mode(
            true,
            true,
            ApproveMode::Both,
            false,
            true,
        ));
        // ApproveMode::Password -> never reject pre-auth.
        assert!(!should_reject_unauthed_click_approve_in_privacy_mode(
            true,
            true,
            ApproveMode::Password,
            false,
            false,
        ));
        // Non-remote or privacy mode off -> never reject.
        assert!(!should_reject_unauthed_click_approve_in_privacy_mode(
            false,
            true,
            ApproveMode::Click,
            false,
            false,
        ));
        assert!(!should_reject_unauthed_click_approve_in_privacy_mode(
            true,
            false,
            ApproveMode::Click,
            false,
            false,
        ));
    }

    #[test]
    fn server_dead_link_timeout_covers_kcp_8s_tcp_12s_and_sec30_fallback() {
        // KCP peer silence: 7s stays alive, 8s closes immediately.
        assert_eq!(
            server_dead_link_timeout_reason(
                Some(Duration::from_secs(7)),
                Duration::from_secs(7),
                Some(Duration::from_secs(7)),
                true,
                false,
            ),
            None
        );
        assert_eq!(
            server_dead_link_timeout_reason(
                Some(Duration::from_secs(8)),
                Duration::from_secs(2),
                None,
                true,
                false,
            ),
            Some("Peer silent timeout")
        );

        // TCP / Relay unanswered TestDelay: 11s stays alive, 12s with 12s inbound silence closes.
        assert_eq!(
            server_dead_link_timeout_reason(
                None,
                Duration::from_secs(11),
                Some(Duration::from_secs(11)),
                true,
                false,
            ),
            None
        );
        assert_eq!(
            server_dead_link_timeout_reason(
                None,
                Duration::from_secs(12),
                Some(Duration::from_secs(12)),
                true,
                false,
            ),
            Some("TestDelay timeout")
        );

        // Active inbound traffic suppresses 12s TestDelay timeout even if TestDelay reply was delayed.
        assert_eq!(
            server_dead_link_timeout_reason(
                None,
                Duration::from_secs(3),
                Some(Duration::from_secs(15)),
                true,
                false,
            ),
            None
        );

        // Port-forward and unauthorized connections bypass the 12s probe timeout.
        assert_eq!(
            server_dead_link_timeout_reason(
                None,
                Duration::from_secs(15),
                Some(Duration::from_secs(15)),
                true,
                true,
            ),
            None
        );
        assert_eq!(
            server_dead_link_timeout_reason(
                None,
                Duration::from_secs(15),
                Some(Duration::from_secs(15)),
                false,
                false,
            ),
            None
        );

        // SEC30 fallback hard cap still triggers if no probe was ever sent.
        assert_eq!(
            server_dead_link_timeout_reason(None, SEC30, None, true, false),
            Some("Timeout")
        );
    }

    #[test]
    fn dropped_mouse_event_permission_diagnostic_triggers_only_when_control_and_cursor_disabled() {
        assert!(!should_warn_dropped_mouse_event(true, false));
        assert!(!should_warn_dropped_mouse_event(true, true));
        assert!(!should_warn_dropped_mouse_event(false, true));
        assert!(should_warn_dropped_mouse_event(false, false));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn retina_logical_bounds_check_uses_scaled_width_height_and_ignores_non_move_events() {
        let mut retina = Retina::default();
        let displays = vec![
            // Primary Retina 2x display: physical 3024x1964 => logical [0, 1512) x [0, 982).
            DisplayInfo {
                x: 0,
                y: 0,
                width: 3024,
                height: 1964,
                scale: 2.0,
                ..Default::default()
            },
            // Secondary external 1x display positioned to the left: logical [-1920, 0) x [0, 1080).
            DisplayInfo {
                x: -1920,
                y: 0,
                width: 1920,
                height: 1080,
                scale: 1.0,
                ..Default::default()
            },
        ];
        retina.set_displays(&displays);

        // Normal Retina MOVE: raw physical (2000, 1000) -> scaled logical (1000, 500), inside [0, 1512) x [0, 982).
        let mut in_retina = MouseEvent {
            mask: crate::input::MOUSE_TYPE_MOVE,
            x: 2000,
            y: 1000,
            ..Default::default()
        };
        retina.on_mouse_event(&mut in_retina, 0);
        assert_eq!((in_retina.x, in_retina.y), (1000, 500));
        assert!(!retina.is_mouse_move_out_of_logical_bounds(&in_retina));

        // Exact inclusive inner corner (1511, 981) is inside; exclusive outer edge (1512, 500) is out of bounds!
        let inner_edge = MouseEvent {
            mask: crate::input::MOUSE_TYPE_MOVE,
            x: 1511,
            y: 981,
            ..Default::default()
        };
        assert!(!retina.is_mouse_move_out_of_logical_bounds(&inner_edge));

        // Crucial HiDPI invariant: x=2000 is < physical 3024, but >= logical 1512 -> MUST be flagged out-of-bounds!
        let unscaled_physical_oob = MouseEvent {
            mask: crate::input::MOUSE_TYPE_MOVE,
            x: 2000,
            y: 500,
            ..Default::default()
        };
        assert!(retina.is_mouse_move_out_of_logical_bounds(&unscaled_physical_oob));

        let exact_outer_edge = MouseEvent {
            mask: crate::input::MOUSE_TYPE_MOVE,
            x: 1512,
            y: 500,
            ..Default::default()
        };
        assert!(retina.is_mouse_move_out_of_logical_bounds(&exact_outer_edge));

        // Point inside secondary display [-1920, 0) x [0, 1080) is in bounds; x=-1921 is out of bounds.
        let secondary_ok = MouseEvent {
            mask: crate::input::MOUSE_TYPE_MOVE,
            x: -500,
            y: 400,
            ..Default::default()
        };
        assert!(!retina.is_mouse_move_out_of_logical_bounds(&secondary_ok));
        let secondary_oob = MouseEvent {
            mask: crate::input::MOUSE_TYPE_MOVE,
            x: -1921,
            y: 400,
            ..Default::default()
        };
        assert!(retina.is_mouse_move_out_of_logical_bounds(&secondary_oob));

        // Non-MOVE events (e.g., MOUSE_TYPE_TRACKPAD delta or MOUSE_TYPE_DOWN) are never flagged.
        let trackpad_delta = MouseEvent {
            mask: crate::input::MOUSE_TYPE_TRACKPAD,
            x: 9999,
            y: 9999,
            ..Default::default()
        };
        assert!(!retina.is_mouse_move_out_of_logical_bounds(&trackpad_delta));

        // Empty displays list does not spuriously warn.
        let empty_retina = Retina::default();
        assert!(!empty_retina.is_mouse_move_out_of_logical_bounds(&exact_outer_edge));
    }
}

#[inline]
#[cfg(any(not(any(target_os = "android", target_os = "ios")), test))]
fn should_warn_dropped_mouse_event(peer_keyboard_enabled: bool, show_my_cursor: bool) -> bool {
    !peer_keyboard_enabled && !show_my_cursor
}

#[inline]
fn consume_clip_recv<T>(clip_closed: &mut bool, item: Option<T>) -> Option<T> {
    if item.is_none() {
        *clip_closed = true;
    }
    item
}

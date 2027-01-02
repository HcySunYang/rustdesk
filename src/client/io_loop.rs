#[cfg(not(any(target_os = "android", target_os = "ios")))]
use crate::clipboard::{clipboard_listener, update_clipboard, ClipboardSide};
#[cfg(not(any(target_os = "ios")))]
use crate::{audio_service, clipboard::CLIPBOARD_INTERVAL, ConnInner, CLIENT_SERVER};
use crate::{
    client::{
        self, new_voice_call_request, Client, Data, Interface, MediaData, MediaSender,
        QualityStatus, MILLI1, SEC30,
    },
    common::get_default_sound_input,
    ui_session_interface::{InvokeUiSession, Session},
};

// Empirical no-data window before exposing the restart reconnect state to the UI.
// Restart msgbox text is kept as a legacy UI fallback; Flutter handles the type as a control event.
const RESTART_REMOTE_DEVICE_NO_DATA_TIMEOUT: Duration = Duration::from_secs(5);
const KCP_CLOSE_REASON_FLUSH_DELAY: Duration = Duration::from_millis(30);
// Deadline for the parting close-reason send once the peer is presumed gone; KCP waits for send
// capacity with no deadline of its own.
const KCP_CLOSE_REASON_GONE_DEADLINE: Duration = Duration::from_millis(500);
// Bounds inline client sends on TCP/WebSocket/KCP streams so a stalled send buffer cannot
// wedge the session select loop indefinitely (matches server SEND_TIMEOUT_VIDEO).
const CLIENT_SEND_TIMEOUT: Duration = Duration::from_secs(12);
// Matches server SEND_TIMEOUT_OTHER for bulk/interactive non-video channels.
const CLIENT_SEND_TIMEOUT_OTHER: Duration = Duration::from_secs(120);
// Single frames above 512 KiB (e.g. uncompressed/Retina PNG clipboard sync on slow relays)
// temporarily raise the per-message deadline so healthy low-bandwidth transfers are not cut off.
const CLIENT_LARGE_MSG_THRESHOLD: u64 = 512 * 1024;
const CLIENT_LARGE_MSG_SEND_TIMEOUT: Duration = Duration::from_secs(45);
// Short bound for best-effort close_reason frames so Data::Close exits promptly even if
// the peer's send queue is already full.
const CLOSE_REASON_SEND_TIMEOUT: Duration = Duration::from_millis(500);
// Grace after ICE reports Disconnected, which it does ~5s after it stops hearing from the peer,
// for ~8s in total. Disconnected is transient by design, so this waits out a Wi-Fi roam or a
// sleep/wake rather than acting on the first hint.
const WEBRTC_SUSPECT_GRACE: Duration = Duration::from_secs(3);
// KCP gets no such hint, only how long since a packet arrived; its endpoint pings an idle peer
// about every 2s, so this is several missed pings, and matches the 8s WebRTC arrives at.
const KCP_PEER_SILENCE_LIMIT: Duration = Duration::from_secs(8);

#[cfg(any(target_os = "ios", target_os = "android", test))]
const IOS_DOWNLINK_CLIPBOARD_MAX_TEXT_BYTES: usize = 4 * 1024 * 1024;
#[cfg(any(target_os = "ios", target_os = "android", test))]
const IOS_DOWNLINK_CLIPBOARD_MAX_PNG_BYTES: usize = 12 * 1024 * 1024;
#[cfg(any(target_os = "ios", target_os = "android", test))]
const IOS_DOWNLINK_CLIPBOARD_PNG_MAGIC: &[u8; 8] = b"\x89PNG\r\n\x1a\n";

#[cfg(any(target_os = "ios", target_os = "android", test))]
#[derive(Debug, Clone, PartialEq, Eq)]
enum IosDownlinkClipboard {
    Text(String),
    ImagePngBase64(String),
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
enum IosDownlinkTextOutcome {
    Empty,
    Valid(String),
    InvalidOrOversized,
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
fn decode_ios_downlink_text(cb: &Clipboard) -> IosDownlinkTextOutcome {
    let raw: std::borrow::Cow<'_, [u8]> = if cb.compress {
        let decompressed = hbb_common::compress::decompress(&cb.content);
        if decompressed.is_empty() {
            return IosDownlinkTextOutcome::Empty;
        }
        std::borrow::Cow::Owned(decompressed)
    } else {
        if cb.content.is_empty() {
            return IosDownlinkTextOutcome::Empty;
        }
        std::borrow::Cow::Borrowed(&cb.content)
    };
    if raw.len() > IOS_DOWNLINK_CLIPBOARD_MAX_TEXT_BYTES {
        return IosDownlinkTextOutcome::InvalidOrOversized;
    }
    match raw {
        std::borrow::Cow::Owned(bytes) => match String::from_utf8(bytes) {
            Ok(s) => IosDownlinkTextOutcome::Valid(s),
            Err(_) => IosDownlinkTextOutcome::InvalidOrOversized,
        },
        std::borrow::Cow::Borrowed(bytes) => match std::str::from_utf8(bytes) {
            Ok(s) => IosDownlinkTextOutcome::Valid(s.to_owned()),
            Err(_) => IosDownlinkTextOutcome::InvalidOrOversized,
        },
    }
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
fn parse_ios_downlink_clipboard(cb: &Clipboard) -> Option<IosDownlinkClipboard> {
    use hbb_common::base64::{engine::general_purpose::STANDARD as BASE64_STANDARD, Engine};

    match cb.format.enum_value() {
        Ok(ClipboardFormat::Text) => match decode_ios_downlink_text(cb) {
            IosDownlinkTextOutcome::Valid(s) => Some(IosDownlinkClipboard::Text(s)),
            IosDownlinkTextOutcome::Empty | IosDownlinkTextOutcome::InvalidOrOversized => None,
        },
        Ok(ClipboardFormat::ImagePng) => {
            let raw: std::borrow::Cow<'_, [u8]> = if cb.compress {
                let decompressed = hbb_common::compress::decompress(&cb.content);
                if decompressed.is_empty() || decompressed.len() > IOS_DOWNLINK_CLIPBOARD_MAX_PNG_BYTES
                {
                    return None;
                }
                std::borrow::Cow::Owned(decompressed)
            } else {
                if cb.content.is_empty() || cb.content.len() > IOS_DOWNLINK_CLIPBOARD_MAX_PNG_BYTES {
                    return None;
                }
                std::borrow::Cow::Borrowed(&cb.content)
            };
            if raw.len() < IOS_DOWNLINK_CLIPBOARD_PNG_MAGIC.len()
                || &raw[..IOS_DOWNLINK_CLIPBOARD_PNG_MAGIC.len()] != IOS_DOWNLINK_CLIPBOARD_PNG_MAGIC
            {
                return None;
            }
            Some(IosDownlinkClipboard::ImagePngBase64(
                BASE64_STANDARD.encode(raw.as_ref()),
            ))
        }
        _ => None,
    }
}

#[cfg(any(target_os = "ios", target_os = "android", test))]
fn parse_ios_downlink_multi_clipboards(mcb: &MultiClipboards) -> Option<IosDownlinkClipboard> {
    let mut saw_non_empty_text = false;
    for cb in &mcb.clipboards {
        if cb.format.enum_value() == Ok(ClipboardFormat::Text) {
            match decode_ios_downlink_text(cb) {
                IosDownlinkTextOutcome::Valid(text) => {
                    return Some(IosDownlinkClipboard::Text(text));
                }
                IosDownlinkTextOutcome::InvalidOrOversized => {
                    saw_non_empty_text = true;
                }
                IosDownlinkTextOutcome::Empty => {}
            }
        }
    }
    if saw_non_empty_text {
        // Non-empty Text was present (e.g. oversized or invalid UTF-8); avoid
        // silently replacing it with a secondary favicon/thumbnail PNG.
        return None;
    }
    for cb in &mcb.clipboards {
        if cb.format.enum_value() == Ok(ClipboardFormat::ImagePng) {
            if let Some(parsed) = parse_ios_downlink_clipboard(cb) {
                return Some(parsed);
            }
        }
    }
    None
}

#[inline]
pub(crate) fn classify_close_reason_msgbox(reason: &str) -> (&'static str, &'static str, &str) {
    if let Some(payload) = reason.strip_prefix(client::VIBE_TAKEN_OVER_PREFIX) {
        ("vibe-taken-over", "Session Taken Over", payload)
    } else if reason == client::VIBE_DISCONNECTED_BY_OWNER
        || reason == "Closed manually by web console"
    {
        ("vibe-disconnected-by-owner", "Disconnected", "")
    } else {
        ("error", "Connection Error", reason)
    }
}
#[cfg(feature = "unix-file-copy-paste")]
use crate::{clipboard::try_empty_clipboard_files, clipboard_file::unix_file_clip};
use base::{
    config::keys,
    fs::{
        self, can_enable_overwrite_detection, get_job, get_string, new_send_confirm,
        DigestCheckResult, RemoveJobMeta,
    },
    message_proto::{permission_info::Permission, *},
};
#[cfg(any(
    target_os = "windows",
    all(target_os = "macos", feature = "unix-file-copy-paste")
))]
use clipboard::ContextSend;
use crossbeam_queue::ArrayQueue;
#[cfg(not(target_os = "ios"))]
use hbb_common::tokio::sync::mpsc::error::TryRecvError;
use hbb_common::{
    allow_err,
    config::{self, LocalConfig, PeerConfig, TransferSerde},
    get_time, log,
    protobuf::Message as _,
    rendezvous_proto::ConnType,
    timeout,
    tokio::{
        self,
        sync::mpsc,
        time::{self, Duration, Instant},
    },
    ResultType, Stream,
};
#[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
use hbb_common::tokio::sync::Mutex as TokioMutex;
use scrap::CodecFormat;
use std::{
    collections::{HashMap, HashSet},
    ffi::c_void,
    num::NonZeroI64,
    path::PathBuf,
    sync::{
        atomic::{AtomicU32, AtomicU64, AtomicUsize, Ordering},
        Arc, Mutex, RwLock,
    },
};

#[inline]
fn client_base_send_timeout_ms(conn_type: ConnType) -> u64 {
    match conn_type {
        ConnType::FILE_TRANSFER | ConnType::TERMINAL => {
            CLIENT_SEND_TIMEOUT_OTHER.as_millis() as u64
        }
        _ => CLIENT_SEND_TIMEOUT.as_millis() as u64,
    }
}

#[inline]
fn configure_client_send_timeout(peer: &mut Stream, timeout_ms: u64) {
    // WebRTC streams already carry a send timeout (and close their peer connection on expiry).
    // TCP/WebSocket/KCP streams default to 0 (unbounded) and must be bounded here.
    if !peer.is_webrtc() && timeout_ms > 0 {
        peer.set_send_timeout(timeout_ms);
    }
}

#[cfg(any(all(target_os = "macos", feature = "unix-file-copy-paste"), test))]
const CLIP_FILE_ERROR_TOAST_THROTTLE: Duration = Duration::from_secs(3);

#[cfg(any(all(target_os = "macos", feature = "unix-file-copy-paste"), test))]
fn classify_macos_clip_file_error(err: &str) -> &'static str {
    let lower = err.to_ascii_lowercase();
    if lower.contains("too many temp files") {
        "vibe_clip_file_too_many_temp"
    } else if lower.contains("previous file paste task is not finished") {
        "vibe_clip_file_paste_busy"
    } else {
        "vibe_clip_file_paste_failed"
    }
}

#[cfg(any(all(target_os = "macos", feature = "unix-file-copy-paste"), test))]
fn should_emit_clip_file_toast(
    last: &mut Option<(&'static str, Instant)>,
    key: &'static str,
    now: Instant,
) -> bool {
    if let Some((prev_key, prev_at)) = *last {
        if prev_key == key && now.saturating_duration_since(prev_at) < CLIP_FILE_ERROR_TOAST_THROTTLE
        {
            return false;
        }
    }
    *last = Some((key, now));
    true
}

#[cfg(any(
    all(
        feature = "flutter",
        any(target_os = "windows", feature = "unix-file-copy-paste")
    ),
    test
))]
#[inline]
fn should_accept_incoming_cliprdr_format_list(
    is_headless_kvm: bool,
    client_conn_id: i32,
    active_flutter_conn_id: i32,
) -> bool {
    is_headless_kvm || client_conn_id == active_flutter_conn_id
}

#[inline]
async fn send_msg_counted(
    peer: &mut Stream,
    msg: &Message,
    tx_bytes_total: &AtomicU64,
) -> ResultType<()> {
    let size = msg.compute_size();
    let res = peer.send(msg).await;
    if res.is_ok() {
        tx_bytes_total.fetch_add(size, Ordering::Relaxed);
    }
    res
}

pub struct Remote<T: InvokeUiSession> {
    handler: Session<T>,
    audio_sender: MediaSender,
    receiver: mpsc::UnboundedReceiver<Data>,
    sender: mpsc::UnboundedSender<Data>,
    // Stop sending local audio to remote client.
    stop_voice_call_sender: Option<std::sync::mpsc::Sender<()>>,
    voice_call_request_timestamp: Option<NonZeroI64>,
    read_jobs: Vec<fs::TransferJob>,
    write_jobs: Vec<fs::TransferJob>,
    remove_jobs: HashMap<i32, RemoveJob>,
    timer: crate::RustDeskInterval,
    last_update_jobs_status: (Instant, HashMap<i32, u64>),
    // Set after PeerInfo for this round, not when the transport connects.
    is_connected: bool,
    // Whether the scheduled initial snapshot may still be sent.
    // The connection loop clears this when handling its result or a live clipboard update.
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    initial_clipboard_pending: bool,
    first_frame: bool,
    #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
    client_conn_id: i32, // used for file clipboard
    #[cfg(all(target_os = "macos", feature = "unix-file-copy-paste"))]
    last_clip_file_error_toast: Option<(&'static str, Instant)>,
    data_count: Arc<AtomicUsize>,
    rx_bytes_total: Arc<AtomicU64>,
    tx_bytes_total: Arc<AtomicU64>,
    video_format: CodecFormat,
    elevation_requested: bool,
    peer_info: ParsedPeerInfo,
    video_threads: HashMap<usize, VideoThread>,
    last_auto_fps: Option<usize>,
    chroma: Arc<RwLock<Option<Chroma>>>,
    last_record_state: bool,
    privacy_mode_confirmed_on: bool,
    sent_close_reason: bool,
    cursor_dedupe: CursorDedupe,
    trusted_device: crate::trusted_devices::client::Session,
    relay_rtt_ms: Arc<AtomicU32>,
    net_rtt_ring: crate::vibe_p2p::telemetry::StageRing<128>,
    last_server_stages: Option<(crate::vibe_p2p::telemetry::ServerStagesMs, std::time::Instant)>,
    round: u32,
    base_send_timeout_ms: u64,
    session_expected_peer_pk: Option<[u8; 32]>,
    session_is_secured: bool,
    session_stream_type: &'static str,
    hot_swap_ready_tx: Option<
        hbb_common::tokio::sync::watch::Sender<
            Option<crate::vibe_p2p::upgrade::HotSwapSessionContext>,
        >,
    >,
}

#[derive(Default)]
struct ParsedPeerInfo {
    platform: String,
    is_installed: bool,
    idd_impl: String,
    support_view_camera: bool,
    support_terminal: bool,
}

impl ParsedPeerInfo {
    fn is_support_virtual_display(&self) -> bool {
        self.is_installed
            && self.platform == "Windows"
            && (self.idd_impl == "rustdesk_idd" || self.idd_impl == "amyuni_idd")
    }
}

impl<T: InvokeUiSession> Remote<T> {
    pub fn new(
        handler: Session<T>,
        receiver: mpsc::UnboundedReceiver<Data>,
        sender: mpsc::UnboundedSender<Data>,
    ) -> Self {
        Self {
            handler,
            audio_sender: crate::client::start_audio_thread(),
            receiver,
            sender,
            read_jobs: Vec::new(),
            write_jobs: Vec::new(),
            remove_jobs: Default::default(),
            timer: crate::rustdesk_interval(time::interval(SEC30)),
            last_update_jobs_status: (Instant::now(), Default::default()),
            is_connected: false,
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            initial_clipboard_pending: false,
            first_frame: false,
            #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
            client_conn_id: 0,
            #[cfg(all(target_os = "macos", feature = "unix-file-copy-paste"))]
            last_clip_file_error_toast: None,
            data_count: Arc::new(AtomicUsize::new(0)),
            rx_bytes_total: Arc::new(AtomicU64::new(0)),
            tx_bytes_total: Arc::new(AtomicU64::new(0)),
            video_format: CodecFormat::Unknown,
            stop_voice_call_sender: None,
            voice_call_request_timestamp: None,
            elevation_requested: false,
            peer_info: Default::default(),
            video_threads: Default::default(),
            last_auto_fps: None,
            chroma: Default::default(),
            last_record_state: false,
            privacy_mode_confirmed_on: false,
            sent_close_reason: false,
            cursor_dedupe: Default::default(),
            trusted_device: Default::default(),
            relay_rtt_ms: Arc::new(AtomicU32::new(0)),
            net_rtt_ring: crate::vibe_p2p::telemetry::StageRing::new(),
            last_server_stages: None,
            round: 0,
            base_send_timeout_ms: 0,
            session_expected_peer_pk: None,
            session_is_secured: false,
            session_stream_type: "",
            hot_swap_ready_tx: None,
        }
    }

    pub async fn io_loop(&mut self, key: &str, token: &str, round: u32) {
        self.round = round;
        self.privacy_mode_confirmed_on = false;
        self.net_rtt_ring.clear();
        self.last_server_stages = None;
        #[cfg(target_os = "windows")]
        let _file_clip_context_holder = {
            // `is_port_forward()` will not reach here, but we still check it for clarity.
            if self.handler.is_default() {
                // It is ok to call this function multiple times.
                ContextSend::enable(true);
                Some(crate::SimpleCallOnReturn {
                    b: true,
                    f: Box::new(|| {
                        // No need to call `enable(false)` for sciter version, because each client of sciter version is a new process.
                        // It's better to check if the peers are windows(support file copy&paste), but it's not necessary.
                        #[cfg(feature = "flutter")]
                        if !crate::flutter::sessions::has_sessions_running(ConnType::DEFAULT_CONN) {
                            ContextSend::enable(false);
                        };
                    }),
                })
            } else {
                None
            }
        };

        let mut received = false;
        let conn_type = if self.handler.is_file_transfer() {
            ConnType::FILE_TRANSFER
        } else if self.handler.is_view_camera() {
            ConnType::VIEW_CAMERA
        } else if self.handler.is_terminal() {
            ConnType::TERMINAL
        } else {
            ConnType::default()
        };
        self.base_send_timeout_ms = client_base_send_timeout_ms(conn_type);

        match Client::start(
            &self.handler.get_id(),
            key,
            token,
            conn_type,
            self.handler.clone(),
        )
        .await
        {
            Ok(((mut peer, mut direct, pk, mut kcp, stream_type), (feedback, rendezvous_server))) => {
                configure_client_send_timeout(&mut peer, self.base_send_timeout_ms);
                let expected_peer_pk: Option<[u8; 32]> =
                    pk.as_deref().and_then(|bytes| bytes.try_into().ok());
                self.handler
                    .connection_round_state
                    .lock()
                    .unwrap()
                    .set_connected();
                let is_secured = peer.is_secured();
                let trust = crate::trusted_devices::client::Session::new(
                    &self.handler.lc.read().unwrap(),
                    is_secured,
                    pk.as_deref(),
                );
                match trust {
                    Ok(trust) => {
                        self.trusted_device = trust;
                        self.handler.lc.write().unwrap().enable_trusted_devices = false;
                    }
                    Err(error) => {
                        self.handler.on_error(&error.to_string());
                        self.handle_disconnected(round);
                        return;
                    }
                }
                // Only WebRTC needs refining: its label names the transport that won the race,
                // not the family ICE ended up nominating, and it is the one path where the two
                // can disagree with the address the rendezvous observed.
                let stream_type = if peer.webrtc_remote_ipv6().await.unwrap_or(false) {
                    "WebRTC/IPv6"
                } else {
                    stream_type
                };
                self.handler
                    .set_connection_type(is_secured, direct, stream_type); // flutter -> connection_ready
                if !is_secured
                    && !crate::common::is_direct_ip_access(&self.handler.get_id())
                    && !client::confirm_insecure_connection(&self.handler, &mut self.receiver).await
                {
                    self.send_close_reason(&mut peer, "").await;
                    if kcp.is_some() {
                        tokio::time::sleep(KCP_CLOSE_REASON_FLUSH_DELAY).await;
                    }
                    self.handle_disconnected(round);
                    return;
                }
                self.handler.update_direct(Some(direct));
                if conn_type == ConnType::DEFAULT_CONN || conn_type == ConnType::VIEW_CAMERA {
                    self.handler
                        .set_fingerprint(crate::common::pk_to_fingerprint(pk.unwrap_or_default()));
                }

                // just build for now
                #[cfg(not(any(target_os = "windows", feature = "unix-file-copy-paste")))]
                let (_tx_holder, mut rx_clip_client) = mpsc::unbounded_channel::<i32>();

                #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
                let (_tx_holder, rx) = mpsc::unbounded_channel();
                #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
                let mut rx_clip_client_holder = (Arc::new(TokioMutex::new(rx)), None);
                #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
                {
                    if self.handler.is_default() {
                        (self.client_conn_id, rx_clip_client_holder.0) =
                            clipboard::get_rx_cliprdr_client(&self.handler.get_id());
                        log::debug!("get cliprdr client for conn_id {}", self.client_conn_id);
                        let client_conn_id = self.client_conn_id;
                        rx_clip_client_holder.1 = Some(crate::SimpleCallOnReturn {
                            b: true,
                            f: Box::new(move || {
                                clipboard::remove_channel_by_conn_id(client_conn_id);
                            }),
                        });
                    };
                }
                #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
                let mut rx_clip_client = rx_clip_client_holder.0.lock().await;

                let mut status_timer =
                    crate::rustdesk_interval(time::interval(Duration::new(1, 0)));
                let mut fps_instant = Instant::now();

                let _keep_it = client::hc_connection(feedback, rendezvous_server, token).await;
                let mut last_recv_time = Instant::now();
                let mut webrtc_suspect_since: Option<Instant> = None;
                let mut last_rx_progress = peer.rx_progress();
                let mut peer_gone = false;
                let diag_peer_id = self.handler.get_id();
                self.session_expected_peer_pk = expected_peer_pk;
                self.session_is_secured = is_secured;
                self.session_stream_type = stream_type;
                crate::vibe_p2p::tailscale::record_transport_hit(&diag_peer_id, stream_type);
                let mut qos_monitor = crate::vibe_p2p::qos::UdpQosMonitor::new();

                let vibe_p2p_stage2_ready =
                    crate::vibe_p2p::is_enabled_for_client(self.handler.is_policy_relay());
                let ts_stage2_ready = !self.handler.is_policy_relay()
                    && !hbb_common::config::Config::is_proxy()
                    && crate::vibe_p2p::tailscale::can_attempt_stage2_tailscale_upgrade(
                        &diag_peer_id,
                    );

                let mut initial_is_backup_relay = false;
                if conn_type == ConnType::DEFAULT_CONN {
                    let initial_relay_mode = if direct {
                        "none".to_owned()
                    } else {
                        let last = crate::vibe_p2p::diag::get_last_relay_mode(&diag_peer_id);
                        if last == "backup" {
                            "backup".to_owned()
                        } else {
                            "default".to_owned()
                        }
                    };
                    initial_is_backup_relay = initial_relay_mode == "backup";
                    let initial_stage = if crate::vibe_p2p::diag::is_temp_force_relay(&diag_peer_id)
                    {
                        "force_relay"
                    } else if direct {
                        "steady"
                    } else if is_secured && (vibe_p2p_stage2_ready || ts_stage2_ready) {
                        "stage2"
                    } else {
                        "steady"
                    };
                    crate::vibe_p2p::diag::update_transport(
                        &diag_peer_id,
                        initial_stage,
                        stream_type,
                        &initial_relay_mode,
                        self.handler.is_policy_relay(),
                    );
                    self.handler.update_quality_status(QualityStatus {
                        active_relay_mode: Some(initial_relay_mode),
                        ..Default::default()
                    });
                }

                let (mut upgrade_rx, mut upgrader_guard) = if conn_type == ConnType::DEFAULT_CONN
                    && !direct
                    && is_secured
                    && (vibe_p2p_stage2_ready || ts_stage2_ready)
                {
                    if let Some(peer_pk) = expected_peer_pk {
                        let (ready_tx, ready_rx) =
                            hbb_common::tokio::sync::watch::channel(None);
                        self.hot_swap_ready_tx = Some(ready_tx);
                        let (rx, guard) = crate::vibe_p2p::upgrade::spawn_p2p_upgrader(
                            self.handler.get_id(),
                            peer_pk,
                            self.relay_rtt_ms.clone(),
                            initial_is_backup_relay,
                            ready_rx,
                        );
                        (Some(rx), Some(guard))
                    } else {
                        (None, None)
                    }
                } else if conn_type == ConnType::DEFAULT_CONN
                    && direct
                    && is_secured
                    && crate::vibe_p2p::tailscale::is_tailscale_stream_type(stream_type)
                {
                    let (ready_tx, ready_rx) = hbb_common::tokio::sync::watch::channel(None);
                    self.hot_swap_ready_tx = Some(ready_tx);
                    let (rx, guard) = crate::vibe_p2p::upgrade::spawn_tailscale_path_monitor(
                        self.handler.get_id(),
                        expected_peer_pk,
                        stream_type,
                        self.relay_rtt_ms.clone(),
                        self.handler.is_policy_relay(),
                        ready_rx,
                    );
                    (Some(rx), Some(guard))
                } else {
                    (None, None)
                };

                if conn_type != ConnType::DEFAULT_CONN {
                    if let Some(ref k) = kcp {
                        k.deactivate_fast_input();
                        k.deactivate_video_channel();
                    }
                }
                let mut fast_input_rx: Option<mpsc::Receiver<Message>> =
                    if conn_type == ConnType::DEFAULT_CONN {
                        kcp.as_mut().and_then(|k| k.take_fast_input_rx())
                    } else {
                        None
                    };
                let mut fast_input_fallback_rx: Option<mpsc::Receiver<Message>> =
                    if conn_type == ConnType::DEFAULT_CONN {
                        kcp.as_mut().and_then(|k| k.take_fast_input_fallback_rx())
                    } else {
                        None
                    };
                let mut video_rx: Option<
                    mpsc::Receiver<crate::vibe_p2p::video_channel::VideoChannelInbound>,
                > = if conn_type == ConnType::DEFAULT_CONN {
                    kcp.as_mut().and_then(|k| k.take_video_rx())
                } else {
                    None
                };

                async fn recv_upgrade_event(
                    rx: &mut Option<mpsc::Receiver<crate::vibe_p2p::upgrade::UpgradeEvent>>,
                ) -> Option<crate::vibe_p2p::upgrade::UpgradeEvent> {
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

                async fn recv_fast_input_fallback(
                    rx: &mut Option<mpsc::Receiver<Message>>,
                ) -> Message {
                    loop {
                        match rx.as_mut() {
                            Some(inner) => match inner.recv().await {
                                Some(msg) => return msg,
                                None => *rx = None,
                            },
                            None => return std::future::pending().await,
                        }
                    }
                }

                async fn recv_video_udp(
                    rx: &mut Option<
                        mpsc::Receiver<crate::vibe_p2p::video_channel::VideoChannelInbound>,
                    >,
                ) -> crate::vibe_p2p::video_channel::VideoChannelInbound {
                    loop {
                        match rx.as_mut() {
                            Some(inner) => match inner.recv().await {
                                Some(item) => return item,
                                None => *rx = None,
                            },
                            None => return std::future::pending().await,
                        }
                    }
                }

                let mut clip_client_closed = false;

                loop {
                    tokio::select! {
                        Some(upgrade_ev) = recv_upgrade_event(&mut upgrade_rx) => {
                            match upgrade_ev {
                                crate::vibe_p2p::upgrade::UpgradeEvent::State(state) => {
                                    self.handler.update_quality_status(QualityStatus {
                                        p2p_upgrade_state: Some(state.to_owned()),
                                        ..Default::default()
                                    });
                                }
                                crate::vibe_p2p::upgrade::UpgradeEvent::Swapped(upgraded) => {
                                    let old_peer = std::mem::replace(&mut peer, upgraded.stream);
                                    configure_client_send_timeout(
                                        &mut peer,
                                        self.base_send_timeout_ms,
                                    );
                                    let old_kcp = std::mem::replace(&mut kcp, upgraded.kcp);
                                    if let Some(ref old) = old_kcp {
                                        old.deactivate_fast_input();
                                        old.deactivate_video_channel();
                                    }
                                    fast_input_rx = if conn_type == ConnType::DEFAULT_CONN {
                                        kcp.as_mut().and_then(|k| k.take_fast_input_rx())
                                    } else {
                                        None
                                    };
                                    fast_input_fallback_rx = if conn_type == ConnType::DEFAULT_CONN
                                    {
                                        kcp.as_mut().and_then(|k| k.take_fast_input_fallback_rx())
                                    } else {
                                        None
                                    };
                                    video_rx = if conn_type == ConnType::DEFAULT_CONN {
                                        kcp.as_mut().and_then(|k| k.take_video_rx())
                                    } else {
                                        None
                                    };
                                    crate::vibe_p2p::upgrade::delayed_drop_transport(
                                        old_peer,
                                        old_kcp,
                                    );
                                    webrtc_suspect_since = None;
                                    let was_constrained_relay = self
                                        .handler
                                        .lc
                                        .read()
                                        .unwrap()
                                        .is_constrained_relay();
                                    last_rx_progress = peer.rx_progress();
                                    last_recv_time = Instant::now();
                                    direct = true;
                                    self.relay_rtt_ms.store(0, Ordering::Relaxed);
                                    qos_monitor.reset();
                                    for thread in self.video_threads.values_mut() {
                                        thread.keyframe_recovery.reset_throttles_on_hot_swap();
                                    }
                                    crate::vibe_p2p::diag::record_path_switch(&diag_peer_id);
                                    crate::vibe_p2p::diag::update_transport(
                                        &diag_peer_id,
                                        "steady",
                                        upgraded.stream_type,
                                        "none",
                                        self.handler.is_policy_relay(),
                                    );
                                    crate::vibe_p2p::diag::update_qos(
                                        &diag_peer_id,
                                        false,
                                        None,
                                        None,
                                        None,
                                        None,
                                        None,
                                        crate::vibe_p2p::qos::QOS_SWITCH_COOLDOWN_SECS,
                                    );
                                    self.handler.update_direct(Some(true));
                                    if was_constrained_relay {
                                        self.last_auto_fps = None;
                                        let restored_opt = self
                                            .handler
                                            .lc
                                            .read()
                                            .unwrap()
                                            .get_option_message(true);
                                        if let Some(opt) = restored_opt {
                                            let mut misc = Misc::new();
                                            misc.set_option(opt);
                                            let mut msg = Message::new();
                                            msg.set_misc(misc);
                                            if !self.send_peer_msg(&mut peer, &msg, true).await {
                                                break;
                                            }
                                        }
                                    }
                                    self.handler.update_quality_status(QualityStatus {
                                        p2p_upgrade_state: Some("upgraded".to_owned()),
                                        transport_direct: Some(true),
                                        transport_stream_type: Some(
                                            upgraded.stream_type.to_owned(),
                                        ),
                                        active_relay_mode: Some("none".to_owned()),
                                        qos_degraded: Some(false),
                                        ..Default::default()
                                    });
                                    self.session_stream_type = upgraded.stream_type;
                                    crate::vibe_p2p::tailscale::record_transport_hit(
                                        &diag_peer_id,
                                        upgraded.stream_type,
                                    );
                                    if conn_type == ConnType::DEFAULT_CONN
                                        && crate::vibe_p2p::tailscale::is_tailscale_stream_type(
                                            upgraded.stream_type,
                                        )
                                    {
                                        let (session_id, salt, challenge) = self
                                            .handler
                                            .lc
                                            .read()
                                            .unwrap()
                                            .hot_swap_binding_inputs();
                                        let (_tx, ready_rx) =
                                            hbb_common::tokio::sync::watch::channel(Some(
                                                crate::vibe_p2p::upgrade::HotSwapSessionContext {
                                                    session_id,
                                                    salt,
                                                    challenge,
                                                },
                                            ));
                                        let (rx, guard) =
                                            crate::vibe_p2p::upgrade::spawn_tailscale_path_monitor(
                                                self.handler.get_id(),
                                                expected_peer_pk,
                                                upgraded.stream_type,
                                                self.relay_rtt_ms.clone(),
                                                self.handler.is_policy_relay(),
                                                ready_rx,
                                            );
                                        upgrade_rx = Some(rx);
                                        upgrader_guard = Some(guard);
                                    } else {
                                        upgrade_rx = None;
                                        upgrader_guard = None;
                                    }
                                }
                                crate::vibe_p2p::upgrade::UpgradeEvent::PathUpdated {
                                    stream_type: new_stream_type,
                                } => {
                                    self.session_stream_type = new_stream_type;
                                    crate::vibe_p2p::tailscale::record_transport_hit(
                                        &diag_peer_id,
                                        new_stream_type,
                                    );
                                    crate::vibe_p2p::diag::update_transport(
                                        &diag_peer_id,
                                        "steady",
                                        new_stream_type,
                                        "none",
                                        self.handler.is_policy_relay(),
                                    );
                                    self.handler.update_quality_status(QualityStatus {
                                        transport_direct: Some(true),
                                        transport_stream_type: Some(new_stream_type.to_owned()),
                                        ..Default::default()
                                    });
                                }
                            }
                        }
                        res = peer.next() => {
                            if let Some(res) = res {
                                match res {
                                    Err(err) => {
                                        self.report_peer_read_error(err);
                                        break;
                                    }
                                    Ok(ref bytes) => {
                                        last_recv_time = Instant::now();
                                        if !received {
                                            received = true;
                                            self.handler.update_received(true);
                                        }
                                        self.data_count.fetch_add(bytes.len(), Ordering::Relaxed);
                                        self.rx_bytes_total
                                            .fetch_add(bytes.len() as u64, Ordering::Relaxed);
                                        if !self.handle_msg_from_peer(bytes, &mut peer, kcp.as_ref()).await {
                                            break
                                        }
                                    }
                                }
                            } else {
                                self.report_peer_eof();
                                break;
                            }
                        }
                        video_in = recv_video_udp(&mut video_rx), if self.is_connected => {
                            if let crate::vibe_p2p::video_channel::VideoChannelInbound::Proto(bytes) = video_in {
                                last_recv_time = Instant::now();
                                if !received {
                                    received = true;
                                    self.handler.update_received(true);
                                }
                                self.data_count.fetch_add(bytes.len(), Ordering::Relaxed);
                                self.rx_bytes_total
                                    .fetch_add(bytes.len() as u64, Ordering::Relaxed);
                                if !self
                                    .handle_vrv1_video_bytes(&bytes, &mut peer, kcp.as_ref())
                                    .await
                                {
                                    break;
                                }
                            }
                        }
                        fallback_msg = recv_fast_input_fallback(&mut fast_input_fallback_rx) => {
                            if self.is_connected {
                                if !self.send_peer_msg(&mut peer, &fallback_msg, true).await {
                                    break;
                                }
                            }
                        }
                        Some(fast_msg) = recv_fast_input(&mut fast_input_rx) => {
                            if let Some(message::Union::TestDelay(mut t)) = fast_msg.union {
                                last_recv_time = Instant::now();
                                if !t.from_client {
                                    if t.last_delay > 0 {
                                        self.relay_rtt_ms.store(t.last_delay, Ordering::Relaxed);
                                        self.net_rtt_ring
                                            .push_us(t.last_delay.saturating_mul(1000));
                                        if let Some(ref k) = kcp {
                                            k.observe_fast_input_rtt(Duration::from_millis(
                                                t.last_delay as u64,
                                            ));
                                        }
                                    }
                                    if let Some(stages) =
                                        crate::vibe_p2p::telemetry::extract_server_stages_from_test_delay(&t)
                                    {
                                        self.last_server_stages =
                                            Some((stages, std::time::Instant::now()));
                                    }
                                    self.handler.update_quality_status(QualityStatus {
                                        delay: Some(t.last_delay as _),
                                        target_bitrate: Some(t.target_bitrate as _),
                                        ..Default::default()
                                    });
                                    let is_vri1_bare_path_probe = t.time < 0;
                                    crate::vibe_p2p::telemetry::clear_server_stages_on_test_delay(
                                        &mut t,
                                    );
                                    let mut msg_out = Message::new();
                                    msg_out.set_test_delay(t);
                                    if kcp
                                        .as_ref()
                                        .and_then(|k| k.try_send_fast_input(&msg_out))
                                        .is_none()
                                        && !is_vri1_bare_path_probe
                                    {
                                        if !self.send_peer_msg(&mut peer, &msg_out, false).await {
                                            break;
                                        }
                                    }
                                } else {
                                    self.handler.on_kvm_heartbeat_reply(t.time);
                                }
                            }
                        }
                        d = self.receiver.recv() => {
                            if let Some(d) = d {
                                if !self.handle_msg_from_ui(d, &mut peer, kcp.as_ref()).await {
                                    break;
                                }
                            }
                        }
                        _msg = rx_clip_client.recv(), if !clip_client_closed => {
                            if _msg.is_none() {
                                clip_client_closed = true;
                            } else {
                                #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
                                if !self.handle_local_clipboard_msg(&mut peer, _msg).await {
                                    break;
                                }
                            }
                        }
                        _ = self.timer.tick() => {
                            if last_recv_time.elapsed() >= SEC30 {
                                self.handler.msgbox("error", "Connection Error", "Timeout", "");
                                break;
                            }
                            if !self.read_jobs.is_empty() {
                                if let Err(err) = fs::handle_read_jobs(&mut self.read_jobs, &mut peer).await {
                                    self.handler.msgbox("error", "Connection Error", &err.to_string(), "");
                                    break;
                                }
                                self.update_jobs_status();
                            } else {
                                self.timer = crate::rustdesk_interval(time::interval_at(Instant::now() + SEC30, SEC30));
                            }
                        }
                        _ = status_timer.tick() => {
                            if self.handler.is_restarting_remote_device()
                                && last_recv_time.elapsed() >= RESTART_REMOTE_DEVICE_NO_DATA_TIMEOUT
                            {
                                self.handler.msgbox("restarting-show", "Restarting remote device", "Connection in progress. Please wait.", "");
                                break;
                            }
                            let rx_progress = peer.rx_progress();
                            // `None` for transports that report none, and it never changes for a
                            // given one, so they are inert here.
                            let progressed = rx_progress != last_rx_progress;
                            last_rx_progress = rx_progress;
                            if peer.webrtc_disconnected() && !progressed {
                                webrtc_suspect_since.get_or_insert_with(Instant::now);
                            } else {
                                webrtc_suspect_since = None;
                            }
                            // Neither limit is a hard upper bound. A send is awaited inline in
                            // this loop, so one in progress delays this tick - bounded on WebRTC
                            // by the timeout the stream was built with, not bounded at all on
                            // KCP. The 30s watchdog above shares the loop and the same delay.
                            peer_gone = webrtc_suspect_since
                                .map_or(false, |since| since.elapsed() >= WEBRTC_SUSPECT_GRACE)
                                || kcp
                                    .as_ref()
                                    .and_then(|k| k.peer_silent_for())
                                    .map_or(false, |silent| silent >= KCP_PEER_SILENCE_LIMIT);
                            if peer_gone {
                                log::info!("Peer stopped answering, reconnecting");
                                #[cfg(feature = "flutter")]
                                self.handler.msgbox("restarting-show", "Connecting...", "Connection in progress. Please wait.", "");
                                // Sciter knows no `restarting-show` and would show a dialog that
                                // waits for a click, where the timeout this arrives ahead of is
                                // retryable and reconnects on its own. Keep that message for it.
                                #[cfg(not(feature = "flutter"))]
                                self.handler.msgbox("error", "Connection Error", "Timeout", "");
                                break;
                            }
                            let elapsed = fps_instant.elapsed().as_millis();
                            if elapsed < 1000 {
                                continue;
                            }
                            fps_instant = Instant::now();
                            if self.is_connected {
                                let now = Instant::now();
                                for (&display, thread) in self.video_threads.iter_mut() {
                                    let discard_queue = *thread
                                        .discard_queue
                                        .read()
                                        .unwrap_or_else(|e| e.into_inner());
                                    if thread.keyframe_recovery.poll_watchdog(now, discard_queue) {
                                        self.handler.refresh_video(display as _);
                                        if let Some(k) = kcp.as_ref() {
                                            let _ = k.request_video_keyframe(display as u16);
                                        }
                                        let awaiting_ms = thread.keyframe_recovery.awaiting_ms(now);
                                        let attempts = thread.keyframe_recovery.recovery_attempts;
                                        hbb_common::throttled_log!(
                                            Duration::from_secs(5),
                                            warn,
                                            "video keyframe recovery watchdog display={} awaiting_ms={} attempts={} discard_queue={}",
                                            display,
                                            awaiting_ms,
                                            attempts,
                                            discard_queue
                                        );
                                    }
                                }
                            }
                            let bytes_in_window = self.data_count.swap(0, Ordering::Relaxed);
                            let speed_bps = ((bytes_in_window as u128) * 1000 / elapsed) as u64;
                            let speed = format!("{:.2}kB/s", speed_bps as f32 / 1024 as f32);
                            let rx_bytes_total = self.rx_bytes_total.load(Ordering::Relaxed);
                            let tx_bytes_total = self.tx_bytes_total.load(Ordering::Relaxed);

                            let fps = self.video_threads.iter().map(|(k, v)| {
                                // Correcting the inaccuracy of status_timer
                                (k.clone(), (*v.frame_count.read().unwrap() as i32) * 1000 / elapsed as i32)
                            }).collect::<HashMap<usize, i32>>();
                            let mut decode_time_us_sum = 0u64;
                            let mut decode_frames_sum = 0u64;
                            self.video_threads.iter().for_each(|(_, v)| {
                                *v.frame_count.write().unwrap() = 0;
                                decode_time_us_sum = decode_time_us_sum
                                    .saturating_add(v.decode_time_us.swap(0, Ordering::Relaxed));
                                decode_frames_sum = decode_frames_sum
                                    .saturating_add(v.decode_frames.swap(0, Ordering::Relaxed) as u64);
                            });
                            let frame_delay_ms = if decode_frames_sum > 0 {
                                let avg_ms = (decode_time_us_sum / decode_frames_sum) / 1000;
                                Some(avg_ms.min(u32::MAX as u64) as u32)
                            } else {
                                Some(0)
                            };
                            if !self.fps_control(direct, fps.clone(), &mut peer).await {
                                break;
                            }
                            let chroma = self.chroma.read().unwrap().clone();
                            let chroma = match chroma {
                                Some(Chroma::I444) => "4:4:4",
                                Some(Chroma::I420) => "4:2:0",
                                None => "-",
                            };
                            let chroma = Some(chroma.to_string());
                            let codec_format = if self.video_format == CodecFormat::Unknown {
                                None
                            } else {
                                Some(self.video_format.clone())
                            };
                            let fec_stats = kcp.as_ref().map(|k| k.take_interval_fec_stats());
                            let packet_loss_pct =
                                fec_stats.as_ref().and_then(|s| s.effective_loss_pct);
                            let (qos_degraded, qos_degraded_reason) =
                                if conn_type == ConnType::DEFAULT_CONN {
                                    if let Some(ref fs) = fec_stats {
                                        crate::vibe_p2p::diag::update_fec_stats(
                                            &diag_peer_id,
                                            fs.fec_enabled,
                                            &fs.fec_mode,
                                            fs.raw_loss_pct,
                                            fs.effective_loss_pct,
                                            fs.fec_recovered_total,
                                            fs.fast_input_active,
                                        );
                                    } else {
                                        crate::vibe_p2p::diag::update_fec_stats(
                                            &diag_peer_id,
                                            false,
                                            "off",
                                            None,
                                            None,
                                            0,
                                            false,
                                        );
                                    }
                                    let active_fps = fps.values().copied().max().unwrap_or(0);
                                    let rtt_val = self.relay_rtt_ms.load(Ordering::Relaxed);
                                    let rtt_ms = (rtt_val > 0).then_some(rtt_val);
                                    let is_direct_udp_p2p =
                                        direct && (kcp.is_some() || peer.is_webrtc());
                                    let eval = qos_monitor.push_sample(
                                        crate::vibe_p2p::qos::QosSample {
                                            is_direct_udp_p2p,
                                            rtt_ms,
                                            packet_loss_pct,
                                            raw_loss_pct: fec_stats
                                                .as_ref()
                                                .and_then(|s| s.raw_loss_pct),
                                            fec_saturated: fec_stats.as_ref().is_some_and(|s| {
                                                s.fec_enabled && s.fec_saturated
                                            }),
                                            speed_bps,
                                            frame_delay_ms,
                                            active_fps,
                                            switch_cooldown_remaining_ms: Some(
                                                crate::vibe_p2p::diag::path_switch_cooldown_remaining_ms(
                                                    &diag_peer_id,
                                                ),
                                            ),
                                        },
                                    );
                                    crate::vibe_p2p::diag::update_qos(
                                        &diag_peer_id,
                                        eval.degraded,
                                        eval.reason,
                                        eval.window_rtt_p95_ms,
                                        eval.window_loss_pct,
                                        eval.window_bitrate_kbps,
                                        eval.window_score,
                                        eval.switch_cooldown_remaining_secs,
                                    );
                                    if eval.changed && eval.degraded {
                                        let _ = crate::vibe_p2p::diag::trigger_backup_relay_probe(
                                            false,
                                        );
                                    }
                                    if eval.changed || eval.degraded {
                                        (Some(eval.degraded), eval.reason.map(str::to_owned))
                                    } else {
                                        (None, None)
                                    }
                                } else {
                                    (None, None)
                                };
                            let net_rtt = self.net_rtt_ring.take_p50_p95_us();
                            let net_rtt_p50_ms = net_rtt.map(|(p50, _)| {
                                crate::vibe_p2p::telemetry::us_to_ms_f32(p50)
                            });
                            let net_rtt_p95_ms = net_rtt.map(|(_, p95)| {
                                crate::vibe_p2p::telemetry::us_to_ms_f32(p95)
                            });
                            let server_stages = self.last_server_stages.and_then(|(s, at)| {
                                (at.elapsed() <= crate::vibe_p2p::telemetry::SERVER_STAGE_MAX_AGE)
                                    .then_some(s)
                            });
                            let mut video_snapshots =
                                [crate::vibe_p2p::telemetry::ClientVideoIntervalSnapshot::default();
                                    crate::vibe_p2p::telemetry::MAX_TELEMETRY_DISPLAYS];
                            let mut video_snapshot_len = 0usize;
                            for (_, v) in self.video_threads.iter() {
                                let snap = v
                                    .video_telemetry
                                    .lock()
                                    .unwrap_or_else(|e| e.into_inner())
                                    .drain_interval();
                                if video_snapshot_len < video_snapshots.len() {
                                    video_snapshots[video_snapshot_len] = snap;
                                    video_snapshot_len += 1;
                                }
                            }
                            let client_video =
                                crate::vibe_p2p::telemetry::aggregate_client_video_snapshots(
                                    &video_snapshots[..video_snapshot_len],
                                );
                            let fec_recovered_total =
                                fec_stats.as_ref().map(|s| s.fec_recovered_total);
                            self.handler.update_quality_status(QualityStatus {
                                speed: Some(speed),
                                fps,
                                chroma,
                                codec_format,
                                speed_bps: Some(speed_bps),
                                rx_bytes_total: Some(rx_bytes_total),
                                tx_bytes_total: Some(tx_bytes_total),
                                frame_delay_ms,
                                packet_loss_pct,
                                qos_degraded,
                                qos_degraded_reason,
                                capture_wait_p50_ms: server_stages
                                    .and_then(|s| s.capture_wait_p50_ms),
                                capture_wait_p95_ms: server_stages
                                    .and_then(|s| s.capture_wait_p95_ms),
                                encode_p50_ms: server_stages.and_then(|s| s.encode_p50_ms),
                                encode_p95_ms: server_stages.and_then(|s| s.encode_p95_ms),
                                tx_queue_p50_ms: server_stages.and_then(|s| s.tx_queue_p50_ms),
                                tx_queue_p95_ms: server_stages.and_then(|s| s.tx_queue_p95_ms),
                                net_rtt_p50_ms,
                                net_rtt_p95_ms,
                                decode_p50_ms: client_video.decode_p50_ms,
                                decode_p95_ms: client_video.decode_p95_ms,
                                render_interval_p50_ms: client_video.render_interval_p50_ms,
                                render_interval_p95_ms: client_video.render_interval_p95_ms,
                                render_interval_p99_ms: client_video.render_interval_p99_ms,
                                render_interval_max_ms: client_video.render_interval_max_ms,
                                render_frames: client_video.render_frames,
                                render_hitch_gt50ms: client_video.render_hitch_gt50ms,
                                render_hitch_gt150ms: client_video.render_hitch_gt150ms,
                                dropped_frames: client_video.dropped_frames,
                                idr_frames: client_video.idr_frames,
                                fec_recovered_total,
                                render_pipeline: client_video
                                    .render_pipeline
                                    .map(|p| p.as_code()),
                                ..Default::default()
                            });
                        }
                    }
                }
                drop(upgrader_guard);
                self.hot_swap_ready_tx = None;
                self.session_expected_peer_pk = None;
                self.session_is_secured = false;
                self.session_stream_type = "";
                log::debug!("Exit io_loop of id={}", self.handler.get_id());
                // Stop client audio server.
                if let Some(s) = self.stop_voice_call_sender.take() {
                    s.send(()).ok();
                }
                if kcp.is_some() {
                    // Attempted rather than skipped even here: if the loss was one-way the peer
                    // does get it, and drops its side instead of waiting out its own timeout.
                    if peer_gone {
                        peer.set_send_timeout(KCP_CLOSE_REASON_GONE_DEADLINE.as_millis() as u64);
                    }
                    // Send the close reason if it hasn't been sent yet, as KCP cannot detect the socket close event.
                    self.send_close_reason(&mut peer, "kcp").await;
                    // KCP does not send messages immediately, so wait to ensure the last message is sent.
                    // 1ms works in my test, but 30ms is more reliable.
                    tokio::time::sleep(KCP_CLOSE_REASON_FLUSH_DELAY).await;
                }
                self.handle_disconnected(round);
            }
            Err(err) => {
                // Transition ConnectionState::Connecting -> Disconnected before pushing
                // the error msgbox so an immediate Dart reconnect (e.g. queued relay switch)
                // cannot race ahead of set_disconnected and be dropped by Session::reconnect.
                self.handle_disconnected(round);
                self.report_peer_read_error(err);
            }
        }
        #[cfg(target_os = "android")]
        for job in &mut self.write_jobs {
            if let Err(error) = job.cancel_document().await {
                const CLEANUP_ERROR_LOG_INTERVAL: Duration = Duration::from_secs(60);
                hbb_common::throttled_log!(
                    CLEANUP_ERROR_LOG_INTERVAL,
                    warn,
                    "Failed to clean up document transfer {} on disconnect: {}",
                    job.id(),
                    error
                );
            }
        }
    }

    fn handle_disconnected(&self, round: u32) {
        // set_disconnected_ok is used to check if new connection round is started.
        let _set_disconnected_ok = self
            .handler
            .connection_round_state
            .lock()
            .unwrap()
            .set_disconnected(round);

        #[cfg(not(target_os = "ios"))]
        if self.handler.is_default() && _set_disconnected_ok {
            // Other sessions may keep the listener running after this one disconnects.
            #[cfg(feature = "flutter")]
            crate::flutter::update_text_clipboard_required();
            #[cfg(all(feature = "flutter", feature = "unix-file-copy-paste"))]
            crate::flutter::update_file_clipboard_required();
            Client::try_stop_clipboard();
        }

        #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
        if self.handler.is_default() && _set_disconnected_ok {
            // Linux client cleanup runs synchronously in try_stop_clipboard() before FUSE is
            // unmounted. Keep this async path for other file-clipboard platforms.
            crate::clipboard::try_empty_clipboard_files(ClipboardSide::Client, self.client_conn_id);
        }

        if _set_disconnected_ok {
            self.handler.on_disconnected();
        }
    }

    #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
    async fn handle_local_clipboard_msg(
        &mut self,
        peer: &mut Stream,
        msg: Option<clipboard::ClipboardFile>,
    ) -> bool {
        match msg {
            Some(clip) => match clip {
                clipboard::ClipboardFile::NotifyCallback {
                    r#type,
                    title,
                    text,
                } => {
                    self.handler.msgbox(&r#type, &title, &text, "");
                }
                // File-data responses bypass is_stopping_allowed, but still require login.
                _ if !self.is_connected => {
                    log::debug!("Discarding local file clipboard message before login");
                }
                _ => {
                    let is_stopping_allowed = clip.is_stopping_allowed();
                    let server_file_transfer_enabled =
                        *self.handler.server_file_transfer_enabled.read().unwrap();
                    let file_transfer_enabled =
                        self.handler.lc.read().unwrap().enable_file_copy_paste.v;
                    let view_only = self.handler.lc.read().unwrap().view_only.v;
                    let stop = is_stopping_allowed
                        && (view_only || !(server_file_transfer_enabled && file_transfer_enabled));
                    log::debug!(
                        "Process clipboard message from system, view_only: {}, stop: {}, is_stopping_allowed: {}, server_file_transfer_enabled: {}, file_transfer_enabled: {}",
                        view_only, stop, is_stopping_allowed, server_file_transfer_enabled, file_transfer_enabled
                    );
                    if stop {
                        #[cfg(target_os = "windows")]
                        {
                            ContextSend::set_is_stopped();
                        }
                    } else {
                        #[cfg(target_os = "windows")]
                        if let Err(e) = ContextSend::make_sure_enabled() {
                            log::error!("failed to restart clipboard context: {}", e);
                            // to-do: Show msgbox with "Don't show again" option
                        };
                        log::debug!("Send system clipboard message to remote");
                        #[cfg(not(any(target_os = "android", target_os = "ios")))]
                        if matches!(&clip, clipboard::ClipboardFile::FormatList { .. }) {
                            self.initial_clipboard_pending = false;
                        }
                        let msg = crate::clipboard_file::clip_2_msg(clip);
                        if !self.send_peer_msg(peer, &msg, true).await {
                            return false;
                        }
                    }
                }
            },
            None => {
                // unreachable!()
            }
        }
        true
    }

    fn handle_job_status(&mut self, id: i32, file_num: i32, err: Option<String>) {
        if let Some(job) = self.remove_jobs.get_mut(&id) {
            if job.no_confirm {
                let file_num = (file_num + 1) as usize;
                if file_num < job.files.len() {
                    let path = format!("{}{}{}", job.path, job.sep, job.files[file_num].name);
                    self.sender
                        .send(Data::RemoveFile((id, path, file_num as i32, job.is_remote)))
                        .ok();
                    let elapsed = job.last_update_job_status.elapsed().as_millis() as i32;
                    if elapsed >= 1000 {
                        job.last_update_job_status = Instant::now();
                    } else {
                        return;
                    }
                } else {
                    self.remove_jobs.remove(&id);
                }
            }
        }
        if let Some(err) = err {
            self.handler.job_error(id, err, file_num);
        } else {
            self.handler.job_done(id, file_num);
        }
    }

    fn stop_voice_call(&mut self) {
        let voice_call_sender = std::mem::replace(&mut self.stop_voice_call_sender, None);
        if let Some(stopper) = voice_call_sender {
            let _ = stopper.send(());
        }
    }

    // Start a voice call recorder, records audio and send to remote
    fn start_voice_call(&mut self) -> Option<std::sync::mpsc::Sender<()>> {
        if self.handler.is_file_transfer()
            || self.handler.is_port_forward()
            || self.handler.is_terminal()
        {
            return None;
        }
        // iOS does not have this server.
        #[cfg(not(any(target_os = "ios")))]
        {
            // NOTE:
            // The client server and --server both use the same sound input device.
            // It's better to distinguish the server side and client side.
            // But it' not necessary for now, because it's not a common case.
            // And it is immediately known when the input device is changed.
            crate::audio_service::set_voice_call_input_device(get_default_sound_input(), false);
            // Create a channel to receive error or closed message
            let (tx, rx) = std::sync::mpsc::channel();
            let (tx_audio_data, mut rx_audio_data) =
                hbb_common::tokio::sync::mpsc::unbounded_channel();
            // Create a stand-alone inner, add subscribe to audio service
            let conn_id = CLIENT_SERVER.write().unwrap().get_new_id();
            let client_conn_inner = ConnInner::new(conn_id.clone(), Some(tx_audio_data), None);
            // now we subscribe
            CLIENT_SERVER.write().unwrap().subscribe(
                audio_service::NAME,
                client_conn_inner.clone(),
                true,
            );
            let tx_audio = self.sender.clone();
            std::thread::spawn(move || {
                loop {
                    // check if client is closed
                    match rx.try_recv() {
                        Ok(_) | Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                            log::debug!("Exit voice call audio service of client");
                            // unsubscribe
                            CLIENT_SERVER.write().unwrap().subscribe(
                                audio_service::NAME,
                                client_conn_inner,
                                false,
                            );
                            crate::audio_service::set_voice_call_input_device(None, true);
                            break;
                        }
                        _ => {}
                    }
                    match rx_audio_data.try_recv() {
                        Ok((_instant, msg)) => match &msg.union {
                            Some(message::Union::AudioFrame(frame)) => {
                                let mut msg = Message::new();
                                msg.set_audio_frame(frame.clone());
                                tx_audio.send(Data::Message(msg)).ok();
                            }
                            Some(message::Union::Misc(misc)) => {
                                let mut msg = Message::new();
                                msg.set_misc(misc.clone());
                                tx_audio.send(Data::Message(msg)).ok();
                            }
                            _ => {}
                        },
                        Err(err) => {
                            if err == TryRecvError::Empty {
                                // ignore
                            } else {
                                log::debug!("Failed to record local audio channel: {}", err);
                            }
                            // Both arms fall through with nothing else in this loop blocking, so
                            // without a pause the thread spun a core for the whole voice call.
                            std::thread::sleep(std::time::Duration::from_millis(1));
                        }
                    }
                }
            });
            return Some(tx);
        }
        #[cfg(target_os = "ios")]
        {
            None
        }
    }

    #[inline]
    fn should_report_connection_error(&self) -> bool {
        !self
            .handler
            .connection_round_state
            .lock()
            .unwrap()
            .is_round_gt(self.round)
    }

    #[inline]
    fn should_report_send_error(&self) -> bool {
        self.should_report_connection_error()
    }

    fn report_send_error(&self, err: impl std::fmt::Display) {
        if self.should_report_connection_error() {
            self.handler.on_establish_connection_error(err.to_string());
        }
    }

    fn report_peer_read_error(&self, err: impl std::fmt::Display) -> bool {
        if self.should_report_connection_error() {
            self.handler.on_establish_connection_error(err.to_string());
            true
        } else {
            false
        }
    }

    fn report_peer_eof(&self) -> bool {
        if !self.should_report_connection_error() {
            return false;
        }
        if self.handler.is_restarting_remote_device() {
            log::info!("Restart remote device");
            self.handler.msgbox(
                "restarting",
                "Restarting remote device",
                "Connection in progress. Please wait.",
                "",
            );
        } else {
            log::info!("Reset by the peer");
            self.handler
                .msgbox("error", "Connection Error", "Reset by the peer", "");
        }
        true
    }

    async fn send_peer_msg(&self, peer: &mut Stream, msg: &Message, count_tx: bool) -> bool {
        let size = msg.compute_size();
        let large_timeout_ms = CLIENT_LARGE_MSG_SEND_TIMEOUT.as_millis() as u64;
        let raised_timeout = if !peer.is_webrtc()
            && self.base_send_timeout_ms > 0
            && self.base_send_timeout_ms < large_timeout_ms
            && size > CLIENT_LARGE_MSG_THRESHOLD
        {
            peer.set_send_timeout(large_timeout_ms);
            true
        } else {
            false
        };
        let res = peer.send(msg).await;
        if raised_timeout {
            peer.set_send_timeout(self.base_send_timeout_ms);
        }
        match res {
            Ok(()) => {
                if count_tx {
                    self.tx_bytes_total.fetch_add(size, Ordering::Relaxed);
                }
                true
            }
            Err(err) => {
                // A timed-out or broken send can leave a FramedStream mid-frame or desync
                // the encryption nonce; tear down this session cleanly instead of reusing it.
                self.report_send_error(err);
                false
            }
        }
    }

    async fn send_close_reason(&mut self, peer: &mut Stream, reason: &str) {
        if self.sent_close_reason {
            return;
        }
        self.sent_close_reason = true;
        let mut misc = Misc::new();
        misc.set_close_reason(reason.to_owned());
        let mut msg = Message::new();
        msg.set_misc(misc);
        // Closing a session must never hang on a stalled send queue; bound the best-effort frame.
        allow_err!(
            time::timeout(
                CLOSE_REASON_SEND_TIMEOUT,
                send_msg_counted(peer, &msg, &self.tx_bytes_total),
            )
            .await
        );
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn start_initial_clipboard_sync(&mut self) {
        let peer_info = {
            let lc = self.handler.lc.read().unwrap();
            lc.peer_info
                .as_ref()
                .map(|pi| (pi.version.clone(), pi.platform.clone()))
        };
        let Some((peer_version, peer_platform)) = peer_info else {
            log::error!("Cannot start initial clipboard sync without peer information");
            return;
        };

        self.initial_clipboard_pending = true;
        let sender = self.sender.clone();
        let permission_config = self.handler.get_permission_config();
        // Clipboard access and encoding must not block the connection loop.
        let read_clipboard = move || {
            // Capture after readiness, before reading; later changes invalidate this snapshot.
            let generation = clipboard_listener::current_generation();
            let msg_out = if permission_config.is_text_clipboard_required() {
                crate::clipboard::get_current_clipboard_msg(
                    &peer_version,
                    &peer_platform,
                    crate::clipboard::ClipboardSide::Client,
                )
            } else {
                None
            };
            let msg_out = msg_out.filter(|_| permission_config.is_text_clipboard_required());
            // Empty or failed reads must also finish the pending initial-sync attempt.
            if let Err(err) = sender.send(Data::InitialClipboard(generation, msg_out)) {
                log::debug!("Failed to send initial clipboard result: {}", err);
            }
        };
        #[cfg(target_os = "linux")]
        self.spawn_initial_clipboard_read_after_ready(read_clipboard);
        #[cfg(not(target_os = "linux"))]
        tokio::task::spawn_blocking(read_clipboard);
    }

    // Linux listener creation returns before X11/Wayland has subscribed to changes.
    // Capture after readiness so changes during the read can invalidate the snapshot.
    // A separate task keeps a stalled backend from blocking the connection loop.
    #[cfg(target_os = "linux")]
    fn spawn_initial_clipboard_read_after_ready(&self, read_clipboard: impl FnOnce() + Send + 'static) {
        // Initial-sync wait budget, not a protocol-defined startup deadline.
        const CLIPBOARD_READY_TIMEOUT: Duration = Duration::from_secs(5);

        let sender = self.sender.clone();
        tokio::spawn(async move {
            let ready = tokio::select! {
                result = time::timeout(CLIPBOARD_READY_TIMEOUT, clipboard_listener::wait_for_ready()) => {
                    match result {
                        Ok(ready) => ready,
                        Err(err) => Err(err.into()),
                    }
                }
                _ = sender.closed() => return,
            };
            if let Err(err) = ready {
                log::error!(
                    "Failed to wait for clipboard listener readiness (limit {:?}): {}",
                    CLIPBOARD_READY_TIMEOUT,
                    err,
                );
                let generation = clipboard_listener::current_generation();
                if let Err(err) = sender.send(Data::InitialClipboard(generation, None)) {
                    log::debug!("Failed to send initial clipboard result: {}", err);
                }
                return;
            }
            tokio::task::spawn_blocking(read_clipboard);
        });
    }

    async fn handle_msg_from_ui(
        &mut self,
        data: Data,
        peer: &mut Stream,
        kcp: Option<&crate::kcp_stream::KcpStream>,
    ) -> bool {
        match data {
            Data::Close => {
                self.send_close_reason(peer, "").await;
                return false;
            }
            Data::Login((os_username, os_password, password, remember)) => {
                if let Err(err) = client::handle_login_from_ui(
                    self.handler.lc.clone(),
                    os_username,
                    os_password,
                    password,
                    remember,
                    &mut self.trusted_device,
                    peer,
                )
                .await
                {
                    self.report_send_error(err);
                    return false;
                }
            }
            #[cfg(all(target_os = "windows", not(feature = "flutter")))]
            Data::ToggleClipboardFile => {
                self.check_clipboard_file_context();
            }
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            Data::InitialClipboard(generation, msg) => {
                // A live update supersedes any initial snapshot still being prepared.
                if !self.initial_clipboard_pending {
                    return true;
                }
                self.initial_clipboard_pending = false;
                if !self.handler.is_text_clipboard_required() {
                    return true;
                }
                if generation != clipboard_listener::current_generation() {
                    // A clipboard change or listener restart can invalidate the snapshot
                    // without sending a live update that supersedes it.
                    drop(msg);
                    self.start_initial_clipboard_sync();
                    return true;
                }
                if let Some(msg) = msg {
                    if !self.send_peer_msg(peer, &msg, true).await {
                        return false;
                    }
                }
            }
            Data::Message(msg) => {
                let msg = self.trusted_device.outgoing(msg);
                // The Flutter clipboard broadcast is process-wide, so a clipboard can reach this
                // round's queue before the round has logged in; it is dropped here, on the round
                // itself.
                #[cfg(feature = "flutter")]
                if !self.is_connected
                    && matches!(
                        msg.union.as_ref(),
                        Some(message::Union::Clipboard(_))
                            | Some(message::Union::MultiClipboards(_))
                    )
                {
                    return true;
                }
                match &msg.union {
                    Some(message::Union::Cliprdr(_)) if !self.is_connected => {
                        log::debug!("Discarding outgoing file clipboard message before login");
                        return true;
                    }
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    Some(message::Union::Clipboard(_)) | Some(message::Union::MultiClipboards(_)) => {
                        self.initial_clipboard_pending = false;
                    }
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    Some(message::Union::Cliprdr(clip))
                        if matches!(clip.union.as_ref(), Some(cliprdr::Union::FormatList(_))) =>
                    {
                        self.initial_clipboard_pending = false;
                    }
                    Some(message::Union::Misc(misc)) => match misc.union {
                        Some(misc::Union::Option(ref option)) => {
                            if option.custom_fps > 0 {
                                self.last_auto_fps = None;
                            }
                        }
                        Some(misc::Union::RefreshVideo(_)) => {
                            let now = Instant::now();
                            self.video_threads.iter_mut().for_each(|(_, v)| {
                                *v.discard_queue
                                    .write()
                                    .unwrap_or_else(|e| e.into_inner()) = true;
                                v.keyframe_recovery.enter_awaiting_keyframe(now, true);
                            });
                        }
                        Some(misc::Union::RefreshVideoDisplay(display)) => {
                            if let Some(v) = self.video_threads.get_mut(&(display as usize)) {
                                *v.discard_queue
                                    .write()
                                    .unwrap_or_else(|e| e.into_inner()) = true;
                                v.keyframe_recovery
                                    .enter_awaiting_keyframe(Instant::now(), true);
                            }
                        }
                        _ => {}
                    },
                    _ => {}
                }
                if self.is_connected
                    && (matches!(
                        msg.union.as_ref(),
                        Some(message::Union::MouseEvent(_) | message::Union::KeyEvent(_))
                    ) || matches!(
                        msg.union.as_ref(),
                        Some(message::Union::TestDelay(t)) if t.from_client
                    ))
                {
                    if let Some(sent_bytes) = kcp.and_then(|k| k.try_send_fast_input(&msg)) {
                        self.tx_bytes_total
                            .fetch_add(sent_bytes as u64, Ordering::Relaxed);
                        return true;
                    }
                }
                let sent_ok = self.send_peer_msg(peer, &msg, true).await;
                crate::vibe_kvm::drag::notify_drag_chunk_written(&msg, sent_ok);
                if !sent_ok {
                    return false;
                }
            }
            Data::SendFiles((id, r#type, path, to, file_num, include_hidden, is_remote)) => {
                log::info!("send files, is remote {}", is_remote);
                let od = can_enable_overwrite_detection(self.handler.lc.read().unwrap().version);
                if is_remote {
                    log::debug!("New job {}, write to {} from remote {}", id, to, path);
                    let to = match r#type {
                        fs::JobType::Generic => {
                            if let Err(err) = fs::download::validate_download_name(
                                &path,
                                self.handler.peer_platform() == "Windows",
                            ) {
                                self.handle_job_status(id, -1, Some(err.to_string()));
                                return true;
                            }
                            fs::DataSource::FilePath(PathBuf::from(&to))
                        }
                        fs::JobType::Printer => {
                            fs::DataSource::MemoryCursor(std::io::Cursor::new(Vec::new()))
                        }
                    };
                    self.write_jobs.push(fs::TransferJob::new_write(
                        id,
                        r#type,
                        path.clone(),
                        to,
                        file_num,
                        include_hidden,
                        is_remote,
                        od,
                    ));
                    if !self
                        .send_peer_msg(
                            peer,
                            &fs::new_send(id, r#type, path, file_num, include_hidden),
                            false,
                        )
                        .await
                    {
                        return false;
                    }
                } else {
                    #[cfg(target_os = "android")]
                    let result = {
                        let source = fs::DataSource::FilePath(PathBuf::from(&path));
                        let destination = to.clone();
                        let read = move || {
                            fs::TransferJob::new_read(
                                id,
                                r#type,
                                destination,
                                source,
                                file_num,
                                include_hidden,
                                is_remote,
                                od,
                            )
                        };
                        if fs::android::is_path(path.as_ref()) {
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
                        r#type,
                        to.clone(),
                        fs::DataSource::FilePath(PathBuf::from(&path)),
                        file_num,
                        include_hidden,
                        is_remote,
                        od,
                    );
                    match result {
                        Err(err) => {
                            self.handle_job_status(id, -1, Some(err.to_string()));
                        }
                        Ok(job) => {
                            log::debug!(
                                "New job {}, read {} to remote {}, {} files",
                                id,
                                path,
                                to,
                                job.files().len()
                            );
                            self.handler.update_folder_files(
                                job.id(),
                                job.files(),
                                path,
                                !is_remote,
                                true,
                            );
                            #[cfg(not(windows))]
                            let files = job.files().clone();
                            #[cfg(windows)]
                            let mut files = job.files().clone();
                            #[cfg(windows)]
                            if self.handler.peer_platform() != "Windows" {
                                // peer is not windows, need transform \ to /
                                fs::transform_windows_path(&mut files);
                            }
                            let total_size = job.total_size();
                            self.read_jobs.push(job);
                            self.timer = crate::rustdesk_interval(time::interval(MILLI1));
                            if !self
                                .send_peer_msg(
                                    peer,
                                    &fs::new_receive(id, to, file_num, files, total_size),
                                    false,
                                )
                                .await
                            {
                                return false;
                            }
                        }
                    }
                }
            }
            Data::AddJob((id, r#type, path, to, file_num, include_hidden, is_remote)) => {
                let od = can_enable_overwrite_detection(self.handler.lc.read().unwrap().version);
                if is_remote {
                    log::debug!(
                        "new write waiting job {}, write to {} from remote {}",
                        id,
                        to,
                        path
                    );
                    let mut job = fs::TransferJob::new_write(
                        id,
                        r#type,
                        path.clone(),
                        fs::DataSource::FilePath(PathBuf::from(&to)),
                        file_num,
                        include_hidden,
                        is_remote,
                        od,
                    );
                    job.is_last_job = true;
                    self.write_jobs.push(job);
                } else {
                    #[cfg(target_os = "android")]
                    let result = {
                        let source = fs::DataSource::FilePath(PathBuf::from(&path));
                        let destination = to.clone();
                        let read = move || {
                            fs::TransferJob::new_read(
                                id,
                                r#type,
                                destination,
                                source,
                                file_num,
                                include_hidden,
                                is_remote,
                                od,
                            )
                        };
                        if fs::android::is_path(path.as_ref()) {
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
                        r#type,
                        to.clone(),
                        fs::DataSource::FilePath(PathBuf::from(&path)),
                        file_num,
                        include_hidden,
                        is_remote,
                        od,
                    );
                    match result {
                        Err(err) => {
                            self.handle_job_status(id, -1, Some(err.to_string()));
                        }
                        Ok(mut job) => {
                            log::debug!(
                                "new read waiting job {}, read {} to remote {}, {} files",
                                id,
                                path,
                                to,
                                job.files().len()
                            );
                            self.handler.update_folder_files(
                                job.id(),
                                job.files(),
                                path,
                                !is_remote,
                                true,
                            );
                            job.is_last_job = true;
                            self.read_jobs.push(job);
                            self.timer = crate::rustdesk_interval(time::interval(MILLI1));
                        }
                    }
                }
            }
            Data::ResumeJob((id, is_remote)) => {
                if is_remote {
                    if let Some(job) = get_job(id, &mut self.write_jobs) {
                        job.is_last_job = false;
                        job.is_resume = true;
                        let msg = fs::new_send(
                            id,
                            fs::JobType::Generic,
                            job.remote.clone(),
                            job.file_num,
                            job.show_hidden,
                        );
                        if !self.send_peer_msg(peer, &msg, false).await {
                            return false;
                        }
                    }
                } else {
                    if let Some(job) = get_job(id, &mut self.read_jobs) {
                        match &job.data_source {
                            fs::DataSource::FilePath(_p) => {
                                job.is_last_job = false;
                                job.is_resume = true;
                                job.set_finished_size_on_resume();
                                #[cfg(not(windows))]
                                let files = job.files().clone();
                                #[cfg(windows)]
                                let mut files = job.files().clone();
                                #[cfg(windows)]
                                if self.handler.peer_platform() != "Windows" {
                                    // peer is not windows, need transform \ to /
                                    fs::transform_windows_path(&mut files);
                                }
                                let msg = fs::new_receive(
                                    id,
                                    job.remote.clone(),
                                    job.file_num,
                                    files,
                                    job.total_size(),
                                );
                                if !self.send_peer_msg(peer, &msg, false).await {
                                    return false;
                                }
                            }
                            fs::DataSource::MemoryCursor(_) => {
                                // unreachable!()
                                log::error!("Resume job with memory cursor");
                            }
                        }
                    }
                }
            }
            Data::SetNoConfirm(id) => {
                if let Some(job) = self.remove_jobs.get_mut(&id) {
                    job.no_confirm = true;
                }
            }
            Data::ConfirmDeleteFiles((id, file_num)) => {
                if let Some(job) = self.remove_jobs.get_mut(&id) {
                    let i = file_num as usize;
                    if i < job.files.len() {
                        self.handler.ui_handler.confirm_delete_files(
                            id,
                            file_num,
                            job.files[i].name.clone(),
                        );
                    }
                }
            }
            Data::SetConfirmOverrideFile((id, file_num, need_override, remember, is_upload)) => {
                if is_upload {
                    if let Some(job) = fs::get_job(id, &mut self.read_jobs) {
                        if remember {
                            job.set_overwrite_strategy(Some(need_override));
                        }
                        job.confirm(&FileTransferSendConfirmRequest {
                            id,
                            file_num,
                            union: if need_override {
                                Some(file_transfer_send_confirm_request::Union::OffsetBlk(0))
                            } else {
                                Some(file_transfer_send_confirm_request::Union::Skip(true))
                            },
                            ..Default::default()
                        })
                        .await;
                    }
                } else {
                    if let Some(job) = fs::get_job(id, &mut self.write_jobs) {
                        if remember {
                            job.set_overwrite_strategy(Some(need_override));
                        }
                        let mut msg = Message::new();
                        let mut file_action = FileAction::new();
                        let req = FileTransferSendConfirmRequest {
                            id,
                            file_num,
                            union: if need_override {
                                Some(file_transfer_send_confirm_request::Union::OffsetBlk(0))
                            } else {
                                Some(file_transfer_send_confirm_request::Union::Skip(true))
                            },
                            ..Default::default()
                        };
                        job.confirm(&req).await;
                        file_action.set_send_confirm(req);
                        msg.set_file_action(file_action);
                        if !self.send_peer_msg(peer, &msg, false).await {
                            return false;
                        }
                    }
                }
            }
            Data::RemoveDirAll((id, path, is_remote, include_hidden)) => {
                let sep = self.handler.get_path_sep(is_remote);
                if is_remote {
                    let mut msg_out = Message::new();
                    let mut file_action = FileAction::new();
                    file_action.set_all_files(ReadAllFiles {
                        id,
                        path: path.clone(),
                        include_hidden,
                        ..Default::default()
                    });
                    msg_out.set_file_action(file_action);
                    if !self.send_peer_msg(peer, &msg_out, false).await {
                        return false;
                    }
                    self.remove_jobs
                        .insert(id, RemoveJob::new(Vec::new(), path, sep, is_remote));
                } else {
                    #[cfg(target_os = "android")]
                    let result = if fs::android::is_path(path.as_ref()) {
                        let path = path.clone();
                        tokio::task::spawn_blocking(move || {
                            fs::get_recursive_files(&path, include_hidden)
                        })
                        .await
                        .map_err(hbb_common::anyhow::Error::from)
                        .and_then(|result| result)
                    } else {
                        fs::get_recursive_files(&path, include_hidden)
                    };
                    #[cfg(not(target_os = "android"))]
                    let result = fs::get_recursive_files(&path, include_hidden);
                    match result {
                        Ok(entries) => {
                            self.handler.update_folder_files(
                                id,
                                &entries,
                                path.clone(),
                                !is_remote,
                                false,
                            );
                            self.remove_jobs
                                .insert(id, RemoveJob::new(entries, path, sep, is_remote));
                        }
                        Err(err) => {
                            self.handle_job_status(id, -1, Some(err.to_string()));
                        }
                    }
                }
            }
            Data::CancelJob(id) => {
                if !self.cancel_transfer_job(id, peer).await {
                    return false;
                }
            }
            Data::RemoveDir((id, path)) => {
                let mut msg_out = Message::new();
                let mut file_action = FileAction::new();
                file_action.set_remove_dir(FileRemoveDir {
                    id,
                    path,
                    recursive: true,
                    ..Default::default()
                });
                msg_out.set_file_action(file_action);
                if !self.send_peer_msg(peer, &msg_out, false).await {
                    return false;
                }
            }
            Data::RemoveFile((id, path, file_num, is_remote)) => {
                if is_remote {
                    let mut msg_out = Message::new();
                    let mut file_action = FileAction::new();
                    file_action.set_remove_file(FileRemoveFile {
                        id,
                        path,
                        file_num,
                        ..Default::default()
                    });
                    msg_out.set_file_action(file_action);
                    if !self.send_peer_msg(peer, &msg_out, false).await {
                        return false;
                    }
                } else {
                    #[cfg(target_os = "android")]
                    let result = if fs::android::is_path(path.as_ref()) {
                        tokio::task::spawn_blocking(move || fs::remove_file(&path))
                            .await
                            .map_err(hbb_common::anyhow::Error::from)
                            .and_then(|result| result)
                    } else {
                        fs::remove_file(&path)
                    };
                    #[cfg(not(target_os = "android"))]
                    let result = fs::remove_file(&path);
                    match result {
                        Err(err) => {
                            self.handle_job_status(id, file_num, Some(err.to_string()));
                        }
                        Ok(()) => {
                            self.handle_job_status(id, file_num, None);
                        }
                    }
                }
            }
            Data::CreateDir((id, path, is_remote)) => {
                if is_remote {
                    let mut msg_out = Message::new();
                    let mut file_action = FileAction::new();
                    file_action.set_create(FileDirCreate {
                        id,
                        path,
                        ..Default::default()
                    });
                    msg_out.set_file_action(file_action);
                    if !self.send_peer_msg(peer, &msg_out, false).await {
                        return false;
                    }
                } else {
                    #[cfg(target_os = "android")]
                    let result = if fs::android::is_path(path.as_ref()) {
                        tokio::task::spawn_blocking(move || fs::create_dir(&path))
                            .await
                            .map_err(hbb_common::anyhow::Error::from)
                            .and_then(|result| result)
                    } else {
                        fs::create_dir(&path)
                    };
                    #[cfg(not(target_os = "android"))]
                    let result = fs::create_dir(&path);
                    match result {
                        Err(err) => {
                            self.handle_job_status(id, -1, Some(err.to_string()));
                        }
                        Ok(()) => {
                            self.handle_job_status(id, -1, None);
                        }
                    }
                }
            }
            Data::RenameFile((id, path, new_name, is_remote)) => {
                if is_remote {
                    let mut msg_out = Message::new();
                    let mut file_action = FileAction::new();
                    file_action.set_rename(FileRename {
                        id,
                        path,
                        new_name,
                        ..Default::default()
                    });
                    msg_out.set_file_action(file_action);
                    if !self.send_peer_msg(peer, &msg_out, false).await {
                        return false;
                    }
                } else {
                    #[cfg(target_os = "android")]
                    let err = if fs::android::is_path(path.as_ref()) {
                        tokio::task::spawn_blocking(move || fs::rename_file(&path, &new_name))
                            .await
                            .map_err(hbb_common::anyhow::Error::from)
                            .and_then(|result| result)
                    } else {
                        fs::rename_file(&path, &new_name)
                    }
                    .err()
                    .map(|e| e.to_string());
                    #[cfg(not(target_os = "android"))]
                    let err = fs::rename_file(&path, &new_name)
                        .err()
                        .map(|e| e.to_string());
                    self.handle_job_status(id, -1, err);
                }
            }
            Data::RecordScreen(start) => {
                self.handler.lc.write().unwrap().record_state = start;
                self.update_record_state();
            }
            Data::ElevateDirect => {
                let mut request = ElevationRequest::new();
                request.set_direct(true);
                let mut misc = Misc::new();
                misc.set_elevation_request(request);
                let mut msg = Message::new();
                msg.set_misc(misc);
                if !self.send_peer_msg(peer, &msg, false).await {
                    return false;
                }
                self.elevation_requested = true;
            }
            Data::ElevateWithLogon(username, password) => {
                let mut request = ElevationRequest::new();
                request.set_logon(ElevationRequestWithLogon {
                    username,
                    password,
                    ..Default::default()
                });
                let mut misc = Misc::new();
                misc.set_elevation_request(request);
                let mut msg = Message::new();
                msg.set_misc(misc);
                if !self.send_peer_msg(peer, &msg, false).await {
                    return false;
                }
                self.elevation_requested = true;
            }
            Data::NewVoiceCall => {
                let msg = new_voice_call_request(true);
                // Save the voice call request timestamp for the further validation.
                self.voice_call_request_timestamp = Some(
                    NonZeroI64::new(msg.voice_call_request().req_timestamp)
                        .unwrap_or(NonZeroI64::new(get_time()).unwrap()),
                );
                if !self.send_peer_msg(peer, &msg, false).await {
                    return false;
                }
                self.handler.on_voice_call_waiting();
            }
            Data::CloseVoiceCall => {
                self.stop_voice_call();
                let msg = new_voice_call_request(false);
                self.handler
                    .on_voice_call_closed("Closed manually by the peer");
                if !self.send_peer_msg(peer, &msg, false).await {
                    return false;
                }
            }
            Data::ResetDecoder(display) => match display {
                Some(display) => {
                    if let Some(v) = self.video_threads.get_mut(&display) {
                        v.video_sender.send(MediaData::Reset).ok();
                    }
                }
                None => {
                    for (_, v) in self.video_threads.iter_mut() {
                        v.video_sender.send(MediaData::Reset).ok();
                    }
                }
            },
            Data::TakeScreenshot((display, sid)) => {
                let mut msg = Message::new();
                msg.set_screenshot_request(ScreenshotRequest {
                    display,
                    sid,
                    ..Default::default()
                });
                if !self.send_peer_msg(peer, &msg, false).await {
                    return false;
                }
            }
            _ => {}
        }
        true
    }

    #[inline]
    fn update_job_status(
        job: &fs::TransferJob,
        elapsed: i32,
        last_update_jobs_status: &mut (Instant, HashMap<i32, u64>),
        handler: &Session<T>,
    ) {
        if elapsed <= 0 {
            return;
        }
        let transferred = job.transferred();
        let last_transferred = {
            if let Some(v) = last_update_jobs_status.1.get(&job.id()) {
                v.to_owned()
            } else {
                0
            }
        };
        last_update_jobs_status.1.insert(job.id(), transferred);
        let speed = (transferred - last_transferred) as f64 / (elapsed as f64 / 1000.);
        let file_num = job.file_num() - 1;
        handler.job_progress(job.id(), file_num, speed, job.finished_size() as f64);
    }

    fn update_jobs_status(&mut self) {
        let elapsed = self.last_update_jobs_status.0.elapsed().as_millis() as i32;
        if elapsed >= 1000 {
            for job in self.read_jobs.iter() {
                Self::update_job_status(
                    job,
                    elapsed,
                    &mut self.last_update_jobs_status,
                    &self.handler,
                );
            }
            for job in self.write_jobs.iter() {
                Self::update_job_status(
                    job,
                    elapsed,
                    &mut self.last_update_jobs_status,
                    &mut self.handler,
                );
            }
            self.last_update_jobs_status.0 = Instant::now();
        }
    }

    async fn cancel_transfer_job(&mut self, id: i32, peer: &mut Stream) -> bool {
        let mut msg_out = Message::new();
        let mut file_action = FileAction::new();
        file_action.set_cancel(FileTransferCancel {
            id,
            ..Default::default()
        });
        msg_out.set_file_action(file_action);
        let sent = self.send_peer_msg(peer, &msg_out, false).await;
        if let Some(job) = fs::remove_job(id, &mut self.write_jobs) {
            #[cfg(target_os = "android")]
            let mut job = job;
            #[cfg(target_os = "android")]
            if let Err(error) = job.cancel_document().await {
                self.handle_job_status(id, job.file_num(), Some(error.to_string()));
            }
            job.remove_download_file();
        }
        let _ = fs::remove_job(id, &mut self.read_jobs);
        self.remove_jobs.remove(&id);
        sent
    }

    pub async fn sync_jobs_status_to_local(&mut self) -> bool {
        if !self.is_connected {
            return false;
        }
        let mut config: PeerConfig = self.handler.load_config();
        let mut transfer_metas = TransferSerde::default();
        for job in self.read_jobs.iter() {
            let json_str = serde_json::to_string(&job.gen_meta()).unwrap_or_default();
            transfer_metas.read_jobs.push(json_str);
        }
        for job in self.write_jobs.iter() {
            let json_str = serde_json::to_string(&job.gen_meta()).unwrap_or_default();
            transfer_metas.write_jobs.push(json_str);
        }
        log::info!("meta: {:?}", transfer_metas);
        if config.transfer != transfer_metas {
            config.transfer = transfer_metas;
            self.handler.save_config(config);
        }
        true
    }

    async fn send_toggle_virtual_display_msg(&self, peer: &mut Stream) -> bool {
        if self.handler.is_view_camera() {
            return true;
        }
        if !self.peer_info.is_support_virtual_display() {
            return true;
        }
        let displays = self.handler.lc.read().unwrap().get_option("virtual-display");
        for d in displays.split(',') {
            if let Ok(index) = d.parse::<i32>() {
                let mut misc = Misc::new();
                misc.set_toggle_virtual_display(ToggleVirtualDisplay {
                    display: index,
                    on: true,
                    ..Default::default()
                });
                let mut msg_out = Message::new();
                msg_out.set_misc(misc);
                if !self.send_peer_msg(peer, &msg_out, false).await {
                    return false;
                }
            }
        }
        true
    }

    async fn send_toggle_privacy_mode_msg(&self, peer: &mut Stream) -> bool {
        if self.handler.is_view_camera() || self.privacy_mode_confirmed_on {
            return true;
        }
        let msg_out = {
            let lc = self.handler.lc.read().unwrap();
            if lc.version >= hbb_common::get_version_number("1.2.4")
                && lc.get_toggle_option("privacy-mode")
            {
                let impl_key = lc.get_option("privacy-mode-impl-key");
                if impl_key == crate::privacy_mode::PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY
                    && !self.peer_info.is_support_virtual_display()
                {
                    None
                } else {
                    let mut misc = Misc::new();
                    misc.set_toggle_privacy_mode(TogglePrivacyMode {
                        impl_key,
                        on: true,
                        ..Default::default()
                    });
                    let mut msg_out = Message::new();
                    msg_out.set_misc(misc);
                    Some(msg_out)
                }
            } else {
                None
            }
        };
        if let Some(msg_out) = msg_out {
            return self.send_peer_msg(peer, &msg_out, false).await;
        }
        true
    }

    // Currently, this function only considers decoding speed and queue length, not network delay.
    // The controlled end can consider auto fps as the maximum decoding fps.
    #[inline]
    async fn fps_control(
        &mut self,
        direct: bool,
        real_fps_map: HashMap<usize, i32>,
        peer: &mut Stream,
    ) -> bool {
        self.video_threads.iter_mut().for_each(|(k, v)| {
            let real_fps = real_fps_map.get(k).cloned().unwrap_or_default();
            if real_fps == 0 {
                v.fps_control.inactive_counter += 1;
            } else {
                v.fps_control.inactive_counter = 0;
            }
        });
        let custom_fps = self.handler.lc.read().unwrap().custom_fps.clone();
        let custom_fps = custom_fps.lock().unwrap().clone();
        let mut custom_fps = custom_fps.unwrap_or(30);
        if custom_fps < 5 || custom_fps > 120 {
            custom_fps = 30;
        }
        let inactive_threshold = 15;
        let max_queue_len = self
            .video_threads
            .iter()
            .map(|v| v.1.video_queue.read().unwrap().len())
            .max()
            .unwrap_or_default();
        let min_decode_fps = self
            .video_threads
            .iter()
            .filter(|v| v.1.fps_control.inactive_counter < inactive_threshold)
            .map(|v| *v.1.decode_fps.read().unwrap())
            .min()
            .flatten();
        let Some(min_decode_fps) = min_decode_fps else {
            return true;
        };
        let mut limited_fps = if direct {
            min_decode_fps * 9 / 10 // 30 got 27
        } else {
            min_decode_fps * 4 / 5 // 30 got 24
        };
        if limited_fps > custom_fps {
            limited_fps = custom_fps;
        }
        let last_auto_fps = self.last_auto_fps;
        let displays = self.video_threads.keys().cloned().collect::<Vec<_>>();
        let mut fps_trending = |display: usize| {
            let thread = self.video_threads.get_mut(&display)?;
            let ctl = &mut thread.fps_control;
            let (len, cap) = {
                let q = thread.video_queue.read().unwrap();
                (q.len(), q.capacity())
            };
            let decode_fps = thread.decode_fps.read().unwrap().clone()?;
            let last_auto_fps = last_auto_fps.clone().unwrap_or(custom_fps as _);
            if ctl.inactive_counter > inactive_threshold {
                return None;
            }
            let backlog_threshold = std::cmp::max(1, std::cmp::min(decode_fps / 2, cap / 2));
            if len > 1 && last_auto_fps > limited_fps || len > backlog_threshold {
                ctl.idle_counter = 0;
                return Some(false);
            }
            if len <= 1 {
                ctl.idle_counter += 1;
                if ctl.idle_counter > 3 && last_auto_fps + 3 <= limited_fps {
                    return Some(true);
                }
            }
            if len > 1 {
                ctl.idle_counter = 0;
            }
            None
        };
        let trendings: Vec<_> = displays.iter().map(|k| fps_trending(*k)).collect();
        let should_decrease = trendings.iter().any(|v| *v == Some(false));
        let should_increase = !should_decrease && trendings.iter().any(|v| *v == Some(true));
        if last_auto_fps.is_none() || should_decrease || should_increase {
            // limited_fps to ensure decoding is faster than encoding
            let mut auto_fps = limited_fps;
            if should_decrease && limited_fps < max_queue_len {
                auto_fps = limited_fps / 2;
            }
            if auto_fps < 1 {
                auto_fps = 1;
            }
            if Some(auto_fps) != last_auto_fps {
                let mut misc = Misc::new();
                misc.set_option(OptionMessage {
                    custom_fps: auto_fps as _,
                    ..Default::default()
                });
                let mut msg = Message::new();
                msg.set_misc(misc);
                // Send inline so a queued manual FPS update is applied after this decision.
                if !self.send_peer_msg(peer, &msg, true).await {
                    return false;
                }
                log::info!("Set fps to {}", auto_fps);
                self.last_auto_fps = Some(auto_fps);
            }
        }
        // send refresh
        for (display, thread) in self.video_threads.iter_mut() {
            let ctl = &mut thread.fps_control;
            let video_queue = thread.video_queue.read().unwrap();
            let tolerable = std::cmp::max(1, std::cmp::min(min_decode_fps, video_queue.capacity() / 2));
            if ctl.refresh_times < 20 // enough
                    && (video_queue.len() > tolerable
                            && (ctl.refresh_times == 0 || ctl.last_refresh_instant.map(|t|t.elapsed().as_secs() > 10).unwrap_or(false)))
            {
                // Refresh causes client set_display, left frames cause flickering.
                drop(video_queue);
                self.handler.refresh_video(*display as _);
                log::info!("Refresh display {} to reduce delay", display);
                ctl.refresh_times += 1;
                ctl.last_refresh_instant = Some(Instant::now());
            }
        }
        true
    }

    fn check_view_camera_support(&self, peer_version: &str, peer_platform: &str) -> bool {
        if self.peer_info.support_view_camera {
            return true;
        }
        if hbb_common::get_version_number(&peer_version) < hbb_common::get_version_number("1.3.9")
            && (peer_platform == "Windows" || peer_platform == "Linux")
        {
            self.handler.msgbox(
                "error",
                "Download new version",
                "upgrade_remote_rustdesk_client_to_{1.3.9}_tip",
                "",
            );
        } else {
            self.handler.on_error("view_camera_unsupported_tip");
        }
        return false;
    }

    fn check_terminal_support(&self, peer_version: &str) -> bool {
        if self.peer_info.support_terminal {
            return true;
        }
        if hbb_common::get_version_number(&peer_version) < hbb_common::get_version_number("1.4.1") {
            self.handler.msgbox(
                "error",
                "Remote terminal not supported",
                "Remote terminal is not supported by the remote side. Please upgrade to version 1.4.1 or higher.",
                "",
            );
        } else {
            self.handler
                .on_error("Remote terminal is not supported by the remote side");
        }
        return false;
    }

    async fn handle_vrv1_video_bytes(
        &mut self,
        data: &[u8],
        peer: &mut Stream,
        kcp: Option<&crate::kcp_stream::KcpStream>,
    ) -> bool {
        if !self.is_connected {
            return true;
        }
        let Ok(msg_in) = Message::parse_from_bytes(data) else {
            return true;
        };
        let Some(message::Union::VideoFrame(vf)) = msg_in.union else {
            return true;
        };
        if self.handler.lc.read().unwrap().disable_video {
            self.handler.on_kvm_peer_unsupported();
            return false;
        }
        if !self.first_frame {
            self.first_frame = true;
            self.handler.close_success();
            self.handler.adapt_size();
            if !self.send_toggle_virtual_display_msg(peer).await
                || !self.send_toggle_privacy_mode_msg(peer).await
            {
                return false;
            }
        }
        self.video_format = CodecFormat::from(&vf);

        let display = vf.display as usize;
        if !self.video_threads.contains_key(&display) {
            self.new_video_thread(display);
        }
        let Some(thread) = self.video_threads.get_mut(&display) else {
            return true;
        };
        if enqueue_video_frame_for_thread_with_cap(
            thread,
            vf,
            Instant::now(),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ) {
            self.handler.refresh_video(display as _);
            if let Some(k) = kcp {
                let _ = k.request_video_keyframe(display as u16);
            }
        }
        true
    }

    async fn handle_msg_from_peer(
        &mut self,
        data: &[u8],
        peer: &mut Stream,
        kcp: Option<&crate::kcp_stream::KcpStream>,
    ) -> bool {
        if let Ok(msg_in) = Message::parse_from_bytes(&data) {
            match msg_in.union {
                Some(message::Union::VideoFrame(vf)) => {
                    if self.handler.lc.read().unwrap().disable_video {
                        self.handler.on_kvm_peer_unsupported();
                        return false;
                    }
                    if !self.first_frame {
                        self.first_frame = true;
                        self.handler.close_success();
                        self.handler.adapt_size();
                        if !self.send_toggle_virtual_display_msg(peer).await
                            || !self.send_toggle_privacy_mode_msg(peer).await
                        {
                            return false;
                        }
                    }
                    self.video_format = CodecFormat::from(&vf);

                    let display = vf.display as usize;
                    if !self.video_threads.contains_key(&display) {
                        self.new_video_thread(display);
                    }
                    let Some(thread) = self.video_threads.get_mut(&display) else {
                        return true;
                    };
                    if enqueue_video_frame_for_thread(thread, vf, Instant::now()) {
                        self.handler.refresh_video(display as _);
                        if let Some(k) = kcp {
                            let _ = k.request_video_keyframe(display as u16);
                        }
                    }
                }
                Some(message::Union::Hash(hash)) => {
                    if !self
                        .handler
                        .handle_hash(
                            &self.handler.password.clone(),
                            hash,
                            &mut self.trusted_device,
                            peer,
                        )
                        .await
                    {
                        return false;
                    }
                }
                Some(message::Union::LoginResponse(lr)) => match self
                    .trusted_device
                    .respond(lr, &self.handler)
                    .await
                    .union
                {
                    Some(login_response::Union::Error(err)) => {
                        if !self.handler.handle_login_error(&err) {
                            return false;
                        }
                    }
                    Some(login_response::Union::PeerInfo(pi)) => {
                        let peer_version = pi.version.clone();
                        let peer_platform = pi.platform.clone();
                        let is_rs_pk_session = !crate::vibe_p2p::tailscale::is_tailscale_stream_type(
                            self.session_stream_type,
                        );
                        crate::vibe_p2p::tailscale::learn_peer_from_platform_additions(
                            &self.handler.get_id(),
                            self.session_is_secured,
                            self.session_expected_peer_pk,
                            is_rs_pk_session,
                            &pi.platform_additions,
                            &pi.hostname,
                        );
                        self.set_peer_info(&pi);
                        if self.handler.is_view_camera() {
                            if !self.check_view_camera_support(&peer_version, &peer_platform) {
                                self.handler.lc.write().unwrap().handle_peer_info(&pi);
                                return false;
                            }
                        }
                        if self.handler.is_terminal() {
                            if !self.check_terminal_support(&peer_version) {
                                self.handler.lc.write().unwrap().handle_peer_info(&pi);
                                return false;
                            }
                        }
                        self.handler.handle_peer_info(pi);
                        #[cfg(all(target_os = "windows", not(feature = "flutter")))]
                        self.check_clipboard_file_context();
                        if self.handler.is_default() {
                            // Startup notifications must see the current sessions' clipboard requirements.
                            #[cfg(feature = "flutter")]
                            #[cfg(not(target_os = "ios"))]
                            crate::flutter::update_text_clipboard_required();

                            #[cfg(all(feature = "flutter", feature = "unix-file-copy-paste"))]
                            crate::flutter::update_file_clipboard_required();

                            #[cfg(feature = "flutter")]
                            #[cfg(not(target_os = "ios"))]
                            let rx = Client::try_start_clipboard(None);
                            #[cfg(not(feature = "flutter"))]
                            #[cfg(not(any(target_os = "android", target_os = "ios")))]
                            let rx = Client::try_start_clipboard(Some(
                                crate::client::ClientClipboardContext {
                                    cfg: self.handler.get_permission_config(),
                                    tx: self.sender.clone(),
                                    #[cfg(feature = "unix-file-copy-paste")]
                                    is_file_supported: crate::is_support_file_copy_paste(
                                        &peer_version,
                                    ),
                                },
                            ));
                            // To make sure current text clipboard data is updated.
                            #[cfg(not(target_os = "ios"))]
                            if let Some(mut rx) = rx {
                                timeout(CLIPBOARD_INTERVAL, rx.recv()).await.ok();
                            }

                            // `is_connected`` becomes true after the first PeerInfo.
                            // Reconnects create a new Remote. Refreshes after a generation change
                            // use a separate entry point and are not blocked by this guard.
                            #[cfg(not(any(target_os = "android", target_os = "ios")))]
                            if !self.is_connected
                                && self.handler.is_text_clipboard_required()
                                && self.handler.lc.read().unwrap().sync_init_clipboard.v
                            {
                                self.start_initial_clipboard_sync();
                            }
                            // to-do: Android, is `sync_init_clipboard` really needed?
                            // https://github.com/rustdesk/rustdesk/discussions/9010
                        }

                        if self.handler.is_file_transfer() {
                            self.handler.load_last_jobs();
                        }

                        self.is_connected = true;
                        if let Some(ready_tx) = self.hot_swap_ready_tx.take() {
                            let (session_id, salt, challenge) =
                                self.handler.lc.read().unwrap().hot_swap_binding_inputs();
                            let _ = ready_tx.send(Some(
                                crate::vibe_p2p::upgrade::HotSwapSessionContext {
                                    session_id,
                                    salt,
                                    challenge,
                                },
                            ));
                        }
                    }
                    _ => {}
                },
                Some(message::Union::CursorData(cd)) if self.dedupes_cursors() => {
                    self.set_cursor_data_by_content(cd);
                }
                Some(message::Union::CursorId(id)) if self.dedupes_cursors() => {
                    self.handler
                        .set_cursor_id(self.cursor_dedupe.id(id).to_string());
                }
                Some(message::Union::CursorData(cd)) => {
                    let id = cd.id;
                    #[cfg(feature = "flutter")]
                    let compressed = cd.colors.clone();
                    match decode_cursor_data(cd) {
                        Ok(cd) => {
                            #[cfg(feature = "flutter")]
                            self.keep_cursor_shape(cursor_shape(id, &cd, &compressed));
                            self.handler.set_cursor_data(cd)
                        }
                        Err(err) => {
                            log::warn!("Rejected cursor {id}: {err}");
                            // The peer shows it now: selected, the UI treats it as a shape it
                            // lacks, as it will when the peer selects it again.
                            self.handler.set_cursor_id(id.to_string());
                        }
                    }
                }
                Some(message::Union::CursorId(id)) => {
                    self.handler.set_cursor_id(id.to_string());
                }
                Some(message::Union::CursorPosition(cp)) => {
                    self.handler.set_cursor_position(cp);
                }
                Some(message::Union::Clipboard(cb)) => {
                    let clipboard_allowed = {
                        let lc = self.handler.lc.read().unwrap();
                        !lc.disable_clipboard.v && !lc.view_only.v
                    };
                    if clipboard_allowed {
                        #[cfg(all(
                            feature = "flutter",
                            not(any(target_os = "android", target_os = "ios"))
                        ))]
                        if self.handler.is_text_clipboard_required()
                            && crate::clipboard::is_sync_clipboard_between_sessions_enabled()
                        {
                            let mut msg = Message::new();
                            msg.set_clipboard(cb.clone());
                            let session_id = self.handler.lc.read().unwrap().session_id;
                            crate::flutter::send_clipboard_msg_to_other_sessions(msg, session_id);
                        }
                        #[cfg(not(any(target_os = "android", target_os = "ios")))]
                        {
                            self.initial_clipboard_pending = false;
                            update_clipboard(vec![cb], ClipboardSide::Client);
                        }
                        #[cfg(any(target_os = "ios", target_os = "android"))]
                        {
                            if let Some(downlink) = parse_ios_downlink_clipboard(&cb) {
                                match downlink {
                                    IosDownlinkClipboard::Text(content) => {
                                        self.handler.clipboard(content);
                                    }
                                    IosDownlinkClipboard::ImagePngBase64(base64) => {
                                        self.handler.clipboard_png(base64);
                                    }
                                }
                            }
                        }
                    }
                }
                Some(message::Union::MultiClipboards(_mcb)) => {
                    let clipboard_allowed = {
                        let lc = self.handler.lc.read().unwrap();
                        !lc.disable_clipboard.v && !lc.view_only.v
                    };
                    if clipboard_allowed {
                        #[cfg(all(
                            feature = "flutter",
                            not(any(target_os = "android", target_os = "ios"))
                        ))]
                        if self.handler.is_text_clipboard_required()
                            && crate::clipboard::is_sync_clipboard_between_sessions_enabled()
                        {
                            let mut msg = Message::new();
                            msg.set_multi_clipboards(_mcb.clone());
                            let session_id = self.handler.lc.read().unwrap().session_id;
                            crate::flutter::send_clipboard_msg_to_other_sessions(msg, session_id);
                        }
                        #[cfg(not(any(target_os = "android", target_os = "ios")))]
                        {
                            self.initial_clipboard_pending = false;
                            update_clipboard(_mcb.clipboards, ClipboardSide::Client);
                        }
                        #[cfg(any(target_os = "ios", target_os = "android"))]
                        {
                            if let Some(downlink) = parse_ios_downlink_multi_clipboards(&_mcb) {
                                match downlink {
                                    IosDownlinkClipboard::Text(content) => {
                                        self.handler.clipboard(content);
                                    }
                                    IosDownlinkClipboard::ImagePngBase64(base64) => {
                                        self.handler.clipboard_png(base64);
                                    }
                                }
                            }
                        }
                    }
                }
                #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
                Some(message::Union::Cliprdr(clip)) => {
                    if !self.handle_cliprdr_msg(clip, peer).await {
                        return false;
                    }
                }
                Some(message::Union::FileResponse(fr)) => {
                    match fr.union {
                        Some(file_response::Union::EmptyDirs(res)) => {
                            self.handler.update_empty_dirs(res);
                        }
                        Some(file_response::Union::Dir(fd)) => {
                            #[cfg(windows)]
                            let entries = fd.entries.to_vec();
                            #[cfg(not(windows))]
                            let mut entries = fd.entries.to_vec();
                            #[cfg(not(windows))]
                            {
                                if self.handler.peer_platform() == "Windows" {
                                    fs::transform_windows_path(&mut entries);
                                }
                            }
                            if fd.id <= 0 {
                                if let Err(err) = fs::download::validate_listing(
                                    &entries,
                                    self.handler.peer_platform() == "Windows",
                                ) {
                                    self.handle_job_status(fd.id, -1, Some(err.to_string()));
                                    return true;
                                }
                            }
                            // We cannot call cancel_transfer_job/handle_job_status while holding
                            // a mutable borrow from fs::get_job(&mut self.write_jobs), so defer
                            // the error handling until after the borrow scope ends.
                            let mut set_files_err = None;
                            if let Some(job) = fs::get_job(fd.id, &mut self.write_jobs) {
                                log::info!("job set_files: {:?}", entries);
                                if let Err(err) = job.set_files(entries) {
                                    set_files_err = Some(err.to_string());
                                } else {
                                    job.set_finished_size_on_resume();
                                    self.handler.update_folder_files(
                                        fd.id,
                                        job.files(),
                                        fd.path,
                                        false,
                                        false,
                                    );
                                }
                            } else if let Some(job) = self.remove_jobs.get_mut(&fd.id) {
                                // Intentionally keep raw entries here:
                                // - remote remove flow executes deletions on peer side;
                                // - local remove flow is populated from local get_recursive_files().
                                job.files = entries;
                                self.handler
                                    .update_folder_files(fd.id, &job.files, fd.path, false, false);
                            } else {
                                self.handler
                                    .update_folder_files(fd.id, &entries, fd.path, false, false);
                            }
                            if let Some(err) = set_files_err {
                                log::warn!(
                                    "Rejected unsafe file list from remote peer for job {}: {}",
                                    fd.id,
                                    err
                                );
                                if !self.cancel_transfer_job(fd.id, peer).await {
                                    return false;
                                }
                                self.handle_job_status(fd.id, -1, Some(err));
                            }
                        }
                        Some(file_response::Union::Digest(digest)) => {
                            if digest.is_upload {
                                if let Some(job) = fs::get_job(digest.id, &mut self.read_jobs) {
                                    if let Some(file) = job.files().get(digest.file_num as usize) {
                                        if let fs::DataSource::FilePath(p) = &job.data_source {
                                            let read_path =
                                                get_string(&fs::TransferJob::join(p, &file.name));
                                            let mut overwrite_strategy =
                                                job.default_overwrite_strategy();
                                            let mut offset = 0;
                                            if digest.is_identical && job.is_resume {
                                                if digest.transferred_size > 0 {
                                                    overwrite_strategy = Some(true);
                                                    offset = digest.transferred_size as _;
                                                }
                                            }
                                            if let Some(overwrite) = overwrite_strategy {
                                                let req = FileTransferSendConfirmRequest {
                                                    id: digest.id,
                                                    file_num: digest.file_num,
                                                    union: Some(if overwrite {
                                                        file_transfer_send_confirm_request::Union::OffsetBlk(offset)
                                                    } else {
                                                        file_transfer_send_confirm_request::Union::Skip(
                                                            true,
                                                        )
                                                    }),
                                                    ..Default::default()
                                                };
                                                job.confirm(&req).await;
                                                let msg = new_send_confirm(req);
                                                if !self.send_peer_msg(peer, &msg, false).await {
                                                    return false;
                                                }
                                            } else {
                                                self.handler.override_file_confirm(
                                                    digest.id,
                                                    digest.file_num,
                                                    read_path,
                                                    true,
                                                    digest.is_identical,
                                                );
                                            }
                                        }
                                    }
                                }
                            } else {
                                if let Some(job) = fs::get_job(digest.id, &mut self.write_jobs) {
                                    if let Some(file) = job.files().get(digest.file_num as usize) {
                                        if let fs::DataSource::FilePath(p) = &job.data_source {
                                            let write_path =
                                                get_string(&fs::TransferJob::join(p, &file.name));
                                            job.set_digest(digest.file_size, digest.last_modified);
                                            let peer_ver = self.handler.lc.read().unwrap().version;
                                            let is_support_resume =
                                                crate::is_support_file_transfer_resume_num(
                                                    peer_ver,
                                                );
                                            #[cfg(target_os = "android")]
                                            let digest_result = if job.is_document() {
                                                let path = write_path.clone();
                                                let digest = digest.clone();
                                                let resume = is_support_resume && job.is_resume;
                                                tokio::task::spawn_blocking(move || {
                                                    fs::is_write_need_confirmation(
                                                        resume, &path, &digest,
                                                    )
                                                })
                                                .await
                                                .map_err(hbb_common::anyhow::Error::from)
                                                .and_then(|result| result)
                                            } else {
                                                job.download_digest(is_support_resume, &digest)
                                            };
                                            #[cfg(not(target_os = "android"))]
                                            let digest_result =
                                                job.download_digest(is_support_resume, &digest);
                                            match digest_result {
                                                Ok(res) => match res {
                                                    DigestCheckResult::IsSame => {
                                                        let req = FileTransferSendConfirmRequest {
                                                            id: digest.id,
                                                            file_num: digest.file_num,
                                                            union: Some(file_transfer_send_confirm_request::Union::Skip(true)),
                                                            ..Default::default()
                                                        };
                                                        job.confirm(&req).await;
                                                        let msg = new_send_confirm(req);
                                                        if !self
                                                            .send_peer_msg(peer, &msg, false)
                                                            .await
                                                        {
                                                            return false;
                                                        }
                                                    }
                                                    DigestCheckResult::NeedConfirm(digest) => {
                                                        let mut overwrite_strategy =
                                                            job.default_overwrite_strategy();
                                                        let mut offset = 0;
                                                        if digest.is_identical
                                                            && job.is_resume
                                                            && digest.transferred_size > 0
                                                        {
                                                            overwrite_strategy = Some(true);
                                                            offset = digest.transferred_size as _;
                                                        }
                                                        if let Some(overwrite) = overwrite_strategy
                                                        {
                                                            let req =
                                                                FileTransferSendConfirmRequest {
                                                                    id: digest.id,
                                                                    file_num: digest.file_num,
                                                                    union: Some(if overwrite {
                                                                        file_transfer_send_confirm_request::Union::OffsetBlk(offset)
                                                                    } else {
                                                                        file_transfer_send_confirm_request::Union::Skip(true)
                                                                    }),
                                                                    ..Default::default()
                                                                };
                                                            job.confirm(&req).await;
                                                            let msg = new_send_confirm(req);
                                                            if !self
                                                                .send_peer_msg(peer, &msg, false)
                                                                .await
                                                            {
                                                                return false;
                                                            }
                                                        } else {
                                                            self.handler.override_file_confirm(
                                                                digest.id,
                                                                digest.file_num,
                                                                write_path,
                                                                false,
                                                                digest.is_identical,
                                                            );
                                                        }
                                                    }
                                                    DigestCheckResult::NoSuchFile => {
                                                        let req = FileTransferSendConfirmRequest {
                                                        id: digest.id,
                                                        file_num: digest.file_num,
                                                        union: Some(file_transfer_send_confirm_request::Union::OffsetBlk(0)),
                                                        ..Default::default()
                                                    };
                                                        // This did not approve replacing an existing local file.
                                                        let msg = new_send_confirm(req);
                                                        if !self
                                                            .send_peer_msg(peer, &msg, false)
                                                            .await
                                                        {
                                                            return false;
                                                        }
                                                    }
                                                },
                                                Err(err) => {
                                                    let sent = self
                                                        .cancel_transfer_job(digest.id, peer)
                                                        .await;
                                                    self.handle_job_status(
                                                        digest.id,
                                                        -1,
                                                        Some(err.to_string()),
                                                    );
                                                    return sent;
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        Some(file_response::Union::Block(block)) => {
                            let id = block.id;
                            let mut write_error = None;
                            if let Some(job) = fs::get_job(block.id, &mut self.write_jobs) {
                                let result = job.write(block).await;
                                if job.r#type == fs::JobType::Generic {
                                    write_error = result.err().map(|err| err.to_string());
                                    self.update_jobs_status();
                                }
                            }
                            if let Some(err) = write_error {
                                let sent = self.cancel_transfer_job(id, peer).await;
                                self.handle_job_status(id, -1, Some(err));
                                if !sent {
                                    return false;
                                }
                            }
                        }
                        Some(file_response::Union::Done(d)) => {
                            let mut err: Option<String> = None;
                            let mut job_type = fs::JobType::Generic;
                            let mut printer_data = None;
                            if let Some(job) = fs::remove_job(d.id, &mut self.write_jobs) {
                                #[cfg(target_os = "android")]
                                let mut job = job;
                                err = job
                                    .finish_download()
                                    .err()
                                    .map(|err| err.to_string())
                                    .or_else(|| job.job_error());
                                #[cfg(target_os = "android")]
                                if let Err(error) = job.finish_document().await {
                                    err = Some(error.to_string());
                                }
                                job_type = job.r#type;
                                printer_data = match job.get_buf_data().await {
                                    Ok(d) => d,
                                    Err(e) => {
                                        log::error!("Failed to get the printer data: {}", e);
                                        None
                                    }
                                };
                            }
                            match job_type {
                                fs::JobType::Generic => {
                                    self.handle_job_status(d.id, d.file_num, err);
                                }
                                fs::JobType::Printer => {
                                    if let Some(err) = err {
                                        log::error!("Receive print job failed, error {err}");
                                    } else {
                                        log::info!(
                                            "Receive print job done, data len: {:?}",
                                            printer_data.as_ref().map(|d| d.len()).unwrap_or(0)
                                        );
                                        #[cfg(target_os = "windows")]
                                        if let Some(data) = printer_data {
                                            let printer_name = self
                                                .handler
                                                .printer_names
                                                .write()
                                                .unwrap()
                                                .remove(&d.id);
                                            // Spawn a new thread to handle the print job.
                                            // Or print job will block the ui thread.
                                            std::thread::spawn(move || {
                                                if let Err(e) =
                                                    crate::platform::send_raw_data_to_printer(
                                                        printer_name,
                                                        data,
                                                    )
                                                {
                                                    log::error!("Print job error: {}", e);
                                                }
                                            });
                                        }
                                    }
                                }
                            }
                        }
                        Some(file_response::Union::Error(e)) => {
                            #[cfg(target_os = "android")]
                            if let Some(job) = fs::get_job(e.id, &mut self.write_jobs) {
                                if let Err(error) = job.cancel_document().await {
                                    const CLEANUP_ERROR_LOG_INTERVAL: Duration =
                                        Duration::from_secs(60);
                                    hbb_common::throttled_log!(
                                        CLEANUP_ERROR_LOG_INTERVAL,
                                        warn,
                                        "Failed to clean up document transfer {}: {}",
                                        e.id,
                                        error
                                    );
                                }
                            }
                            let job_type = fs::remove_job(e.id, &mut self.write_jobs)
                                .or_else(|| fs::remove_job(e.id, &mut self.read_jobs))
                                .map(|j| j.r#type)
                                .unwrap_or(fs::JobType::Generic);
                            match job_type {
                                fs::JobType::Generic => {
                                    self.handle_job_status(e.id, e.file_num, Some(e.error));
                                }
                                fs::JobType::Printer => {
                                    log::error!("Printer job error: {}", e.error);
                                }
                            }
                        }
                        _ => {}
                    }
                }
                Some(message::Union::Misc(misc)) => match misc.union {
                    Some(misc::Union::AudioFormat(f)) => {
                        self.audio_sender.send(MediaData::AudioFormat(f)).ok();
                    }
                    Some(misc::Union::ChatMessage(c)) => {
                        self.handler.new_message(c.text);
                    }
                    Some(misc::Union::PermissionInfo(p)) => {
                        log::info!("Change permission {:?} -> {}", p.permission, p.enabled);
                        // https://github.com/rustdesk/rustdesk/issues/3703#issuecomment-1474734754
                        match p.permission.enum_value() {
                            Ok(Permission::Keyboard) => {
                                *self.handler.server_keyboard_enabled.write().unwrap() = p.enabled;
                                #[cfg(feature = "flutter")]
                                #[cfg(not(target_os = "ios"))]
                                crate::flutter::update_text_clipboard_required();
                                #[cfg(all(feature = "flutter", feature = "unix-file-copy-paste"))]
                                crate::flutter::update_file_clipboard_required();
                                self.handler.set_permission("keyboard", p.enabled);
                            }
                            Ok(Permission::Clipboard) => {
                                *self.handler.server_clipboard_enabled.write().unwrap() = p.enabled;
                                #[cfg(feature = "flutter")]
                                #[cfg(not(target_os = "ios"))]
                                crate::flutter::update_text_clipboard_required();
                                self.handler.set_permission("clipboard", p.enabled);
                            }
                            Ok(Permission::Audio) => {
                                self.handler.set_permission("audio", p.enabled);
                            }
                            Ok(Permission::File) => {
                                *self.handler.server_file_transfer_enabled.write().unwrap() =
                                    p.enabled;
                                if !p.enabled && self.handler.is_file_transfer() {
                                    return true;
                                }
                                #[cfg(all(feature = "flutter", feature = "unix-file-copy-paste"))]
                                crate::flutter::update_file_clipboard_required();
                                self.handler.set_permission("file", p.enabled);
                                #[cfg(feature = "unix-file-copy-paste")]
                                if !p.enabled {
                                    try_empty_clipboard_files(
                                        ClipboardSide::Client,
                                        self.client_conn_id,
                                    );
                                }
                            }
                            Ok(Permission::Restart) => {
                                self.handler.set_permission("restart", p.enabled);
                            }
                            Ok(Permission::Recording) => {
                                self.handler.lc.write().unwrap().record_permission = p.enabled;
                                self.update_record_state();
                                self.handler.set_permission("recording", p.enabled);
                            }
                            Ok(Permission::BlockInput) => {
                                self.handler.set_permission("block_input", p.enabled);
                            }
                            Ok(Permission::PrivacyMode) => {
                                self.handler.set_permission("privacy_mode", p.enabled);
                            }
                            _ => {}
                        }
                    }
                    Some(misc::Union::SwitchDisplay(s)) => {
                        self.handler.handle_peer_switch_display(&s);
                        if let Some(thread) = self.video_threads.get_mut(&(s.display as usize)) {
                            thread.video_sender.send(MediaData::Reset).ok();
                        }

                        let mut scale = 1.0;
                        if let Some(pi) = &self.handler.lc.read().unwrap().peer_info {
                            if let Some(d) = pi.displays.get(s.display as usize) {
                                scale = d.scale;
                            }
                        }

                        if s.width > 0 && s.height > 0 {
                            self.handler.set_display(
                                s.x,
                                s.y,
                                s.width,
                                s.height,
                                s.cursor_embedded,
                                scale,
                            );
                        }
                    }
                    Some(misc::Union::CloseReason(c)) => {
                        self.sent_close_reason = true; // The controlled end will close, no need to send close reason
                        let (msgtype, title, text) = classify_close_reason_msgbox(&c);
                        self.handler.msgbox(msgtype, title, text, "");
                        return false;
                    }
                    Some(misc::Union::BackNotification(notification)) => {
                        if !self.handle_back_notification(notification).await {
                            return false;
                        }
                    }
                    Some(misc::Union::Uac(uac)) => {
                        let keyboard = self.handler.server_keyboard_enabled.read().unwrap().clone();
                        #[cfg(feature = "flutter")]
                        {
                            if uac && keyboard {
                                self.handler.msgbox(
                                    "on-uac",
                                    "Prompt",
                                    "Please wait for confirmation of UAC...",
                                    "",
                                );
                            } else {
                                self.handler.cancel_msgbox("on-uac");
                                self.handler.cancel_msgbox("wait-uac");
                                self.handler.cancel_msgbox("elevation-error");
                            }
                        }
                        #[cfg(not(feature = "flutter"))]
                        {
                            let msgtype = "custom-uac-nocancel";
                            let title = "Prompt";
                            let text = "Please wait for confirmation of UAC...";
                            let link = "";
                            if uac && keyboard {
                                self.handler.msgbox(msgtype, title, text, link);
                            } else {
                                self.handler.cancel_msgbox(&format!(
                                    "{}-{}-{}-{}",
                                    msgtype, title, text, link,
                                ));
                            }
                        }
                    }
                    Some(misc::Union::ForegroundWindowElevated(elevated)) => {
                        let keyboard = self.handler.server_keyboard_enabled.read().unwrap().clone();
                        #[cfg(feature = "flutter")]
                        {
                            if elevated && keyboard {
                                self.handler.msgbox(
                                    "on-foreground-elevated",
                                    "Prompt",
                                    "elevated_foreground_window_tip",
                                    "",
                                );
                            } else {
                                self.handler.cancel_msgbox("on-foreground-elevated");
                                self.handler.cancel_msgbox("wait-uac");
                                self.handler.cancel_msgbox("elevation-error");
                            }
                        }
                        #[cfg(not(feature = "flutter"))]
                        {
                            let msgtype = "custom-elevated-foreground-nocancel";
                            let title = "Prompt";
                            let text = "elevated_foreground_window_tip";
                            let link = "";
                            if elevated && keyboard {
                                self.handler.msgbox(msgtype, title, text, link);
                            } else {
                                self.handler.cancel_msgbox(&format!(
                                    "{}-{}-{}-{}",
                                    msgtype, title, text, link,
                                ));
                            }
                        }
                    }
                    Some(misc::Union::ElevationResponse(err)) => {
                        if err.is_empty() {
                            self.handler.msgbox("wait-uac", "", "", "");
                        } else {
                            self.handler.cancel_msgbox("wait-uac");
                            self.handler
                                .msgbox("elevation-error", "Elevation Error", &err, "");
                        }
                    }
                    Some(misc::Union::PortableServiceRunning(b)) => {
                        self.handler.portable_service_running(b);
                        if self.elevation_requested && b {
                            self.handler.msgbox(
                                "custom-nocancel-success",
                                "Successful",
                                "Elevate successfully",
                                "",
                            );
                        }
                    }
                    #[cfg(feature = "flutter")]
                    #[cfg(not(any(target_os = "android", target_os = "ios")))]
                    Some(misc::Union::SwitchBack(_)) => {
                        let allow_switch_back = self
                            .handler
                            .lc
                            .write()
                            .unwrap()
                            .consume_switch_back_permission();
                        if allow_switch_back {
                            self.handler.switch_back(&self.handler.get_id());
                        } else {
                            log::warn!(
                                "Ignored unsolicited SwitchBack from {}",
                                self.handler.get_id()
                            );
                        }
                    }
                    Some(misc::Union::SupportedEncoding(e)) => {
                        log::info!("update supported encoding:{:?}", e);
                        self.handler.lc.write().unwrap().supported_encoding = e;
                    }
                    Some(misc::Union::FollowCurrentDisplay(d_idx)) => {
                        self.handler.set_current_display(d_idx);
                    }
                    Some(misc::Union::KvmControl(ctrl)) => {
                        self.handler.on_kvm_control(ctrl);
                    }
                    _ => {}
                },
                Some(message::Union::TestDelay(mut t)) => {
                    if !t.from_client {
                        if t.last_delay > 0 {
                            self.relay_rtt_ms.store(t.last_delay, Ordering::Relaxed);
                            self.net_rtt_ring
                                .push_us(t.last_delay.saturating_mul(1000));
                            if let Some(k) = kcp {
                                k.observe_fast_input_rtt(Duration::from_millis(
                                    t.last_delay as u64,
                                ));
                            }
                        }
                        if let Some(stages) =
                            crate::vibe_p2p::telemetry::extract_server_stages_from_test_delay(&t)
                        {
                            self.last_server_stages = Some((stages, std::time::Instant::now()));
                        }
                        self.handler.update_quality_status(QualityStatus {
                            delay: Some(t.last_delay as _),
                            target_bitrate: Some(t.target_bitrate as _),
                            ..Default::default()
                        });
                        crate::vibe_p2p::telemetry::clear_server_stages_on_test_delay(&mut t);
                        let mut msg_out = Message::new();
                        msg_out.set_test_delay(t);
                        if !self.send_peer_msg(peer, &msg_out, false).await {
                            return false;
                        }
                    } else {
                        self.handler.on_kvm_heartbeat_reply(t.time);
                    }
                }
                Some(message::Union::AudioFrame(frame)) => {
                    if !self.handler.lc.read().unwrap().disable_audio.v {
                        self.audio_sender
                            .send(MediaData::AudioFrame(Box::new(frame)))
                            .ok();
                    }
                }
                Some(message::Union::FileAction(action)) => match action.union {
                    Some(file_action::Union::Send(_s)) => match _s.file_type.enum_value() {
                        #[cfg(target_os = "windows")]
                        Ok(file_transfer_send_request::FileType::Printer) => {
                            #[cfg(feature = "flutter")]
                            let action =
                                LocalConfig::get_option(keys::OPTION_PRINTER_INCOMING_JOB_ACTION);
                            #[cfg(not(feature = "flutter"))]
                            let action = "";
                            if action == "dismiss" {
                                // Just ignore the incoming print job.
                            } else {
                                let id = fs::get_next_job_id();
                                #[cfg(feature = "flutter")]
                                let allow_auto_print = LocalConfig::get_bool_option(
                                    keys::OPTION_PRINTER_ALLOW_AUTO_PRINT,
                                );
                                #[cfg(not(feature = "flutter"))]
                                let allow_auto_print = false;
                                if allow_auto_print {
                                    let printer_name = if action == "" {
                                        "".to_string()
                                    } else {
                                        LocalConfig::get_option(keys::OPTION_PRINTER_SELECTED_NAME)
                                    };
                                    self.handler.printer_response(id, _s.path, printer_name);
                                } else {
                                    self.handler.printer_request(id, _s.path);
                                }
                            }
                        }
                        _ => {}
                    },
                    Some(file_action::Union::SendConfirm(c)) => {
                        if let Some(job) = fs::get_job(c.id, &mut self.read_jobs) {
                            job.confirm(&c).await;
                        }
                    }
                    _ => {}
                },
                Some(message::Union::MessageBox(msgbox)) => {
                    let mut link = msgbox.link;
                    if let Some(v) = config::HELPER_URL.get(&link as &str) {
                        link = v.to_string();
                    } else {
                        log::warn!("Message box ignore link {} for security", &link);
                        link = "".to_string();
                    }
                    self.handler
                        .msgbox(&msgbox.msgtype, &msgbox.title, &msgbox.text, &link);
                }
                Some(message::Union::VoiceCallRequest(request)) => {
                    if request.is_connect {
                        // TODO: maybe we will do a voice call from the peer in the future.
                    } else {
                        log::debug!("The remote has requested to close the voice call");
                        if let Some(sender) = self.stop_voice_call_sender.take() {
                            allow_err!(sender.send(()));
                            self.handler.on_voice_call_closed("");
                        }
                    }
                }
                Some(message::Union::VoiceCallResponse(response)) => {
                    let ts = std::mem::replace(&mut self.voice_call_request_timestamp, None);
                    if let Some(ts) = ts {
                        if response.req_timestamp != ts.get() {
                            log::debug!("Possible encountering a voice call attack.");
                        } else {
                            if response.accepted {
                                // The peer accepted the voice call.
                                self.handler.on_voice_call_started();
                                self.stop_voice_call_sender = self.start_voice_call();
                            } else {
                                // The peer refused the voice call.
                                self.handler.on_voice_call_closed("");
                            }
                        }
                    }
                }
                Some(message::Union::PeerInfo(pi)) => {
                    self.handler.set_displays(&pi.displays);
                    self.handler.set_platform_additions(&pi.platform_additions);
                }
                Some(message::Union::ScreenshotResponse(response)) => {
                    crate::client::screenshot::set_screenshot(response.data);
                    self.handler
                        .handle_screenshot_resp(response.sid, response.msg);
                }
                Some(message::Union::TerminalResponse(response)) => {
                    use base::message_proto::terminal_response::Union;
                    if let Some(Union::Opened(opened)) = &response.union {
                        if opened.success && !opened.service_id.is_empty() {
                            let mut lc = self.handler.lc.write().unwrap();
                            let key = lc.get_key_terminal_service_id().to_owned();
                            lc.set_option(key, opened.service_id.clone());
                        }
                    }
                    self.handler.handle_terminal_response(response);
                }
                _ => {}
            }
        }
        true
    }

    fn set_peer_info(&mut self, pi: &PeerInfo) {
        self.last_auto_fps = None;
        self.peer_info.platform = pi.platform.clone();

        // Check features field for terminal support
        if let Some(features) = pi.features.as_ref() {
            self.peer_info.support_terminal = features.terminal;
        }

        if let Ok(platform_additions) =
            serde_json::from_str::<HashMap<String, serde_json::Value>>(&pi.platform_additions)
        {
            self.peer_info.is_installed = platform_additions
                .get("is_installed")
                .map(|v| v.as_bool())
                .flatten()
                .unwrap_or(false);
            self.peer_info.idd_impl = platform_additions
                .get("idd_impl")
                .map(|v| v.as_str())
                .flatten()
                .unwrap_or_default()
                .to_string();
            self.peer_info.support_view_camera = platform_additions
                .get("support_view_camera")
                .map(|v| v.as_bool())
                .flatten()
                .unwrap_or(false);
        }
    }

    async fn handle_back_notification(&mut self, notification: BackNotification) -> bool {
        match notification.union {
            Some(back_notification::Union::BlockInputState(state)) => {
                self.handle_back_msg_block_input(
                    state.enum_value_or(back_notification::BlockInputState::BlkStateUnknown),
                    notification.details,
                )
                .await;
            }
            Some(back_notification::Union::PrivacyModeState(state)) => {
                if !self
                    .handle_back_msg_privacy_mode(
                        state.enum_value_or(back_notification::PrivacyModeState::PrvStateUnknown),
                        notification.details,
                        notification.impl_key,
                    )
                    .await
                {
                    return false;
                }
            }
            _ => {}
        }
        true
    }

    #[inline(always)]
    fn update_block_input_state(&mut self, on: bool) {
        self.handler.update_block_input_state(on);
    }

    async fn handle_back_msg_block_input(
        &mut self,
        state: back_notification::BlockInputState,
        details: String,
    ) {
        match state {
            back_notification::BlockInputState::BlkOnSucceeded => {
                self.update_block_input_state(true);
            }
            back_notification::BlockInputState::BlkOnFailed => {
                self.handler.msgbox(
                    "custom-error",
                    "Block user input",
                    if details.is_empty() {
                        "Failed"
                    } else {
                        &details
                    },
                    "",
                );
                self.update_block_input_state(false);
            }
            back_notification::BlockInputState::BlkOffSucceeded => {
                self.update_block_input_state(false);
            }
            back_notification::BlockInputState::BlkOffFailed => {
                self.handler.msgbox(
                    "custom-error",
                    "Unblock user input",
                    if details.is_empty() {
                        "Failed"
                    } else {
                        &details
                    },
                    "",
                );
            }
            _ => {}
        }
    }

    #[inline(always)]
    fn update_privacy_mode(&mut self, impl_key: String, on: bool) {
        self.handler
            .lc
            .write()
            .unwrap()
            .set_session_privacy_mode(impl_key, on);

        self.handler.update_privacy_mode();
    }

    async fn handle_back_msg_privacy_mode(
        &mut self,
        state: back_notification::PrivacyModeState,
        details: String,
        impl_key: String,
    ) -> bool {
        match state {
            back_notification::PrivacyModeState::PrvOnByOther => {
                self.handler.msgbox(
                    "error",
                    "Connecting...",
                    "Someone turns on privacy mode, exit",
                    "",
                );
                return false;
            }
            back_notification::PrivacyModeState::PrvNotSupported => {
                self.privacy_mode_confirmed_on = false;
                self.handler
                    .msgbox("custom-error", "Privacy mode", "Unsupported", "");
                self.update_privacy_mode(impl_key, false);
            }
            back_notification::PrivacyModeState::PrvOnSucceeded => {
                self.privacy_mode_confirmed_on = true;
                self.update_privacy_mode(impl_key, true);
            }
            back_notification::PrivacyModeState::PrvOnFailedDenied => {
                self.privacy_mode_confirmed_on = false;
                self.handler
                    .msgbox("custom-error", "Privacy mode", "Peer denied", "");
                self.update_privacy_mode(impl_key, false);
            }
            back_notification::PrivacyModeState::PrvOnFailedPlugin
            | back_notification::PrivacyModeState::PrvOnFailed => {
                self.privacy_mode_confirmed_on = false;
                self.handler.msgbox(
                    "custom-error",
                    "Privacy mode",
                    if details.is_empty() {
                        "Failed"
                    } else {
                        &details
                    },
                    "",
                );
                self.update_privacy_mode(impl_key, false);
            }
            back_notification::PrivacyModeState::PrvOffSucceeded => {
                self.privacy_mode_confirmed_on = false;
                self.update_privacy_mode(impl_key, false);
            }
            back_notification::PrivacyModeState::PrvOffByPeer => {
                self.privacy_mode_confirmed_on = false;
                self.handler
                    .msgbox("custom-error", "Privacy mode", "Peer exit", "");
                self.update_privacy_mode(impl_key, false);
            }
            back_notification::PrivacyModeState::PrvOffFailed => {
                self.handler.msgbox(
                    "custom-error",
                    "Privacy mode",
                    if details.is_empty() {
                        "Failed to turn off"
                    } else {
                        &details
                    },
                    "",
                );
            }
            back_notification::PrivacyModeState::PrvOffUnknown => {
                self.privacy_mode_confirmed_on = false;
                self.handler
                    .msgbox("custom-error", "Privacy mode", "Turned off", "");
                // log::error!("Privacy mode is turned off with unknown reason");
                self.update_privacy_mode(impl_key, false);
            }
            _ => {}
        }
        true
    }

    #[cfg(all(target_os = "windows", not(feature = "flutter")))]
    fn check_clipboard_file_context(&self) {
        let enabled = *self.handler.server_file_transfer_enabled.read().unwrap()
            && self.handler.lc.read().unwrap().enable_file_copy_paste.v;
        ContextSend::enable(enabled);
    }

    #[cfg(any(target_os = "windows", feature = "unix-file-copy-paste"))]
    async fn handle_cliprdr_msg(
        &mut self,
        clip: base::message_proto::Cliprdr,
        _peer: &mut Stream,
    ) -> bool {
        if !self.is_connected {
            log::debug!("Discarding incoming file clipboard message before login");
            return true;
        }
        log::debug!("handling cliprdr msg from server peer");
        #[cfg(feature = "flutter")]
        if let Some(base::message_proto::cliprdr::Union::FormatList(_)) = &clip.union {
            let is_headless_kvm = self.handler.lc.read().unwrap().disable_video;
            let active_flutter_conn_id =
                clipboard::get_client_conn_id(&crate::flutter::get_cur_peer_id()).unwrap_or(0);
            if !should_accept_incoming_cliprdr_format_list(
                is_headless_kvm,
                self.client_conn_id,
                active_flutter_conn_id,
            ) {
                return true;
            }
        }

        let Some(clip) = crate::clipboard_file::msg_2_clip(clip) else {
            log::warn!("failed to decode cliprdr msg from server peer");
            return true;
        };

        let is_stopping_allowed = clip.is_beginning_message();
        let file_transfer_enabled = self.handler.is_file_clipboard_required();
        let stop = is_stopping_allowed && !file_transfer_enabled;
        log::debug!(
                "Process clipboard message from server peer, stop: {}, is_stopping_allowed: {}, file_transfer_enabled: {}",
                stop, is_stopping_allowed, file_transfer_enabled);
        if !stop {
            #[cfg(any(
                target_os = "windows",
                all(target_os = "macos", feature = "unix-file-copy-paste")
            ))]
            if let Err(e) = ContextSend::make_sure_enabled() {
                log::error!("failed to restart clipboard context: {}", e);
            };
            #[cfg(target_os = "windows")]
            {
                if matches!(&clip, clipboard::ClipboardFile::FormatList { .. }) {
                    self.initial_clipboard_pending = false;
                }
                let _ = ContextSend::proc(|context| -> ResultType<()> {
                    context
                        .server_clip_file(self.client_conn_id, clip)
                        .map_err(|e| e.into())
                });
            }
            #[cfg(feature = "unix-file-copy-paste")]
            if crate::is_support_file_copy_paste_num(self.handler.lc.read().unwrap().version) {
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                if matches!(&clip, clipboard::ClipboardFile::FormatList { .. }) {
                    self.initial_clipboard_pending = false;
                }
                let mut out_msgs = vec![];

                #[cfg(target_os = "macos")]
                if clipboard::platform::unix::macos::should_handle_msg(&clip) {
                    if let Err(e) = ContextSend::proc(|context| -> ResultType<()> {
                        context
                            .server_clip_file(self.client_conn_id, clip)
                            .map_err(|e| e.into())
                    }) {
                        log::error!("failed to handle cliprdr msg: {}", e);
                        let key = classify_macos_clip_file_error(&e.to_string());
                        if should_emit_clip_file_toast(
                            &mut self.last_clip_file_error_toast,
                            key,
                            Instant::now(),
                        ) {
                            self.handler.msgbox("vibe-clip-file-toast-error", "", key, "");
                        }
                    }
                } else {
                    out_msgs = unix_file_clip::serve_clip_messages(
                        ClipboardSide::Client,
                        clip,
                        self.client_conn_id,
                    );
                }

                #[cfg(not(target_os = "macos"))]
                {
                    out_msgs = unix_file_clip::serve_clip_messages(
                        ClipboardSide::Client,
                        clip,
                        self.client_conn_id,
                    );
                }

                for msg in out_msgs.into_iter() {
                    if !self.send_peer_msg(_peer, &msg, false).await {
                        return false;
                    }
                }
            }
        }
        true
    }

    fn new_video_thread(&mut self, display: usize) {
        let video_queue = Arc::new(RwLock::new(ArrayQueue::new(client::VIDEO_QUEUE_SIZE)));
        let (video_sender, video_receiver) = std::sync::mpsc::channel::<MediaData>();
        let decode_fps = Arc::new(RwLock::new(None));
        let frame_count = Arc::new(RwLock::new(0));
        let decode_time_us = Arc::new(AtomicU64::new(0));
        let decode_frames = Arc::new(AtomicU32::new(0));
        let discard_queue = Arc::new(RwLock::new(false));
        let video_telemetry = Arc::new(Mutex::new(
            crate::vibe_p2p::telemetry::ClientVideoTelemetryWindow::new(),
        ));
        let video_thread = VideoThread {
            video_queue: video_queue.clone(),
            video_sender,
            decode_fps: decode_fps.clone(),
            frame_count: frame_count.clone(),
            decode_time_us: decode_time_us.clone(),
            decode_frames: decode_frames.clone(),
            video_telemetry: video_telemetry.clone(),
            fps_control: Default::default(),
            discard_queue: discard_queue.clone(),
            keyframe_recovery: Default::default(),
        };
        let handler = self.handler.ui_handler.clone();
        crate::client::start_video_thread(
            self.handler.clone(),
            display,
            video_receiver,
            video_queue,
            decode_fps,
            self.chroma.clone(),
            discard_queue,
            decode_time_us,
            decode_frames,
            video_telemetry,
            move |display: usize,
                  data: &mut scrap::ImageRgb,
                  _texture: *mut c_void,
                  pixelbuffer: bool| {
                *frame_count.write().unwrap() += 1;
                if pixelbuffer {
                    handler.on_rgba(display, data);
                } else {
                    #[cfg(all(
                        any(
                            feature = "vram",
                            target_os = "macos",
                            target_os = "ios",
                            target_os = "android"
                        ),
                        feature = "flutter"
                    ))]
                    handler.on_texture(display, _texture);
                }
            },
        );
        self.video_threads.insert(display, video_thread);
        if self.video_threads.len() == 1 {
            let auto_record = LocalConfig::get_bool_option(keys::OPTION_ALLOW_AUTO_RECORD_OUTGOING);
            self.handler.lc.write().unwrap().record_state = auto_record;
            self.update_record_state();
        }
    }

    fn update_record_state(&mut self) {
        // state
        let permission = self.handler.lc.read().unwrap().record_permission;
        if !permission {
            self.handler.lc.write().unwrap().record_state = false;
        }
        let state = self.handler.lc.read().unwrap().record_state;
        let start = state && permission;
        if self.last_record_state == start {
            return;
        }
        self.last_record_state = start;
        log::info!("record screen start: {start}");
        // update local
        for (_, v) in self.video_threads.iter_mut() {
            v.video_sender.send(MediaData::RecordScreen(start)).ok();
        }
        self.handler.update_record_status(start);
        // update remote
        let mut misc = Misc::new();
        misc.set_client_record_status(start);
        let mut msg = Message::new();
        msg.set_misc(misc);
        self.sender.send(Data::Message(msg)).ok();
    }

    /// A shape that decoded, for the UI to ask for again; see `Session::cursor_shapes`.
    #[cfg(feature = "flutter")]
    fn keep_cursor_shape(&self, shape: CursorData) {
        self.handler
            .cursor_shapes
            .write()
            .unwrap()
            .insert(shape.id, shape);
    }

    fn dedupes_cursors(&self) -> bool {
        !crate::is_peer_naming_cursors_by_content(self.handler.lc.read().unwrap().version)
    }

    /// A shape the UI already has, under whatever handle, is only selected.
    fn set_cursor_data_by_content(&mut self, cd: CursorData) {
        let peer_id = cd.id;
        let id = CursorDedupe::name(&cd);
        if self.cursor_dedupe.has_decoded(id) {
            self.cursor_dedupe.record(peer_id, id);
            self.handler.set_cursor_id(id.to_string());
            return;
        }
        #[cfg(feature = "flutter")]
        let compressed = cd.colors.clone();
        match decode_cursor_data(cd) {
            Ok(mut cd) => {
                cd.id = id;
                self.cursor_dedupe.record(peer_id, id);
                #[cfg(feature = "flutter")]
                self.keep_cursor_shape(cursor_shape(id, &cd, &compressed));
                self.handler.set_cursor_data(cd);
            }
            Err(err) => {
                log::warn!("Rejected cursor {peer_id}: {err}");
                self.handler
                    .set_cursor_id(self.cursor_dedupe.rejected(peer_id, id).to_string());
            }
        }
    }
}

/// A shape that decoded, still compressed, under the id the UI knows it by. Copied once it
/// decoded: the message's colors may be a slice of a larger received buffer, which a clone
/// would keep alive.
#[cfg(feature = "flutter")]
fn cursor_shape(id: u64, cd: &CursorData, compressed: &[u8]) -> CursorData {
    CursorData {
        id,
        hotx: cd.hotx,
        hoty: cd.hoty,
        width: cd.width,
        height: cd.height,
        colors: compressed.to_vec().into(),
        ..Default::default()
    }
}

/// The RGBA of a shape kept by `Session::cursor_shapes`, for the UI to draw it again.
#[cfg(any(feature = "flutter", test))]
pub(crate) fn kept_cursor_rgba(shape: CursorData) -> hbb_common::ResultType<CursorData> {
    decode_cursor_data(shape)
}

// Both UI handlers receive validated, uncompressed RGBA from the receive loop.
fn decode_cursor_data(data: CursorData) -> hbb_common::ResultType<CursorData> {
    use hbb_common::{anyhow::anyhow, bail};

    // Limit decoded cursor data to 1 MiB before JSON serialization.
    const MAX_CURSOR_SIZE: i32 = 512;
    const RGBA_CHANNELS: usize = 4;

    let mut cd = data;
    if !(1..=MAX_CURSOR_SIZE).contains(&cd.width) || !(1..=MAX_CURSOR_SIZE).contains(&cd.height) {
        bail!("invalid source size {}x{}", cd.width, cd.height);
    }
    if !(0..cd.width).contains(&cd.hotx) || !(0..cd.height).contains(&cd.hoty) {
        bail!(
            "hotspot ({},{}) is outside the cursor image",
            cd.hotx,
            cd.hoty
        );
    }
    let expected = (cd.width as usize)
        .checked_mul(cd.height as usize)
        .and_then(|pixels| pixels.checked_mul(RGBA_CHANNELS))
        .ok_or_else(|| anyhow!("cursor RGBA size overflow"))?;
    let max_compressed_size = zstd::zstd_safe::compress_bound(expected);
    if cd.colors.len() > max_compressed_size {
        bail!(
            "compressed cursor data too large: {} bytes (limit {max_compressed_size})",
            cd.colors.len()
        );
    }
    let colors = zstd::bulk::decompress(&cd.colors, expected)?;
    if colors.len() != expected {
        bail!(
            "invalid RGBA length: expected {expected}, got {}",
            colors.len()
        );
    }
    cd.colors = colors.into();
    Ok(cd)
}

/// Gives the UI one id per shape for a peer that names shapes by handle, so the UI decodes and
/// keeps a shape once however many handles it arrives under. Nothing is dropped for the
/// connection: the peer sends a shape once and may select any handle it named again.
#[derive(Default)]
struct CursorDedupe {
    ids: HashMap<u64, u64>,
    // The shapes given to the UI, by content id: whether one that arrives needs decoding.
    decoded: HashSet<u64>,
}

impl CursorDedupe {
    /// Hashes the compressed colors: one peer compresses the same pixels to the same bytes, and
    /// a shape seen before is then never decompressed again.
    fn name(cd: &CursorData) -> u64 {
        crate::cursor_content_id(cd.width, cd.height, cd.hotx, cd.hoty, &cd.colors)
    }

    fn id(&self, peer_id: u64) -> u64 {
        self.ids.get(&peer_id).copied().unwrap_or(peer_id)
    }

    fn has_decoded(&self, id: u64) -> bool {
        self.decoded.contains(&id)
    }

    /// Names the handle once its shape decoded, now or before.
    fn record(&mut self, peer_id: u64, id: u64) {
        self.ids.insert(peer_id, id);
        self.decoded.insert(id);
    }

    /// Names a known handle by the content of a shape that did not decode, which is never
    /// marked decoded: the UI has no shape under it, now or when the handle is selected again,
    /// and the shape the handle named before is not shown in its place. A handle never seen is
    /// not filed, so what a peer sends that does not decode takes no room.
    fn rejected(&mut self, peer_id: u64, id: u64) -> u64 {
        if let Some(named) = self.ids.get_mut(&peer_id) {
            *named = id;
        }
        id
    }
}

struct RemoveJob {
    files: Vec<FileEntry>,
    path: String,
    sep: &'static str,
    is_remote: bool,
    no_confirm: bool,
    last_update_job_status: Instant,
}

impl RemoveJob {
    fn new(files: Vec<FileEntry>, path: String, sep: &'static str, is_remote: bool) -> Self {
        Self {
            files,
            path,
            sep,
            is_remote,
            no_confirm: false,
            last_update_job_status: Instant::now(),
        }
    }

    pub fn _gen_meta(&self) -> RemoveJobMeta {
        RemoveJobMeta {
            path: self.path.clone(),
            is_remote: self.is_remote,
            no_confirm: self.no_confirm,
        }
    }
}

const KEYFRAME_RECOVERY_RETRY_INITIAL: Duration = Duration::from_millis(500);
const KEYFRAME_RECOVERY_RETRY_SECOND: Duration = Duration::from_millis(1_000);
const KEYFRAME_RECOVERY_RETRY_MAX: Duration = Duration::from_millis(2_000);

#[inline]
fn recovery_retry_interval(attempts: u32) -> Duration {
    match attempts {
        0 => KEYFRAME_RECOVERY_RETRY_INITIAL,
        1 => KEYFRAME_RECOVERY_RETRY_SECOND,
        _ => KEYFRAME_RECOVERY_RETRY_MAX,
    }
}

#[derive(Debug, Default)]
struct KeyframeRecoveryState {
    awaiting_keyframe_since: Option<Instant>,
    last_recovery_refresh_at: Option<Instant>,
    recovery_attempts: u32,
}

impl KeyframeRecoveryState {
    #[inline]
    fn is_awaiting_keyframe(&self) -> bool {
        self.awaiting_keyframe_since.is_some()
    }

    #[inline]
    fn awaiting_ms(&self, now: Instant) -> u64 {
        self.awaiting_keyframe_since
            .map(|since| {
                now.saturating_duration_since(since)
                    .as_millis()
                    .min(u64::MAX as u128) as u64
            })
            .unwrap_or(0)
    }

    fn on_keyframe_arrived(&mut self) {
        self.awaiting_keyframe_since = None;
        self.last_recovery_refresh_at = None;
        self.recovery_attempts = 0;
    }

    fn enter_awaiting_keyframe(&mut self, now: Instant, just_requested: bool) {
        self.awaiting_keyframe_since.get_or_insert(now);
        if just_requested {
            self.last_recovery_refresh_at = Some(now);
        }
    }

    fn poll_recovery_refresh(&mut self, now: Instant) -> bool {
        if self.awaiting_keyframe_since.is_none() {
            return false;
        }
        match self.last_recovery_refresh_at {
            None => {
                self.last_recovery_refresh_at = Some(now);
                true
            }
            Some(prev) => {
                if now.saturating_duration_since(prev)
                    >= recovery_retry_interval(self.recovery_attempts)
                {
                    self.last_recovery_refresh_at = Some(now);
                    self.recovery_attempts = self.recovery_attempts.saturating_add(1);
                    true
                } else {
                    false
                }
            }
        }
    }

    fn poll_watchdog(&mut self, now: Instant, discard_queue: bool) -> bool {
        if !self.is_awaiting_keyframe() && !discard_queue {
            return false;
        }
        if discard_queue {
            self.enter_awaiting_keyframe(now, false);
        }
        self.poll_recovery_refresh(now)
    }

    fn reset_throttles_on_hot_swap(&mut self) {
        self.last_recovery_refresh_at = None;
        self.recovery_attempts = 0;
    }
}

#[derive(Debug, Default)]
struct FpsControl {
    refresh_times: usize,
    last_refresh_instant: Option<Instant>,
    idle_counter: usize,
    inactive_counter: usize,
}

pub(crate) fn video_frame_is_key(vf: &VideoFrame) -> bool {
    use video_frame::Union::*;
    match &vf.union {
        Some(Vp8s(f)) | Some(Vp9s(f)) | Some(Av1s(f)) | Some(H264s(f)) | Some(H265s(f)) => {
            f.frames.iter().any(|e| e.key)
        }
        _ => false,
    }
}

// Must stay strictly greater than `1 + MAX_DISPLAY_READY_FRAMES (8) = 9` so a single
// VRV1 NACK recovery flush never overflows the decode queue or evicts a fresh keyframe.
const VRV1_CLIENT_QUEUE_CAP: usize = 16;

/// Enqueues an incoming video frame onto `thread`'s bounded decode queue without blocking.
/// Returns `true` when recovery is needed and a backed-off keyframe refresh should be sent.
fn enqueue_video_frame_for_thread(
    thread: &mut VideoThread,
    vf: VideoFrame,
    now: Instant,
) -> bool {
    enqueue_video_frame_for_thread_with_cap(thread, vf, now, None)
}

fn enqueue_video_frame_for_thread_with_cap(
    thread: &mut VideoThread,
    vf: VideoFrame,
    now: Instant,
    max_len: Option<usize>,
) -> bool {
    if video_frame_is_key(&vf) {
        let mut dropped = 0u32;
        let video_queue = thread
            .video_queue
            .write()
            .unwrap_or_else(|e| e.into_inner());
        while video_queue.pop().is_some() {
            dropped = dropped.saturating_add(1);
        }
        let _ = video_queue.push(vf);
        // Clear `discard_queue` under `video_queue.write()` (matching the
        // `video_queue -> discard_queue` lock order in `dequeue_video_media_data`)
        // so P-frames arriving immediately after this keyframe in the same burst
        // are not spuriously dropped before the decode thread wakes up to pop `K`.
        *thread
            .discard_queue
            .write()
            .unwrap_or_else(|e| e.into_inner()) = false;
        drop(video_queue);
        if dropped > 0 {
            thread
                .video_telemetry
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .record_dropped_frame(dropped);
        }
        thread.keyframe_recovery.on_keyframe_arrived();
        thread.video_sender.send(MediaData::VideoQueue).ok();
        false
    } else {
        let discard = *thread
            .discard_queue
            .read()
            .unwrap_or_else(|e| e.into_inner());
        if thread.keyframe_recovery.is_awaiting_keyframe() || discard {
            thread.keyframe_recovery.enter_awaiting_keyframe(now, false);
            thread
                .video_telemetry
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .record_dropped_frame(1);
            return thread.keyframe_recovery.poll_recovery_refresh(now);
        }

        // Tail-drop prefix-preserving overflow: NEVER pop from the front of `video_queue`
        // on P-frame overflow so any unconsumed keyframe and contiguous GOP prefix stay intact.
        let pushed = if let Some(cap) = max_len {
            let video_queue = thread
                .video_queue
                .write()
                .unwrap_or_else(|e| e.into_inner());
            if video_queue.len() >= cap {
                false
            } else {
                video_queue.push(vf).is_ok()
            }
        } else {
            thread
                .video_queue
                .read()
                .unwrap_or_else(|e| e.into_inner())
                .push(vf)
                .is_ok()
        };

        if pushed {
            thread.video_sender.send(MediaData::VideoQueue).ok();
            false
        } else {
            thread
                .video_telemetry
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .record_dropped_frame(1);
            thread.keyframe_recovery.enter_awaiting_keyframe(now, false);
            thread.keyframe_recovery.poll_recovery_refresh(now)
        }
    }
}

struct VideoThread {
    video_queue: Arc<RwLock<ArrayQueue<VideoFrame>>>,
    video_sender: MediaSender,
    decode_fps: Arc<RwLock<Option<usize>>>,
    frame_count: Arc<RwLock<usize>>,
    decode_time_us: Arc<AtomicU64>,
    decode_frames: Arc<AtomicU32>,
    video_telemetry: Arc<Mutex<crate::vibe_p2p::telemetry::ClientVideoTelemetryWindow>>,
    discard_queue: Arc<RwLock<bool>>,
    fps_control: FpsControl,
    keyframe_recovery: KeyframeRecoveryState,
}

impl Drop for VideoThread {
    fn drop(&mut self) {
        // since channels are buffered, messages sent before the disconnect will still be properly received.
        *self
            .discard_queue
            .write()
            .unwrap_or_else(|e| e.into_inner()) = true;
    }
}

#[cfg(test)]
#[cfg(feature = "flutter")]
mod tests {
    use super::*;
    use crate::flutter::FlutterHandler;

    /// A round's `Remote` over a loopback pair, before any login: what it sends to `peer`
    /// arrives at `far`.
    async fn remote_and_peer() -> (Remote<FlutterHandler>, Stream, Stream) {
        let listener = hbb_common::tcp::new_listener("127.0.0.1:0", false)
            .await
            .unwrap();
        let addr = listener.local_addr().unwrap();
        let (peer, accepted) = tokio::join!(
            hbb_common::socket_client::connect_tcp(addr.to_string(), 3000),
            listener.accept()
        );
        let (accepted, far_addr) = accepted.unwrap();
        let far = Stream::Tcp(hbb_common::tcp::FramedStream::from(accepted, far_addr));
        let (sender, receiver) = mpsc::unbounded_channel::<Data>();
        let remote = Remote::new(Session::<FlutterHandler>::default(), receiver, sender);
        (remote, peer.unwrap(), far)
    }

    async fn arrives(far: &mut Stream) -> bool {
        matches!(hbb_common::timeout(300, far.next()).await, Ok(Some(Ok(_))))
    }

    fn clipboard() -> Data {
        let mut msg = Message::new();
        msg.set_clipboard(Clipboard {
            content: b"copied while this login was pending".to_vec().into(),
            ..Default::default()
        });
        Data::Message(msg)
    }

    fn auth_2fa() -> Data {
        let mut msg = Message::new();
        msg.set_auth_2fa(Auth2FA {
            code: "123456".to_owned(),
            ..Default::default()
        });
        Data::Message(msg)
    }

    // A clipboard queued before this round's login stays here; what the login itself sends
    // through the same queue does not.
    #[tokio::test]
    async fn a_clipboard_queued_before_this_rounds_login_is_dropped() {
        let (mut remote, mut peer, mut far) = remote_and_peer().await;
        assert!(!remote.is_connected);
        assert!(remote.handle_msg_from_ui(clipboard(), &mut peer, None).await);
        assert!(
            !arrives(&mut far).await,
            "a clipboard went out before the login"
        );
        assert!(remote.handle_msg_from_ui(auth_2fa(), &mut peer, None).await);
        assert!(arrives(&mut far).await, "the 2FA code was held back");

        remote.is_connected = true;
        assert!(remote.handle_msg_from_ui(clipboard(), &mut peer, None).await);
        assert!(
            arrives(&mut far).await,
            "a clipboard after the login was held back"
        );
    }

    #[tokio::test]
    async fn manual_fps_update_allows_the_same_automatic_limit_again() {
        let (mut remote, mut peer, mut far) = remote_and_peer().await;
        let (video_sender, _video_receiver) = std::sync::mpsc::channel();
        remote.video_threads.insert(
            0,
            VideoThread {
                video_queue: Arc::new(RwLock::new(ArrayQueue::new(client::VIDEO_QUEUE_SIZE))),
                video_sender,
                decode_fps: Arc::new(RwLock::new(Some(23))),
                frame_count: Default::default(),
                decode_time_us: Default::default(),
                decode_frames: Default::default(),
                video_telemetry: Default::default(),
                discard_queue: Default::default(),
                fps_control: Default::default(),
                keyframe_recovery: Default::default(),
            },
        );

        for (manual_fps, expected) in [(None, 20), (Some(90), 90), (None, 20)] {
            if let Some(fps) = manual_fps {
                let lc = &remote.handler.lc;
                let msg = lc.write().unwrap().set_custom_fps(fps, false);
                remote
                    .handle_msg_from_ui(Data::Message(msg), &mut peer, None)
                    .await;
            } else {
                remote
                    .fps_control(true, HashMap::from([(0, 20)]), &mut peer)
                    .await;
            }
            let bytes = timeout(1000, far.next())
                .await
                .expect("FPS update was not sent")
                .unwrap()
                .unwrap();
            let msg = Message::parse_from_bytes(&bytes).unwrap();
            assert_eq!(msg.misc().option().custom_fps, expected);
        }
        assert!(
            remote.tx_bytes_total.load(Ordering::Relaxed) > 0,
            "outgoing UI/FPS messages should be counted in tx_bytes_total"
        );
    }

    #[tokio::test]
    async fn stalled_tcp_send_breaks_loop_instead_of_hanging_forever() {
        let (mut remote, mut peer, _far) = remote_and_peer().await;
        remote.is_connected = true;
        // Simulate a stalled peer that never reads until the TCP send buffer fills.
        peer.set_send_timeout(150);

        let mut payload = Message::new();
        payload.set_clipboard(Clipboard {
            content: vec![b'x'; 256 * 1024].into(),
            ..Default::default()
        });

        let mut broke = false;
        for _ in 0..64 {
            if !remote
                .handle_msg_from_ui(Data::Message(payload.clone()), &mut peer, None)
                .await
            {
                broke = true;
                break;
            }
        }
        assert!(
            broke,
            "handle_msg_from_ui must return false once a stalled send times out"
        );
    }

    async fn fill_tcp_send_buffer(peer: &mut Stream) {
        peer.set_send_timeout(100);
        let mut payload = Message::new();
        payload.set_clipboard(Clipboard {
            content: vec![b'y'; 256 * 1024].into(),
            ..Default::default()
        });
        for _ in 0..64 {
            if peer.send(&payload).await.is_err() {
                break;
            }
        }
    }

    #[tokio::test]
    async fn data_close_exits_promptly_when_tcp_send_buffer_is_full() {
        let (mut remote, mut peer, _far) = remote_and_peer().await;
        remote.is_connected = true;
        fill_tcp_send_buffer(&mut peer).await;

        // Remove the stream timeout to verify send_close_reason enforces its own short cap.
        peer.set_send_timeout(0);
        let started = Instant::now();
        let keep_running = remote
            .handle_msg_from_ui(Data::Close, &mut peer, None)
            .await;
        assert!(!keep_running);
        assert!(
            started.elapsed() < Duration::from_secs(2),
            "Data::Close took too long on a full send buffer: {:?}",
            started.elapsed()
        );
    }

    #[tokio::test]
    async fn stalled_tcp_send_on_test_delay_breaks_loop() {
        let (mut remote, mut peer, _far) = remote_and_peer().await;
        remote.is_connected = true;
        fill_tcp_send_buffer(&mut peer).await;

        peer.set_send_timeout(150);
        let mut incoming = Message::new();
        incoming.set_test_delay(TestDelay {
            time: 1234,
            from_client: false,
            last_delay: 42,
            target_bitrate: 5000,
            ..Default::default()
        });
        let bytes = incoming.write_to_bytes().unwrap();

        let keep_running = remote.handle_msg_from_peer(&bytes, &mut peer, None).await;
        assert!(
            !keep_running,
            "handle_msg_from_peer must return false when echoing TestDelay times out"
        );
        assert_eq!(remote.relay_rtt_ms.load(Ordering::Relaxed), 42);
    }

    #[tokio::test]
    async fn test_delay_extracts_server_stages_records_rtt_and_clears_echo() {
        let (mut remote, mut peer, mut far) = remote_and_peer().await;
        remote.is_connected = true;

        let mut incoming = Message::new();
        incoming.set_test_delay(TestDelay {
            time: 77,
            from_client: false,
            last_delay: 35,
            target_bitrate: 12_000,
            capture_wait_p50_us: Some(1_100),
            capture_wait_p95_us: Some(2_400),
            encode_p50_us: Some(4_500),
            encode_p95_us: Some(8_100),
            tx_queue_p50_us: Some(1_800),
            tx_queue_p95_us: Some(5_200),
            ..Default::default()
        });
        let bytes = incoming.write_to_bytes().unwrap();

        assert!(remote.handle_msg_from_peer(&bytes, &mut peer, None).await);
        assert_eq!(remote.net_rtt_ring.take_p50_p95_us(), Some((35_000, 35_000)));
        let (stages, _) = remote
            .last_server_stages
            .expect("server stages must be cached from TestDelay");
        assert_eq!(stages.capture_wait_p50_ms, Some(1.1));
        assert_eq!(stages.encode_p95_ms, Some(8.1));
        assert_eq!(stages.tx_queue_p95_ms, Some(5.2));

        let echoed_bytes = timeout(1000, far.next())
            .await
            .expect("echoed TestDelay should arrive")
            .expect("stream open")
            .expect("valid frame");
        let echoed_msg = Message::parse_from_bytes(&echoed_bytes).unwrap();
        let echoed_td = echoed_msg.test_delay();
        assert_eq!(echoed_td.time, 77);
        assert_eq!(echoed_td.last_delay, 35);
        assert_eq!(
            crate::vibe_p2p::telemetry::extract_server_stages_from_test_delay(echoed_td),
            None,
            "fields 5..10 must be cleared before echoing TestDelay back to server"
        );
    }

    #[tokio::test]
    async fn stalled_tcp_send_on_login_breaks_loop() {
        let (mut remote, mut peer, _far) = remote_and_peer().await;
        fill_tcp_send_buffer(&mut peer).await;

        peer.set_send_timeout(150);
        let keep_running = remote
            .handle_msg_from_ui(
                Data::Login((
                    String::new(),
                    String::new(),
                    "pw".to_owned(),
                    false,
                )),
                &mut peer,
                None,
            )
            .await;
        assert!(
            !keep_running,
            "Data::Login must return false when sending LoginRequest times out"
        );
    }

    #[tokio::test]
    async fn superseded_round_suppresses_send_error_and_conn_type_timeouts_differ() {
        let (mut remote, mut peer, _far) = remote_and_peer().await;
        let round1 = remote
            .handler
            .connection_round_state
            .lock()
            .unwrap()
            .new_round();
        remote.round = round1;
        assert!(remote.should_report_send_error());

        // Simulate Session::reconnect() advancing the shared handler to round 2.
        let round2 = remote
            .handler
            .connection_round_state
            .lock()
            .unwrap()
            .new_round();
        assert_ne!(round1, round2);
        assert!(
            !remote.should_report_send_error(),
            "a superseded round must not push send-timeout UI errors onto the active round"
        );

        // Even while superseded, the old round still tears down its own stalled loop.
        fill_tcp_send_buffer(&mut peer).await;
        peer.set_send_timeout(150);
        let mut msg = Message::new();
        msg.set_test_delay(TestDelay {
            time: 99,
            from_client: false,
            ..Default::default()
        });
        assert!(!remote.send_peer_msg(&mut peer, &msg, false).await);

        assert_eq!(
            client_base_send_timeout_ms(ConnType::DEFAULT_CONN),
            CLIENT_SEND_TIMEOUT.as_millis() as u64
        );
        assert_eq!(
            client_base_send_timeout_ms(ConnType::FILE_TRANSFER),
            CLIENT_SEND_TIMEOUT_OTHER.as_millis() as u64
        );
        assert_eq!(
            client_base_send_timeout_ms(ConnType::TERMINAL),
            CLIENT_SEND_TIMEOUT_OTHER.as_millis() as u64
        );
    }

    #[tokio::test]
    async fn superseded_round_suppresses_peer_read_error_and_eof() {
        let (mut remote, _peer, _far) = remote_and_peer().await;
        let round1 = remote
            .handler
            .connection_round_state
            .lock()
            .unwrap()
            .new_round();
        remote.round = round1;
        assert!(remote.should_report_connection_error());
        assert!(remote.report_peer_read_error("connection reset by peer"));
        assert!(remote.report_peer_eof());

        // Advance to round 2 (e.g. wake/network silent reconnect). Round 1's late read
        // error or EOF must be suppressed so it cannot overwrite round 2's UI state.
        let round2 = remote
            .handler
            .connection_round_state
            .lock()
            .unwrap()
            .new_round();
        assert_ne!(round1, round2);
        assert!(!remote.should_report_connection_error());
        assert!(!remote.report_peer_read_error("connection reset by peer"));
        assert!(!remote.report_peer_eof());
    }

    #[tokio::test]
    async fn vrv1_early_frame_before_login_does_not_skip_privacy_mode() {
        let (mut remote, mut peer, mut far) = remote_and_peer().await;
        {
            let mut lc = remote.handler.lc.write().unwrap();
            lc.config.privacy_mode.v = true;
            assert_eq!(lc.version, 0);
        }
        let (video_sender, _video_receiver) = std::sync::mpsc::channel();
        remote.video_threads.insert(
            0,
            VideoThread {
                video_queue: Arc::new(RwLock::new(ArrayQueue::new(client::VIDEO_QUEUE_SIZE))),
                video_sender,
                decode_fps: Arc::new(RwLock::new(Some(60))),
                frame_count: Default::default(),
                decode_time_us: Default::default(),
                decode_frames: Default::default(),
                video_telemetry: Default::default(),
                discard_queue: Default::default(),
                fps_control: Default::default(),
                keyframe_recovery: Default::default(),
            },
        );

        let mut vf = VideoFrame::new();
        vf.display = 0;
        vf.set_h265s(EncodedVideoFrames {
            frames: vec![EncodedVideoFrame {
                data: vec![1u8; 32].into(),
                key: true,
                ..Default::default()
            }],
            ..Default::default()
        });
        let mut msg = Message::new();
        msg.set_video_frame(vf);
        let vrv1_bytes = msg.write_to_bytes().unwrap();

        let (vtx, mut vrx) =
            mpsc::channel::<crate::vibe_p2p::video_channel::VideoChannelInbound>(4);
        vtx.send(crate::vibe_p2p::video_channel::VideoChannelInbound::Proto(
            vrv1_bytes.clone().into(),
        ))
        .await
        .unwrap();

        // While `!remote.is_connected` (before KCP LoginResponse/PeerInfo), the select guard
        // must keep the early VRV1 IDR buffered, and handle_vrv1_video_bytes must not flip
        // `first_frame` or silently skip TogglePrivacyMode while lc.version == 0.
        assert!(!remote.is_connected);
        let consumed_early = tokio::select! {
            biased;
            _ = vrx.recv(), if remote.is_connected => true,
            _ = tokio::task::yield_now() => false,
        };
        assert!(!consumed_early, "early VRV1 frame must stay buffered until is_connected");
        assert!(remote.handle_vrv1_video_bytes(&vrv1_bytes, &mut peer, None).await);
        assert!(!remote.first_frame);
        assert!(!arrives(&mut far).await);

        // Simulate LoginResponse(PeerInfo) populating lc.version and setting is_connected = true.
        remote.handler.lc.write().unwrap().version = hbb_common::get_version_number("1.5.3");
        remote.is_connected = true;

        let buffered = tokio::select! {
            biased;
            item = vrx.recv(), if remote.is_connected => item,
            _ = tokio::task::yield_now() => None,
        };
        let Some(crate::vibe_p2p::video_channel::VideoChannelInbound::Proto(bytes)) = buffered
        else {
            panic!("buffered VRV1 frame must drain immediately once is_connected == true");
        };
        assert!(remote.handle_vrv1_video_bytes(&bytes, &mut peer, None).await);
        assert!(remote.first_frame);

        let raw = hbb_common::timeout(300, far.next())
            .await
            .expect("timed out waiting for TogglePrivacyMode")
            .expect("peer stream closed")
            .expect("peer stream read error");
        let sent = Message::parse_from_bytes(&raw).unwrap();
        match sent.union {
            Some(message::Union::Misc(misc)) => match misc.union {
                Some(misc::Union::TogglePrivacyMode(tpm)) => assert!(tpm.on),
                other => panic!("expected TogglePrivacyMode, got {other:?}"),
            },
            other => panic!("expected Misc::TogglePrivacyMode, got {other:?}"),
        }
    }

    #[tokio::test]
    async fn host_auto_privacy_notification_deduplicates_client_toggle_and_keeps_disk_clean() {
        let (mut remote, mut peer, mut far) = remote_and_peer().await;
        {
            let mut lc = remote.handler.lc.write().unwrap();
            lc.version = hbb_common::get_version_number("1.5.3");
            lc.config.privacy_mode.v = true;
        }

        // Host auto-enabled privacy mode and notified client before first frame arrived.
        assert!(
            remote
                .handle_back_msg_privacy_mode(
                    back_notification::PrivacyModeState::PrvOnSucceeded,
                    String::new(),
                    "privacy_mode_impl_macos".to_owned(),
                )
                .await
        );
        assert!(remote.privacy_mode_confirmed_on);
        assert!(remote
            .handler
            .lc
            .read()
            .unwrap()
            .get_toggle_option("privacy-mode"));

        // First-frame hook should not send a duplicate TogglePrivacyMode(on=true).
        assert!(remote.send_toggle_privacy_mode_msg(&mut peer).await);
        assert!(!arrives(&mut far).await);

        // Turning privacy off updates in-memory session state and clears confirmed flag.
        assert!(
            remote
                .handle_back_msg_privacy_mode(
                    back_notification::PrivacyModeState::PrvOffSucceeded,
                    String::new(),
                    "privacy_mode_impl_macos".to_owned(),
                )
                .await
        );
        assert!(!remote.privacy_mode_confirmed_on);
        assert!(!remote
            .handler
            .lc
            .read()
            .unwrap()
            .get_toggle_option("privacy-mode"));
    }

    #[tokio::test]
    async fn refresh_video_and_refresh_display_enter_awaiting_keyframe_state() {
        let (mut remote, mut peer, mut far) = remote_and_peer().await;
        remote.is_connected = true;
        for display in [0usize, 1usize] {
            let (video_sender, _video_receiver) = std::sync::mpsc::channel();
            remote.video_threads.insert(
                display,
                VideoThread {
                    video_queue: Arc::new(RwLock::new(ArrayQueue::new(client::VIDEO_QUEUE_SIZE))),
                    video_sender,
                    decode_fps: Arc::new(RwLock::new(Some(60))),
                    frame_count: Default::default(),
                    decode_time_us: Default::default(),
                    decode_frames: Default::default(),
                    video_telemetry: Default::default(),
                    discard_queue: Default::default(),
                    fps_control: Default::default(),
                    keyframe_recovery: Default::default(),
                },
            );
        }

        // RefreshVideoDisplay(0) only enters recovery on display 0.
        let refresh_display_msg = crate::client::LoginConfigHandler::refresh_display(0);
        assert!(
            remote
                .handle_msg_from_ui(Data::Message(refresh_display_msg), &mut peer, None)
                .await
        );
        let _ = timeout(500, far.next()).await;

        let t0_thread = remote.video_threads.get(&0).unwrap();
        assert!(*t0_thread.discard_queue.read().unwrap());
        assert!(t0_thread.keyframe_recovery.is_awaiting_keyframe());
        assert!(t0_thread.keyframe_recovery.last_recovery_refresh_at.is_some());
        assert_eq!(t0_thread.keyframe_recovery.recovery_attempts, 0);
        let t1_thread = remote.video_threads.get(&1).unwrap();
        assert!(!*t1_thread.discard_queue.read().unwrap());
        assert!(!t1_thread.keyframe_recovery.is_awaiting_keyframe());

        // RefreshVideo enters recovery on all displays without resetting existing attempts on display 0.
        remote
            .video_threads
            .get_mut(&0)
            .unwrap()
            .keyframe_recovery
            .recovery_attempts = 2;
        let refresh_all_msg = crate::client::LoginConfigHandler::refresh();
        assert!(
            remote
                .handle_msg_from_ui(Data::Message(refresh_all_msg), &mut peer, None)
                .await
        );
        let _ = timeout(500, far.next()).await;

        let t0_thread = remote.video_threads.get(&0).unwrap();
        assert_eq!(t0_thread.keyframe_recovery.recovery_attempts, 2);
        let t1_thread = remote.video_threads.get(&1).unwrap();
        assert!(*t1_thread.discard_queue.read().unwrap());
        assert!(t1_thread.keyframe_recovery.is_awaiting_keyframe());
        assert!(t1_thread.keyframe_recovery.last_recovery_refresh_at.is_some());
    }
}

#[cfg(test)]
mod privacy_mode_tests {
    use super::*;

    #[derive(Clone, Default)]
    struct RecordingPrivacyUiHandler {
        msgboxes: Arc<std::sync::Mutex<Vec<(String, String, String, String)>>>,
        privacy_updates: Arc<AtomicUsize>,
    }

    impl RecordingPrivacyUiHandler {
        fn take_msgboxes(&self) -> Vec<(String, String, String, String)> {
            std::mem::take(&mut *self.msgboxes.lock().unwrap())
        }

        fn privacy_update_count(&self) -> usize {
            self.privacy_updates.load(Ordering::SeqCst)
        }
    }

    impl InvokeUiSession for RecordingPrivacyUiHandler {
        fn set_cursor_data(&self, _cd: CursorData) {}
        fn set_cursor_id(&self, _id: String) {}
        fn set_cursor_position(&self, _cp: CursorPosition) {}
        fn set_display(
            &self,
            _x: i32,
            _y: i32,
            _w: i32,
            _h: i32,
            _cursor_embedded: bool,
            _scale: f64,
        ) {
        }
        fn switch_display(&self, _display: &SwitchDisplay) {}
        fn set_peer_info(&self, _peer_info: &PeerInfo) {}
        fn set_displays(&self, _displays: &Vec<DisplayInfo>) {}
        fn set_platform_additions(&self, _data: &str) {}
        fn on_connected(&self, _conn_type: ConnType) {}
        fn update_privacy_mode(&self) {
            self.privacy_updates.fetch_add(1, Ordering::SeqCst);
        }
        fn set_permission(&self, _name: &str, _value: bool) {}
        fn close_success(&self) {}
        fn update_quality_status(&self, _qs: QualityStatus) {}
        fn set_connection_type(&self, _is_secured: bool, _direct: bool, _stream_type: &str) {}
        fn set_fingerprint(&self, _fingerprint: String) {}
        fn job_error(&self, _id: i32, _err: String, _file_num: i32) {}
        fn job_done(&self, _id: i32, _file_num: i32) {}
        fn clear_all_jobs(&self) {}
        fn new_message(&self, _msg: String) {}
        fn update_transfer_list(&self) {}
        fn load_last_job(&self, _cnt: i32, _job_json: &str, _auto_start: bool) {}
        fn update_folder_files(
            &self,
            _id: i32,
            _entries: &Vec<FileEntry>,
            _path: String,
            _is_local: bool,
            _only_count: bool,
        ) {
        }
        fn confirm_delete_files(&self, _id: i32, _i: i32, _name: String) {}
        fn override_file_confirm(
            &self,
            _id: i32,
            _file_num: i32,
            _to: String,
            _is_upload: bool,
            _is_identical: bool,
        ) {
        }
        fn update_block_input_state(&self, _on: bool) {}
        fn job_progress(&self, _id: i32, _file_num: i32, _speed: f64, _finished_size: f64) {}
        fn adapt_size(&self) {}
        fn on_rgba(&self, _display: usize, _rgba: &mut scrap::ImageRgb) {}
        fn msgbox(&self, msgtype: &str, title: &str, text: &str, link: &str, _retry: bool) {
            self.msgboxes.lock().unwrap().push((
                msgtype.to_owned(),
                title.to_owned(),
                text.to_owned(),
                link.to_owned(),
            ));
        }
        #[cfg(any(target_os = "android", target_os = "ios"))]
        fn clipboard(&self, _content: String) {}
        fn cancel_msgbox(&self, _tag: &str) {}
        fn switch_back(&self, _id: &str) {}
        fn portable_service_running(&self, _running: bool) {}
        fn on_voice_call_started(&self) {}
        fn on_voice_call_closed(&self, _reason: &str) {}
        fn on_voice_call_waiting(&self) {}
        fn on_voice_call_incoming(&self) {}
        fn get_rgba(&self, _display: usize) -> *const u8 {
            std::ptr::null()
        }
        fn next_rgba(&self, _display: usize) {}
        #[cfg(all(
            any(
                feature = "vram",
                target_os = "macos",
                target_os = "ios",
                target_os = "android"
            ),
            feature = "flutter"
        ))]
        fn on_texture(&self, _display: usize, _texture: *mut c_void) {}
        fn set_multiple_windows_session(&self, _sessions: Vec<WindowsSession>) {}
        fn set_current_display(&self, _disp_idx: i32) {}
        #[cfg(feature = "flutter")]
        fn is_multi_ui_session(&self) -> bool {
            false
        }
        fn update_record_status(&self, _start: bool) {}
        fn printer_request(&self, _id: i32, _path: String) {}
        fn handle_screenshot_resp(&self, _sid: String, _msg: String) {}
        fn handle_terminal_response(&self, _response: TerminalResponse) {}
    }

    #[tokio::test]
    async fn privacy_mode_succeeded_syncs_state_without_blocking_msgbox_and_errors_still_report() {
        let ui = RecordingPrivacyUiHandler::default();
        let session = Session::<RecordingPrivacyUiHandler> {
            ui_handler: ui.clone(),
            ..Default::default()
        };
        let (sender, receiver) = mpsc::unbounded_channel::<Data>();
        let mut remote = Remote::new(session, receiver, sender);

        // 1. PrvOnSucceeded (initial & repeated/reconnect sync) must NOT emit any msgbox.
        assert!(
            remote
                .handle_back_msg_privacy_mode(
                    back_notification::PrivacyModeState::PrvOnSucceeded,
                    String::new(),
                    "privacy_mode_impl_macos".to_owned(),
                )
                .await
        );
        assert!(remote.privacy_mode_confirmed_on);
        assert_eq!(ui.privacy_update_count(), 1);
        assert!(
            ui.take_msgboxes().is_empty(),
            "PrvOnSucceeded must not emit a blocking msgbox"
        );

        assert!(
            remote
                .handle_back_msg_privacy_mode(
                    back_notification::PrivacyModeState::PrvOnSucceeded,
                    String::new(),
                    "privacy_mode_impl_macos".to_owned(),
                )
                .await
        );
        assert!(remote.privacy_mode_confirmed_on);
        assert_eq!(ui.privacy_update_count(), 2);
        assert!(ui.take_msgboxes().is_empty());

        // 2. PrvOffSucceeded must NOT emit any msgbox and must sync state to off.
        assert!(
            remote
                .handle_back_msg_privacy_mode(
                    back_notification::PrivacyModeState::PrvOffSucceeded,
                    String::new(),
                    "privacy_mode_impl_macos".to_owned(),
                )
                .await
        );
        assert!(!remote.privacy_mode_confirmed_on);
        assert_eq!(ui.privacy_update_count(), 3);
        assert!(
            ui.take_msgboxes().is_empty(),
            "PrvOffSucceeded must not emit a blocking msgbox"
        );

        // 3. Real error / passive exit states must still report msgbox events accurately.
        let error_cases = [
            (
                back_notification::PrivacyModeState::PrvNotSupported,
                "",
                "Unsupported",
                true,
            ),
            (
                back_notification::PrivacyModeState::PrvOnFailedDenied,
                "",
                "Peer denied",
                true,
            ),
            (
                back_notification::PrivacyModeState::PrvOnFailed,
                "",
                "Failed",
                true,
            ),
            (
                back_notification::PrivacyModeState::PrvOnFailedPlugin,
                "custom-plugin-err",
                "custom-plugin-err",
                true,
            ),
            (
                back_notification::PrivacyModeState::PrvOffByPeer,
                "",
                "Peer exit",
                true,
            ),
            (
                back_notification::PrivacyModeState::PrvOffUnknown,
                "",
                "Turned off",
                true,
            ),
        ];

        let mut expected_updates = 3;
        for (state, details, expected_text, expected_continue) in error_cases {
            remote.privacy_mode_confirmed_on = true;
            assert_eq!(
                remote
                    .handle_back_msg_privacy_mode(
                        state,
                        details.to_owned(),
                        "privacy_mode_impl_macos".to_owned(),
                    )
                    .await,
                expected_continue
            );
            expected_updates += 1;
            assert!(!remote.privacy_mode_confirmed_on);
            assert_eq!(ui.privacy_update_count(), expected_updates);
            assert_eq!(
                ui.take_msgboxes(),
                vec![(
                    "custom-error".to_owned(),
                    "Privacy mode".to_owned(),
                    expected_text.to_owned(),
                    String::new(),
                )]
            );
        }

        // 4. PrvOffFailed reports error without clearing confirmed_on or emitting update_privacy_mode.
        remote.privacy_mode_confirmed_on = true;
        assert!(
            remote
                .handle_back_msg_privacy_mode(
                    back_notification::PrivacyModeState::PrvOffFailed,
                    String::new(),
                    "privacy_mode_impl_macos".to_owned(),
                )
                .await
        );
        assert!(remote.privacy_mode_confirmed_on);
        assert_eq!(ui.privacy_update_count(), expected_updates);
        assert_eq!(
            ui.take_msgboxes(),
            vec![(
                "custom-error".to_owned(),
                "Privacy mode".to_owned(),
                "Failed to turn off".to_owned(),
                String::new(),
            )]
        );

        // 5. PrvOnByOther reports fatal connection error and returns false.
        assert!(
            !remote
                .handle_back_msg_privacy_mode(
                    back_notification::PrivacyModeState::PrvOnByOther,
                    String::new(),
                    "privacy_mode_impl_macos".to_owned(),
                )
                .await
        );
        assert_eq!(
            ui.take_msgboxes(),
            vec![(
                "error".to_owned(),
                "Connecting...".to_owned(),
                "Someone turns on privacy mode, exit".to_owned(),
                String::new(),
            )]
        );
    }

    #[test]
    fn classify_close_reason_routes_takeover_and_remote_disconnect() {
        let taken_payload = r#"{"by_name":"iPhone 16 Pro","by_platform":"iOS"}"#;
        let taken_reason = format!("{}{}", crate::client::VIBE_TAKEN_OVER_PREFIX, taken_payload);
        assert_eq!(
            classify_close_reason_msgbox(&taken_reason),
            ("vibe-taken-over", "Session Taken Over", taken_payload)
        );
        assert_eq!(
            classify_close_reason_msgbox(crate::client::VIBE_DISCONNECTED_BY_OWNER),
            ("vibe-disconnected-by-owner", "Disconnected", "")
        );
        assert_eq!(
            classify_close_reason_msgbox("Closed manually by web console"),
            ("vibe-disconnected-by-owner", "Disconnected", "")
        );
        assert_eq!(
            classify_close_reason_msgbox("Closed manually by the peer"),
            ("error", "Connection Error", "Closed manually by the peer")
        );
    }
}

#[cfg(test)]
mod video_queue_tests {
    use super::*;

    fn make_vf(key: bool, tag: u8) -> VideoFrame {
        let mut vf = VideoFrame::new();
        vf.set_h265s(EncodedVideoFrames {
            frames: vec![EncodedVideoFrame {
                data: vec![tag; 16].into(),
                key,
                ..Default::default()
            }],
            ..Default::default()
        });
        vf
    }

    fn make_test_video_thread() -> (VideoThread, std::sync::mpsc::Receiver<MediaData>) {
        let (video_sender, video_receiver) = std::sync::mpsc::channel();
        let thread = VideoThread {
            video_queue: Arc::new(RwLock::new(ArrayQueue::new(client::VIDEO_QUEUE_SIZE))),
            video_sender,
            decode_fps: Arc::new(RwLock::new(Some(60))),
            frame_count: Default::default(),
            decode_time_us: Default::default(),
            decode_frames: Default::default(),
            video_telemetry: Default::default(),
            discard_queue: Default::default(),
            fps_control: Default::default(),
            keyframe_recovery: Default::default(),
        };
        (thread, video_receiver)
    }

    fn extract_h265_tag(vf: VideoFrame) -> u8 {
        match vf.union {
            Some(video_frame::Union::H265s(f)) => f.frames[0].data[0],
            other => panic!("unexpected video frame union: {other:?}"),
        }
    }

    #[test]
    fn bounded_video_queue_skips_on_overflow_throttles_refresh_and_recovers_on_keyframe() {
        assert_eq!(client::VIDEO_QUEUE_SIZE, 32);

        let (mut thread, video_receiver) = make_test_video_thread();

        let t0 = Instant::now();
        // Fill all 32 slots without overflow or blocking.
        for i in 0..client::VIDEO_QUEUE_SIZE {
            assert!(!enqueue_video_frame_for_thread(
                &mut thread,
                make_vf(false, i as u8),
                t0
            ));
        }
        assert_eq!(thread.video_queue.read().unwrap().len(), client::VIDEO_QUEUE_SIZE);
        assert!(!*thread.discard_queue.read().unwrap());
        assert!(!thread.keyframe_recovery.is_awaiting_keyframe());

        // Next P-frame overflows: tail-drops P-frame, triggers initial refresh, enters awaiting_keyframe
        // without setting discard_queue (preserving any valid GOP prefix already in video_queue).
        assert!(enqueue_video_frame_for_thread(
            &mut thread,
            make_vf(false, 99),
            t0
        ));
        assert_eq!(thread.video_queue.read().unwrap().len(), client::VIDEO_QUEUE_SIZE);
        assert!(thread.keyframe_recovery.is_awaiting_keyframe());
        assert!(!*thread.discard_queue.read().unwrap());

        // Immediate subsequent P-frames within 500ms are dropped at ingress and do NOT spam refresh_video.
        for i in 10..15 {
            assert!(!enqueue_video_frame_for_thread(
                &mut thread,
                make_vf(false, i),
                t0 + Duration::from_millis(200)
            ));
        }
        // After >= 500ms, another incoming P-frame triggers backed-off retry #1.
        assert!(enqueue_video_frame_for_thread(
            &mut thread,
            make_vf(false, 15),
            t0 + Duration::from_millis(500)
        ));

        // Fresh keyframe drains obsolete P-frames, clears recovery state, and enqueues onto FIFO video_queue.
        assert!(!enqueue_video_frame_for_thread(
            &mut thread,
            make_vf(true, 99),
            t0 + Duration::from_millis(550)
        ));
        assert_eq!(thread.video_queue.read().unwrap().len(), 1);
        assert!(!thread.keyframe_recovery.is_awaiting_keyframe());
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 0);
        let mut decoded_tags = Vec::new();
        while let Ok(item) = video_receiver.try_recv() {
            assert!(matches!(item, MediaData::VideoQueue));
            if let Some(vf) =
                crate::client::dequeue_video_media_data(item, &thread.video_queue, &thread.discard_queue)
            {
                assert!(video_frame_is_key(&vf));
                decoded_tags.push(extract_h265_tag(vf));
            }
        }
        assert_eq!(decoded_tags, vec![99]);
        assert!(!*thread.discard_queue.read().unwrap());
        // 1 + 5 + 1 = 7 dropped incoming P-frames + 32 obsolete P-frames drained by keyframe = 39 dropped.
        let telemetry_snap = thread.video_telemetry.lock().unwrap().drain_interval();
        assert_eq!(telemetry_snap.dropped_frames, 39);
    }

    #[test]
    fn keyframe_and_following_pframe_preserve_fifo_order_across_stale_tokens() {
        for overflow_before_keyframe in [true, false] {
            let (mut thread, video_receiver) = make_test_video_thread();

            let t0 = Instant::now();
            let old_p_count = if overflow_before_keyframe {
                client::VIDEO_QUEUE_SIZE + 1
            } else {
                4
            };
            for i in 0..old_p_count {
                let _ = enqueue_video_frame_for_thread(&mut thread, make_vf(false, i as u8), t0);
            }
            assert_eq!(
                thread.keyframe_recovery.is_awaiting_keyframe(),
                overflow_before_keyframe
            );
            assert!(!*thread.discard_queue.read().unwrap());

            // Enqueue keyframe K1 (101) followed immediately by P1 (102) while stale
            // MediaData::VideoQueue tokens from old P-frames are still sitting in video_receiver.
            assert!(!enqueue_video_frame_for_thread(
                &mut thread,
                make_vf(true, 101),
                t0 + Duration::from_millis(10)
            ));
            assert!(!enqueue_video_frame_for_thread(
                &mut thread,
                make_vf(false, 102),
                t0 + Duration::from_millis(20)
            ));

            let mut decoded = Vec::new();
            while let Ok(item) = video_receiver.try_recv() {
                if let Some(vf) = crate::client::dequeue_video_media_data(
                    item,
                    &thread.video_queue,
                    &thread.discard_queue,
                ) {
                    decoded.push(extract_h265_tag(vf));
                }
            }
            assert_eq!(
                decoded,
                vec![101, 102],
                "overflow_before_keyframe={overflow_before_keyframe}: must decode strictly [K1, P1]"
            );
            assert!(!*thread.discard_queue.read().unwrap());
            assert!(!thread.keyframe_recovery.is_awaiting_keyframe());
        }

        // Cover all 5 codec unions in video_frame_is_key.
        for setter in [
            |vf: &mut VideoFrame, frames| vf.set_vp8s(frames),
            |vf: &mut VideoFrame, frames| vf.set_vp9s(frames),
            |vf: &mut VideoFrame, frames| vf.set_av1s(frames),
            |vf: &mut VideoFrame, frames| vf.set_h264s(frames),
            |vf: &mut VideoFrame, frames| vf.set_h265s(frames),
        ] {
            let mut key_vf = VideoFrame::new();
            setter(
                &mut key_vf,
                EncodedVideoFrames {
                    frames: vec![EncodedVideoFrame {
                        key: true,
                        ..Default::default()
                    }],
                    ..Default::default()
                },
            );
            assert!(video_frame_is_key(&key_vf));

            let mut delta_vf = VideoFrame::new();
            setter(
                &mut delta_vf,
                EncodedVideoFrames {
                    frames: vec![EncodedVideoFrame {
                        key: false,
                        ..Default::default()
                    }],
                    ..Default::default()
                },
            );
            assert!(!video_frame_is_key(&delta_vf));
        }
    }

    #[test]
    fn vrv1_queue_cap_bounds_depth_without_changing_kcp_queue_size() {
        assert_eq!(client::VIDEO_QUEUE_SIZE, 32);
        assert_eq!(VRV1_CLIENT_QUEUE_CAP, 16);
        assert!(VRV1_CLIENT_QUEUE_CAP > 9);
        assert!(VRV1_CLIENT_QUEUE_CAP < client::VIDEO_QUEUE_SIZE);

        let (mut thread, _video_receiver) = make_test_video_thread();
        let t0 = Instant::now();
        for i in 0..VRV1_CLIENT_QUEUE_CAP {
            assert!(!enqueue_video_frame_for_thread_with_cap(
                &mut thread,
                make_vf(false, i as u8),
                t0,
                Some(VRV1_CLIENT_QUEUE_CAP),
            ));
        }
        assert_eq!(thread.video_queue.read().unwrap().len(), VRV1_CLIENT_QUEUE_CAP);

        // Next delta frame overflows the VRV1 cap (16), tail-drops, enters awaiting_keyframe, and requests refresh.
        assert!(enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 99),
            t0 + Duration::from_millis(5),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert_eq!(thread.video_queue.read().unwrap().len(), VRV1_CLIENT_QUEUE_CAP);
        assert!(thread.keyframe_recovery.is_awaiting_keyframe());
        assert!(!*thread.discard_queue.read().unwrap());
    }

    #[test]
    fn vrv1_nine_frame_burst_enqueues_with_zero_drops_and_preserves_keyframe() {
        // Simulates VRV1 NACK recovery flushing 1 keyframe + MAX_DISPLAY_READY_FRAMES (8) P-frames synchronously.
        let (mut thread, video_receiver) = make_test_video_thread();
        let t0 = Instant::now();

        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(true, 10),
            t0,
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        for tag in 11u8..=18u8 {
            assert!(!enqueue_video_frame_for_thread_with_cap(
                &mut thread,
                make_vf(false, tag),
                t0,
                Some(VRV1_CLIENT_QUEUE_CAP),
            ));
        }

        assert_eq!(thread.video_queue.read().unwrap().len(), 9);
        assert!(!thread.keyframe_recovery.is_awaiting_keyframe());
        assert!(!*thread.discard_queue.read().unwrap());
        assert_eq!(
            thread.video_telemetry.lock().unwrap().drain_interval().dropped_frames,
            0
        );

        let mut decoded = Vec::new();
        while let Ok(item) = video_receiver.try_recv() {
            if let Some(vf) = crate::client::dequeue_video_media_data(
                item,
                &thread.video_queue,
                &thread.discard_queue,
            ) {
                decoded.push((video_frame_is_key(&vf), extract_h265_tag(vf)));
            }
        }
        assert_eq!(
            decoded,
            vec![
                (true, 10),
                (false, 11),
                (false, 12),
                (false, 13),
                (false, 14),
                (false, 15),
                (false, 16),
                (false, 17),
                (false, 18),
            ]
        );
    }

    #[test]
    fn vrv1_overflow_tail_drops_pframe_and_preserves_head_keyframe() {
        let (mut thread, video_receiver) = make_test_video_thread();
        let t0 = Instant::now();

        // Fill VRV1_CLIENT_QUEUE_CAP (16) with [K(1), P(2)..P(16)].
        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(true, 1),
            t0,
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        for tag in 2u8..=(VRV1_CLIENT_QUEUE_CAP as u8) {
            assert!(!enqueue_video_frame_for_thread_with_cap(
                &mut thread,
                make_vf(false, tag),
                t0,
                Some(VRV1_CLIENT_QUEUE_CAP),
            ));
        }
        assert_eq!(thread.video_queue.read().unwrap().len(), VRV1_CLIENT_QUEUE_CAP);

        // 17th frame (P17) overflows: MUST drop tail P17, keep head keyframe K(1) + P(2)..P(16) intact!
        assert!(enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 17),
            t0 + Duration::from_millis(1),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert_eq!(thread.video_queue.read().unwrap().len(), VRV1_CLIENT_QUEUE_CAP);
        assert!(thread.keyframe_recovery.is_awaiting_keyframe());
        assert!(!*thread.discard_queue.read().unwrap());
        assert_eq!(
            thread.video_telemetry.lock().unwrap().drain_interval().dropped_frames,
            1
        );

        let mut decoded = Vec::new();
        while let Ok(item) = video_receiver.try_recv() {
            if let Some(vf) = crate::client::dequeue_video_media_data(
                item,
                &thread.video_queue,
                &thread.discard_queue,
            ) {
                decoded.push((video_frame_is_key(&vf), extract_h265_tag(vf)));
            }
        }
        assert_eq!(decoded.len(), VRV1_CLIENT_QUEUE_CAP);
        assert_eq!(decoded[0], (true, 1), "head keyframe must never be evicted on P-frame overflow");
        for (idx, &(is_key, tag)) in decoded.iter().enumerate().skip(1) {
            assert!(!is_key);
            assert_eq!(tag, (idx + 1) as u8);
        }
    }

    #[test]
    fn awaiting_keyframe_drops_pframes_at_ingress_and_recovers_after_rtt_suppression() {
        let (mut thread, video_receiver) = make_test_video_thread();
        let t0 = Instant::now();

        // Seed [K(1), P(2)..P(16)] and overflow with P(17) at t0 (sends initial refresh).
        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(true, 1),
            t0,
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        for tag in 2u8..=(VRV1_CLIENT_QUEUE_CAP as u8) {
            assert!(!enqueue_video_frame_for_thread_with_cap(
                &mut thread,
                make_vf(false, tag),
                t0,
                Some(VRV1_CLIENT_QUEUE_CAP),
            ));
        }
        assert!(enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 17),
            t0,
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        // Drain existing tokens so we can assert incoming P-frames while awaiting do NOT wake decoder.
        let mut initial_tokens = 0usize;
        while video_receiver.try_recv().is_ok() {
            initial_tokens += 1;
        }
        assert_eq!(initial_tokens, VRV1_CLIENT_QUEUE_CAP);

        // Simulate RTT = 162ms suppression (< 500ms cooldown): P-frames dropped at ingress, queue untouched.
        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 18),
            t0 + Duration::from_millis(162),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 19),
            t0 + Duration::from_millis(499),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert!(video_receiver.try_recv().is_err(), "dropped P-frames must not wake decode thread");
        assert_eq!(thread.video_queue.read().unwrap().len(), VRV1_CLIENT_QUEUE_CAP);

        // Deterministic backoff schedule: 500ms -> 1000ms -> 2000ms (unlimited retries, no 0fps deadlock).
        assert!(enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 20),
            t0 + Duration::from_millis(500),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 1);

        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 21),
            t0 + Duration::from_millis(1_499),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert!(enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 22),
            t0 + Duration::from_millis(1_500),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 2);

        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 23),
            t0 + Duration::from_millis(3_499),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert!(enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 24),
            t0 + Duration::from_millis(3_500),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 3);

        // Stays capped at 2000ms indefinitely while connected.
        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 25),
            t0 + Duration::from_millis(5_499),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert!(enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 26),
            t0 + Duration::from_millis(5_500),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 4);

        // Keyframe arrival clears all recovery state cleanly.
        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(true, 200),
            t0 + Duration::from_millis(5_550),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert!(!thread.keyframe_recovery.is_awaiting_keyframe());
        assert_eq!(thread.keyframe_recovery.last_recovery_refresh_at, None);
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 0);
    }

    #[test]
    fn refresh_video_display_lost_keyframe_recovers_on_static_screen_via_status_timer_watchdog() {
        let (mut thread, video_receiver) = make_test_video_thread();
        let t0 = Instant::now();

        // Simulate outgoing RefreshVideoDisplay: sets discard_queue = true and enters awaiting_keyframe(just_requested=true).
        *thread.discard_queue.write().unwrap() = true;
        thread.keyframe_recovery.enter_awaiting_keyframe(t0, true);
        assert!(thread.keyframe_recovery.is_awaiting_keyframe());
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 0);

        // Zero subsequent frames arrive (static screen, lost keyframe).
        // status_timer watchdog ticks recover deterministically with 500ms -> 1s -> 2s backoff.
        assert!(!thread
            .keyframe_recovery
            .poll_watchdog(t0 + Duration::from_millis(400), true));
        assert!(thread
            .keyframe_recovery
            .poll_watchdog(t0 + Duration::from_millis(500), true));
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 1);

        assert!(!thread
            .keyframe_recovery
            .poll_watchdog(t0 + Duration::from_millis(1_400), true));
        assert!(thread
            .keyframe_recovery
            .poll_watchdog(t0 + Duration::from_millis(1_500), true));
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 2);

        assert!(!thread
            .keyframe_recovery
            .poll_watchdog(t0 + Duration::from_millis(3_400), true));
        assert!(thread
            .keyframe_recovery
            .poll_watchdog(t0 + Duration::from_millis(3_500), true));
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 3);

        assert!(thread
            .keyframe_recovery
            .poll_watchdog(t0 + Duration::from_millis(5_500), true));
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 4);

        // When keyframe finally arrives followed immediately by P1 (before decode thread wakes up),
        // BOTH enqueue cleanly, discard_queue clears, and recovery state resets to idle.
        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(true, 77),
            t0 + Duration::from_millis(5_560),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert!(!*thread.discard_queue.read().unwrap());
        assert!(!thread.keyframe_recovery.is_awaiting_keyframe());
        assert_eq!(thread.keyframe_recovery.recovery_attempts, 0);

        assert!(!enqueue_video_frame_for_thread_with_cap(
            &mut thread,
            make_vf(false, 78),
            t0 + Duration::from_millis(5_561),
            Some(VRV1_CLIENT_QUEUE_CAP),
        ));
        assert!(!thread
            .keyframe_recovery
            .poll_watchdog(t0 + Duration::from_millis(7_000), false));

        // Defensive check: if discard_queue is somehow set without enter_awaiting_keyframe,
        // poll_watchdog initializes awaiting_keyframe_since and immediately triggers recovery.
        let t1 = t0 + Duration::from_millis(8_000);
        assert!(thread.keyframe_recovery.poll_watchdog(t1, true));
        assert_eq!(thread.keyframe_recovery.awaiting_keyframe_since, Some(t1));

        let mut decoded = Vec::new();
        while let Ok(item) = video_receiver.try_recv() {
            if let Some(vf) = crate::client::dequeue_video_media_data(
                item,
                &thread.video_queue,
                &thread.discard_queue,
            ) {
                decoded.push(extract_h265_tag(vf));
            }
        }
        assert_eq!(decoded, vec![77, 78]);
    }

    #[test]
    fn hot_swap_reset_clears_recovery_throttles_while_preserving_awaiting_state() {
        let mut recovery = KeyframeRecoveryState::default();
        let t0 = Instant::now();

        // Not awaiting: hot-swap reset stays idle.
        recovery.reset_throttles_on_hot_swap();
        assert!(!recovery.is_awaiting_keyframe());
        assert!(!recovery.poll_recovery_refresh(t0));

        // Enter awaiting and consume initial + 500ms retry (next retry would normally wait 1000ms).
        recovery.enter_awaiting_keyframe(t0, true);
        assert!(recovery.poll_recovery_refresh(t0 + Duration::from_millis(500)));
        assert_eq!(recovery.recovery_attempts, 1);
        assert!(!recovery.poll_recovery_refresh(t0 + Duration::from_millis(600)));

        // Hot-swap clears cooldown & attempts while preserving `awaiting_keyframe_since`.
        recovery.reset_throttles_on_hot_swap();
        assert_eq!(recovery.awaiting_keyframe_since, Some(t0));
        assert_eq!(recovery.last_recovery_refresh_at, None);
        assert_eq!(recovery.recovery_attempts, 0);

        // Immediate post-swap recovery fires with zero pre-swap cooldown penalty.
        assert!(recovery.poll_recovery_refresh(t0 + Duration::from_millis(600)));
        assert_eq!(recovery.recovery_attempts, 0);
        // Backoff restarts cleanly at 500ms -> 1000ms -> 2000ms.
        assert!(!recovery.poll_recovery_refresh(t0 + Duration::from_millis(1_099)));
        assert!(recovery.poll_recovery_refresh(t0 + Duration::from_millis(1_100)));
        assert_eq!(recovery.recovery_attempts, 1);
        assert!(recovery.poll_recovery_refresh(t0 + Duration::from_millis(2_100)));
        assert_eq!(recovery.recovery_attempts, 2);
        assert!(recovery.poll_recovery_refresh(t0 + Duration::from_millis(4_100)));
        assert_eq!(recovery.recovery_attempts, 3);
    }
}

#[cfg(test)]
mod cursor_dedupe_tests {
    use super::*;

    fn shape(id: u64, hotx: i32, colors: &[u8]) -> CursorData {
        CursorData {
            id,
            hotx,
            width: 2,
            height: 2,
            colors: colors.to_vec().into(),
            ..Default::default()
        }
    }

    #[test]
    fn a_shape_sent_under_a_new_handle_keeps_its_id() {
        let mut dedupe = CursorDedupe::default();
        let first = CursorDedupe::name(&shape(1, 0, b"arrow"));
        assert!(!dedupe.has_decoded(first));
        dedupe.record(1, first);

        let again = CursorDedupe::name(&shape(2, 0, b"arrow"));
        assert_eq!(again, first);
        assert!(dedupe.has_decoded(again));
        dedupe.record(2, again);
        assert_eq!(dedupe.id(2), first);
        assert_eq!(dedupe.id(1), first);
    }
}

#[cfg(test)]
mod kept_cursor_tests {
    use super::*;

    fn compressed(width: i32, height: i32) -> CursorData {
        let rgba = vec![7u8; (width * height * 4) as usize];
        CursorData {
            id: 1,
            width,
            height,
            colors: hbb_common::compress::compress(&rgba).into(),
            ..Default::default()
        }
    }

    #[test]
    fn a_kept_shape_is_checked_again_when_it_is_read() {
        assert_eq!(kept_cursor_rgba(compressed(4, 4)).unwrap().colors.len(), 64);
        assert!(
            kept_cursor_rgba(compressed(513, 1)).is_err(),
            "over the size cap"
        );
        let mut bomb = compressed(4, 4);
        bomb.colors = hbb_common::compress::compress(&vec![0u8; 1 << 20]).into();
        assert!(kept_cursor_rgba(bomb).is_err(), "more pixels than its size");
    }
}

#[cfg(test)]
mod clip_file_toast_tests {
    use super::*;

    #[test]
    fn classify_macos_clip_file_error_maps_known_and_fallback_messages() {
        assert_eq!(
            classify_macos_clip_file_error("too many temp files, current: 3, limit: 3"),
            "vibe_clip_file_too_many_temp"
        );
        assert_eq!(
            classify_macos_clip_file_error("CommonError: TOO MANY TEMP FILES"),
            "vibe_clip_file_too_many_temp"
        );
        assert_eq!(
            classify_macos_clip_file_error("previous file paste task is not finished"),
            "vibe_clip_file_paste_busy"
        );
        assert_eq!(
            classify_macos_clip_file_error("Previous File Paste Task Is Not Finished"),
            "vibe_clip_file_paste_busy"
        );
        assert_eq!(
            classify_macos_clip_file_error("pasteboard context is not inited"),
            "vibe_clip_file_paste_failed"
        );
        assert_eq!(
            classify_macos_clip_file_error(""),
            "vibe_clip_file_paste_failed"
        );
    }

    #[test]
    fn should_emit_clip_file_toast_throttles_repeats_for_3s_per_key() {
        let mut last = None;
        let t0 = Instant::now();

        assert!(should_emit_clip_file_toast(
            &mut last,
            "vibe_clip_file_too_many_temp",
            t0
        ));
        assert!(!should_emit_clip_file_toast(
            &mut last,
            "vibe_clip_file_too_many_temp",
            t0 + Duration::from_millis(500)
        ));
        assert!(!should_emit_clip_file_toast(
            &mut last,
            "vibe_clip_file_too_many_temp",
            t0 + Duration::from_millis(2_999)
        ));
        assert!(should_emit_clip_file_toast(
            &mut last,
            "vibe_clip_file_too_many_temp",
            t0 + Duration::from_secs(3)
        ));

        // A distinct error key surfaces immediately without waiting for the previous key's window.
        assert!(should_emit_clip_file_toast(
            &mut last,
            "vibe_clip_file_paste_busy",
            t0 + Duration::from_millis(3_200)
        ));
        assert!(!should_emit_clip_file_toast(
            &mut last,
            "vibe_clip_file_paste_busy",
            t0 + Duration::from_millis(5_000)
        ));
    }

    #[test]
    fn headless_kvm_accepts_incoming_cliprdr_format_list_without_active_flutter_window() {
        // Headless KVM (disable_video == true) accepts FormatList even with no Flutter remote
        // window open (active_flutter_conn_id == 0) or when another video window is focused.
        assert!(should_accept_incoming_cliprdr_format_list(true, 1, 0));
        assert!(should_accept_incoming_cliprdr_format_list(true, 1, 42));

        // Standard multi-window video sessions (disable_video == false) keep exact legacy gating.
        assert!(should_accept_incoming_cliprdr_format_list(false, 7, 7));
        assert!(!should_accept_incoming_cliprdr_format_list(false, 7, 0));
        assert!(!should_accept_incoming_cliprdr_format_list(false, 7, 42));
    }
}

#[cfg(test)]
mod ios_downlink_clipboard_tests {
    use super::*;
    use hbb_common::{
        base64::{engine::general_purpose::STANDARD as BASE64_STANDARD, Engine},
        compress::compress as compress_func,
    };

    fn make_png(extra_len: usize) -> Vec<u8> {
        let mut bytes = Vec::with_capacity(IOS_DOWNLINK_CLIPBOARD_PNG_MAGIC.len() + extra_len);
        bytes.extend_from_slice(IOS_DOWNLINK_CLIPBOARD_PNG_MAGIC);
        bytes.resize(IOS_DOWNLINK_CLIPBOARD_PNG_MAGIC.len() + extra_len, 0x42);
        bytes
    }

    #[test]
    fn parses_text_uncompressed_compressed_and_enforces_bounds() {
        let plain = Clipboard {
            compress: false,
            content: b"hello mac -> ios".to_vec().into(),
            format: ClipboardFormat::Text.into(),
            ..Default::default()
        };
        assert_eq!(
            parse_ios_downlink_clipboard(&plain),
            Some(IosDownlinkClipboard::Text("hello mac -> ios".to_owned()))
        );

        let repeated = "viberemote ".repeat(512);
        let compressed = Clipboard {
            compress: true,
            content: compress_func(repeated.as_bytes()).into(),
            format: ClipboardFormat::Text.into(),
            ..Default::default()
        };
        assert_eq!(
            parse_ios_downlink_clipboard(&compressed),
            Some(IosDownlinkClipboard::Text(repeated))
        );

        // Empty and invalid UTF-8 rejected.
        let empty = Clipboard {
            compress: false,
            content: Vec::new().into(),
            format: ClipboardFormat::Text.into(),
            ..Default::default()
        };
        assert_eq!(parse_ios_downlink_clipboard(&empty), None);

        let bad_utf8 = Clipboard {
            compress: false,
            content: vec![0xff, 0xfe, 0xfd].into(),
            format: ClipboardFormat::Text.into(),
            ..Default::default()
        };
        assert_eq!(parse_ios_downlink_clipboard(&bad_utf8), None);

        // Exact 4 MiB boundary accepted; 4 MiB + 1 rejected (both raw and compressed).
        let exact_limit = vec![b'a'; IOS_DOWNLINK_CLIPBOARD_MAX_TEXT_BYTES];
        let at_limit = Clipboard {
            compress: false,
            content: exact_limit.into(),
            format: ClipboardFormat::Text.into(),
            ..Default::default()
        };
        assert!(matches!(
            parse_ios_downlink_clipboard(&at_limit),
            Some(IosDownlinkClipboard::Text(s)) if s.len() == IOS_DOWNLINK_CLIPBOARD_MAX_TEXT_BYTES
        ));

        let over_limit_raw = vec![b'a'; IOS_DOWNLINK_CLIPBOARD_MAX_TEXT_BYTES + 1];
        let over_raw_cb = Clipboard {
            compress: false,
            content: over_limit_raw.clone().into(),
            format: ClipboardFormat::Text.into(),
            ..Default::default()
        };
        assert_eq!(parse_ios_downlink_clipboard(&over_raw_cb), None);

        let over_compressed_cb = Clipboard {
            compress: true,
            content: compress_func(&over_limit_raw).into(),
            format: ClipboardFormat::Text.into(),
            ..Default::default()
        };
        assert_eq!(parse_ios_downlink_clipboard(&over_compressed_cb), None);
    }

    #[test]
    fn parses_png_validates_magic_and_enforces_12mib_limit() {
        let png = make_png(16);
        let expected_b64 = BASE64_STANDARD.encode(&png);
        let raw_png_cb = Clipboard {
            compress: false,
            content: png.clone().into(),
            format: ClipboardFormat::ImagePng.into(),
            ..Default::default()
        };
        assert_eq!(
            parse_ios_downlink_clipboard(&raw_png_cb),
            Some(IosDownlinkClipboard::ImagePngBase64(expected_b64.clone()))
        );

        let compressed_png_cb = Clipboard {
            compress: true,
            content: compress_func(&png).into(),
            format: ClipboardFormat::ImagePng.into(),
            ..Default::default()
        };
        assert_eq!(
            parse_ios_downlink_clipboard(&compressed_png_cb),
            Some(IosDownlinkClipboard::ImagePngBase64(expected_b64))
        );

        // Invalid magic and truncated (< 8 bytes) rejected.
        let bad_magic = Clipboard {
            compress: false,
            content: b"\xff\xd8\xff\xe0jpegdata".to_vec().into(),
            format: ClipboardFormat::ImagePng.into(),
            ..Default::default()
        };
        assert_eq!(parse_ios_downlink_clipboard(&bad_magic), None);

        let truncated = Clipboard {
            compress: false,
            content: b"\x89PNG\r\n".to_vec().into(),
            format: ClipboardFormat::ImagePng.into(),
            ..Default::default()
        };
        assert_eq!(parse_ios_downlink_clipboard(&truncated), None);

        // Exact 12 MiB accepted; 12 MiB + 1 rejected.
        let exact_png = make_png(
            IOS_DOWNLINK_CLIPBOARD_MAX_PNG_BYTES - IOS_DOWNLINK_CLIPBOARD_PNG_MAGIC.len(),
        );
        let exact_png_cb = Clipboard {
            compress: false,
            content: exact_png.into(),
            format: ClipboardFormat::ImagePng.into(),
            ..Default::default()
        };
        assert!(matches!(
            parse_ios_downlink_clipboard(&exact_png_cb),
            Some(IosDownlinkClipboard::ImagePngBase64(_))
        ));

        let oversized_png = make_png(
            IOS_DOWNLINK_CLIPBOARD_MAX_PNG_BYTES - IOS_DOWNLINK_CLIPBOARD_PNG_MAGIC.len() + 1,
        );
        let oversized_png_cb = Clipboard {
            compress: false,
            content: oversized_png.into(),
            format: ClipboardFormat::ImagePng.into(),
            ..Default::default()
        };
        assert_eq!(parse_ios_downlink_clipboard(&oversized_png_cb), None);

        // Unsupported formats ignored cleanly.
        let html_cb = Clipboard {
            compress: false,
            content: b"<b>hi</b>".to_vec().into(),
            format: ClipboardFormat::Html.into(),
            ..Default::default()
        };
        assert_eq!(parse_ios_downlink_clipboard(&html_cb), None);
    }

    #[test]
    fn multi_clipboards_prefers_non_empty_text_and_falls_back_to_png_for_image_copies() {
        let png = make_png(8);
        let png_b64 = BASE64_STANDARD.encode(&png);

        // Rich copy with both non-empty Text and ImagePng -> Text wins.
        let text_and_png = MultiClipboards {
            clipboards: vec![
                Clipboard {
                    compress: false,
                    content: png.clone().into(),
                    format: ClipboardFormat::ImagePng.into(),
                    ..Default::default()
                },
                Clipboard {
                    compress: false,
                    content: b"copied paragraph".to_vec().into(),
                    format: ClipboardFormat::Text.into(),
                    ..Default::default()
                },
            ],
            ..Default::default()
        };
        assert_eq!(
            parse_ios_downlink_multi_clipboards(&text_and_png),
            Some(IosDownlinkClipboard::Text("copied paragraph".to_owned()))
        );

        // Pure image copy with empty Text alongside ImagePng -> ImagePng wins.
        let empty_text_and_png = MultiClipboards {
            clipboards: vec![
                Clipboard {
                    compress: false,
                    content: Vec::new().into(),
                    format: ClipboardFormat::Text.into(),
                    ..Default::default()
                },
                Clipboard {
                    compress: false,
                    content: png.clone().into(),
                    format: ClipboardFormat::ImagePng.into(),
                    ..Default::default()
                },
            ],
            ..Default::default()
        };
        assert_eq!(
            parse_ios_downlink_multi_clipboards(&empty_text_and_png),
            Some(IosDownlinkClipboard::ImagePngBase64(png_b64.clone()))
        );

        // Pure ImagePng without Text -> ImagePng extracted.
        let png_only = MultiClipboards {
            clipboards: vec![Clipboard {
                compress: false,
                content: png.clone().into(),
                format: ClipboardFormat::ImagePng.into(),
                ..Default::default()
            }],
            ..Default::default()
        };
        assert_eq!(
            parse_ios_downlink_multi_clipboards(&png_only),
            Some(IosDownlinkClipboard::ImagePngBase64(png_b64))
        );

        // Oversized non-empty Text + secondary PNG icon -> must NOT fall back to icon.
        let oversized_text_and_png = MultiClipboards {
            clipboards: vec![
                Clipboard {
                    compress: false,
                    content: vec![b'x'; IOS_DOWNLINK_CLIPBOARD_MAX_TEXT_BYTES + 1].into(),
                    format: ClipboardFormat::Text.into(),
                    ..Default::default()
                },
                Clipboard {
                    compress: false,
                    content: png.into(),
                    format: ClipboardFormat::ImagePng.into(),
                    ..Default::default()
                },
            ],
            ..Default::default()
        };
        assert_eq!(parse_ios_downlink_multi_clipboards(&oversized_text_and_png), None);
    }
}

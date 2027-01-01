// 24FPS (actually 23.976FPS) is what video professionals ages ago determined to be the
// slowest playback rate that still looks smooth enough to feel real.
// Our eyes can see a slight difference and even though 30FPS actually shows
// more information and is more realistic.
// 60FPS is commonly used in game, teamviewer 12 support this for video editing user.

// how to capture with mouse cursor:
// https://docs.microsoft.com/zh-cn/windows/win32/direct3ddxgi/desktop-dup-api?redirectedfrom=MSDN

// RECORD: The following Project has implemented audio capture, hardware codec and mouse cursor drawn.
// https://github.com/PHZ76/DesktopSharing

// dxgi memory leak issue
// https://stackoverflow.com/questions/47801238/memory-leak-in-creating-direct2d-device
// but per my test, it is more related to AcquireNextFrame,
// https://forums.developer.nvidia.com/t/dxgi-outputduplication-memory-leak-when-using-nv-but-not-amd-drivers/108582

// to-do:
// https://slhck.info/video/2017/03/01/rate-control.html

use super::{display_service::check_display_changed, service::ServiceTmpl, video_qos::VideoQoS, *};
pub use video_qos::vibe_decouple_capture_send_enabled;
#[cfg(target_os = "linux")]
use crate::common::SimpleCallOnReturn;
#[cfg(target_os = "linux")]
use crate::platform::linux::is_x11;
use crate::privacy_mode::{get_privacy_mode_conn_id, INVALID_PRIVACY_MODE_CONN_ID};
#[cfg(windows)]
use crate::{
    platform::windows::is_process_consent_running,
    privacy_mode::{is_current_privacy_mode_impl, PRIVACY_MODE_IMPL_WIN_MAG},
    ui_interface::is_installed,
};
use hbb_common::{anyhow::anyhow, config};
#[cfg(feature = "hwcodec")]
use scrap::hwcodec::{HwRamEncoder, HwRamEncoderConfig};
#[cfg(feature = "vram")]
use scrap::vram::{VRamEncoder, VRamEncoderConfig};
#[cfg(not(windows))]
use scrap::Capturer;
use scrap::{
    aom::AomEncoderConfig,
    codec::{Encoder, EncoderCfg},
    record::{Recorder, RecorderContext},
    vpxcodec::{VpxEncoderConfig, VpxVideoCodecId},
    CodecFormat, Display, EncodeInput, TraitCapturer, TraitPixelBuffer,
};
#[cfg(windows)]
use std::io::ErrorKind::ConnectionReset;
#[cfg(windows)]
use std::sync::Once;
use std::{
    collections::HashSet,
    io::ErrorKind::WouldBlock,
    ops::{Deref, DerefMut},
    sync::mpsc::{self, Receiver as MpscReceiver, RecvTimeoutError, Sender as MpscSender},
    time::{self, Duration, Instant},
};

pub const OPTION_REFRESH: &'static str = "refresh";

const MAX_CONSECUTIVE_EMPTY_ENCODES: u32 = 15;

#[derive(Debug)]
struct HandleOneFrameResult {
    frame_result: static_refresh::FrameEncodeResult,
    emitted_frame: bool,
}

impl Deref for HandleOneFrameResult {
    type Target = static_refresh::FrameEncodeResult;

    fn deref(&self) -> &Self::Target {
        &self.frame_result
    }
}

#[derive(Debug, Default)]
struct EmptyEncodeCircuitBreaker {
    consecutive_empty: u32,
}

impl EmptyEncodeCircuitBreaker {
    #[inline]
    fn new() -> Self {
        Self {
            consecutive_empty: 0,
        }
    }

    /// Records the outcome of a live-frame encode attempt.
    /// Returns `true` once consecutive empty outputs reach `MAX_CONSECUTIVE_EMPTY_ENCODES`.
    #[inline]
    fn record(&mut self, emitted_frame: bool) -> bool {
        if emitted_frame {
            self.consecutive_empty = 0;
            false
        } else {
            self.consecutive_empty = self.consecutive_empty.saturating_add(1);
            self.consecutive_empty >= MAX_CONSECUTIVE_EMPTY_ENCODES
        }
    }

    #[inline]
    fn consecutive_empty(&self) -> u32 {
        self.consecutive_empty
    }
}

#[inline]
fn should_switch_on_refresh_result(encoder_warmed_up: bool, emitted_frame: bool) -> bool {
    encoder_warmed_up && !emitted_frame
}

mod static_refresh;

#[cfg(windows)]
const DXGI_RECOVERY_LIMIT: usize = 3;
#[cfg(windows)]
const DXGI_RECOVERY_WINDOW: Duration = Duration::from_secs(10);
#[cfg(windows)]
const DXGI_RECOVERY_FRAME_GRACE: Duration = Duration::from_secs(2);

#[cfg(windows)]
struct DxgiRecoveryState {
    attempts: usize,
    window_started: Option<Instant>,
    restart_pending: bool,
    fallback_pending: bool,
}

#[cfg(windows)]
impl DxgiRecoveryState {
    fn new() -> Self {
        Self {
            attempts: 0,
            window_started: None,
            restart_pending: false,
            fallback_pending: false,
        }
    }

    fn next_attempt(&mut self) -> Option<usize> {
        if self
            .window_started
            .map(|started| started.elapsed() > DXGI_RECOVERY_WINDOW)
            .unwrap_or(true)
        {
            self.attempts = 0;
            self.window_started = Some(Instant::now());
        }
        if self.attempts >= DXGI_RECOVERY_LIMIT {
            self.fallback_pending = true;
            return None;
        }
        self.attempts += 1;
        self.restart_pending = true;
        Some(self.attempts)
    }

    fn take_restart_pending(&mut self) -> bool {
        std::mem::take(&mut self.restart_pending)
    }

    fn take_fallback_pending(&mut self) -> bool {
        std::mem::take(&mut self.fallback_pending)
    }
}

type FrameFetchedNotifierSender = MpscSender<(i32, Option<Instant>)>;
type FrameFetchedNotifierReceiver = Arc<Mutex<MpscReceiver<(i32, Option<Instant>)>>>;

lazy_static::lazy_static! {
    static ref FRAME_FETCHED_NOTIFIERS: Mutex<HashMap<usize, (FrameFetchedNotifierSender, FrameFetchedNotifierReceiver)>> = Mutex::new(HashMap::default());

    // display_idx -> set of conn id.
    // Used to record which connections need to be notified when
    // 1. A new frame is received from a web client.
    //   Because web client does not send the display index in message `VideoReceived`.
    // 2. The client is closing.
    static ref DISPLAY_CONN_IDS: Arc<Mutex<HashMap<usize, HashSet<i32>>>> = Default::default();
    pub static ref VIDEO_QOS: Arc<Mutex<VideoQoS>> = Default::default();
    pub static ref IS_UAC_RUNNING: Arc<Mutex<bool>> = Default::default();
    pub static ref IS_FOREGROUND_WINDOW_ELEVATED: Arc<Mutex<bool>> = Default::default();
    static ref SCREENSHOTS: Mutex<HashMap<(VideoSource, usize), Screenshot>> = Default::default();
}

struct Screenshot {
    sid: String,
    tx: Sender,
    restore_vram: bool,
}

#[inline]
pub fn notify_video_frame_fetched(display_idx: usize, conn_id: i32, frame_tm: Option<Instant>) {
    if let Some(notifier) = FRAME_FETCHED_NOTIFIERS.lock().unwrap().get(&display_idx) {
        notifier.0.send((conn_id, frame_tm)).ok();
    }
}

#[inline]
pub fn notify_video_frame_fetched_by_conn_id(conn_id: i32, frame_tm: Option<Instant>) {
    let vec_display_idx: Vec<usize> = {
        let display_conn_ids = DISPLAY_CONN_IDS.lock().unwrap();
        display_conn_ids
            .iter()
            .filter_map(|(display_idx, conn_ids)| {
                if conn_ids.contains(&conn_id) {
                    Some(*display_idx)
                } else {
                    None
                }
            })
            .collect()
    };
    let notifiers = FRAME_FETCHED_NOTIFIERS.lock().unwrap();
    for display_idx in vec_display_idx {
        if let Some(notifier) = notifiers.get(&display_idx) {
            notifier.0.send((conn_id, frame_tm)).ok();
        }
    }
}

struct VideoFrameController {
    display_idx: usize,
    cur: Instant,
    send_conn_ids: HashSet<i32>,
    registered_in_display_map: bool,
}

impl VideoFrameController {
    fn new(display_idx: usize) -> Self {
        Self {
            display_idx,
            cur: Instant::now(),
            send_conn_ids: HashSet::new(),
            registered_in_display_map: false,
        }
    }

    fn reset(&mut self) {
        self.send_conn_ids.clear();
        self.clear_display_registration();
    }

    fn clear_display_registration(&mut self) {
        if self.registered_in_display_map {
            DISPLAY_CONN_IDS.lock().unwrap().remove(&self.display_idx);
            self.registered_in_display_map = false;
        }
    }

    fn set_send(&mut self, tm: Instant, mut conn_ids: HashSet<i32>) {
        if !conn_ids.is_empty() {
            VIDEO_QOS
                .lock()
                .unwrap()
                .retain_blocking_wait_conn_ids(&mut conn_ids);
        }
        if conn_ids.is_empty() {
            return;
        }
        self.cur = tm;
        self.send_conn_ids = conn_ids;
        DISPLAY_CONN_IDS
            .lock()
            .unwrap()
            .insert(self.display_idx, self.send_conn_ids.clone());
        self.registered_in_display_map = true;

        // Re-check VIDEO_QOS after publishing DISPLAY_CONN_IDS (without holding nested locks)
        // to close the false->true decouple TOCTOU window where connection.rs marks VRV1
        // active and calls notify_video_frame_fetched_by_conn_id before DISPLAY_CONN_IDS
        // records this display.
        let prev_len = self.send_conn_ids.len();
        VIDEO_QOS
            .lock()
            .unwrap()
            .retain_blocking_wait_conn_ids(&mut self.send_conn_ids);
        if self.send_conn_ids.is_empty() {
            self.clear_display_registration();
        } else if self.send_conn_ids.len() != prev_len {
            DISPLAY_CONN_IDS
                .lock()
                .unwrap()
                .insert(self.display_idx, self.send_conn_ids.clone());
        }
    }

    fn try_wait_next(&mut self, fetched_conn_ids: &mut HashSet<i32>, timeout_millis: u64) {
        if self.send_conn_ids.is_empty() {
            return;
        }

        let timeout_dur = Duration::from_millis(timeout_millis);
        let receiver = {
            match FRAME_FETCHED_NOTIFIERS
                .lock()
                .unwrap()
                .get(&self.display_idx)
            {
                Some(notifier) => notifier.1.clone(),
                None => {
                    return;
                }
            }
        };
        let receiver_guard = receiver.lock().unwrap();
        match receiver_guard.recv_timeout(timeout_dur) {
            Err(RecvTimeoutError::Timeout) | Err(RecvTimeoutError::Disconnected) => {}
            Ok((id, instant)) => {
                if let Some(tm) = instant {
                    log::trace!("Channel recv latency: {}", tm.elapsed().as_secs_f32());
                }
                fetched_conn_ids.insert(id);
            }
        }
        while let Ok((id, instant)) = receiver_guard.try_recv() {
            if let Some(tm) = instant {
                log::trace!("Channel recv latency: {}", tm.elapsed().as_secs_f32());
            }
            fetched_conn_ids.insert(id);
        }
    }
}

#[derive(Clone, Copy, Debug, Hash, PartialEq, Eq)]
pub enum VideoSource {
    Monitor,
    Camera,
}

impl VideoSource {
    pub fn service_name_prefix(&self) -> &'static str {
        match self {
            VideoSource::Monitor => "monitor",
            VideoSource::Camera => "camera",
        }
    }

    pub fn is_monitor(&self) -> bool {
        matches!(self, VideoSource::Monitor)
    }

    pub fn is_camera(&self) -> bool {
        matches!(self, VideoSource::Camera)
    }
}

#[derive(Clone)]
pub struct VideoService {
    sp: GenericService,
    idx: usize,
    source: VideoSource,
    #[cfg(windows)]
    dxgi_recovery_state: Arc<Mutex<DxgiRecoveryState>>,
}

impl Deref for VideoService {
    type Target = ServiceTmpl<ConnInner>;

    fn deref(&self) -> &Self::Target {
        &self.sp
    }
}

impl DerefMut for VideoService {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.sp
    }
}

pub fn get_service_name(source: VideoSource, idx: usize) -> String {
    format!("{}{}", source.service_name_prefix(), idx)
}

pub fn new(source: VideoSource, idx: usize) -> GenericService {
    let _ = FRAME_FETCHED_NOTIFIERS
        .lock()
        .unwrap()
        .entry(idx)
        .or_insert_with(|| {
            let (tx, rx) = mpsc::channel();
            (tx, Arc::new(Mutex::new(rx)))
        });
    let vs = VideoService {
        sp: GenericService::new(get_service_name(source, idx), true),
        idx,
        source,
        #[cfg(windows)]
        dxgi_recovery_state: Arc::new(Mutex::new(DxgiRecoveryState::new())),
    };
    GenericService::run(&vs, run);
    vs.sp
}

#[cfg(target_os = "macos")]
fn should_use_macos_vt_encoder(width: usize, height: usize, source: VideoSource) -> bool {
    if !source.is_monitor() || width < 16 || height < 16 || width % 2 != 0 || height % 2 != 0 {
        return false;
    }
    if !scrap::macos_vt::macos_vt_zerocopy_enabled() {
        return false;
    }
    let negotiated = Encoder::negotiated_codec();
    matches!(negotiated, CodecFormat::H264 | CodecFormat::H265)
        && scrap::macos_vt::MacVtEncoder::is_available(negotiated)
}

// Capturer object is expensive, avoiding to create it frequently.
fn create_capturer(
    privacy_mode_id: i32,
    display: Display,
    _current: usize,
    _portable_service_running: bool,
) -> ResultType<Box<dyn TraitCapturer>> {
    #[cfg(not(windows))]
    let c: Option<Box<dyn TraitCapturer>> = None;
    #[cfg(windows)]
    let mut c: Option<Box<dyn TraitCapturer>> = None;
    if privacy_mode_id > 0 {
        #[cfg(windows)]
        {
            // Windows Mode 1 can cover every local monitor with overlay windows,
            // but the legacy magnifier capture backend is still single-monitor
            // constrained. Keep display-switch gating aligned with that backend
            // limit, not just the overlay coverage.
            if let Some(c1) = crate::privacy_mode::win_mag::create_capturer(
                privacy_mode_id,
                display.origin(),
                display.width(),
                display.height(),
            )? {
                c = Some(Box::new(c1));
            }
        }
    }

    match c {
        Some(c1) => return Ok(c1),
        None => {
            #[cfg(windows)]
            {
                log::debug!("Create capturer dxgi|gdi");
                return crate::portable_service::client::create_capturer(
                    _current,
                    display,
                    _portable_service_running,
                );
            }
            #[cfg(target_os = "macos")]
            {
                let output_texture = should_use_macos_vt_encoder(
                    display.width(),
                    display.height(),
                    VideoSource::Monitor,
                );
                log::debug!(
                    "Create capturer from scrap (macos, output_texture={})",
                    output_texture
                );
                return Ok(Box::new(
                    Capturer::new_with_output_texture(display, output_texture)
                        .with_context(|| "Failed to create capturer")?,
                ));
            }
            #[cfg(not(any(windows, target_os = "macos")))]
            {
                log::debug!("Create capturer from scrap");
                return Ok(Box::new(
                    Capturer::new(display).with_context(|| "Failed to create capturer")?,
                ));
            }
        }
    };
}

// This function works on privacy mode. Windows only for now.
pub fn test_create_capturer(
    privacy_mode_id: i32,
    display_idx: usize,
    timeout_millis: u64,
) -> String {
    let test_begin = Instant::now();
    loop {
        let err = match Display::all() {
            Ok(mut displays) => {
                if displays.len() <= display_idx {
                    anyhow!(
                        "Failed to get display {}, the displays' count is {}",
                        display_idx,
                        displays.len()
                    )
                } else {
                    let display = displays.remove(display_idx);
                    match create_capturer(privacy_mode_id, display, display_idx, false) {
                        Ok(_) => return "".to_owned(),
                        Err(e) => e,
                    }
                }
            }
            Err(e) => e.into(),
        };
        if test_begin.elapsed().as_millis() >= timeout_millis as _ {
            return err.to_string();
        }
        std::thread::sleep(Duration::from_millis(300));
    }
}

// Note: This function is extremely expensive, do not call it frequently.
#[cfg(windows)]
fn check_uac_switch(privacy_mode_id: i32, capturer_privacy_mode_id: i32) -> ResultType<()> {
    if capturer_privacy_mode_id != INVALID_PRIVACY_MODE_CONN_ID
        && is_current_privacy_mode_impl(PRIVACY_MODE_IMPL_WIN_MAG)
    {
        if !is_installed() {
            if privacy_mode_id != capturer_privacy_mode_id {
                if !is_process_consent_running()? {
                    bail!("consent.exe is not running");
                }
            }
            if is_process_consent_running()? {
                bail!("consent.exe is running");
            }
        }
    }
    Ok(())
}

pub(super) struct CapturerInfo {
    pub origin: (i32, i32),
    pub width: usize,
    pub height: usize,
    pub ndisplay: usize,
    pub current: usize,
    pub privacy_mode_id: i32,
    pub _capturer_privacy_mode_id: i32,
    pub capturer: Box<dyn TraitCapturer>,
}

impl Deref for CapturerInfo {
    type Target = Box<dyn TraitCapturer>;

    fn deref(&self) -> &Self::Target {
        &self.capturer
    }
}

impl DerefMut for CapturerInfo {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.capturer
    }
}

fn get_capturer_monitor(
    current: usize,
    portable_service_running: bool,
) -> ResultType<CapturerInfo> {
    #[cfg(target_os = "linux")]
    {
        if !is_x11() {
            return super::wayland::get_capturer_for_display(current);
        }
    }

    let mut displays = Display::all()?;
    let ndisplay = displays.len();
    if ndisplay <= current {
        bail!(
            "Failed to get display {}, displays len: {}",
            current,
            ndisplay
        );
    }

    let display = displays.remove(current);

    #[cfg(target_os = "linux")]
    if let Display::X11(inner) = &display {
        if let Err(err) = inner.get_shm_status() {
            log::warn!(
                "MIT-SHM extension not working properly on select X11 server: {:?}",
                err
            );
        }
    }

    let (origin, width, height) = (display.origin(), display.width(), display.height());
    let name = display.name();
    log::debug!(
        "#displays={}, current={}, origin: {:?}, width={}, height={}, cpus={}/{}, name:{}",
        ndisplay,
        current,
        &origin,
        width,
        height,
        num_cpus::get_physical(),
        num_cpus::get(),
        &name,
    );

    let privacy_mode_id = get_privacy_mode_conn_id().unwrap_or(INVALID_PRIVACY_MODE_CONN_ID);
    #[cfg(not(windows))]
    let capturer_privacy_mode_id = privacy_mode_id;
    #[cfg(windows)]
    let mut capturer_privacy_mode_id = privacy_mode_id;
    #[cfg(windows)]
    {
        if capturer_privacy_mode_id != INVALID_PRIVACY_MODE_CONN_ID
            && is_current_privacy_mode_impl(PRIVACY_MODE_IMPL_WIN_MAG)
        {
            if !is_installed() {
                if is_process_consent_running()? {
                    capturer_privacy_mode_id = INVALID_PRIVACY_MODE_CONN_ID;
                }
            }
        }
    }
    log::debug!(
        "Try create capturer with capturer privacy mode id {}",
        capturer_privacy_mode_id,
    );

    if privacy_mode_id != INVALID_PRIVACY_MODE_CONN_ID {
        if privacy_mode_id != capturer_privacy_mode_id {
            log::info!("In privacy mode, but show UAC prompt window for now");
        } else {
            log::info!("In privacy mode, the peer side cannot watch the screen");
        }
    }
    let capturer = create_capturer(
        capturer_privacy_mode_id,
        display,
        current,
        portable_service_running,
    )?;
    Ok(CapturerInfo {
        origin,
        width,
        height,
        ndisplay,
        current,
        privacy_mode_id,
        _capturer_privacy_mode_id: capturer_privacy_mode_id,
        capturer,
    })
}

fn get_capturer_camera(current: usize) -> ResultType<CapturerInfo> {
    let cameras = camera::Cameras::get_sync_cameras();
    let ncamera = cameras.len();
    if ncamera <= current {
        bail!("Failed to get camera {}, cameras len: {}", current, ncamera,);
    }
    let Some(camera) = cameras.get(current) else {
        bail!(
            "Camera of index {} doesn't exist or platform not supported",
            current
        );
    };
    let capturer = camera::Cameras::get_capturer(current)?;
    let (width, height) = (camera.width as usize, camera.height as usize);
    let origin = (camera.x as i32, camera.y as i32);
    let name = &camera.name;
    let privacy_mode_id = get_privacy_mode_conn_id().unwrap_or(INVALID_PRIVACY_MODE_CONN_ID);
    let _capturer_privacy_mode_id = privacy_mode_id;
    log::debug!(
        "#cameras={}, current={}, origin: {:?}, width={}, height={}, cpus={}/{}, name:{}",
        ncamera,
        current,
        &origin,
        width,
        height,
        num_cpus::get_physical(),
        num_cpus::get(),
        name,
    );
    return Ok(CapturerInfo {
        origin,
        width,
        height,
        ndisplay: ncamera,
        current,
        privacy_mode_id,
        _capturer_privacy_mode_id: privacy_mode_id,
        capturer,
    });
}
fn get_capturer(
    source: VideoSource,
    current: usize,
    portable_service_running: bool,
) -> ResultType<CapturerInfo> {
    match source {
        VideoSource::Monitor => get_capturer_monitor(current, portable_service_running),
        VideoSource::Camera => get_capturer_camera(current),
    }
}

fn run(vs: VideoService) -> ResultType<()> {
    let mut _raii = Raii::new(vs.idx, vs.sp.name());
    // Wayland only support one video capturer for now. It is ok to call ensure_inited() here.
    //
    // ensure_inited() is needed because clear() may be called.
    // to-do: wayland ensure_inited should pass current display index.
    // But for now, we do not support multi-screen capture on wayland.
    #[cfg(target_os = "linux")]
    super::wayland::ensure_inited()?;
    #[cfg(target_os = "linux")]
    let _wayland_call_on_ret = {
        // Increment active display count when starting
        let _display_count = super::wayland::increment_active_display_count();

        SimpleCallOnReturn {
            b: true,
            f: Box::new(|| {
                // Decrement active display count and only clear if this was the last display
                let remaining_count = super::wayland::decrement_active_display_count();
                if remaining_count == 0 {
                    super::wayland::clear();
                }
            }),
        }
    };

    #[cfg(windows)]
    let last_portable_service_running = crate::portable_service::client::running();
    #[cfg(not(windows))]
    let last_portable_service_running = false;

    let display_idx = vs.idx;
    #[cfg(windows)]
    let dxgi_recovery_state = vs.dxgi_recovery_state.clone();
    let sp = vs.sp;
    let mut c = get_capturer(vs.source, display_idx, last_portable_service_running)?;
    #[cfg(windows)]
    // ACCESS_LOST marks the next successful capturer creation as a recovery. This timestamp is
    // consumed once and temporarily holds off the normal WouldBlock-to-GDI fallback, giving the
    // replacement DXGI capturer time to produce its first frame. Normal startup is unaffected.
    let dxgi_recovery_started = dxgi_recovery_state
        .lock()
        .unwrap()
        .take_restart_pending()
        .then(Instant::now);
    #[cfg(windows)]
    if dxgi_recovery_state.lock().unwrap().take_fallback_pending() {
        c.set_gdi();
        log::info!("dxgi recovery exhausted, fall back to gdi");
    }
    #[cfg(windows)]
    if !scrap::codec::enable_directx_capture() && !c.is_gdi() {
        log::info!("disable dxgi with option, fall back to gdi");
        c.set_gdi();
    }
    let mut video_qos = VIDEO_QOS.lock().unwrap();
    let mut spf = video_qos.spf();
    let mut quality = video_qos.ratio();
    let record_incoming = config::option2bool(
        "allow-auto-record-incoming",
        &Config::get_option("allow-auto-record-incoming"),
    );
    let client_record = video_qos.record();
    drop(video_qos);
    let (mut encoder, encoder_cfg, codec_format, use_i444, recorder) = match setup_encoder(
        &c,
        sp.name(),
        quality,
        client_record,
        record_incoming,
        last_portable_service_running,
        vs.source,
        display_idx,
    ) {
        Ok(result) => result,
        Err(err) => {
            log::error!("Failed to create encoder: {err:?}, fallback to VP9");
            Encoder::set_fallback(&EncoderCfg::VPX(VpxEncoderConfig {
                width: c.width as _,
                height: c.height as _,
                quality,
                codec: VpxVideoCodecId::VP9,
                keyframe_interval: None,
            }));
            setup_encoder(
                &c,
                sp.name(),
                quality,
                client_record,
                record_incoming,
                last_portable_service_running,
                vs.source,
                display_idx,
            )?
        }
    };
    #[cfg(any(feature = "vram", target_os = "macos"))]
    c.set_output_texture(encoder.input_texture());
    #[cfg(target_os = "android")]
    if vs.source.is_monitor() {
        if let Err(e) = check_change_scale(encoder.is_hardware()) {
            try_broadcast_display_changed(&sp, display_idx, &c, true).ok();
            bail!(e);
        }
    }
    let mut i444_fallback = !use_i444 && Encoder::use_i444(&encoder_cfg);
    let mut last_max_bitrate_kbps = VIDEO_QOS.lock().unwrap().max_bitrate_kbps();
    if last_max_bitrate_kbps.is_some() {
        allow_err!(encoder.set_max_bitrate(last_max_bitrate_kbps));
    }
    let mut last_encoder_fps = VIDEO_QOS.lock().unwrap().fps();
    allow_err!(encoder.set_fps(last_encoder_fps));
    let mut capturer_high_fps = last_encoder_fps > 60;
    if capturer_high_fps {
        c.set_max_fps(120);
    }
    {
        let mut qos = VIDEO_QOS.lock().unwrap();
        qos.store_bitrate(encoder.bitrate());
        qos.set_support_changing_quality(&sp.name(), encoder.support_changing_quality());
        qos.set_display_supports_120fps(&sp.name(), encoder.supports_120fps());
    }
    log::info!("initial quality: {quality:?}");

    if sp.is_option_true(OPTION_REFRESH) {
        sp.set_option_bool(OPTION_REFRESH, false);
    }

    let mut frame_controller = VideoFrameController::new(display_idx);

    let start = time::Instant::now();
    let mut last_check_displays = time::Instant::now();
    #[cfg(windows)]
    let mut try_gdi = 1;
    #[cfg(windows)]
    log::info!("gdi: {}", c.is_gdi());
    #[cfg(windows)]
    start_uac_elevation_check();

    #[cfg(target_os = "linux")]
    let mut would_block_count = 0u32;
    let mut yuv = Vec::new();
    let mut mid_data = Vec::new();
    let mut repeat_encode_counter = 0;
    let repeat_encode_max = 10;
    let mut encode_fail_counter = 0;
    let mut first_frame = true;
    // Set once the encoder emits its first packet; until then it may legitimately return nothing.
    let mut encoder_warmed_up = false;
    let mut empty_encode_breaker = EmptyEncodeCircuitBreaker::new();
    let capture_width = c.width;
    let capture_height = c.height;
    let mut static_refresh = static_refresh::StaticRefresh::new(
        vs.source,
        codec_format,
        &encoder_cfg,
        &sp,
        &recorder,
        display_idx,
        capture_width,
        capture_height,
    );
    let (mut second_instant, mut send_counter) = (Instant::now(), 0);
    let mut capture_ring = crate::vibe_p2p::telemetry::StageRing::<128>::new();
    let mut encode_ring = crate::vibe_p2p::telemetry::StageRing::<128>::new();
    let mut last_telemetry_publish = Instant::now();

    while sp.ok() {
        #[cfg(windows)]
        check_uac_switch(c.privacy_mode_id, c._capturer_privacy_mode_id)?;
        let pending_fps = check_qos(
            &mut encoder,
            &mut quality,
            &mut last_max_bitrate_kbps,
            last_encoder_fps,
            &mut spf,
            client_record,
            &mut send_counter,
            &mut second_instant,
            &sp.name(),
        )?;
        if let Some(next_fps) = pending_fps {
            // Drain any in-flight async frame outside VIDEO_QOS before dropping back to <= 60 fps
            // synchronous encoding so the encoder never discards a referenced HEVC frame mid-GOP.
            if last_encoder_fps > 60 && next_fps <= 60 {
                match encoder.flush_pending() {
                    Ok(mut vf) if vf.union.is_some() => {
                        encoder_warmed_up = true;
                        vf.display = display_idx as _;
                        let mut msg = Message::new();
                        msg.set_video_frame(vf);
                        recorder
                            .lock()
                            .unwrap()
                            .as_mut()
                            .map(|r| r.write_message(&msg, capture_width, capture_height));
                        let send_conn_ids = sp.send_video_frame(msg);
                        static_refresh.on_encoded(!send_conn_ids.is_empty());
                        empty_encode_breaker.record(true);
                        send_counter += 1;
                    }
                    Ok(_) => {}
                    Err(err) => {
                        log::warn!("encoder flush_pending before fps downgrade failed: {err:?}");
                    }
                }
            }
            last_encoder_fps = next_fps;
            allow_err!(encoder.set_fps(next_fps));
        }
        let want_high_fps = last_encoder_fps > 60;
        if want_high_fps != capturer_high_fps {
            c.set_max_fps(if want_high_fps { 120 } else { 60 });
            capturer_high_fps = want_high_fps;
        }
        // On macOS, a refresh here would destroy a hardware encoder that has been fed a frame but
        // not yet produced its first packet, restarting the warm-up forever. Defer until it has;
        // one that never does is still switched away from by max_fail_times in handle_one_frame.
        if sp.is_option_true(OPTION_REFRESH)
            && refresh_allowed(first_frame, encoder_warmed_up, encoder.latency_free())
        {
            if vs.source.is_monitor() {
                try_broadcast_display_changed(&sp, display_idx, &c, true)?;
            }
            if encoder.request_keyframe() {
                sp.set_option_bool(OPTION_REFRESH, false);
                let was_warmed_up = encoder_warmed_up;
                if was_warmed_up {
                    let now = Instant::now();
                    let ms = now.duration_since(start).as_millis() as i64;
                    let result = handle_one_frame(
                        display_idx,
                        &sp,
                        EncodeInput::Repeat,
                        ms,
                        &mut encoder,
                        recorder.clone(),
                        &mut encode_fail_counter,
                        &mut first_frame,
                        &mut encoder_warmed_up,
                        capture_width,
                        capture_height,
                    )?;
                    if let Some(us) = result.encode_us {
                        encode_ring.push_us(us);
                    }
                    if should_switch_on_refresh_result(was_warmed_up, result.emitted_frame) {
                        log::warn!(
                            "in-place keyframe refresh emitted 0 packets; switching capturer/encoder"
                        );
                        bail!("SWITCH");
                    }
                    if !result.frame_result.send_conn_ids.is_empty() {
                        frame_controller.set_send(now, result.frame_result.send_conn_ids);
                    }
                    if result.emitted_frame {
                        empty_encode_breaker.record(true);
                        send_counter += 1;
                    }
                }
                log::debug!("in-place keyframe refresh completed");
            } else {
                log::info!("switch to refresh");
                bail!("SWITCH");
            }
        }
        if codec_format != Encoder::negotiated_codec() {
            log::info!(
                "switch due to codec changed, {:?} -> {:?}",
                codec_format,
                Encoder::negotiated_codec()
            );
            bail!("SWITCH");
        }
        #[cfg(windows)]
        if last_portable_service_running != crate::portable_service::client::running() {
            log::info!("switch due to portable service running changed");
            bail!("SWITCH");
        }
        let want_i444 = Encoder::use_i444(&encoder_cfg);
        if i444_fallback && !want_i444 {
            i444_fallback = false;
        } else if !i444_fallback && want_i444 != use_i444 {
            log::info!("switch due to i444 changed");
            bail!("SWITCH");
        }
        #[cfg(all(windows, feature = "vram"))]
        if c.is_gdi() && encoder.input_texture() {
            log::info!("changed to gdi when using vram");
            VRamEncoder::set_fallback_gdi(sp.name(), true);
            bail!("SWITCH");
        }
        if vs.source.is_monitor() {
            check_privacy_mode_changed(&sp, display_idx, &c)?;
        }
        #[cfg(windows)]
        {
            if crate::platform::windows::desktop_changed()
                && !crate::portable_service::client::running()
            {
                bail!("Desktop changed");
            }
        }
        let now = time::Instant::now();
        if vs.source.is_monitor() && last_check_displays.elapsed().as_millis() > 1000 {
            last_check_displays = now;
            // This check may be redundant, but it is better to be safe.
            // The previous check in `sp.is_option_true(OPTION_REFRESH)` block may be enough.
            try_broadcast_display_changed(&sp, display_idx, &c, false)?;
        }

        frame_controller.reset();

        let time = now - start;
        let ms = (time.as_secs() * 1000 + time.subsec_millis() as u64) as i64;
        let capture_begin = Instant::now();
        let res = match c.frame(spf) {
            Ok(frame) => {
                repeat_encode_counter = 0;
                if frame.valid() {
                    capture_ring.push_duration(capture_begin.elapsed());
                    let screenshot_key = (vs.source, display_idx);
                    let screenshot = SCREENSHOTS.lock().unwrap().remove(&screenshot_key);
                    #[cfg_attr(target_os = "macos", allow(unused_mut))]
                    if let Some(mut screenshot) = screenshot {
                        let restore_vram = screenshot.restore_vram;
                        let (msg, w, h, data) = match &frame {
                            scrap::Frame::PixelBuffer(f) => match get_rgba_from_pixelbuf(f) {
                                Ok(rgba) => ("".to_owned(), f.width(), f.height(), rgba),
                                Err(e) => {
                                    let serr = e.to_string();
                                    log::error!(
                                        "Failed to convert the pix format into rgba, {}",
                                        &serr
                                    );
                                    (format!("Convert pixfmt: {}", serr), 0, 0, vec![])
                                }
                            },
                            scrap::Frame::Texture((surface, _)) => {
                                #[cfg(target_os = "macos")]
                                {
                                    match scrap::nv12_iosurface_to_rgba(
                                        *surface,
                                        capture_width,
                                        capture_height,
                                    ) {
                                        Ok(rgba) => (
                                            "".to_owned(),
                                            capture_width,
                                            capture_height,
                                            rgba,
                                        ),
                                        Err(e) => {
                                            let serr = e.to_string();
                                            log::error!(
                                                "Failed to convert NV12 IOSurface into rgba, {}",
                                                &serr
                                            );
                                            (format!("Convert pixfmt: {}", serr), 0, 0, vec![])
                                        }
                                    }
                                }
                                #[cfg(not(target_os = "macos"))]
                                {
                                    let _ = surface;
                                    if restore_vram {
                                        // Already set one time, just ignore to break infinite loop.
                                        // Though it's unreachable, this branch is kept to avoid infinite loop.
                                        (
                                            "Please change codec and try again.".to_owned(),
                                            0,
                                            0,
                                            vec![],
                                        )
                                    } else {
                                        #[cfg(all(windows, feature = "vram"))]
                                        VRamEncoder::set_not_use(sp.name(), true);
                                        screenshot.restore_vram = true;
                                        SCREENSHOTS
                                            .lock()
                                            .unwrap()
                                            .insert(screenshot_key, screenshot);
                                        _raii.try_vram = false;
                                        bail!("SWITCH");
                                    }
                                }
                            }
                        };
                        std::thread::spawn(move || {
                            handle_screenshot(screenshot, msg, w, h, data);
                        });
                        if restore_vram {
                            bail!("SWITCH");
                        }
                    }

                    #[cfg(target_os = "macos")]
                    if encoder.input_texture() && matches!(&frame, scrap::Frame::PixelBuffer(_)) {
                        log::warn!(
                            "macOS capturer fell back to BGRA while zero-copy VT encoder requires IOSurface; disabling zero-copy encode and switching"
                        );
                        encoder.disable();
                        bail!("SWITCH");
                    }

                    let frame = frame.to(encoder.yuvfmt(), &mut yuv, &mut mid_data)?;
                    static_refresh.on_frame(&frame);
                    let result = handle_one_frame(
                        display_idx,
                        &sp,
                        frame,
                        ms,
                        &mut encoder,
                        recorder.clone(),
                        &mut encode_fail_counter,
                        &mut first_frame,
                        &mut encoder_warmed_up,
                        capture_width,
                        capture_height,
                    )?;
                    if let Some(us) = result.encode_us {
                        encode_ring.push_us(us);
                    }
                    static_refresh.on_frame_encoded(&result);
                    let emitted_frame = result.emitted_frame;
                    if !result.frame_result.send_conn_ids.is_empty() {
                        frame_controller.set_send(now, result.frame_result.send_conn_ids);
                    }
                    if emitted_frame {
                        empty_encode_breaker.record(true);
                        send_counter += 1;
                    } else {
                        let tripped = empty_encode_breaker.record(false);
                        if empty_encode_breaker.consecutive_empty() >= 2 {
                            hbb_common::throttled_log!(
                                Duration::from_secs(5),
                                warn,
                                "encoder emitted 0 packets for live frame (consecutive={}/{})",
                                empty_encode_breaker.consecutive_empty(),
                                MAX_CONSECUTIVE_EMPTY_ENCODES
                            );
                        }
                        if tripped {
                            log::warn!(
                                "encoder emitted 0 packets for {} consecutive live frames; switching encoder",
                                MAX_CONSECUTIVE_EMPTY_ENCODES
                            );
                            bail!("SWITCH");
                        }
                    }
                }
                #[cfg(windows)]
                {
                    #[cfg(feature = "vram")]
                    if try_gdi == 1 && !c.is_gdi() {
                        VRamEncoder::set_fallback_gdi(sp.name(), false);
                    }
                    try_gdi = 0;
                }
                Ok(())
            }
            Err(err) => Err(err),
        };

        match res {
            Err(ref e) if e.kind() == WouldBlock => {
                #[cfg(windows)]
                if dxgi_recovery_started
                    .map(|started| started.elapsed() >= DXGI_RECOVERY_FRAME_GRACE)
                    .unwrap_or(true)
                {
                    if try_gdi > 0 && !c.is_gdi() {
                        if try_gdi > 3 {
                            c.set_gdi();
                            try_gdi = 0;
                            log::info!("No image, fall back to gdi");
                        }
                        try_gdi += 1;
                    }
                }
                #[cfg(target_os = "linux")]
                {
                    would_block_count += 1;
                    if !is_x11() {
                        if would_block_count >= 100 {
                            // to-do: Unknown reason for WouldBlock 100 times (seconds = 100 * 1 / fps)
                            // https://github.com/rustdesk/rustdesk/blob/63e6b2f8ab51743e77a151e2b7ff18816f5fa2fb/libs/scrap/src/common/wayland.rs#L81
                            //
                            // Do not reset the capturer for now, as it will cause the prompt to show every few minutes.
                            // https://github.com/rustdesk/rustdesk/issues/4276
                            //
                            // super::wayland::clear();
                            // bail!("Wayland capturer none 100 times, try restart capture");
                        }
                    }
                }
                match encoder.flush_pending() {
                    Ok(mut vf) if vf.union.is_some() => {
                        encoder_warmed_up = true;
                        vf.display = display_idx as _;
                        let mut msg = Message::new();
                        msg.set_video_frame(vf);
                        recorder
                            .lock()
                            .unwrap()
                            .as_mut()
                            .map(|r| r.write_message(&msg, capture_width, capture_height));
                        let send_conn_ids = sp.send_video_frame(msg);
                        static_refresh.on_encoded(!send_conn_ids.is_empty());
                        frame_controller.set_send(now, send_conn_ids);
                        empty_encode_breaker.record(true);
                        send_counter += 1;
                    }
                    Ok(_) => {}
                    Err(err) => {
                        log::warn!("encoder flush_pending failed: {err:?}");
                    }
                }
                if !encoder.latency_free() && yuv.len() > 0 {
                    // yun.len() > 0 means the frame is not texture.
                    if repeat_encode_counter < repeat_encode_max {
                        repeat_encode_counter += 1;
                        let result = handle_one_frame(
                            display_idx,
                            &sp,
                            EncodeInput::YUV(&yuv),
                            ms,
                            &mut encoder,
                            recorder.clone(),
                            &mut encode_fail_counter,
                            &mut first_frame,
                            &mut encoder_warmed_up,
                            capture_width,
                            capture_height,
                        )?;
                        if let Some(us) = result.encode_us {
                            encode_ring.push_us(us);
                        }
                        let emitted_frame = result.emitted_frame;
                        let send_conn_ids = result.frame_result.send_conn_ids;
                        static_refresh.on_encoded(!send_conn_ids.is_empty());
                        frame_controller.set_send(now, send_conn_ids);
                        if emitted_frame {
                            empty_encode_breaker.record(true);
                            send_counter += 1;
                        }
                    }
                }
                static_refresh.try_encode(
                    &yuv,
                    spf,
                    quality,
                    now,
                    ms,
                    &mut encoder,
                    &mut frame_controller,
                )?;
            }
            Err(err) => {
                #[cfg(windows)]
                // The display-change check can restart capture before error handling below.
                let recovery_attempt = if !c.is_gdi() && err.kind() == ConnectionReset {
                    dxgi_recovery_state.lock().unwrap().next_attempt()
                } else {
                    None
                };
                // This check may be redundant, but it is better to be safe.
                // The previous check in `sp.is_option_true(OPTION_REFRESH)` block may be enough.
                if vs.source.is_monitor() {
                    try_broadcast_display_changed(&sp, display_idx, &c, true)?;
                }

                #[cfg(windows)]
                if !c.is_gdi() {
                    if err.kind() == ConnectionReset {
                        if let Some(attempt) = recovery_attempt {
                            log::debug!(
                                "dxgi access lost, restart capture: attempt {attempt}, error: {err:?}"
                            );
                            bail!("SWITCH");
                        }
                        log::warn!(
                            "dxgi access lost after {DXGI_RECOVERY_LIMIT} restarts in {} seconds, fall back to gdi: {err:?}",
                            DXGI_RECOVERY_WINDOW.as_secs()
                        );
                        dxgi_recovery_state.lock().unwrap().take_fallback_pending();
                    }
                    c.set_gdi();
                    log::info!("dxgi error, fall back to gdi: {:?}", err);
                    continue;
                }
                return Err(err.into());
            }
            _ => {
                #[cfg(target_os = "linux")]
                {
                    would_block_count = 0;
                }
            }
        }

        if !frame_controller.send_conn_ids.is_empty() {
            let mut fetched_conn_ids = HashSet::new();
            let timeout_millis = 3_000u64;
            let wait_begin = Instant::now();
            while wait_begin.elapsed().as_millis() < timeout_millis as _ {
                if vs.source.is_monitor() {
                    check_privacy_mode_changed(&sp, display_idx, &c)?;
                }
                frame_controller.try_wait_next(&mut fetched_conn_ids, 300);
                // break if all connections have received current frame
                if fetched_conn_ids.len() >= frame_controller.send_conn_ids.len() {
                    break;
                }
            }
            frame_controller.clear_display_registration();
        }

        if vs.source.is_monitor() && last_telemetry_publish.elapsed() >= Duration::from_millis(500) {
            last_telemetry_publish = Instant::now();
            if !capture_ring.is_empty() || !encode_ring.is_empty() {
                let capture = capture_ring.take_p50_p95_us();
                let encode = encode_ring.take_p50_p95_us();
                crate::vibe_p2p::telemetry::publish_server_display_stages(
                    display_idx,
                    crate::vibe_p2p::telemetry::ServerDisplayStageSummary {
                        capture_wait_p50_us: capture.map(|(p50, _)| p50),
                        capture_wait_p95_us: capture.map(|(_, p95)| p95),
                        encode_p50_us: encode.map(|(p50, _)| p50),
                        encode_p95_us: encode.map(|(_, p95)| p95),
                        published_at: last_telemetry_publish,
                    },
                );
            }
        }

        let elapsed = now.elapsed();
        // may need to enable frame(timeout)
        log::trace!("{:?} {:?}", time::Instant::now(), elapsed);
        if elapsed < spf {
            std::thread::sleep(spf - elapsed);
        }
    }

    Ok(())
}

struct Raii {
    display_idx: usize,
    name: String,
    try_vram: bool,
}

impl Raii {
    fn new(display_idx: usize, name: String) -> Self {
        log::info!("new video service: {}", name);
        VIDEO_QOS.lock().unwrap().new_display(name.clone());
        Raii {
            display_idx,
            name,
            try_vram: true,
        }
    }
}

impl Drop for Raii {
    fn drop(&mut self) {
        log::info!("stop video service: {}", self.name);
        #[cfg(feature = "vram")]
        if self.try_vram {
            VRamEncoder::set_not_use(self.name.clone(), false);
        }
        #[cfg(feature = "vram")]
        Encoder::update(scrap::codec::EncodingUpdate::Check);
        VIDEO_QOS.lock().unwrap().remove_display(&self.name);
        DISPLAY_CONN_IDS.lock().unwrap().remove(&self.display_idx);
    }
}

fn setup_encoder(
    c: &CapturerInfo,
    name: String,
    quality: f32,
    client_record: bool,
    record_incoming: bool,
    last_portable_service_running: bool,
    source: VideoSource,
    display_idx: usize,
) -> ResultType<(
    Encoder,
    EncoderCfg,
    CodecFormat,
    bool,
    Arc<Mutex<Option<Recorder>>>,
)> {
    let encoder_cfg = get_encoder_config(
        &c,
        name.to_string(),
        quality,
        client_record || record_incoming,
        last_portable_service_running,
        source,
    );
    Encoder::set_fallback(&encoder_cfg);
    let codec_format = Encoder::negotiated_codec();
    let recorder = get_recorder(record_incoming, display_idx, source == VideoSource::Camera);
    let use_i444 = Encoder::use_i444(&encoder_cfg);
    let (encoder, use_i444) = match Encoder::new(encoder_cfg.clone(), use_i444) {
        Ok(encoder) => (encoder, use_i444),
        Err(err) if use_i444 => {
            log::warn!("Failed to create i444 encoder ({err:?}), falling back to 4:2:0");
            (Encoder::new(encoder_cfg.clone(), false)?, false)
        }
        Err(err) => return Err(err),
    };
    Ok((encoder, encoder_cfg, codec_format, use_i444, recorder))
}

fn get_encoder_config(
    c: &CapturerInfo,
    _name: String,
    quality: f32,
    record: bool,
    _portable_service: bool,
    _source: VideoSource,
) -> EncoderCfg {
    #[cfg(all(windows, feature = "vram"))]
    if _portable_service || c.is_gdi() || _source == VideoSource::Camera {
        log::info!("gdi:{}, portable:{}", c.is_gdi(), _portable_service);
        VRamEncoder::set_not_use(_name, true);
    }
    #[cfg(feature = "vram")]
    Encoder::update(scrap::codec::EncodingUpdate::Check);
    // https://www.wowza.com/community/t/the-correct-keyframe-interval-in-obs-studio/95162
    let keyframe_interval = if record { Some(240) } else { None };
    let negotiated_codec = Encoder::negotiated_codec();
    match negotiated_codec {
        CodecFormat::H264 | CodecFormat::H265 => {
            #[cfg(target_os = "macos")]
            if should_use_macos_vt_encoder(c.width, c.height, _source) {
                return EncoderCfg::MacVt(scrap::macos_vt::MacVtEncoderConfig {
                    format: negotiated_codec,
                    width: c.width,
                    height: c.height,
                    quality,
                    keyframe_interval,
                });
            }
            #[cfg(feature = "vram")]
            if let Some(feature) = VRamEncoder::try_get(&c.device(), negotiated_codec) {
                return EncoderCfg::VRAM(VRamEncoderConfig {
                    device: c.device(),
                    width: c.width,
                    height: c.height,
                    quality,
                    feature,
                    keyframe_interval,
                });
            }
            #[cfg(feature = "hwcodec")]
            if let Some(hw) = HwRamEncoder::try_get(negotiated_codec) {
                return EncoderCfg::HWRAM(HwRamEncoderConfig {
                    name: hw.name,
                    mc_name: hw.mc_name,
                    width: c.width,
                    height: c.height,
                    quality,
                    keyframe_interval,
                });
            }
            EncoderCfg::VPX(VpxEncoderConfig {
                width: c.width as _,
                height: c.height as _,
                quality,
                codec: VpxVideoCodecId::VP9,
                keyframe_interval,
            })
        }
        format @ (CodecFormat::VP8 | CodecFormat::VP9) => EncoderCfg::VPX(VpxEncoderConfig {
            width: c.width as _,
            height: c.height as _,
            quality,
            codec: if format == CodecFormat::VP8 {
                VpxVideoCodecId::VP8
            } else {
                VpxVideoCodecId::VP9
            },
            keyframe_interval,
        }),
        CodecFormat::AV1 => EncoderCfg::AOM(AomEncoderConfig {
            width: c.width as _,
            height: c.height as _,
            quality,
            keyframe_interval,
        }),
        _ => EncoderCfg::VPX(VpxEncoderConfig {
            width: c.width as _,
            height: c.height as _,
            quality,
            codec: VpxVideoCodecId::VP9,
            keyframe_interval,
        }),
    }
}

fn get_recorder(
    record_incoming: bool,
    display_idx: usize,
    camera: bool,
) -> Arc<Mutex<Option<Recorder>>> {
    #[cfg(windows)]
    let root = crate::platform::is_root();
    #[cfg(not(windows))]
    let root = false;
    let recorder = if record_incoming {
        use crate::hbbs_http::record_upload;

        let tx = if record_upload::is_enable() {
            let (tx, rx) = std::sync::mpsc::channel();
            record_upload::run(rx);
            Some(tx)
        } else {
            None
        };
        Recorder::new(RecorderContext {
            server: true,
            id: Config::get_id(),
            dir: crate::ui_interface::video_save_directory(root),
            display_idx,
            camera,
            tx,
        })
        .map_or(Default::default(), |r| Arc::new(Mutex::new(Some(r))))
    } else {
        Default::default()
    };

    recorder
}

#[cfg(target_os = "android")]
fn check_change_scale(hardware: bool) -> ResultType<()> {
    use base::config::keys::OPTION_ENABLE_ANDROID_SOFTWARE_ENCODING_HALF_SCALE as SCALE_SOFT;

    // isStart flag is set at the end of startCapture() in Android, wait it to be set.
    let n = 60; // 3s
    for i in 0..n {
        if scrap::is_start() == Some(true) {
            log::info!("start flag is set");
            break;
        }
        log::info!("wait for start, {i}");
        std::thread::sleep(Duration::from_millis(50));
        if i == n - 1 {
            log::error!("wait for start timeout");
        }
    }
    let screen_size = scrap::screen_size();
    let scale_soft = hbb_common::config::option2bool(SCALE_SOFT, &Config::get_option(SCALE_SOFT));
    let half_scale = !hardware && scale_soft;
    log::info!("hardware: {hardware}, scale_soft: {scale_soft}, screen_size: {screen_size:?}",);
    scrap::android::call_main_service_set_by_name(
        "half_scale",
        Some(half_scale.to_string().as_str()),
        None,
    )
    .ok();
    let old_scale = screen_size.2;
    let new_scale = scrap::screen_size().2;
    log::info!("old_scale: {old_scale}, new_scale: {new_scale}");
    if old_scale != new_scale {
        log::info!("switch due to scale changed, {old_scale} -> {new_scale}");
        // switch is not a must, but it is better to do so.
        bail!("SWITCH");
    }
    Ok(())
}

fn check_privacy_mode_changed(
    sp: &GenericService,
    display_idx: usize,
    ci: &CapturerInfo,
) -> ResultType<()> {
    let privacy_mode_id_2 = get_privacy_mode_conn_id().unwrap_or(INVALID_PRIVACY_MODE_CONN_ID);
    if ci.privacy_mode_id != privacy_mode_id_2 {
        if privacy_mode_id_2 != INVALID_PRIVACY_MODE_CONN_ID {
            let msg_out = crate::common::make_privacy_mode_msg(
                back_notification::PrivacyModeState::PrvOnByOther,
                "".to_owned(),
            );
            sp.send_to_others(msg_out, privacy_mode_id_2);
        }
        log::info!("switch due to privacy mode changed");
        try_broadcast_display_changed(&sp, display_idx, ci, true).ok();
        bail!("SWITCH");
    }
    Ok(())
}

#[inline]
fn refresh_allowed(unfed: bool, warmed_up: bool, latency_free: bool) -> bool {
    // Only VideoToolbox has been seen to need this; other platforms keep refreshing as before.
    !cfg!(target_os = "macos") || unfed || warmed_up || latency_free
}

#[inline]
fn handle_one_frame(
    display: usize,
    sp: &GenericService,
    frame: EncodeInput,
    ms: i64,
    encoder: &mut Encoder,
    recorder: Arc<Mutex<Option<Recorder>>>,
    encode_fail_counter: &mut usize,
    first_frame: &mut bool,
    encoder_warmed_up: &mut bool,
    width: usize,
    height: usize,
) -> ResultType<HandleOneFrameResult> {
    sp.snapshot(|sps| {
        // so that new sub and old sub share the same encoder after switch
        if sps.has_subscribes() {
            log::info!("switch due to new subscriber");
            bail!("SWITCH");
        }
        Ok(())
    })?;

    let mut send_conn_ids: HashSet<i32> = Default::default();
    let mut vpx_no_output = false;
    let mut encode_us = None;
    let mut emitted_frame = false;
    let first = *first_frame;
    *first_frame = false;
    let encode_begin = Instant::now();
    match encoder.encode_to_message(frame, ms) {
        Ok(mut vf) => {
            *encode_fail_counter = 0;
            if vf.union.is_none() {
                return Ok(HandleOneFrameResult {
                    frame_result: static_refresh::FrameEncodeResult {
                        send_conn_ids,
                        vpx_no_output: false,
                        encode_us: None,
                    },
                    emitted_frame: false,
                });
            }
            encode_us = Some(crate::vibe_p2p::telemetry::duration_to_us(
                encode_begin.elapsed(),
            ));
            *encoder_warmed_up = true;
            emitted_frame = true;
            vf.display = display as _;
            let mut msg = Message::new();
            msg.set_video_frame(vf);
            recorder
                .lock()
                .unwrap()
                .as_mut()
                .map(|r| r.write_message(&msg, width, height));
            send_conn_ids = sp.send_video_frame(msg);
        }
        Err(e) => {
            vpx_no_output = e.is::<scrap::VpxNoOutput>();
            *encode_fail_counter += 1;
            // Encoding errors are not frequent except on Android
            if !cfg!(target_os = "android") {
                log::error!("encode fail: {e:?}, times: {}", *encode_fail_counter,);
            }
            let max_fail_times = if cfg!(target_os = "android") && encoder.is_hardware() {
                9
            } else {
                3
            };
            let repeat = !encoder.latency_free();
            // repeat encoders can reach max_fail_times on the first frame
            if (first && !repeat) || *encode_fail_counter >= max_fail_times {
                *encode_fail_counter = 0;
                if encoder.is_hardware() {
                    encoder.disable();
                    log::error!("switch due to encoding fails, first frame: {first}, error: {e:?}");
                    bail!("SWITCH");
                }
            }
            match e.to_string().as_str() {
                scrap::codec::ENCODE_NEED_SWITCH => {
                    encoder.disable();
                    log::error!("switch due to encoder need switch");
                    bail!("SWITCH");
                }
                _ => {}
            }
        }
    }
    Ok(HandleOneFrameResult {
        frame_result: static_refresh::FrameEncodeResult {
            send_conn_ids,
            vpx_no_output,
            encode_us,
        },
        emitted_frame,
    })
}

#[inline]
pub fn refresh() {
    #[cfg(target_os = "android")]
    Display::refresh_size();
}

#[cfg(windows)]
fn start_uac_elevation_check() {
    static START: Once = Once::new();
    START.call_once(|| {
        if !crate::platform::is_installed() && !crate::platform::is_root() {
            std::thread::spawn(|| loop {
                std::thread::sleep(std::time::Duration::from_secs(1));
                if let Ok(uac) = is_process_consent_running() {
                    *IS_UAC_RUNNING.lock().unwrap() = uac;
                }
                if !crate::platform::is_elevated(None).unwrap_or(false) {
                    if let Ok(elevated) = crate::platform::is_foreground_window_elevated() {
                        *IS_FOREGROUND_WINDOW_ELEVATED.lock().unwrap() = elevated;
                    }
                }
            });
        }
    });
}

#[inline]
fn try_broadcast_display_changed(
    sp: &GenericService,
    display_idx: usize,
    cap: &CapturerInfo,
    refresh: bool,
) -> ResultType<()> {
    if refresh {
        // Get display information immediately.
        crate::display_service::check_displays_changed().ok();
    }
    if let Some(display) = check_display_changed(
        cap.ndisplay,
        cap.current,
        (cap.origin.0, cap.origin.1, cap.width, cap.height),
    ) {
        log::info!("Display {} changed", display);
        if let Some(msg_out) =
            make_display_changed_msg(display_idx, Some(display), VideoSource::Monitor)
        {
            let msg_out = Arc::new(msg_out);
            sp.send_shared(msg_out.clone());
            // switch display may occur before the first video frame, add snapshot to send to new subscribers
            sp.snapshot(move |sps| {
                sps.send_shared(msg_out.clone());
                Ok(())
            })?;
            bail!("SWITCH");
        }
    }
    Ok(())
}

pub fn make_display_changed_msg(
    display_idx: usize,
    opt_display: Option<DisplayInfo>,
    source: VideoSource,
) -> Option<Message> {
    let display = match opt_display {
        Some(d) => d,
        None => match source {
            VideoSource::Monitor => display_service::get_display_info(display_idx)?,
            VideoSource::Camera => camera::Cameras::get_sync_cameras()
                .get(display_idx)?
                .clone(),
        },
    };
    let mut misc = Misc::new();
    misc.set_switch_display(SwitchDisplay {
        display: display_idx as _,
        x: display.x,
        y: display.y,
        width: display.width,
        height: display.height,
        cursor_embedded: match source {
            VideoSource::Monitor => display_service::capture_cursor_embedded(),
            VideoSource::Camera => false,
        },
        #[cfg(not(target_os = "android"))]
        resolutions: Some(SupportedResolutions {
            resolutions: match source {
                VideoSource::Monitor => {
                    if display.name.is_empty() {
                        vec![]
                    } else {
                        crate::platform::resolutions(&display.name)
                    }
                }
                VideoSource::Camera => camera::Cameras::get_camera_resolution(display_idx)
                    .ok()
                    .into_iter()
                    .collect(),
            },
            ..SupportedResolutions::default()
        })
        .into(),
        original_resolution: display.original_resolution,
        ..Default::default()
    });
    let mut msg_out = Message::new();
    msg_out.set_misc(misc);
    Some(msg_out)
}

#[inline]
fn should_sync_encoder_fps(applied_fps: u32, current_fps: u32) -> bool {
    if current_fps == applied_fps {
        return false;
    }
    if (applied_fps > 60) != (current_fps > 60) {
        return true;
    }
    let diff = current_fps.abs_diff(applied_fps);
    diff >= 5 || (applied_fps > 0 && diff.saturating_mul(5) >= applied_fps)
}

fn check_qos(
    encoder: &mut Encoder,
    ratio: &mut f32,
    max_bitrate_kbps: &mut Option<u32>,
    last_encoder_fps: u32,
    spf: &mut Duration,
    client_record: bool,
    send_counter: &mut usize,
    second_instant: &mut Instant,
    name: &str,
) -> ResultType<Option<u32>> {
    let mut video_qos = VIDEO_QOS.lock().unwrap();
    *spf = video_qos.spf();
    let current_fps = video_qos.fps();
    let pending_fps = if should_sync_encoder_fps(last_encoder_fps, current_fps) {
        Some(current_fps)
    } else {
        None
    };
    if *ratio != video_qos.ratio() {
        *ratio = video_qos.ratio();
        if encoder.support_changing_quality() {
            allow_err!(encoder.set_quality(*ratio));
            video_qos.store_bitrate(encoder.bitrate());
        } else {
            // Now only vaapi doesn't support changing quality
            if !video_qos.in_vbr_state() && !video_qos.latest_quality().is_custom() {
                log::info!("switch to change quality");
                bail!("SWITCH");
            }
        }
    }
    if *max_bitrate_kbps != video_qos.max_bitrate_kbps() {
        *max_bitrate_kbps = video_qos.max_bitrate_kbps();
        if encoder.support_changing_quality() {
            allow_err!(encoder.set_max_bitrate(*max_bitrate_kbps));
            video_qos.store_bitrate(encoder.bitrate());
        }
    }
    if client_record != video_qos.record() {
        log::info!("switch due to record changed");
        bail!("SWITCH");
    }
    if second_instant.elapsed() > Duration::from_secs(1) {
        *second_instant = Instant::now();
        video_qos.update_display_data(&name, *send_counter);
        *send_counter = 0;
    }
    drop(video_qos);
    Ok(pending_fps)
}

pub fn set_take_screenshot(source: VideoSource, display_idx: usize, sid: String, tx: Sender) {
    SCREENSHOTS.lock().unwrap().insert(
        (source, display_idx),
        Screenshot {
            sid,
            tx,
            restore_vram: false,
        },
    );
}

// We need to this function, because the `stride` may be larger than `width * 4`.
fn get_rgba_from_pixelbuf<'a>(pixbuf: &scrap::PixelBuffer<'a>) -> ResultType<Vec<u8>> {
    let w = pixbuf.width();
    let h = pixbuf.height();
    let stride = pixbuf.stride();
    let Some(s) = stride.get(0) else {
        bail!("Invalid pixel buf stride.")
    };

    if *s == w * 4 {
        let mut rgba = vec![];
        scrap::convert(pixbuf, scrap::Pixfmt::RGBA, &mut rgba)?;
        Ok(rgba)
    } else {
        let bgra = pixbuf.data();
        let mut bit_flipped = Vec::with_capacity(w * h * 4);
        for y in 0..h {
            for x in 0..w {
                let i = s * y + 4 * x;
                bit_flipped.extend_from_slice(&[bgra[i + 2], bgra[i + 1], bgra[i], bgra[i + 3]]);
            }
        }
        Ok(bit_flipped)
    }
}

fn handle_screenshot(screenshot: Screenshot, msg: String, w: usize, h: usize, data: Vec<u8>) {
    let mut response = ScreenshotResponse::new();
    response.sid = screenshot.sid;
    if msg.is_empty() {
        if data.is_empty() {
            response.msg = "Failed to take screenshot, please try again later.".to_owned();
        } else {
            fn encode_png(width: usize, height: usize, rgba: Vec<u8>) -> ResultType<Vec<u8>> {
                let mut png = Vec::new();
                let mut encoder =
                    repng::Options::smallest(width as _, height as _).build(&mut png)?;
                encoder.write(&rgba)?;
                encoder.finish()?;
                Ok(png)
            }
            match encode_png(w as _, h as _, data) {
                Ok(png) => {
                    response.data = png.into();
                }
                Err(e) => {
                    response.msg = format!("Error encoding png: {}", e);
                }
            }
        }
    } else {
        response.msg = msg;
    }
    let mut msg_out = Message::new();
    msg_out.set_screenshot_response(response);
    if let Err(e) = screenshot
        .tx
        .send((hbb_common::tokio::time::Instant::now(), Arc::new(msg_out)))
    {
        log::error!("Failed to send screenshot, {}", e);
    }
}

#[cfg(test)]
mod tests {
    use super::{
        notify_video_frame_fetched, refresh_allowed, should_switch_on_refresh_result,
        should_sync_encoder_fps, EmptyEncodeCircuitBreaker, VideoFrameController,
        FRAME_FETCHED_NOTIFIERS, MAX_CONSECUTIVE_EMPTY_ENCODES,
    };
    use std::{
        collections::HashSet,
        sync::{mpsc, Arc, Mutex},
        thread,
        time::{Duration, Instant},
    };

    #[test]
    fn refresh_waits_for_hw_encoder_warmup() {
        // Deferred on macOS only; everywhere else a refresh is always allowed.
        assert_eq!(
            refresh_allowed(false, false, false),
            !cfg!(target_os = "macos")
        );
        assert!(refresh_allowed(false, true, false));
        assert!(refresh_allowed(false, false, true));
        // Nothing fed yet: no warm-up to lose, and a refresh can restart a stalled capturer.
        assert!(refresh_allowed(true, false, false));
    }

    #[test]
    fn try_wait_next_runs_without_nested_tokio_runtime_and_drains_promptly() {
        let display_idx = 98_765usize;
        {
            let (tx, rx) = mpsc::channel();
            FRAME_FETCHED_NOTIFIERS
                .lock()
                .unwrap()
                .insert(display_idx, (tx, Arc::new(Mutex::new(rx))));
        }

        // Calling inside an active Tokio runtime would panic if try_wait_next still created
        // a nested #[tokio::main] current_thread runtime per frame.
        let rt = hbb_common::tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async {
            let mut ctrl = VideoFrameController::new(display_idx);
            let mut send_ids = HashSet::new();
            send_ids.insert(101);
            send_ids.insert(202);
            ctrl.set_send(Instant::now(), send_ids);

            let sender = thread::spawn(move || {
                thread::sleep(Duration::from_millis(8));
                notify_video_frame_fetched(display_idx, 101, Some(Instant::now()));
                notify_video_frame_fetched(display_idx, 202, Some(Instant::now()));
            });

            let mut fetched = HashSet::new();
            let started = Instant::now();
            ctrl.try_wait_next(&mut fetched, 300);
            let elapsed = started.elapsed();
            sender.join().unwrap();

            assert!(fetched.contains(&101));
            assert!(
                elapsed < Duration::from_millis(150),
                "expected prompt wakeup on mpsc notification, took {:?}",
                elapsed
            );
            if !fetched.contains(&202) {
                ctrl.try_wait_next(&mut fetched, 100);
            }
            assert!(fetched.contains(&202));
        });

        FRAME_FETCHED_NOTIFIERS.lock().unwrap().remove(&display_idx);
    }

    #[test]
    fn should_sync_encoder_fps_tracks_significant_changes_without_jitter() {
        assert!(!should_sync_encoder_fps(30, 30));
        assert!(!should_sync_encoder_fps(30, 32));
        assert!(should_sync_encoder_fps(30, 60));
        assert!(should_sync_encoder_fps(60, 45));
        assert!(should_sync_encoder_fps(30, 24));
        // Crossing the 60 fps ProMotion boundary always syncs immediately.
        assert!(should_sync_encoder_fps(60, 61));
        assert!(should_sync_encoder_fps(61, 60));
        // Low-fps relative threshold (>=20%) also triggers promptly.
        assert!(should_sync_encoder_fps(10, 8));
        assert!(!should_sync_encoder_fps(10, 9));
    }

    #[test]
    fn frame_controller_decouples_vrv1_subscribers_and_skips_display_map_lock() {
        let display_idx = 98_766usize;
        let conn_vrv1 = 88_001i32;
        let conn_tcp = 88_002i32;
        {
            let mut qos = super::VIDEO_QOS.lock().unwrap();
            qos.on_connection_open(conn_vrv1);
            qos.user_video_ack_required(conn_vrv1, false);
            qos.user_vrv1_link_state(conn_vrv1, true, Some(10), Some(25_000));
            qos.on_connection_open(conn_tcp);
            qos.user_video_ack_required(conn_tcp, false);
            qos.user_vrv1_link_state(conn_tcp, false, None, None);
        }

        // Pure VRV1 decoupled subscriber -> send_conn_ids stays empty and DISPLAY_CONN_IDS untouched.
        let mut ctrl = VideoFrameController::new(display_idx);
        let vrv1_only: HashSet<i32> = [conn_vrv1].into_iter().collect();
        ctrl.set_send(Instant::now(), vrv1_only);
        assert!(ctrl.send_conn_ids.is_empty());
        assert!(
            !super::DISPLAY_CONN_IDS
                .lock()
                .unwrap()
                .contains_key(&display_idx),
            "decoupled VRV1 frame must skip DISPLAY_CONN_IDS registration"
        );

        // Mixed subscribers -> only non-decoupled TCP subscriber remains in wait set.
        let mixed: HashSet<i32> = [conn_vrv1, conn_tcp].into_iter().collect();
        ctrl.set_send(Instant::now(), mixed);
        assert_eq!(ctrl.send_conn_ids.len(), 1);
        assert!(ctrl.send_conn_ids.contains(&conn_tcp));
        assert!(super::DISPLAY_CONN_IDS
            .lock()
            .unwrap()
            .get(&display_idx)
            .is_some_and(|s| s.len() == 1 && s.contains(&conn_tcp)));

        ctrl.reset();
        assert!(!super::DISPLAY_CONN_IDS
            .lock()
            .unwrap()
            .contains_key(&display_idx));

        {
            let mut qos = super::VIDEO_QOS.lock().unwrap();
            qos.on_connection_close(conn_vrv1);
            qos.on_connection_close(conn_tcp);
        }
    }

    #[test]
    fn empty_encode_circuit_breaker_tolerates_transient_drops_and_trips_at_threshold() {
        let mut breaker = EmptyEncodeCircuitBreaker::new();
        assert_eq!(breaker.consecutive_empty(), 0);

        // Transient empty outputs below threshold never trip and reset cleanly on any emitted frame.
        for i in 1..MAX_CONSECUTIVE_EMPTY_ENCODES {
            assert!(
                !breaker.record(false),
                "breaker must not trip at {} < {}",
                i,
                MAX_CONSECUTIVE_EMPTY_ENCODES
            );
            assert_eq!(breaker.consecutive_empty(), i);
        }
        assert!(!breaker.record(true));
        assert_eq!(breaker.consecutive_empty(), 0);

        // Exactly MAX_CONSECUTIVE_EMPTY_ENCODES (15) consecutive empty live frames trips the breaker.
        for i in 1..MAX_CONSECUTIVE_EMPTY_ENCODES {
            assert!(!breaker.record(false), "unexpected early trip at {}", i);
        }
        assert!(breaker.record(false));
        assert_eq!(breaker.consecutive_empty(), MAX_CONSECUTIVE_EMPTY_ENCODES);

        // Subsequent emitted frame resets cleanly.
        assert!(!breaker.record(true));
        assert_eq!(breaker.consecutive_empty(), 0);
    }

    #[test]
    fn refresh_switch_decision_depends_on_emitted_frame_even_in_decoupled_vrv1_mode() {
        // Warmed-up encoder emitting 0 packets on EncodeInput::Repeat must trigger SWITCH.
        assert!(should_switch_on_refresh_result(true, false));

        // Warmed-up encoder emitting a valid frame must NOT trigger SWITCH even when
        // send_conn_ids is empty in VRV1 decoupled mode (tracked via emitted_frame, not send_conn_ids).
        assert!(!should_switch_on_refresh_result(true, true));

        // Before warm-up, request_keyframe queues IDR for the next live frame (no Repeat run).
        assert!(!should_switch_on_refresh_result(false, false));
        assert!(!should_switch_on_refresh_result(false, true));
    }
}

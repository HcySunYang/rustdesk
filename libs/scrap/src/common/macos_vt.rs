#[cfg(target_os = "macos")]
use crate::{
    codec::{
        apply_max_bitrate, base_bitrate, EncoderApi, EncoderCfg, BR_BEST, MIN_SAFE_BITRATE_KBPS,
    },
    EncodeInput, EncodeYuvFormat, Pixfmt,
};
use crate::{CodecFormat, ImageTexture};
#[cfg(target_os = "macos")]
use base::message_proto::{EncodedVideoFrame, VideoFrame};
use base::{config::keys, message_proto::EncodedVideoFrames};
#[cfg(target_os = "macos")]
use hbb_common::{anyhow::anyhow, bytes::Bytes, log};
use hbb_common::{
    anyhow::bail,
    config::{Config, LocalConfig},
    ResultType,
};
#[cfg(target_os = "macos")]
use std::{
    slice,
    sync::atomic::{AtomicBool, Ordering},
};
use std::{ffi::c_void, ptr};

const CODEC_H264: i32 = 1;
const CODEC_H265: i32 = 2;

const DECODE_NO_OUTPUT: i32 = 0;
const DECODE_GOT_FRAME: i32 = 1;
const DECODE_NEED_KEYFRAME: i32 = 2;

#[cfg(target_os = "macos")]
const DEFAULT_FPS: i32 = 30;
#[cfg(target_os = "macos")]
const MIN_ENCODER_FPS: u32 = 1;
#[cfg(target_os = "macos")]
const MAX_ENCODER_FPS: u32 = 240;
#[cfg(target_os = "macos")]
const DEFAULT_GOP: i32 = 3000;
#[cfg(target_os = "macos")]
const MAX_BITRATE_KBPS: u32 = 100_000;
#[cfg(target_os = "macos")]
const CONGESTION_FLOOR_RATIO: f32 = 0.1;

#[cfg(target_os = "macos")]
type MacVtEncodedPacketCallback = extern "C" fn(
    ctx: *mut c_void,
    data: *const u8,
    len: usize,
    pts_ms: i64,
    is_keyframe: bool,
);

pub const CV_PIXEL_FORMAT_32BGRA: u32 = u32::from_be_bytes(*b"BGRA");
pub const CV_PIXEL_FORMAT_420V: u32 = u32::from_be_bytes(*b"420v");

#[cfg(target_os = "macos")]
pub const PROMOTION_120FPS_MAX_WIDTH: usize = 2560;
#[cfg(target_os = "macos")]
pub const PROMOTION_120FPS_MAX_HEIGHT: usize = 1600;
#[cfg(target_os = "macos")]
pub const PROMOTION_120FPS_MAX_PIXELS: usize =
    PROMOTION_120FPS_MAX_WIDTH * PROMOTION_120FPS_MAX_HEIGHT;

/// Hardware resolution & codec gate single source of truth for controlled 120 fps ProMotion.
#[cfg(target_os = "macos")]
#[inline]
pub fn mac_vt_supports_120fps(format: CodecFormat, width: usize, height: usize) -> bool {
    format == CodecFormat::H265
        && width > 0
        && height > 0
        && width <= PROMOTION_120FPS_MAX_WIDTH
        && height <= PROMOTION_120FPS_MAX_HEIGHT
        && width.saturating_mul(height) <= PROMOTION_120FPS_MAX_PIXELS
}

/// Enabled on macOS when `vibe-promotion-120fps` is not `"N"`.
#[cfg(target_os = "macos")]
#[inline]
pub fn vibe_promotion_120fps_enabled() -> bool {
    Config::get_option(keys::OPTION_VIBE_PROMOTION_120FPS) != "N"
}

/// Positive 64-bit flag distinguishing native Apple Metal Canvas handles (bit 62 = 1)
/// from legacy `FlutterTexture` handles (`1, 2, 3...`, bit 62 = 0).
pub const VIBE_METAL_CANVAS_HANDLE_BIT: u64 = 1u64 << 62;

#[repr(i32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MacVtDecodePixelFormat {
    Bgra32 = 0,
    Nv12_420v = 1,
}

#[inline]
pub fn is_vibe_metal_canvas_handle(handle_id: u64) -> bool {
    (handle_id & VIBE_METAL_CANVAS_HANDLE_BIT) != 0
}

/// Enabled on macOS when `vibe-native-metal-canvas` is not `"N"`.
#[cfg(target_os = "macos")]
#[inline]
pub fn vibe_native_metal_canvas_enabled() -> bool {
    LocalConfig::get_option(keys::OPTION_VIBE_NATIVE_METAL_CANVAS) != "N"
}

/// Enabled on iOS when `vibe-ios-native-metal-canvas` is not `"N"`.
#[inline]
pub fn vibe_ios_native_metal_canvas_enabled() -> bool {
    LocalConfig::get_option(keys::OPTION_VIBE_IOS_NATIVE_METAL_CANVAS) != "N"
}

/// Cross-Apple gate for zero-copy VideoToolbox hardware decoding.
#[inline]
pub fn apple_vt_zerocopy_decode_enabled() -> bool {
    #[cfg(target_os = "macos")]
    {
        macos_vt_zerocopy_enabled()
    }
    #[cfg(target_os = "ios")]
    {
        Config::get_option(keys::OPTION_ENABLE_HWCODEC) != "N"
            && vibe_ios_native_metal_canvas_enabled()
    }
}

extern "C" {
    fn MacVtPixelBufferRetain(pixel_buffer: *mut c_void);
    fn MacVtPixelBufferRelease(pixel_buffer: *mut c_void);
    fn MacCvPixelBufferGetPixelFormat(pixel_buffer: *const c_void) -> u32;

    fn MacVtDecoderCreateWithFormat(codec_id: i32, pixel_format: i32) -> *mut c_void;
    fn MacVtDecoderSetOutputFormat(handle: *mut c_void, pixel_format: i32) -> bool;
    fn MacVtDecoderDecode(
        handle: *mut c_void,
        annexb_data: *const u8,
        len: usize,
        out_pixel_buffer: *mut *mut c_void,
        out_width: *mut u32,
        out_height: *mut u32,
    ) -> i32;
    fn MacVtDecoderInvalidateSession(handle: *mut c_void);
    fn MacVtDecoderDestroy(handle: *mut c_void);
}

#[cfg(target_os = "macos")]
extern "C" {
    fn MacVtEncoderIsHardwareAvailable(codec_id: i32) -> bool;
    fn MacVtEncoderCreate(
        codec_id: i32,
        width: i32,
        height: i32,
        bitrate_kbps: i32,
        fps: i32,
        gop: i32,
    ) -> *mut c_void;
    fn MacVtEncoderSetBitrate(handle: *mut c_void, bitrate_kbps: i32) -> i32;
    fn MacVtEncoderSetFps(handle: *mut c_void, fps: i32) -> i32;
    fn MacVtEncoderSetAsyncPipelined(handle: *mut c_void, enabled: bool) -> i32;
    fn MacVtEncoderFlushPending(
        handle: *mut c_void,
        cb: MacVtEncodedPacketCallback,
        cb_ctx: *mut c_void,
    ) -> i32;
    fn MacVtEncoderForceKeyframe(handle: *mut c_void);
    fn MacVtEncoderEncodeSurface(
        handle: *mut c_void,
        iosurface_ref: *mut c_void,
        pts_ms: i64,
        force_keyframe: bool,
        cb: MacVtEncodedPacketCallback,
        cb_ctx: *mut c_void,
    ) -> i32;
    fn MacVtEncoderRepeatLast(
        handle: *mut c_void,
        pts_ms: i64,
        cb: MacVtEncodedPacketCallback,
        cb_ctx: *mut c_void,
    ) -> i32;
    fn MacVtEncoderDestroy(handle: *mut c_void);
}

#[cfg(target_os = "macos")]
static MAC_VT_ENCODE_DISABLED: AtomicBool = AtomicBool::new(false);

#[inline]
fn codec_id_for(format: CodecFormat) -> Option<i32> {
    match format {
        CodecFormat::H264 => Some(CODEC_H264),
        CodecFormat::H265 => Some(CODEC_H265),
        _ => None,
    }
}

/// Enabled on macOS when both `enable-hwcodec` and `vibe-macos-vt-zerocopy` are not `"N"`.
#[cfg(target_os = "macos")]
#[inline]
pub fn macos_vt_zerocopy_enabled() -> bool {
    Config::get_option(keys::OPTION_ENABLE_HWCODEC) != "N"
        && Config::get_option(keys::OPTION_VIBE_MACOS_VT_ZEROCOPY) != "N"
}

#[cfg(target_os = "macos")]
#[inline]
pub fn is_mac_vt_encode_disabled() -> bool {
    MAC_VT_ENCODE_DISABLED.load(Ordering::Acquire)
}

#[cfg(target_os = "macos")]
#[inline]
pub fn set_mac_vt_encode_disabled(disabled: bool) {
    MAC_VT_ENCODE_DISABLED.store(disabled, Ordering::Release);
}

#[cfg(target_os = "macos")]
pub fn reset_mac_vt_encode_disabled_for_test() {
    MAC_VT_ENCODE_DISABLED.store(false, Ordering::Release);
}

/// Queries `CVPixelBufferGetPixelFormatType` on a `CVPixelBufferRef` (returns `0` on null).
#[inline]
pub fn mac_cv_pixel_buffer_format(ptr: *const c_void) -> u32 {
    if ptr.is_null() {
        0
    } else {
        unsafe { MacCvPixelBufferGetPixelFormat(ptr) }
    }
}

/// Owned, reference-counted handle to a `CVPixelBufferRef`.
pub struct MacCvPixelBuffer {
    ptr: *mut c_void,
}

unsafe impl Send for MacCvPixelBuffer {}

impl MacCvPixelBuffer {
    /// Takes ownership of an already +1 retained `CVPixelBufferRef`.
    pub unsafe fn from_retained(ptr: *mut c_void) -> Option<Self> {
        if ptr.is_null() {
            None
        } else {
            Some(Self { ptr })
        }
    }

    /// Retains a borrowed `CVPixelBufferRef` and returns an owned handle.
    pub unsafe fn retain(ptr: *mut c_void) -> Option<Self> {
        if ptr.is_null() {
            None
        } else {
            MacVtPixelBufferRetain(ptr);
            Some(Self { ptr })
        }
    }

    #[inline]
    pub fn as_ptr(&self) -> *mut c_void {
        self.ptr
    }

    #[inline]
    pub fn pixel_format(&self) -> u32 {
        mac_cv_pixel_buffer_format(self.ptr)
    }
}

impl Clone for MacCvPixelBuffer {
    fn clone(&self) -> Self {
        unsafe {
            MacVtPixelBufferRetain(self.ptr);
        }
        Self { ptr: self.ptr }
    }
}

impl Drop for MacCvPixelBuffer {
    fn drop(&mut self) {
        if !self.ptr.is_null() {
            unsafe {
                MacVtPixelBufferRelease(self.ptr);
            }
            self.ptr = ptr::null_mut();
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MacVtDecodeStatus {
    Frame,
    NoOutput,
    NeedKeyframe,
    HardwareError(i32),
}

pub struct MacVtDecoder {
    handle: *mut c_void,
    format: CodecFormat,
    pixel_format: MacVtDecodePixelFormat,
    last_frame: Option<MacCvPixelBuffer>,
}

unsafe impl Send for MacVtDecoder {}

impl MacVtDecoder {
    pub fn new(format: CodecFormat) -> ResultType<Self> {
        Self::new_with_format(format, MacVtDecodePixelFormat::Bgra32)
    }

    pub fn new_with_format(
        format: CodecFormat,
        pixel_format: MacVtDecodePixelFormat,
    ) -> ResultType<Self> {
        let Some(codec_id) = codec_id_for(format) else {
            bail!("MacVtDecoder unsupported codec: {:?}", format);
        };
        let handle = unsafe { MacVtDecoderCreateWithFormat(codec_id, pixel_format as i32) };
        if handle.is_null() {
            bail!(
                "MacVtDecoderCreateWithFormat failed for {:?} ({:?})",
                format,
                pixel_format
            );
        }
        Ok(Self {
            handle,
            format,
            pixel_format,
            last_frame: None,
        })
    }

    #[inline]
    pub fn format(&self) -> CodecFormat {
        self.format
    }

    #[inline]
    pub fn pixel_format(&self) -> MacVtDecodePixelFormat {
        self.pixel_format
    }

    #[inline]
    pub fn set_output_format(&mut self, pixel_format: MacVtDecodePixelFormat) -> bool {
        if self.pixel_format == pixel_format {
            return true;
        }
        if self.handle.is_null() {
            return false;
        }
        let ok = unsafe { MacVtDecoderSetOutputFormat(self.handle, pixel_format as i32) };
        if ok {
            self.pixel_format = pixel_format;
            self.last_frame = None;
        }
        ok
    }

    pub fn decode(
        &mut self,
        frames: &EncodedVideoFrames,
        texture: &mut ImageTexture,
    ) -> MacVtDecodeStatus {
        let mut got_frame = false;
        let mut need_keyframe = false;

        for frame in frames.frames.iter() {
            if frame.data.is_empty() {
                continue;
            }
            let mut out_pb: *mut c_void = ptr::null_mut();
            let mut out_w: u32 = 0;
            let mut out_h: u32 = 0;
            let rc = unsafe {
                MacVtDecoderDecode(
                    self.handle,
                    frame.data.as_ptr(),
                    frame.data.len(),
                    &mut out_pb,
                    &mut out_w,
                    &mut out_h,
                )
            };
            match rc {
                DECODE_GOT_FRAME => {
                    if let Some(pb) = unsafe { MacCvPixelBuffer::from_retained(out_pb) } {
                        let raw_ptr = pb.as_ptr();
                        // Keep the CVPixelBuffer alive inside `self.last_frame` for the duration
                        // of the synchronous `video_callback` -> Swift `setFrame` handoff.
                        self.last_frame = Some(pb);
                        *texture = ImageTexture {
                            texture: raw_ptr,
                            w: out_w as usize,
                            h: out_h as usize,
                        };
                        got_frame = true;
                    }
                }
                DECODE_NO_OUTPUT => {}
                DECODE_NEED_KEYFRAME => {
                    need_keyframe = true;
                }
                err => {
                    return MacVtDecodeStatus::HardwareError(err);
                }
            }
        }

        if got_frame {
            MacVtDecodeStatus::Frame
        } else if need_keyframe {
            MacVtDecodeStatus::NeedKeyframe
        } else {
            MacVtDecodeStatus::NoOutput
        }
    }
    /// Invalidates the underlying VTDecompressionSession and marks the decoder as
    /// awaiting the next IDR/IRAP keyframe (mirrors macOS sleep/wake session invalidation).
    pub fn invalidate_session(&mut self) {
        if !self.handle.is_null() {
            unsafe {
                MacVtDecoderInvalidateSession(self.handle);
            }
        }
    }
}

impl Drop for MacVtDecoder {
    fn drop(&mut self) {
        self.last_frame = None;
        if !self.handle.is_null() {
            unsafe {
                MacVtDecoderDestroy(self.handle);
            }
            self.handle = ptr::null_mut();
        }
    }
}

#[cfg(target_os = "macos")]
#[derive(Debug, Clone)]
pub struct MacVtEncoderConfig {
    pub format: CodecFormat,
    pub width: usize,
    pub height: usize,
    pub quality: f32,
    pub keyframe_interval: Option<usize>,
}

#[cfg(target_os = "macos")]
pub struct MacVtEncoder {
    handle: *mut c_void,
    config: MacVtEncoderConfig,
    bitrate: u32,
    fps: u32,
    max_bitrate_kbps: Option<u32>,
    async_pipelined: bool,
}

#[cfg(target_os = "macos")]
unsafe impl Send for MacVtEncoder {}

#[cfg(target_os = "macos")]
extern "C" fn encode_packet_trampoline(
    ctx: *mut c_void,
    data: *const u8,
    len: usize,
    pts_ms: i64,
    is_keyframe: bool,
) {
    if ctx.is_null() || data.is_null() || len == 0 {
        return;
    }
    let packets = unsafe { &mut *(ctx as *mut Vec<EncodedVideoFrame>) };
    let bytes = unsafe { slice::from_raw_parts(data, len) };
    packets.push(EncodedVideoFrame {
        data: Bytes::copy_from_slice(bytes),
        pts: pts_ms,
        key: is_keyframe,
        ..Default::default()
    });
}

#[cfg(target_os = "macos")]
impl MacVtEncoder {
    pub fn is_available(format: CodecFormat) -> bool {
        if is_mac_vt_encode_disabled() {
            return false;
        }
        let Some(codec_id) = codec_id_for(format) else {
            return false;
        };
        unsafe { MacVtEncoderIsHardwareAvailable(codec_id) }
    }

    pub fn calc_bitrate(width: usize, height: usize, ratio: f32, max_kbps: Option<u32>) -> u32 {
        let safe_ratio = if ratio.is_finite() && ratio > 0.0 {
            ratio
        } else {
            0.0
        };
        let base = base_bitrate(width as u32, height as u32) as f32 * safe_ratio;
        let threshold = 2000.0;
        let decay_rate = 0.001;
        let factor = if base > threshold {
            1.0 + 0.5 / (1.0 + (base - threshold) * decay_rate)
        } else {
            1.5
        };
        let default_target =
            ((base * factor).round() as u32).clamp(MIN_SAFE_BITRATE_KBPS, MAX_BITRATE_KBPS);
        let Some(cap_kbps) = max_kbps else {
            return default_target;
        };
        let safe_cap = cap_kbps.clamp(MIN_SAFE_BITRATE_KBPS, MAX_BITRATE_KBPS);
        if safe_cap <= default_target {
            return apply_max_bitrate(default_target, Some(safe_cap));
        }
        // Smoothly unlock the user's bitrate slider ceiling (12 / 30 / 100 Mbps) while keeping
        // default Balanced (~5.3 Mbps at 1440p with 12 Mbps slider) gentle enough to avoid KCP
        // retransmission storms on cross-network full-screen animations, scaling smoothly to
        // full `safe_cap` at BR_BEST (1.5) and converging to `default_target` at floor 0.10.
        let t = ((safe_ratio - CONGESTION_FLOOR_RATIO) / (BR_BEST - CONGESTION_FLOOR_RATIO))
            .clamp(0.0, 1.0);
        let unlocked = (default_target as f64)
            * ((safe_cap as f64) / (default_target as f64)).powf(t as f64);
        let target = (unlocked.round() as u32).clamp(MIN_SAFE_BITRATE_KBPS, MAX_BITRATE_KBPS);
        apply_max_bitrate(target, Some(safe_cap))
    }

    #[inline]
    pub fn fps(&self) -> u32 {
        self.fps
    }

    #[inline]
    pub fn is_async_pipelined(&self) -> bool {
        self.async_pipelined
    }

    fn apply_bitrate(&mut self) -> ResultType<()> {
        let bitrate = Self::calc_bitrate(
            self.config.width,
            self.config.height,
            self.config.quality,
            self.max_bitrate_kbps,
        );
        if bitrate > 0 {
            let rc = unsafe { MacVtEncoderSetBitrate(self.handle, bitrate as i32) };
            if rc != 0 {
                log::warn!(
                    "MacVtEncoderSetBitrate({} kbps) returned {}",
                    bitrate,
                    rc
                );
            } else {
                self.bitrate = bitrate;
            }
        }
        Ok(())
    }
}

#[cfg(target_os = "macos")]
impl EncoderApi for MacVtEncoder {
    fn new(cfg: EncoderCfg, _i444: bool) -> ResultType<Self>
    where
        Self: Sized,
    {
        match cfg {
            EncoderCfg::MacVt(config) => {
                let Some(codec_id) = codec_id_for(config.format) else {
                    bail!("MacVtEncoder unsupported format: {:?}", config.format);
                };
                if config.width < 16
                    || config.height < 16
                    || config.width % 2 != 0
                    || config.height % 2 != 0
                {
                    bail!(
                        "MacVtEncoder requires even dimensions >= 16, got {}x{}",
                        config.width,
                        config.height
                    );
                }
                let bitrate = Self::calc_bitrate(config.width, config.height, config.quality, None);
                let gop = config
                    .keyframe_interval
                    .map(|g| g.min(i32::MAX as usize) as i32)
                    .unwrap_or(DEFAULT_GOP);
                let handle = unsafe {
                    MacVtEncoderCreate(
                        codec_id,
                        config.width as i32,
                        config.height as i32,
                        bitrate as i32,
                        DEFAULT_FPS,
                        gop,
                    )
                };
                if handle.is_null() {
                    bail!(
                        "MacVtEncoderCreate failed ({:?} {}x{})",
                        config.format,
                        config.width,
                        config.height
                    );
                }
                log::info!(
                    "MacVtEncoder created ({:?}, {}x{}, {} kbps, gop={})",
                    config.format,
                    config.width,
                    config.height,
                    bitrate,
                    gop
                );
                Ok(Self {
                    handle,
                    config,
                    bitrate,
                    fps: DEFAULT_FPS as u32,
                    max_bitrate_kbps: None,
                    async_pipelined: false,
                })
            }
            _ => Err(anyhow!("encoder type mismatch")),
        }
    }

    fn encode_to_message(&mut self, frame: EncodeInput, ms: i64) -> ResultType<VideoFrame> {
        let mut packets: Vec<EncodedVideoFrame> = Vec::with_capacity(1);
        let repeated = match frame {
            EncodeInput::Texture((surface, rotation)) => {
                if rotation != 0 {
                    bail!("MacVtEncoder does not support rotated textures");
                }
                if surface.is_null() {
                    bail!("MacVtEncoder received null IOSurface");
                }
                let rc = unsafe {
                    MacVtEncoderEncodeSurface(
                        self.handle,
                        surface,
                        ms,
                        false,
                        encode_packet_trampoline,
                        &mut packets as *mut _ as *mut c_void,
                    )
                };
                if rc < 0 {
                    bail!("MacVtEncoderEncodeSurface failed: {}", rc);
                }
                false
            }
            EncodeInput::Repeat => {
                let rc = unsafe {
                    MacVtEncoderRepeatLast(
                        self.handle,
                        ms,
                        encode_packet_trampoline,
                        &mut packets as *mut _ as *mut c_void,
                    )
                };
                if rc < 0 {
                    bail!("MacVtEncoderRepeatLast failed: {}", rc);
                }
                true
            }
            EncodeInput::YUV(_) => {
                bail!("MacVtEncoder requires IOSurface texture input");
            }
        };

        let mut vf = VideoFrame::new();
        if packets.is_empty() {
            // `rc == 0` with empty packets indicates a benign rate-control frame drop, VT
            // `kVTEncodeInfo_FrameDropped`, or empty repeat (not a hardware failure). Returning
            // an empty VideoFrame (`vf.union == None`) lets `video_service` track consecutive
            // empty outputs and enforce its deterministic `SWITCH` circuit breaker without
            // permanently disabling zero-copy VT on a single transient drop.
            let _ = repeated;
            return Ok(vf);
        }

        let frames = EncodedVideoFrames {
            frames: packets.into(),
            ..Default::default()
        };
        match self.config.format {
            CodecFormat::H264 => vf.set_h264s(frames),
            CodecFormat::H265 => vf.set_h265s(frames),
            other => bail!("unsupported format: {:?}", other),
        }
        Ok(vf)
    }

    fn yuvfmt(&self) -> EncodeYuvFormat {
        EncodeYuvFormat {
            pixfmt: Pixfmt::BGRA,
            w: self.config.width,
            h: self.config.height,
            stride: Vec::new(),
            u: 0,
            v: 0,
        }
    }

    fn input_texture(&self) -> bool {
        true
    }

    fn set_quality(&mut self, ratio: f32) -> ResultType<()> {
        self.config.quality = ratio;
        self.apply_bitrate()
    }

    fn set_max_bitrate(&mut self, max_kbps: Option<u32>) -> ResultType<()> {
        self.max_bitrate_kbps = max_kbps;
        self.apply_bitrate()
    }

    fn set_fps(&mut self, fps: u32) -> ResultType<()> {
        let safe_fps = fps.clamp(MIN_ENCODER_FPS, MAX_ENCODER_FPS);
        if safe_fps != self.fps {
            let rc = unsafe { MacVtEncoderSetFps(self.handle, safe_fps as i32) };
            if rc != 0 {
                log::warn!("MacVtEncoderSetFps({}) returned {}", safe_fps, rc);
            } else {
                self.fps = safe_fps;
            }
        }
        let want_async =
            self.fps > 60 && self.supports_120fps() && vibe_promotion_120fps_enabled();
        if want_async != self.async_pipelined {
            let rc = unsafe { MacVtEncoderSetAsyncPipelined(self.handle, want_async) };
            if rc == 0 {
                self.async_pipelined = want_async;
            } else if want_async {
                log::warn!(
                    "MacVtEncoderSetAsyncPipelined(true) rejected ({}) for {:?} {}x{}",
                    rc,
                    self.config.format,
                    self.config.width,
                    self.config.height
                );
            } else {
                self.async_pipelined = false;
            }
        }
        Ok(())
    }

    fn flush_pending(&mut self) -> ResultType<VideoFrame> {
        if self.handle.is_null() || !self.async_pipelined {
            return Ok(VideoFrame::new());
        }
        let mut packets: Vec<EncodedVideoFrame> = Vec::with_capacity(1);
        let rc = unsafe {
            MacVtEncoderFlushPending(
                self.handle,
                encode_packet_trampoline,
                &mut packets as *mut _ as *mut c_void,
            )
        };
        if rc < 0 {
            bail!("MacVtEncoderFlushPending failed: {}", rc);
        }
        let mut vf = VideoFrame::new();
        if packets.is_empty() {
            return Ok(vf);
        }
        let frames = EncodedVideoFrames {
            frames: packets.into(),
            ..Default::default()
        };
        match self.config.format {
            CodecFormat::H264 => vf.set_h264s(frames),
            CodecFormat::H265 => vf.set_h265s(frames),
            other => bail!("unsupported format: {:?}", other),
        }
        Ok(vf)
    }

    fn supports_120fps(&self) -> bool {
        mac_vt_supports_120fps(self.config.format, self.config.width, self.config.height)
    }

    fn request_keyframe(&mut self) -> bool {
        if !self.handle.is_null() {
            unsafe {
                MacVtEncoderForceKeyframe(self.handle);
            }
            true
        } else {
            false
        }
    }

    fn bitrate(&self) -> u32 {
        self.bitrate
    }

    fn support_changing_quality(&self) -> bool {
        true
    }

    fn latency_free(&self) -> bool {
        true
    }

    fn is_hardware(&self) -> bool {
        true
    }

    fn disable(&self) {
        set_mac_vt_encode_disabled(true);
    }
}

#[cfg(target_os = "macos")]
impl Drop for MacVtEncoder {
    fn drop(&mut self) {
        if !self.handle.is_null() {
            unsafe {
                MacVtEncoderDestroy(self.handle);
            }
            self.handle = ptr::null_mut();
        }
    }
}

// Host-provided Objective-C++ bridge lives in `src/platform/macos_vt_zerocopy.mm` and is linked
// by the root crate. Provide no-op stubs only when compiling `scrap`'s own unit tests.
#[cfg(test)]
mod vt_host_bridge_test_stubs {
    use super::*;

    #[no_mangle]
    extern "C" fn MacVtPixelBufferRetain(_pixel_buffer: *mut c_void) {}

    #[no_mangle]
    extern "C" fn MacVtPixelBufferRelease(_pixel_buffer: *mut c_void) {}

    #[no_mangle]
    extern "C" fn MacCvPixelBufferGetPixelFormat(_pixel_buffer: *const c_void) -> u32 {
        0
    }

    #[no_mangle]
    extern "C" fn MacVtDecoderCreateWithFormat(_codec_id: i32, _pixel_format: i32) -> *mut c_void {
        ptr::null_mut()
    }

    #[no_mangle]
    extern "C" fn MacVtDecoderSetOutputFormat(_handle: *mut c_void, _pixel_format: i32) -> bool {
        false
    }

    #[no_mangle]
    extern "C" fn MacVtDecoderDecode(
        _handle: *mut c_void,
        _annexb_data: *const u8,
        _len: usize,
        _out_pixel_buffer: *mut *mut c_void,
        _out_width: *mut u32,
        _out_height: *mut u32,
    ) -> i32 {
        -1
    }

    #[no_mangle]
    extern "C" fn MacVtDecoderInvalidateSession(_handle: *mut c_void) {}

    #[no_mangle]
    extern "C" fn MacVtDecoderDestroy(_handle: *mut c_void) {}

    #[cfg(target_os = "macos")]
    #[no_mangle]
    extern "C" fn MacVtEncoderIsHardwareAvailable(_codec_id: i32) -> bool {
        false
    }

    #[cfg(target_os = "macos")]
    #[no_mangle]
    extern "C" fn MacVtEncoderCreate(
        _codec_id: i32,
        _width: i32,
        _height: i32,
        _bitrate_kbps: i32,
        _fps: i32,
        _gop: i32,
    ) -> *mut c_void {
        ptr::null_mut()
    }

    #[cfg(target_os = "macos")]
    #[no_mangle]
    extern "C" fn MacVtEncoderSetBitrate(_handle: *mut c_void, _bitrate_kbps: i32) -> i32 {
        -1
    }

    #[cfg(target_os = "macos")]
    #[no_mangle]
    extern "C" fn MacVtEncoderSetFps(_handle: *mut c_void, _fps: i32) -> i32 {
        -1
    }

    #[cfg(target_os = "macos")]
    #[no_mangle]
    extern "C" fn MacVtEncoderSetAsyncPipelined(_handle: *mut c_void, _enabled: bool) -> i32 {
        -1
    }

    #[cfg(target_os = "macos")]
    #[no_mangle]
    extern "C" fn MacVtEncoderFlushPending(
        _handle: *mut c_void,
        _cb: MacVtEncodedPacketCallback,
        _cb_ctx: *mut c_void,
    ) -> i32 {
        0
    }

    #[cfg(target_os = "macos")]
    #[no_mangle]
    extern "C" fn MacVtEncoderForceKeyframe(_handle: *mut c_void) {}

    #[cfg(target_os = "macos")]
    #[no_mangle]
    extern "C" fn MacVtEncoderEncodeSurface(
        _handle: *mut c_void,
        _iosurface_ref: *mut c_void,
        _pts_ms: i64,
        _force_keyframe: bool,
        _cb: MacVtEncodedPacketCallback,
        _cb_ctx: *mut c_void,
    ) -> i32 {
        -1
    }

    #[cfg(target_os = "macos")]
    #[no_mangle]
    extern "C" fn MacVtEncoderRepeatLast(
        _handle: *mut c_void,
        _pts_ms: i64,
        _cb: MacVtEncodedPacketCallback,
        _cb_ctx: *mut c_void,
    ) -> i32 {
        -1
    }

    #[cfg(target_os = "macos")]
    #[no_mangle]
    extern "C" fn MacVtEncoderDestroy(_handle: *mut c_void) {}
}

#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(target_os = "macos")]
    use crate::codec::BR_BALANCED;

    #[cfg(target_os = "macos")]
    #[test]
    fn calc_bitrate_unlocks_balanced_slider_and_obeys_congestion_and_relay_caps() {
        let (w, h) = (2560, 1440);

        // Legacy viewers without max_bitrate_kbps keep classic formula (~3 Mbps at 1440p Balanced).
        let legacy = MacVtEncoder::calc_bitrate(w, h, BR_BALANCED, None);
        assert!(
            (2_900..=3_100).contains(&legacy),
            "unexpected legacy bitrate: {}",
            legacy
        );

        // Default Balanced (12 Mbps slider) stays gentle (~5.2 Mbps at 1440p) so cross-network
        // full-screen animations do not trigger KCP retransmission storms, while raising the
        // slider genuinely increases throughput and BR_BEST reaches the full slider ceiling.
        let bal_12 = MacVtEncoder::calc_bitrate(w, h, BR_BALANCED, Some(12_000));
        let bal_30 = MacVtEncoder::calc_bitrate(w, h, BR_BALANCED, Some(30_000));
        let bal_100 = MacVtEncoder::calc_bitrate(w, h, BR_BALANCED, Some(100_000));
        assert!(
            (4_500..=6_000).contains(&bal_12),
            "expected gentle Balanced 12M target around ~5.2 Mbps, got {}",
            bal_12
        );
        assert!(bal_30 > bal_12, "30M slider should exceed 12M at Balanced");
        assert!(bal_100 > bal_30, "100M slider should exceed 30M at Balanced");
        assert_eq!(
            MacVtEncoder::calc_bitrate(w, h, BR_BEST, Some(12_000)),
            12_000
        );
        assert_eq!(
            MacVtEncoder::calc_bitrate(w, h, BR_BEST, Some(30_000)),
            30_000
        );
        assert_eq!(
            MacVtEncoder::calc_bitrate(w, h, BR_BEST, Some(100_000)),
            100_000
        );

        // C3 constrained relay cap (4 Mbps) and low manual cap (1.5 Mbps) are strictly respected.
        assert!(
            MacVtEncoder::calc_bitrate(w, h, BR_BALANCED, Some(4_000)) <= 4_000
        );
        assert_eq!(
            MacVtEncoder::calc_bitrate(w, h, BR_BALANCED, Some(1_500)),
            1_500
        );

        // Congestion ratio cuts monotonically reduce bitrate even with a 30 Mbps or 100 Mbps slider,
        // converging all the way down to the legacy floor (~450 kbps) at ratio=0.10.
        for cap in [12_000u32, 30_000, 100_000] {
            let r_full = MacVtEncoder::calc_bitrate(w, h, BR_BALANCED, Some(cap));
            let r_mild = MacVtEncoder::calc_bitrate(w, h, 0.55, Some(cap));
            let r_mid = MacVtEncoder::calc_bitrate(w, h, 0.35, Some(cap));
            let r_low = MacVtEncoder::calc_bitrate(w, h, 0.20, Some(cap));
            let r_floor = MacVtEncoder::calc_bitrate(w, h, CONGESTION_FLOOR_RATIO, Some(cap));

            assert!(r_full > r_mild, "cap={}: {} <= {}", cap, r_full, r_mild);
            assert!(r_mild > r_mid, "cap={}: {} <= {}", cap, r_mild, r_mid);
            assert!(r_mid > r_low, "cap={}: {} <= {}", cap, r_mid, r_low);
            assert!(r_low > r_floor, "cap={}: {} <= {}", cap, r_low, r_floor);
            assert!(
                r_floor <= 600,
                "cap={}: floor bitrate {} kbps too high to drain congestion",
                cap,
                r_floor
            );
        }

        // Degenerate / NaN ratio never panics and stays clamped to safe minimum.
        assert_eq!(
            MacVtEncoder::calc_bitrate(w, h, f32::NAN, Some(30_000)),
            MIN_SAFE_BITRATE_KBPS
        );
        assert_eq!(
            MacVtEncoder::calc_bitrate(w, h, -1.0, Some(30_000)),
            MIN_SAFE_BITRATE_KBPS
        );
    }

    #[test]
    fn metal_canvas_handle_bit_and_pixel_format_helpers() {
        assert!(!is_vibe_metal_canvas_handle(0));
        assert!(!is_vibe_metal_canvas_handle(1));
        assert!(!is_vibe_metal_canvas_handle(42));
        assert!(is_vibe_metal_canvas_handle(VIBE_METAL_CANVAS_HANDLE_BIT | 1));
        assert!(is_vibe_metal_canvas_handle(VIBE_METAL_CANVAS_HANDLE_BIT | 99));
        assert!(
            (VIBE_METAL_CANVAS_HANDLE_BIT as i64) > 0,
            "handle bit must remain positive as signed int64 across Dart/Swift/C ABI"
        );
        assert_eq!(mac_cv_pixel_buffer_format(ptr::null()), 0);
        assert_eq!(MacVtDecodePixelFormat::Bgra32 as i32, 0);
        assert_eq!(MacVtDecodePixelFormat::Nv12_420v as i32, 1);
    }
}

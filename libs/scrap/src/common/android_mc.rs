use crate::CodecFormat;
use base::config::keys;
use hbb_common::config::LocalConfig;
use std::sync::RwLock;

#[cfg(target_os = "android")]
use crate::ImageTexture;
#[cfg(target_os = "android")]
use base::message_proto::EncodedVideoFrames;
#[cfg(target_os = "android")]
use hbb_common::log;
#[cfg(target_os = "android")]
use jni::{
    objects::{GlobalRef, JByteBuffer, JObject, JValue},
    sys::{jboolean, jint, jlong},
};
#[cfg(target_os = "android")]
use std::ffi::c_void;

/// Positive 64-bit routing flag distinguishing native Android GLES 3.0 Canvas handles (bit 62 = 1).
/// Matches `VIBE_METAL_CANVAS_HANDLE_BIT` on macOS/iOS so `session_register_gpu_texture` stays unified.
pub const VIBE_ANDROID_GL_CANVAS_HANDLE_BIT: u64 = 1u64 << 62;

/// Non-null sentinel tokens carried through `ImageTexture.texture` to distinguish
/// MediaCodec → SurfaceTexture OES frames from VP9 I444/I420 3-Slot Mailbox frames.
pub const ANDROID_GL_HW_FRAME_TOKEN: usize = 0x1;
pub const ANDROID_GL_YUV_FRAME_TOKEN: usize = 0x2;

/// Decode status codes shared across the single-JNI boundary with `VibeAndroidHardwareDecoderBridge`.
pub const ANDROID_MC_STATUS_NO_OUTPUT: i32 = 0;
pub const ANDROID_MC_STATUS_GOT_FRAME: i32 = 1;
pub const ANDROID_MC_STATUS_NEED_KEYFRAME: i32 = 2;

/// Consecutive hardware decode failures before automatic degradation to software decode.
/// Strictly below `MAX_DECODE_FAIL_COUNTER = 3` in `src/client.rs`.
pub const ANDROID_MC_MAX_CONSECUTIVE_ERRORS: u8 = 2;

/// Default maximum safe resolution for Annex-B parser sanity checks.
const MAX_PARSED_DIMENSION: u32 = 16384;

#[inline]
pub fn is_vibe_android_gl_canvas_handle(handle_id: u64) -> bool {
    (handle_id & VIBE_ANDROID_GL_CANVAS_HANDLE_BIT) != 0
}

/// Escape switch: enabled on Android unless `vibe-android-native-gl-canvas == "N"`.
#[inline]
pub fn android_gl_canvas_enabled() -> bool {
    LocalConfig::get_option(keys::OPTION_VIBE_ANDROID_NATIVE_GL_CANVAS) != "N"
}

// -----------------------------------------------------------------------------
// YUV 3-Slot Mailbox callback registration (zero circular crate dependency)
// -----------------------------------------------------------------------------

pub type AndroidYuvPublishFn = unsafe extern "C" fn(
    y_ptr: *const u8,
    y_stride: u32,
    u_ptr: *const u8,
    u_stride: u32,
    v_ptr: *const u8,
    v_stride: u32,
    width: u32,
    height: u32,
    chroma_width: u32,
    chroma_height: u32,
    ycbcr_matrix: u32,
    gamut_mode: u32,
    full_range: bool,
    is_i444: bool,
) -> bool;

lazy_static::lazy_static! {
    static ref ANDROID_YUV_PUBLISH_CB: RwLock<Option<AndroidYuvPublishFn>> = RwLock::new(None);
}

pub fn register_android_yuv_publish_cb(cb: Option<AndroidYuvPublishFn>) {
    if let Ok(mut guard) = ANDROID_YUV_PUBLISH_CB.write() {
        *guard = cb;
    }
}

/// Synchronously copies planar Y/U/V data into the active C++ Triple-Buffered Mailbox
/// while the caller's decoded frame (`vpx_image_t`) is alive on the decode thread.
#[allow(clippy::too_many_arguments)]
pub fn publish_android_yuv_frame(
    y_ptr: *const u8,
    y_stride: u32,
    u_ptr: *const u8,
    u_stride: u32,
    v_ptr: *const u8,
    v_stride: u32,
    width: u32,
    height: u32,
    chroma_width: u32,
    chroma_height: u32,
    ycbcr_matrix: u32,
    gamut_mode: u32,
    full_range: bool,
    is_i444: bool,
) -> bool {
    let cb = ANDROID_YUV_PUBLISH_CB.read().ok().and_then(|guard| *guard);
    match cb {
        Some(func) => unsafe {
            func(
                y_ptr,
                y_stride,
                u_ptr,
                u_stride,
                v_ptr,
                v_stride,
                width,
                height,
                chroma_width,
                chroma_height,
                ycbcr_matrix,
                gamut_mode,
                full_range,
                is_i444,
            )
        },
        None => false,
    }
}

/// Maps `vpx_color_space_t` & `vpx_color_range_t` raw enum values to shader uniforms:
/// `(ycbcr_matrix, gamut_mode, full_range)`.
///
/// - `ycbcr_matrix`: `0` = BT.709, `1` = BT.601, `2` = BT.2020
/// - `gamut_mode`: `1` = sRGB/BT.709 -> P3, `2` = BT.2020 -> P3
/// - `VPX_CS_UNKNOWN (0)` defaults to BT.601 studio range matching `libyuv` `ARGBToI444`/`I444ToABGR`.
#[inline]
pub fn map_vpx_color_metadata(vpx_cs: u32, vpx_range: u32) -> (u32, u32, bool) {
    // From vpx/vpx_image.h:
    // VPX_CS_UNKNOWN = 0, VPX_CS_BT_601 = 1, VPX_CS_BT_709 = 2,
    // VPX_CS_SMPTE_170 = 3, VPX_CS_SMPTE_240 = 4, VPX_CS_BT_2020 = 5, VPX_CS_SRGB = 7
    let (ycbcr_matrix, gamut_mode) = match vpx_cs {
        2 => (0, 1), // BT.709
        5 => (2, 2), // BT.2020
        _ => (1, 1), // BT.601 (including VPX_CS_UNKNOWN / SMPTE.170 / sRGB)
    };
    let full_range = vpx_range == 1; // VPX_CR_FULL_RANGE = 1
    (ycbcr_matrix, gamut_mode, full_range)
}

// -----------------------------------------------------------------------------
// Hardware Decoder Filtering & Selection (cross-platform testable)
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AndroidCodecCandidate {
    pub name: String,
    pub is_encoder: bool,
    pub hw: Option<bool>,
    pub mime_type: String,
    pub low_latency: Option<bool>,
    pub adaptive_playback: Option<bool>,
    pub max_width: usize,
    pub max_height: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AndroidHwDecoderDescriptor {
    pub name: String,
    pub mime_type: String,
    pub low_latency: bool,
    pub adaptive_playback: bool,
    pub max_width: usize,
    pub max_height: usize,
}

pub fn mime_type_for_format(format: CodecFormat) -> Option<&'static str> {
    match format {
        CodecFormat::H264 => Some("video/avc"),
        CodecFormat::H265 => Some("video/hevc"),
        CodecFormat::AV1 => Some("video/av01"),
        _ => None,
    }
}

/// Returns true if a MediaCodec name belongs to a known software decoder implementation.
pub fn is_software_codec_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    lower.starts_with("omx.google.")
        || lower.starts_with("c2.android.")
        || lower.starts_with("omx.ffmpeg.")
        || lower.starts_with("c2.vda.")
        || lower.contains(".sw.")
        || lower.ends_with(".sw")
        || lower.contains("sw.decoder")
        || lower.contains("av1.dav1d")
        || lower.contains("gav1")
}

/// Selects the highest-priority real hardware decoder for `mime_type`, preferring:
/// 1. `FEATURE_LowLatency` support
/// 2. `FEATURE_AdaptivePlayback` support
/// 3. Codec2 (`c2.`) over legacy OpenMAX (`OMX.`)
/// 4. Higher max pixel capacity
pub fn select_best_hw_decoder(
    candidates: &[AndroidCodecCandidate],
    mime_type: &str,
) -> Option<AndroidHwDecoderDescriptor> {
    candidates
        .iter()
        .filter(|c| !c.is_encoder)
        .filter(|c| c.mime_type.eq_ignore_ascii_case(mime_type))
        .filter(|c| c.hw == Some(true) && !is_software_codec_name(&c.name))
        .max_by_key(|c| {
            let low_lat = u8::from(c.low_latency == Some(true));
            let adaptive = u8::from(c.adaptive_playback == Some(true));
            let is_c2 = u8::from(c.name.to_ascii_lowercase().starts_with("c2."));
            let pixels = c.max_width.saturating_mul(c.max_height);
            (low_lat, adaptive, is_c2, pixels)
        })
        .map(|c| AndroidHwDecoderDescriptor {
            name: c.name.clone(),
            mime_type: c.mime_type.clone(),
            low_latency: c.low_latency == Some(true),
            adaptive_playback: c.adaptive_playback == Some(true),
            max_width: c.max_width,
            max_height: c.max_height,
        })
}

// -----------------------------------------------------------------------------
// Consecutive Failure Degradation State Machine (cross-platform testable)
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AndroidMcDecodeStatus {
    Frame,
    NoOutput,
    NeedKeyframe,
    HardwareError(i32),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AndroidMcFallbackDecision {
    ContinueFrame,
    ContinueNoOutput,
    RequestKeyframe,
    RetryHardwareError,
    DegradeToSoftware,
}

#[derive(Debug, Default, Clone)]
pub struct AndroidMcFallbackTracker {
    decoded_any: bool,
    consecutive_errors: u8,
    degraded: bool,
}

impl AndroidMcFallbackTracker {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn is_degraded(&self) -> bool {
        self.degraded
    }

    pub fn consecutive_errors(&self) -> u8 {
        self.consecutive_errors
    }

    pub fn decoded_any(&self) -> bool {
        self.decoded_any
    }

    pub fn record(&mut self, status: AndroidMcDecodeStatus) -> AndroidMcFallbackDecision {
        if self.degraded {
            return AndroidMcFallbackDecision::DegradeToSoftware;
        }
        match status {
            AndroidMcDecodeStatus::Frame => {
                self.decoded_any = true;
                self.consecutive_errors = 0;
                AndroidMcFallbackDecision::ContinueFrame
            }
            AndroidMcDecodeStatus::NoOutput => AndroidMcFallbackDecision::ContinueNoOutput,
            AndroidMcDecodeStatus::NeedKeyframe => {
                // Recoverable reset / cold-start keyframe wait never poisons error count.
                self.consecutive_errors = 0;
                AndroidMcFallbackDecision::RequestKeyframe
            }
            AndroidMcDecodeStatus::HardwareError(_code) => {
                self.consecutive_errors = self.consecutive_errors.saturating_add(1);
                if !self.decoded_any || self.consecutive_errors >= ANDROID_MC_MAX_CONSECUTIVE_ERRORS
                {
                    self.degraded = true;
                    AndroidMcFallbackDecision::DegradeToSoftware
                } else {
                    AndroidMcFallbackDecision::RetryHardwareError
                }
            }
        }
    }

    pub fn reset(&mut self) {
        self.decoded_any = false;
        self.consecutive_errors = 0;
        self.degraded = false;
    }
}

// -----------------------------------------------------------------------------
// Annex-B SPS/PPS/VPS Pre-Parser & AV1 Sequence Header Parser
// -----------------------------------------------------------------------------

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct AnnexBStreamInfo {
    pub width: u32,
    pub height: u32,
    pub csd0: Vec<u8>,
    pub csd1: Vec<u8>,
    pub is_keyframe: bool,
    pub has_config: bool,
}

/// Iterates raw NAL unit payloads (excluding start codes) in an Annex-B byte stream.
pub fn split_annexb_nals(data: &[u8]) -> Vec<&[u8]> {
    let mut nals = Vec::new();
    let len = data.len();
    let mut i = 0usize;
    let mut nal_start: Option<usize> = None;

    while i + 2 < len {
        let sc_len = if data[i] == 0 && data[i + 1] == 0 {
            if data[i + 2] == 1 {
                3
            } else if i + 3 < len && data[i + 2] == 0 && data[i + 3] == 1 {
                4
            } else {
                0
            }
        } else {
            0
        };

        if sc_len > 0 {
            if let Some(start) = nal_start {
                if start < i {
                    nals.push(&data[start..i]);
                }
            }
            i += sc_len;
            nal_start = Some(i);
        } else {
            i += 1;
        }
    }

    if let Some(start) = nal_start {
        if start < len {
            nals.push(&data[start..len]);
        }
    }
    nals
}

fn strip_emulation_prevention(nal_body: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(nal_body.len());
    let mut zeros = 0u8;
    for &b in nal_body {
        if zeros == 2 && b == 0x03 {
            zeros = 0;
            continue;
        }
        out.push(b);
        if b == 0 {
            zeros = zeros.saturating_add(1).min(2);
        } else {
            zeros = 0;
        }
    }
    out
}

struct BitReader<'a> {
    data: &'a [u8],
    bit_pos: usize,
}

impl<'a> BitReader<'a> {
    fn new(data: &'a [u8]) -> Self {
        Self { data, bit_pos: 0 }
    }

    fn remaining_bits(&self) -> usize {
        self.data.len().saturating_mul(8).saturating_sub(self.bit_pos)
    }

    fn read_bit(&mut self) -> Option<u32> {
        let byte_idx = self.bit_pos / 8;
        if byte_idx >= self.data.len() {
            return None;
        }
        let shift = 7 - (self.bit_pos % 8);
        self.bit_pos += 1;
        Some(((self.data[byte_idx] >> shift) & 1) as u32)
    }

    fn read_bits(&mut self, count: usize) -> Option<u32> {
        if count == 0 {
            return Some(0);
        }
        if count > 32 || count > self.remaining_bits() {
            return None;
        }
        let mut val = 0u32;
        for _ in 0..count {
            val = (val << 1) | self.read_bit()?;
        }
        Some(val)
    }

    fn skip_bits(&mut self, count: usize) -> Option<()> {
        if count > self.remaining_bits() {
            return None;
        }
        self.bit_pos += count;
        Some(())
    }

    fn read_ue(&mut self) -> Option<u32> {
        let mut leading_zeros = 0usize;
        while self.read_bit()? == 0 {
            leading_zeros += 1;
            if leading_zeros >= 32 {
                return None;
            }
        }
        if leading_zeros == 0 {
            return Some(0);
        }
        let suffix = self.read_bits(leading_zeros)?;
        let base = 1u32.checked_shl(leading_zeros as u32)?;
        base.checked_sub(1)?.checked_add(suffix)
    }

    fn read_se(&mut self) -> Option<i32> {
        let code = self.read_ue()?;
        let val = ((code + 1) >> 1) as i32;
        Some(if (code & 1) != 0 { val } else { -val })
    }
}

fn skip_h264_scaling_list(br: &mut BitReader<'_>, size: usize) -> Option<()> {
    let mut last_scale = 8i32;
    let mut next_scale = 8i32;
    for _ in 0..size {
        if next_scale != 0 {
            let delta = br.read_se()?;
            next_scale = (last_scale + delta + 256) % 256;
        }
        if next_scale != 0 {
            last_scale = next_scale;
        }
    }
    Some(())
}

/// Parses an H.264 SPS NAL unit (starting with NAL header byte, e.g. `0x67`) to `(width, height)`.
pub fn parse_h264_sps_dimensions(sps_nal: &[u8]) -> Option<(u32, u32)> {
    if sps_nal.len() < 4 {
        return None;
    }
    if (sps_nal[0] & 0x1F) != 7 {
        return None;
    }
    let rbsp = strip_emulation_prevention(&sps_nal[1..]);
    let mut br = BitReader::new(&rbsp);

    let profile_idc = br.read_bits(8)?;
    br.skip_bits(16)?; // constraint flags + level_idc
    let _sps_id = br.read_ue()?;

    let mut chroma_format_idc = 1u32;
    let mut separate_colour_plane_flag = 0u32;
    if matches!(
        profile_idc,
        100 | 110 | 122 | 244 | 44 | 83 | 86 | 118 | 128 | 138 | 139 | 134 | 135
    ) {
        chroma_format_idc = br.read_ue()?;
        if chroma_format_idc == 3 {
            separate_colour_plane_flag = br.read_bit()?;
        }
        let _bit_depth_luma = br.read_ue()?;
        let _bit_depth_chroma = br.read_ue()?;
        let _qpprime = br.read_bit()?;
        let scaling_matrix_present = br.read_bit()?;
        if scaling_matrix_present == 1 {
            let count = if chroma_format_idc != 3 { 8 } else { 12 };
            for i in 0..count {
                if br.read_bit()? == 1 {
                    skip_h264_scaling_list(&mut br, if i < 6 { 16 } else { 64 })?;
                }
            }
        }
    }

    let _log2_max_frame_num = br.read_ue()?;
    let poc_type = br.read_ue()?;
    if poc_type == 0 {
        let _log2_max_poc = br.read_ue()?;
    } else if poc_type == 1 {
        let _delta_pic_order = br.read_bit()?;
        let _offset_non_ref = br.read_se()?;
        let _offset_top_bottom = br.read_se()?;
        let num_ref_in_cycle = br.read_ue()?;
        if num_ref_in_cycle > 255 {
            return None;
        }
        for _ in 0..num_ref_in_cycle {
            let _ = br.read_se()?;
        }
    }

    let _max_num_ref_frames = br.read_ue()?;
    let _gaps_allowed = br.read_bit()?;
    let pic_width_in_mbs_minus1 = br.read_ue()?;
    let pic_height_in_map_units_minus1 = br.read_ue()?;
    let frame_mbs_only_flag = br.read_bit()?;
    if frame_mbs_only_flag == 0 {
        let _mb_adaptive = br.read_bit()?;
    }
    let _direct_8x8 = br.read_bit()?;
    let frame_cropping_flag = br.read_bit()?;

    let (crop_left, crop_right, crop_top, crop_bottom) = if frame_cropping_flag == 1 {
        (br.read_ue()?, br.read_ue()?, br.read_ue()?, br.read_ue()?)
    } else {
        (0, 0, 0, 0)
    };

    let raw_w = pic_width_in_mbs_minus1.checked_add(1)?.checked_mul(16)?;
    let raw_h = (2u32.checked_sub(frame_mbs_only_flag)?)
        .checked_mul(pic_height_in_map_units_minus1.checked_add(1)?)?
        .checked_mul(16)?;

    let chroma_array_type = if separate_colour_plane_flag == 0 {
        chroma_format_idc
    } else {
        0
    };
    let (crop_unit_x, crop_unit_y) = if chroma_array_type == 0 {
        (1u32, 2u32 - frame_mbs_only_flag)
    } else {
        let sub_w = if chroma_format_idc == 3 { 1u32 } else { 2u32 };
        let sub_h = if chroma_format_idc == 1 { 2u32 } else { 1u32 };
        (sub_w, sub_h * (2u32 - frame_mbs_only_flag))
    };

    let crop_w = crop_left.checked_add(crop_right)?.checked_mul(crop_unit_x)?;
    let crop_h = crop_top.checked_add(crop_bottom)?.checked_mul(crop_unit_y)?;
    let width = raw_w.checked_sub(crop_w)?;
    let height = raw_h.checked_sub(crop_h)?;

    if width == 0 || height == 0 || width > MAX_PARSED_DIMENSION || height > MAX_PARSED_DIMENSION {
        return None;
    }
    Some((width, height))
}

/// Parses an HEVC/H.265 SPS NAL unit (starting with 2-byte NAL header, type 33) to `(width, height)`.
pub fn parse_hevc_sps_dimensions(sps_nal: &[u8]) -> Option<(u32, u32)> {
    if sps_nal.len() < 16 {
        return None;
    }
    let nal_type = (sps_nal[0] >> 1) & 0x3F;
    if nal_type != 33 {
        return None;
    }
    let rbsp = strip_emulation_prevention(&sps_nal[2..]);
    let mut br = BitReader::new(&rbsp);

    let _vps_id = br.read_bits(4)?;
    let max_sub_layers_minus1 = br.read_bits(3)? as usize;
    if max_sub_layers_minus1 > 6 {
        return None;
    }
    let _temporal_nesting = br.read_bit()?;

    // profile_tier_level(1, max_sub_layers_minus1):
    // general_profile_space(2) + general_tier_flag(1) + general_profile_idc(5)
    // + general_profile_compatibility_flag(32) + general_constraint_indicator_flags(48)
    // + general_level_idc(8) = 96 bits.
    br.skip_bits(96)?;

    let mut sub_profile_present = [false; 7];
    let mut sub_level_present = [false; 7];
    for i in 0..max_sub_layers_minus1 {
        sub_profile_present[i] = br.read_bit()? == 1;
        sub_level_present[i] = br.read_bit()? == 1;
    }
    if max_sub_layers_minus1 > 0 {
        for _ in max_sub_layers_minus1..8 {
            br.skip_bits(2)?;
        }
    }
    for i in 0..max_sub_layers_minus1 {
        if sub_profile_present[i] {
            br.skip_bits(88)?;
        }
        if sub_level_present[i] {
            br.skip_bits(8)?;
        }
    }

    let _sps_id = br.read_ue()?;
    let chroma_format_idc = br.read_ue()?;
    if chroma_format_idc == 3 {
        let _separate_colour_plane = br.read_bit()?;
    }
    let pic_width = br.read_ue()?;
    let pic_height = br.read_ue()?;
    let conformance_window_flag = br.read_bit()?;

    let (crop_left, crop_right, crop_top, crop_bottom) = if conformance_window_flag == 1 {
        (br.read_ue()?, br.read_ue()?, br.read_ue()?, br.read_ue()?)
    } else {
        (0, 0, 0, 0)
    };

    let sub_w = if chroma_format_idc == 1 || chroma_format_idc == 2 {
        2u32
    } else {
        1u32
    };
    let sub_h = if chroma_format_idc == 1 { 2u32 } else { 1u32 };

    let crop_w = crop_left.checked_add(crop_right)?.checked_mul(sub_w)?;
    let crop_h = crop_top.checked_add(crop_bottom)?.checked_mul(sub_h)?;
    let width = pic_width.checked_sub(crop_w)?;
    let height = pic_height.checked_sub(crop_h)?;

    if width == 0 || height == 0 || width > MAX_PARSED_DIMENSION || height > MAX_PARSED_DIMENSION {
        return None;
    }
    Some((width, height))
}

/// Parses an H.264 Annex-B frame to extract `csd-0` (SPS), `csd-1` (PPS), dimensions, and keyframe flag.
pub fn parse_h264_annexb(data: &[u8]) -> AnnexBStreamInfo {
    let mut info = AnnexBStreamInfo::default();
    let mut sps_found = false;
    let mut pps_found = false;
    for nal in split_annexb_nals(data) {
        if nal.is_empty() {
            continue;
        }
        let nal_type = nal[0] & 0x1F;
        match nal_type {
            7 => {
                if !sps_found {
                    info.csd0.extend_from_slice(&[0, 0, 0, 1]);
                    info.csd0.extend_from_slice(nal);
                    sps_found = true;
                }
                if let Some((w, h)) = parse_h264_sps_dimensions(nal) {
                    info.width = w;
                    info.height = h;
                }
            }
            8 => {
                if !pps_found {
                    info.csd1.extend_from_slice(&[0, 0, 0, 1]);
                    info.csd1.extend_from_slice(nal);
                    pps_found = true;
                }
            }
            5 => {
                info.is_keyframe = true;
            }
            _ => {}
        }
    }
    info.has_config = !info.csd0.is_empty() && !info.csd1.is_empty();
    info
}

/// Parses an HEVC/H.265 Annex-B frame to extract `csd-0` (VPS + SPS + PPS concatenated per Android MediaCodec spec),
/// dimensions, and keyframe flag.
pub fn parse_hevc_annexb(data: &[u8]) -> AnnexBStreamInfo {
    let mut info = AnnexBStreamInfo::default();
    let mut vps: Option<&[u8]> = None;
    let mut sps: Option<&[u8]> = None;
    let mut pps: Option<&[u8]> = None;

    for nal in split_annexb_nals(data) {
        if nal.len() < 2 {
            continue;
        }
        let nal_type = (nal[0] >> 1) & 0x3F;
        match nal_type {
            32 => {
                if vps.is_none() {
                    vps = Some(nal);
                }
            }
            33 => {
                if sps.is_none() {
                    sps = Some(nal);
                }
                if let Some((w, h)) = parse_hevc_sps_dimensions(nal) {
                    info.width = w;
                    info.height = h;
                }
            }
            34 => {
                if pps.is_none() {
                    pps = Some(nal);
                }
            }
            16..=21 => {
                // BLA_W_LP..=CRA_NUT (includes IDR_W_RADL=19, IDR_N_LP=20, CRA_NUT=21)
                info.is_keyframe = true;
            }
            _ => {}
        }
    }

    if let (Some(sps_nal), Some(pps_nal)) = (sps, pps) {
        if let Some(vps_nal) = vps {
            info.csd0.extend_from_slice(&[0, 0, 0, 1]);
            info.csd0.extend_from_slice(vps_nal);
        }
        info.csd0.extend_from_slice(&[0, 0, 0, 1]);
        info.csd0.extend_from_slice(sps_nal);
        info.csd0.extend_from_slice(&[0, 0, 0, 1]);
        info.csd0.extend_from_slice(pps_nal);
        info.has_config = true;
    }
    info
}

fn read_leb128(data: &[u8], pos: &mut usize) -> Option<usize> {
    let mut value = 0usize;
    for i in 0..8 {
        if *pos >= data.len() {
            return None;
        }
        let byte = data[*pos];
        *pos += 1;
        value |= ((byte & 0x7F) as usize) << (i * 7);
        if (byte & 0x80) == 0 {
            return Some(value);
        }
    }
    None
}

/// Parses an AV1 OBU frame to detect Sequence Header OBU (type 1) and extract
/// `max_frame_width` & `max_frame_height` for `video/av01` hardware MediaCodec init.
pub fn parse_av1_obu_info(data: &[u8]) -> AnnexBStreamInfo {
    let mut info = AnnexBStreamInfo::default();
    let mut pos = 0usize;
    while pos < data.len() {
        let header = data[pos];
        pos += 1;
        if (header & 0x80) != 0 {
            break; // obu_forbidden_bit must be 0
        }
        let obu_type = (header >> 3) & 0x0F;
        let has_extension = (header & 0x04) != 0;
        let has_size = (header & 0x02) != 0;
        if has_extension {
            if pos >= data.len() {
                break;
            }
            pos += 1;
        }
        let obu_size = if has_size {
            let Some(sz) = read_leb128(data, &mut pos) else {
                break;
            };
            sz
        } else {
            data.len().saturating_sub(pos)
        };
        if pos.saturating_add(obu_size) > data.len() {
            break;
        }
        let payload = &data[pos..pos + obu_size];
        pos += obu_size;

        if obu_type == 1 {
            // OBU_SEQUENCE_HEADER
            info.is_keyframe = true;
            info.has_config = true;
            if let Some((w, h)) = parse_av1_sequence_header_dims(payload) {
                info.width = w;
                info.height = h;
            }
            break;
        }
    }
    info
}

fn parse_av1_sequence_header_dims(payload: &[u8]) -> Option<(u32, u32)> {
    let mut br = BitReader::new(payload);
    let _seq_profile = br.read_bits(3)?;
    let _still_picture = br.read_bit()?;
    let reduced_still_picture_header = br.read_bit()?;
    if reduced_still_picture_header == 1 {
        br.skip_bits(5)?; // seq_level_idx[0]
    } else {
        let timing_info_present = br.read_bit()?;
        if timing_info_present == 1 {
            br.skip_bits(32 + 32)?; // num_units_in_display_tick + time_scale
            let equal_picture_interval = br.read_bit()?;
            if equal_picture_interval == 1 {
                // uvlc
                let _ = br.read_ue()?;
            }
            let decoder_model_info_present = br.read_bit()?;
            if decoder_model_info_present == 1 {
                br.skip_bits(5 + 32 + 5 + 5)?;
            }
            let initial_display_delay_present = br.read_bit()?;
            let op_cnt_minus_1 = br.read_bits(5)? as usize;
            for _ in 0..=op_cnt_minus_1 {
                br.skip_bits(12)?; // operating_point_idc
                let seq_level = br.read_bits(5)?;
                if seq_level > 7 {
                    br.skip_bits(1)?; // seq_tier
                }
                if decoder_model_info_present == 1 {
                    let present = br.read_bit()?;
                    if present == 1 {
                        // Variable bit-width based on buffer_delay_length_minus_1; bail gracefully.
                        return None;
                    }
                }
                if initial_display_delay_present == 1 {
                    if br.read_bit()? == 1 {
                        br.skip_bits(4)?;
                    }
                }
            }
        } else {
            let initial_display_delay_present = br.read_bit()?;
            let op_cnt_minus_1 = br.read_bits(5)? as usize;
            for _ in 0..=op_cnt_minus_1 {
                br.skip_bits(12)?; // operating_point_idc
                let seq_level = br.read_bits(5)?;
                if seq_level > 7 {
                    br.skip_bits(1)?;
                }
                if initial_display_delay_present == 1 && br.read_bit()? == 1 {
                    br.skip_bits(4)?;
                }
            }
        }
    }

    let frame_width_bits = br.read_bits(4)? as usize + 1;
    let frame_height_bits = br.read_bits(4)? as usize + 1;
    let max_width = br.read_bits(frame_width_bits)? + 1;
    let max_height = br.read_bits(frame_height_bits)? + 1;
    if max_width == 0
        || max_height == 0
        || max_width > MAX_PARSED_DIMENSION
        || max_height > MAX_PARSED_DIMENSION
    {
        return None;
    }
    Some((max_width, max_height))
}

pub fn parse_stream_info(format: CodecFormat, data: &[u8]) -> AnnexBStreamInfo {
    match format {
        CodecFormat::H264 => parse_h264_annexb(data),
        CodecFormat::H265 => parse_hevc_annexb(data),
        CodecFormat::AV1 => parse_av1_obu_info(data),
        _ => AnnexBStreamInfo::default(),
    }
}

// -----------------------------------------------------------------------------
// Android Single-Track Zero-Copy Hardware Decoder Bridge (JNI)
// -----------------------------------------------------------------------------

#[cfg(target_os = "android")]
fn codec_candidates_from_android_ffi() -> Vec<AndroidCodecCandidate> {
    let Some(infos) = crate::android::ffi::get_codec_info() else {
        return Vec::new();
    };
    infos
        .codecs
        .into_iter()
        .map(|c| AndroidCodecCandidate {
            name: c.name,
            is_encoder: c.is_encoder,
            hw: c.hw,
            mime_type: c.mime_type,
            low_latency: c.low_latency,
            adaptive_playback: c.adaptive_playback,
            max_width: c.max_width,
            max_height: c.max_height,
        })
        .collect()
}

#[cfg(target_os = "android")]
pub fn best_hw_decoder(format: CodecFormat) -> Option<AndroidHwDecoderDescriptor> {
    let mime = mime_type_for_format(format)?;
    let candidates = codec_candidates_from_android_ffi();
    select_best_hw_decoder(&candidates, mime)
}

#[cfg(target_os = "android")]
pub fn has_hw_decoder(format: CodecFormat) -> bool {
    best_hw_decoder(format).is_some()
}

#[cfg(target_os = "android")]
pub struct AndroidMcDecoder {
    format: CodecFormat,
    decoder_id: i64,
    direct_buf: Option<GlobalRef>,
    direct_buf_ptr: *mut u8,
    direct_buf_cap: usize,
    configured_width: u32,
    configured_height: u32,
    cached_csd0: Vec<u8>,
    cached_csd1: Vec<u8>,
    has_configured: bool,
    frame_pts_counter: i64,
}

#[cfg(target_os = "android")]
unsafe impl Send for AndroidMcDecoder {}

#[cfg(target_os = "android")]
impl AndroidMcDecoder {
    const INITIAL_DIRECT_BUF_CAP: usize = 256 * 1024;
    const MAX_DIRECT_BUF_CAP: usize = 16 * 1024 * 1024;

    pub fn new(format: CodecFormat) -> Option<Self> {
        let descriptor = best_hw_decoder(format)?;
        let decoder_id = crate::android::ffi::with_decoder_bridge_env(|env, cls| {
            env.with_local_frame(8, |env| {
                let j_name = env.new_string(&descriptor.name)?;
                let j_mime = env.new_string(&descriptor.mime_type)?;
                let id = env
                    .call_static_method(
                        cls,
                        "createDecoder",
                        "(Ljava/lang/String;Ljava/lang/String;ZZII)J",
                        &[
                            JValue::Object(&JObject::from(j_name)),
                            JValue::Object(&JObject::from(j_mime)),
                            JValue::Bool(jboolean::from(descriptor.low_latency)),
                            JValue::Bool(jboolean::from(descriptor.adaptive_playback)),
                            JValue::Int(descriptor.max_width.min(i32::MAX as usize) as jint),
                            JValue::Int(descriptor.max_height.min(i32::MAX as usize) as jint),
                        ],
                    )?
                    .j()?;
                Ok(id)
            })
        })
        .ok()?;

        if decoder_id <= 0 {
            log::warn!(
                "VibeAndroidHardwareDecoderBridge.createDecoder failed for {} ({})",
                descriptor.name,
                descriptor.mime_type
            );
            return None;
        }

        log::info!(
            "Created AndroidMcDecoder id={} codec={} mime={} low_latency={} adaptive={}",
            decoder_id,
            descriptor.name,
            descriptor.mime_type,
            descriptor.low_latency,
            descriptor.adaptive_playback
        );

        Some(Self {
            format,
            decoder_id,
            direct_buf: None,
            direct_buf_ptr: std::ptr::null_mut(),
            direct_buf_cap: 0,
            configured_width: 0,
            configured_height: 0,
            cached_csd0: Vec::new(),
            cached_csd1: Vec::new(),
            has_configured: false,
            frame_pts_counter: 0,
        })
    }

    fn ensure_direct_buffer(&mut self, required: usize) -> bool {
        if required == 0 || required > Self::MAX_DIRECT_BUF_CAP {
            return false;
        }
        if self.direct_buf.is_some()
            && !self.direct_buf_ptr.is_null()
            && self.direct_buf_cap >= required
        {
            return true;
        }
        let target_cap = required
            .max(Self::INITIAL_DIRECT_BUF_CAP)
            .next_power_of_two()
            .min(Self::MAX_DIRECT_BUF_CAP);

        let allocated = crate::android::ffi::with_decoder_bridge_env(|env, _cls| {
            env.with_local_frame(8, |env| {
                let bb_cls = env.find_class("java/nio/ByteBuffer")?;
                let obj = env
                    .call_static_method(
                        bb_cls,
                        "allocateDirect",
                        "(I)Ljava/nio/ByteBuffer;",
                        &[JValue::Int(target_cap as jint)],
                    )?
                    .l()?;
                let jbb = JByteBuffer::from(obj);
                let ptr = env.get_direct_buffer_address(&jbb)?;
                let cap = env.get_direct_buffer_capacity(&jbb)?;
                let global = env.new_global_ref(jbb)?;
                Ok((global, ptr, cap))
            })
        });

        match allocated {
            Ok((global, ptr, cap)) if !ptr.is_null() && cap >= required => {
                self.direct_buf = Some(global);
                self.direct_buf_ptr = ptr;
                self.direct_buf_cap = cap;
                true
            }
            _ => false,
        }
    }

    pub fn decode(
        &mut self,
        frames: &EncodedVideoFrames,
        texture: &mut ImageTexture,
    ) -> AndroidMcDecodeStatus {
        let mut last_status = AndroidMcDecodeStatus::NoOutput;
        for frame in frames.frames.iter() {
            let payload: &[u8] = &frame.data;
            if payload.is_empty() {
                continue;
            }
            let status = self.decode_single_unit(payload, frame.pts, frame.key);
            match status {
                AndroidMcDecodeStatus::Frame => {
                    texture.texture = ANDROID_GL_HW_FRAME_TOKEN as *mut c_void;
                    texture.w = self.configured_width as usize;
                    texture.h = self.configured_height as usize;
                    last_status = AndroidMcDecodeStatus::Frame;
                }
                AndroidMcDecodeStatus::NoOutput => {
                    if last_status != AndroidMcDecodeStatus::Frame {
                        last_status = AndroidMcDecodeStatus::NoOutput;
                    }
                }
                AndroidMcDecodeStatus::NeedKeyframe => return AndroidMcDecodeStatus::NeedKeyframe,
                AndroidMcDecodeStatus::HardwareError(code) => {
                    return AndroidMcDecodeStatus::HardwareError(code);
                }
            }
        }
        last_status
    }

    fn decode_single_unit(
        &mut self,
        payload: &[u8],
        pts_ms: i64,
        proto_key: bool,
    ) -> AndroidMcDecodeStatus {
        let info = parse_stream_info(self.format, payload);
        let is_key = proto_key || info.is_keyframe;

        let mut csd_changed = false;
        if info.width > 0 && info.height > 0 {
            if info.width != self.configured_width || info.height != self.configured_height {
                self.configured_width = info.width;
                self.configured_height = info.height;
                csd_changed = true;
            }
        }
        if info.has_config && (!info.csd0.is_empty() || !info.csd1.is_empty()) {
            if info.csd0 != self.cached_csd0 || info.csd1 != self.cached_csd1 {
                self.cached_csd0 = info.csd0;
                self.cached_csd1 = info.csd1;
                csd_changed = true;
            }
        }

        // Before first successful configure, require config (SPS/PPS/VPS for H264/H265,
        // or Sequence Header for AV1) + real dimensions so low-tolerance SoCs never crash.
        if !self.has_configured {
            let ready = match self.format {
                CodecFormat::H264 => {
                    !self.cached_csd0.is_empty()
                        && !self.cached_csd1.is_empty()
                        && self.configured_width > 0
                        && self.configured_height > 0
                }
                CodecFormat::H265 => {
                    !self.cached_csd0.is_empty()
                        && self.configured_width > 0
                        && self.configured_height > 0
                }
                CodecFormat::AV1 => is_key,
                _ => false,
            };
            if !ready {
                return AndroidMcDecodeStatus::NeedKeyframe;
            }
            if self.configured_width == 0 || self.configured_height == 0 {
                self.configured_width = 1920;
                self.configured_height = 1080;
            }
            csd_changed = true;
        }

        let csd0_len = if csd_changed {
            self.cached_csd0.len()
        } else {
            0
        };
        let csd1_len = if csd_changed {
            self.cached_csd1.len()
        } else {
            0
        };
        let total_len = match csd0_len
            .checked_add(csd1_len)
            .and_then(|n| n.checked_add(payload.len()))
        {
            Some(n) if n > 0 => n,
            _ => return AndroidMcDecodeStatus::HardwareError(-10),
        };

        if !self.ensure_direct_buffer(total_len) {
            return AndroidMcDecodeStatus::HardwareError(-11);
        }

        // Pack [csd0 | csd1 | payload] into the reused DirectByteBuffer (zero GC).
        unsafe {
            let mut dst = self.direct_buf_ptr;
            if csd0_len > 0 {
                std::ptr::copy_nonoverlapping(self.cached_csd0.as_ptr(), dst, csd0_len);
                dst = dst.add(csd0_len);
            }
            if csd1_len > 0 {
                std::ptr::copy_nonoverlapping(self.cached_csd1.as_ptr(), dst, csd1_len);
                dst = dst.add(csd1_len);
            }
            std::ptr::copy_nonoverlapping(payload.as_ptr(), dst, payload.len());
        }

        self.frame_pts_counter = self.frame_pts_counter.wrapping_add(1);
        let pts_us = if pts_ms > 0 {
            pts_ms.saturating_mul(1000)
        } else {
            self.frame_pts_counter.saturating_mul(16_666)
        };

        let Some(direct_buf_ref) = self.direct_buf.as_ref() else {
            return AndroidMcDecodeStatus::HardwareError(-12);
        };

        let rc = crate::android::ffi::with_decoder_bridge_env(|env, cls| {
            env.with_local_frame(8, |env| {
                env.call_static_method(
                    cls,
                    "submitFrame",
                    "(JLjava/nio/ByteBuffer;IIIIIJZ)I",
                    &[
                        JValue::Long(self.decoder_id as jlong),
                        JValue::Object(direct_buf_ref.as_obj()),
                        JValue::Int(payload.len() as jint),
                        JValue::Int(csd0_len as jint),
                        JValue::Int(csd1_len as jint),
                        JValue::Int(self.configured_width as jint),
                        JValue::Int(self.configured_height as jint),
                        JValue::Long(pts_us as jlong),
                        JValue::Bool(jboolean::from(is_key)),
                    ],
                )?
                .i()
            })
        });

        match rc {
            Ok(ANDROID_MC_STATUS_GOT_FRAME) => {
                self.has_configured = true;
                AndroidMcDecodeStatus::Frame
            }
            Ok(ANDROID_MC_STATUS_NO_OUTPUT) => {
                self.has_configured = true;
                AndroidMcDecodeStatus::NoOutput
            }
            Ok(ANDROID_MC_STATUS_NEED_KEYFRAME) => {
                // Force CSD resend on the incoming keyframe after recoverable reset.
                self.has_configured = false;
                AndroidMcDecodeStatus::NeedKeyframe
            }
            Ok(err_code) => AndroidMcDecodeStatus::HardwareError(err_code),
            Err(_) => AndroidMcDecodeStatus::HardwareError(-13),
        }
    }
}

#[cfg(target_os = "android")]
impl Drop for AndroidMcDecoder {
    fn drop(&mut self) {
        if self.decoder_id > 0 {
            let id = self.decoder_id;
            let _ = crate::android::ffi::with_decoder_bridge_env(|env, cls| {
                env.with_local_frame(4, |env| {
                    env.call_static_method(
                        cls,
                        "releaseDecoder",
                        "(J)V",
                        &[JValue::Long(id as jlong)],
                    )?;
                    Ok(())
                })
            });
        }
        self.direct_buf = None;
        self.direct_buf_ptr = std::ptr::null_mut();
        self.direct_buf_cap = 0;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct BitWriter {
        bytes: Vec<u8>,
        cur: u8,
        bit_count: u8,
    }

    impl BitWriter {
        fn new() -> Self {
            Self {
                bytes: Vec::new(),
                cur: 0,
                bit_count: 0,
            }
        }

        fn push_bit(&mut self, bit: u32) {
            self.cur = (self.cur << 1) | ((bit & 1) as u8);
            self.bit_count += 1;
            if self.bit_count == 8 {
                self.bytes.push(self.cur);
                self.cur = 0;
                self.bit_count = 0;
            }
        }

        fn push_bits(&mut self, val: u32, count: usize) {
            for i in (0..count).rev() {
                self.push_bit((val >> i) & 1);
            }
        }

        fn push_ue(&mut self, val: u32) {
            let code = val + 1;
            let bits = 32 - code.leading_zeros() as usize;
            for _ in 0..(bits - 1) {
                self.push_bit(0);
            }
            self.push_bits(code, bits);
        }

        fn finish(mut self) -> Vec<u8> {
            self.push_bit(1); // rbsp_stop_one_bit
            if self.bit_count > 0 {
                self.cur <<= 8 - self.bit_count;
                self.bytes.push(self.cur);
            }
            self.bytes
        }
    }

    fn build_synthetic_h264_sps(profile_idc: u32, width: u32, height: u32) -> Vec<u8> {
        let mbs_w = (width + 15) / 16;
        let mbs_h = (height + 15) / 16;
        let crop_right = (mbs_w * 16 - width) / 2;
        let crop_bottom = (mbs_h * 16 - height) / 2;

        let mut bw = BitWriter::new();
        bw.push_bits(profile_idc, 8);
        bw.push_bits(0, 8); // constraint flags
        bw.push_bits(42, 8); // level 4.2
        bw.push_ue(0); // sps_id
        if profile_idc == 100 {
            bw.push_ue(1); // chroma_format_idc = 4:2:0
            bw.push_ue(0); // bit_depth_luma_minus8
            bw.push_ue(0); // bit_depth_chroma_minus8
            bw.push_bit(0); // qpprime
            bw.push_bit(0); // scaling_matrix_present
        }
        bw.push_ue(0); // log2_max_frame_num_minus4
        bw.push_ue(0); // pic_order_cnt_type
        bw.push_ue(0); // log2_max_pic_order_cnt_lsb_minus4
        bw.push_ue(1); // max_num_ref_frames
        bw.push_bit(0); // gaps_allowed
        bw.push_ue(mbs_w - 1);
        bw.push_ue(mbs_h - 1);
        bw.push_bit(1); // frame_mbs_only_flag
        bw.push_bit(1); // direct_8x8_inference_flag
        if crop_right > 0 || crop_bottom > 0 {
            bw.push_bit(1);
            bw.push_ue(0);
            bw.push_ue(crop_right);
            bw.push_ue(0);
            bw.push_ue(crop_bottom);
        } else {
            bw.push_bit(0);
        }
        let mut nal = vec![0x67]; // H.264 SPS NAL header
        nal.extend_from_slice(&bw.finish());
        nal
    }

    fn build_synthetic_hevc_sps(width: u32, height: u32, crop_bottom: u32) -> Vec<u8> {
        let mut bw = BitWriter::new();
        bw.push_bits(0, 4); // vps_id
        bw.push_bits(0, 3); // max_sub_layers_minus1 = 0
        bw.push_bit(1); // temporal_nesting
        // 96-bit profile_tier_level
        for _ in 0..12 {
            bw.push_bits(0, 8);
        }
        bw.push_ue(0); // sps_id
        bw.push_ue(1); // chroma_format_idc = 4:2:0
        bw.push_ue(width);
        bw.push_ue(height + crop_bottom * 2);
        if crop_bottom > 0 {
            bw.push_bit(1); // conformance_window_flag
            bw.push_ue(0); // left
            bw.push_ue(0); // right
            bw.push_ue(0); // top
            bw.push_ue(crop_bottom); // bottom
        } else {
            bw.push_bit(0);
        }
        let mut nal = vec![0x42, 0x01]; // HEVC SPS NAL header (type 33 << 1 = 0x42)
        nal.extend_from_slice(&bw.finish());
        nal
    }

    #[test]
    fn h264_annexb_extracts_csd_and_cropped_1080p_and_2k_dimensions() {
        let sps_1080 = build_synthetic_h264_sps(100, 1920, 1080);
        let pps = vec![0x68, 0xCE, 0x3C, 0x80];
        let idr = vec![0x65, 0x88, 0x84, 0x00];

        let mut stream = Vec::new();
        stream.extend_from_slice(&[0, 0, 0, 1]);
        stream.extend_from_slice(&sps_1080);
        stream.extend_from_slice(&[0, 0, 1]); // mixed 3-byte start code
        stream.extend_from_slice(&pps);
        stream.extend_from_slice(&[0, 0, 0, 1]);
        stream.extend_from_slice(&idr);

        let info = parse_h264_annexb(&stream);
        assert_eq!(info.width, 1920);
        assert_eq!(info.height, 1080);
        assert!(info.is_keyframe);
        assert!(info.has_config);
        assert_eq!(&info.csd0[..4], &[0, 0, 0, 1]);
        assert_eq!(&info.csd0[4..], sps_1080.as_slice());
        assert_eq!(&info.csd1[..4], &[0, 0, 0, 1]);
        assert_eq!(&info.csd1[4..], pps.as_slice());

        let sps_2k = build_synthetic_h264_sps(66, 2560, 1440);
        assert_eq!(parse_h264_sps_dimensions(&sps_2k), Some((2560, 1440)));
    }

    #[test]
    fn hevc_annexb_extracts_concatenated_vps_sps_pps_and_cropped_dimensions() {
        let vps = vec![0x40, 0x01, 0x0C, 0x01]; // type 32
        let sps = build_synthetic_hevc_sps(2560, 1440, 4); // raw 1448 -> cropped 1440
        let pps = vec![0x44, 0x01, 0xC1, 0x72]; // type 34
        let idr = vec![0x26, 0x01, 0xAF, 0x08]; // type 19 (IDR_W_RADL)

        let mut stream = Vec::new();
        for nal in [&vps, &sps, &pps, &idr] {
            stream.extend_from_slice(&[0, 0, 0, 1]);
            stream.extend_from_slice(nal);
        }

        let info = parse_hevc_annexb(&stream);
        assert_eq!(info.width, 2560);
        assert_eq!(info.height, 1440);
        assert!(info.is_keyframe);
        assert!(info.has_config);
        assert!(info.csd1.is_empty());
        // Android HEVC MediaCodec requires VPS+SPS+PPS concatenated in csd-0.
        let csd_nals = split_annexb_nals(&info.csd0);
        assert_eq!(csd_nals.len(), 3);
        assert_eq!(csd_nals[0], vps.as_slice());
        assert_eq!(csd_nals[1], sps.as_slice());
        assert_eq!(csd_nals[2], pps.as_slice());
    }

    #[test]
    fn emulation_prevention_bytes_are_stripped_before_sps_parse() {
        let raw = vec![0x00, 0x00, 0x03, 0x01, 0x00, 0x00, 0x03, 0x00, 0x55];
        let stripped = strip_emulation_prevention(&raw);
        assert_eq!(stripped, vec![0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x55]);
    }

    #[test]
    fn hardware_decoder_selector_rejects_software_and_encoders_and_prefers_low_latency() {
        let candidates = vec![
            AndroidCodecCandidate {
                name: "c2.android.avc.decoder".to_owned(),
                is_encoder: false,
                hw: Some(true), // even if misreported, name filter catches software codec
                mime_type: "video/avc".to_owned(),
                low_latency: Some(true),
                adaptive_playback: Some(true),
                max_width: 4096,
                max_height: 2160,
            },
            AndroidCodecCandidate {
                name: "c2.qti.avc.encoder".to_owned(),
                is_encoder: true,
                hw: Some(true),
                mime_type: "video/avc".to_owned(),
                low_latency: Some(true),
                adaptive_playback: Some(true),
                max_width: 4096,
                max_height: 2160,
            },
            AndroidCodecCandidate {
                name: "OMX.qcom.video.decoder.avc".to_owned(),
                is_encoder: false,
                hw: Some(true),
                mime_type: "video/avc".to_owned(),
                low_latency: Some(false),
                adaptive_playback: Some(true),
                max_width: 4096,
                max_height: 2160,
            },
            AndroidCodecCandidate {
                name: "c2.qti.avc.decoder.low_latency".to_owned(),
                is_encoder: false,
                hw: Some(true),
                mime_type: "video/avc".to_owned(),
                low_latency: Some(true),
                adaptive_playback: Some(true),
                max_width: 4096,
                max_height: 2160,
            },
            AndroidCodecCandidate {
                name: "c2.mtk.av1.decoder".to_owned(),
                is_encoder: false,
                hw: Some(true),
                mime_type: "video/av01".to_owned(),
                low_latency: Some(true),
                adaptive_playback: Some(true),
                max_width: 3840,
                max_height: 2160,
            },
        ];

        let avc = select_best_hw_decoder(&candidates, "video/avc").unwrap();
        assert_eq!(avc.name, "c2.qti.avc.decoder.low_latency");
        assert!(avc.low_latency);
        assert!(avc.adaptive_playback);

        let av1 = select_best_hw_decoder(&candidates, "video/av01").unwrap();
        assert_eq!(av1.name, "c2.mtk.av1.decoder");

        assert!(select_best_hw_decoder(&candidates, "video/hevc").is_none());
    }

    #[test]
    fn fallback_state_machine_degrades_on_first_frame_or_consecutive_errors_but_survives_reset() {
        // First-frame fatal hardware error degrades immediately.
        let mut first_fail = AndroidMcFallbackTracker::new();
        assert_eq!(
            first_fail.record(AndroidMcDecodeStatus::HardwareError(-1)),
            AndroidMcFallbackDecision::DegradeToSoftware
        );
        assert!(first_fail.is_degraded());

        // Steady-state decoder survives recoverable reset and single transient error,
        // then degrades cleanly after 2 consecutive hardware errors.
        let mut tracker = AndroidMcFallbackTracker::new();
        assert_eq!(
            tracker.record(AndroidMcDecodeStatus::NeedKeyframe),
            AndroidMcFallbackDecision::RequestKeyframe
        );
        assert_eq!(
            tracker.record(AndroidMcDecodeStatus::Frame),
            AndroidMcFallbackDecision::ContinueFrame
        );
        assert!(tracker.decoded_any());

        // Single transient error retries, then next successful frame resets counter.
        assert_eq!(
            tracker.record(AndroidMcDecodeStatus::HardwareError(-2)),
            AndroidMcFallbackDecision::RetryHardwareError
        );
        assert_eq!(tracker.consecutive_errors(), 1);
        assert_eq!(
            tracker.record(AndroidMcDecodeStatus::Frame),
            AndroidMcFallbackDecision::ContinueFrame
        );
        assert_eq!(tracker.consecutive_errors(), 0);

        // Two consecutive hardware errors trigger degradation to software decode.
        assert_eq!(
            tracker.record(AndroidMcDecodeStatus::HardwareError(-3)),
            AndroidMcFallbackDecision::RetryHardwareError
        );
        assert_eq!(
            tracker.record(AndroidMcDecodeStatus::HardwareError(-4)),
            AndroidMcFallbackDecision::DegradeToSoftware
        );
        assert!(tracker.is_degraded());
    }

    #[test]
    fn vpx_color_metadata_maps_bt601_bt709_bt2020_and_range() {
        // Unknown defaults to BT.601 studio range (matches libyuv ARGBToI444).
        assert_eq!(map_vpx_color_metadata(0, 0), (1, 1, false));
        // BT.709 full range
        assert_eq!(map_vpx_color_metadata(2, 1), (0, 1, true));
        // BT.2020 studio range
        assert_eq!(map_vpx_color_metadata(5, 0), (2, 2, false));
    }

    #[test]
    fn android_gl_canvas_handle_bit_62_distinguishes_native_handles() {
        assert!(!is_vibe_android_gl_canvas_handle(0));
        assert!(!is_vibe_android_gl_canvas_handle(42));
        assert!(is_vibe_android_gl_canvas_handle(
            VIBE_ANDROID_GL_CANVAS_HANDLE_BIT | 1
        ));
    }
}

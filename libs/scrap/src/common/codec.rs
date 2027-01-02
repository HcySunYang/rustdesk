use std::{
    collections::HashMap,
    ops::{Deref, DerefMut},
    sync::{Arc, Mutex},
    time::Instant,
};

#[cfg(target_os = "android")]
use crate::android_mc::{
    android_gl_canvas_enabled, has_hw_decoder, map_vpx_color_metadata, publish_android_yuv_frame,
    AndroidMcDecoder, AndroidMcFallbackDecision, AndroidMcFallbackTracker,
    ANDROID_GL_YUV_FRAME_TOKEN,
};
#[cfg(feature = "hwcodec")]
use crate::hwcodec::*;
#[cfg(any(target_os = "macos", target_os = "ios"))]
use crate::macos_vt::{
    apple_vt_zerocopy_decode_enabled, MacVtDecodePixelFormat, MacVtDecodeStatus, MacVtDecoder,
};
#[cfg(target_os = "macos")]
use crate::macos_vt::{
    macos_vt_zerocopy_enabled, set_mac_vt_encode_disabled, MacVtEncoder, MacVtEncoderConfig,
};
#[cfg(feature = "mediacodec")]
use crate::mediacodec::{MediaCodecDecoder, H264_DECODER_SUPPORT, H265_DECODER_SUPPORT};
#[cfg(feature = "vram")]
use crate::vram::*;
use crate::{
    aom::{self, AomDecoder, AomEncoder, AomEncoderConfig},
    common::GoogleImage,
    vpxcodec::{self, VpxDecoder, VpxDecoderConfig, VpxEncoder, VpxEncoderConfig, VpxVideoCodecId},
    CodecFormat, EncodeInput, EncodeYuvFormat, ImageRgb, ImageTexture,
};

use base::message_proto::{
    supported_decoding::PreferCodec, video_frame, Chroma, CodecAbility, EncodedVideoFrames,
    SupportedDecoding, SupportedEncoding, VideoFrame,
};
#[cfg(any(
    feature = "hwcodec",
    feature = "mediacodec",
    feature = "vram",
    target_os = "windows"
))]
use hbb_common::config::option2bool;
use hbb_common::{
    anyhow::anyhow,
    bail,
    config::{Config, PeerConfig},
    lazy_static, log,
    sysinfo::System,
    ResultType,
};

lazy_static::lazy_static! {
    static ref PEER_DECODINGS: Arc<Mutex<HashMap<i32, SupportedDecoding>>> = Default::default();
    static ref ENCODE_CODEC_FORMAT: Arc<Mutex<CodecFormat>> = Arc::new(Mutex::new(CodecFormat::VP9));
    static ref THREAD_LOG_TIME: Arc<Mutex<Option<Instant>>> = Arc::new(Mutex::new(None));
    static ref USABLE_ENCODING: Arc<Mutex<Option<SupportedEncoding>>> = Arc::new(Mutex::new(None));
}

pub const ENCODE_NEED_SWITCH: &'static str = "ENCODE_NEED_SWITCH";

#[derive(Debug, Clone)]
pub enum EncoderCfg {
    VPX(VpxEncoderConfig),
    AOM(AomEncoderConfig),
    #[cfg(feature = "hwcodec")]
    HWRAM(HwRamEncoderConfig),
    #[cfg(feature = "vram")]
    VRAM(VRamEncoderConfig),
    #[cfg(target_os = "macos")]
    MacVt(MacVtEncoderConfig),
}

pub trait EncoderApi {
    fn new(cfg: EncoderCfg, i444: bool) -> ResultType<Self>
    where
        Self: Sized;

    fn encode_to_message(&mut self, frame: EncodeInput, ms: i64) -> ResultType<VideoFrame>;

    fn yuvfmt(&self) -> EncodeYuvFormat;

    #[cfg(any(feature = "vram", target_os = "macos"))]
    fn input_texture(&self) -> bool {
        false
    }

    fn set_quality(&mut self, ratio: f32) -> ResultType<()>;

    fn set_max_bitrate(&mut self, _max_kbps: Option<u32>) -> ResultType<()> {
        Ok(())
    }

    fn set_fps(&mut self, _fps: u32) -> ResultType<()> {
        Ok(())
    }

    fn flush_pending(&mut self) -> ResultType<VideoFrame> {
        Ok(VideoFrame::new())
    }

    fn supports_120fps(&self) -> bool {
        false
    }

    fn request_keyframe(&mut self) -> bool {
        false
    }

    fn bitrate(&self) -> u32;

    fn support_changing_quality(&self) -> bool;

    fn latency_free(&self) -> bool;

    fn is_hardware(&self) -> bool;

    fn disable(&self);
}

pub struct Encoder {
    pub codec: Box<dyn EncoderApi>,
}

impl Deref for Encoder {
    type Target = Box<dyn EncoderApi>;

    fn deref(&self) -> &Self::Target {
        &self.codec
    }
}

impl DerefMut for Encoder {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.codec
    }
}

pub struct Decoder {
    vp8: Option<VpxDecoder>,
    vp9: Option<VpxDecoder>,
    av1: Option<AomDecoder>,
    #[cfg(feature = "hwcodec")]
    h264_ram: Option<HwRamDecoder>,
    #[cfg(feature = "hwcodec")]
    h265_ram: Option<HwRamDecoder>,
    #[cfg(feature = "vram")]
    h264_vram: Option<VRamDecoder>,
    #[cfg(feature = "vram")]
    h265_vram: Option<VRamDecoder>,
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    h264_mac_vt: Option<MacVtDecoder>,
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    h265_mac_vt: Option<MacVtDecoder>,
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    mac_vt_err_count: u8,
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    mac_vt_decoded_any: bool,
    #[cfg(all(any(target_os = "macos", target_os = "ios"), feature = "hwcodec"))]
    mac_vt_fallback_awaiting_keyframe: bool,
    #[cfg(feature = "mediacodec")]
    h264_media_codec: MediaCodecDecoder,
    #[cfg(feature = "mediacodec")]
    h265_media_codec: MediaCodecDecoder,
    #[cfg(target_os = "android")]
    h264_android_mc: Option<AndroidMcDecoder>,
    #[cfg(target_os = "android")]
    h265_android_mc: Option<AndroidMcDecoder>,
    #[cfg(target_os = "android")]
    av1_android_mc: Option<AndroidMcDecoder>,
    #[cfg(target_os = "android")]
    android_mc_fallback: AndroidMcFallbackTracker,
    #[cfg(target_os = "android")]
    android_gl_yuv: bool,
    format: CodecFormat,
    valid: bool,
    #[cfg(feature = "hwcodec")]
    i420: Vec<u8>,
}

#[derive(Debug, Clone)]
pub enum EncodingUpdate {
    Update(i32, SupportedDecoding),
    Remove(i32),
    NewOnlyVP9(i32),
    Check,
}

impl Encoder {
    pub fn new(config: EncoderCfg, i444: bool) -> ResultType<Encoder> {
        log::info!("new encoder: {config:?}, i444: {i444}");
        match config {
            EncoderCfg::VPX(_) => Ok(Encoder {
                codec: Box::new(VpxEncoder::new(config, i444)?),
            }),
            EncoderCfg::AOM(_) => Ok(Encoder {
                codec: Box::new(AomEncoder::new(config, i444)?),
            }),

            #[cfg(feature = "hwcodec")]
            EncoderCfg::HWRAM(_) => match HwRamEncoder::new(config, i444) {
                Ok(hw) => Ok(Encoder {
                    codec: Box::new(hw),
                }),
                Err(e) => {
                    log::error!("new hw encoder failed: {e:?}, clear config");
                    HwCodecConfig::clear(false, true);
                    *ENCODE_CODEC_FORMAT.lock().unwrap() = CodecFormat::VP9;
                    Err(e)
                }
            },
            #[cfg(feature = "vram")]
            EncoderCfg::VRAM(_) => match VRamEncoder::new(config, i444) {
                Ok(tex) => Ok(Encoder {
                    codec: Box::new(tex),
                }),
                Err(e) => {
                    log::error!("new vram encoder failed: {e:?}, clear config");
                    HwCodecConfig::clear(true, true);
                    *ENCODE_CODEC_FORMAT.lock().unwrap() = CodecFormat::VP9;
                    Err(e)
                }
            },
            #[cfg(target_os = "macos")]
            EncoderCfg::MacVt(_) => match MacVtEncoder::new(config, i444) {
                Ok(vt) => Ok(Encoder {
                    codec: Box::new(vt),
                }),
                Err(e) => {
                    log::error!("new mac_vt encoder failed: {e:?}");
                    set_mac_vt_encode_disabled(true);
                    Err(e)
                }
            },
        }
    }

    pub fn update(update: EncodingUpdate) {
        log::info!("update:{:?}", update);
        let mut decodings = PEER_DECODINGS.lock().unwrap();
        match update {
            EncodingUpdate::Update(id, decoding) => {
                decodings.insert(id, decoding);
            }
            EncodingUpdate::Remove(id) => {
                decodings.remove(&id);
            }
            EncodingUpdate::NewOnlyVP9(id) => {
                decodings.insert(
                    id,
                    SupportedDecoding {
                        ability_vp9: 1,
                        ..Default::default()
                    },
                );
            }
            EncodingUpdate::Check => {}
        }

        let vp8_useable = decodings.len() > 0 && decodings.iter().all(|(_, s)| s.ability_vp8 > 0);
        let av1_useable = decodings.len() > 0
            && decodings.iter().all(|(_, s)| s.ability_av1 > 0)
            && !disable_av1();
        let _all_support_h264_decoding =
            decodings.len() > 0 && decodings.iter().all(|(_, s)| s.ability_h264 > 0);
        let _all_support_h265_decoding =
            decodings.len() > 0 && decodings.iter().all(|(_, s)| s.ability_h265 > 0);
        #[allow(unused_mut)]
        let mut h264vram_encoding = false;
        #[allow(unused_mut)]
        let mut h265vram_encoding = false;
        #[cfg(feature = "vram")]
        if enable_vram_option(true) {
            if _all_support_h264_decoding {
                if VRamEncoder::available(CodecFormat::H264).len() > 0 {
                    h264vram_encoding = true;
                }
            }
            if _all_support_h265_decoding {
                if VRamEncoder::available(CodecFormat::H265).len() > 0 {
                    h265vram_encoding = true;
                }
            }
        }
        #[cfg(target_os = "macos")]
        if macos_vt_zerocopy_enabled() {
            if _all_support_h264_decoding && MacVtEncoder::is_available(CodecFormat::H264) {
                h264vram_encoding = true;
            }
            if _all_support_h265_decoding && MacVtEncoder::is_available(CodecFormat::H265) {
                h265vram_encoding = true;
            }
        }
        #[allow(unused_mut)]
        let mut h264hw_encoding: Option<String> = None;
        #[allow(unused_mut)]
        let mut h265hw_encoding: Option<String> = None;
        #[cfg(feature = "hwcodec")]
        if enable_hwcodec_option() {
            if _all_support_h264_decoding {
                h264hw_encoding =
                    HwRamEncoder::try_get(CodecFormat::H264).map_or(None, |c| Some(c.name));
            }
            if _all_support_h265_decoding {
                h265hw_encoding =
                    HwRamEncoder::try_get(CodecFormat::H265).map_or(None, |c| Some(c.name));
            }
        }
        let h264_useable =
            _all_support_h264_decoding && (h264vram_encoding || h264hw_encoding.is_some());
        let h265_useable =
            _all_support_h265_decoding && (h265vram_encoding || h265hw_encoding.is_some());
        let mut format = ENCODE_CODEC_FORMAT.lock().unwrap();
        let preferences: Vec<_> = decodings
            .iter()
            .filter(|(_, s)| {
                s.prefer == PreferCodec::VP9.into()
                    || s.prefer == PreferCodec::VP8.into() && vp8_useable
                    || s.prefer == PreferCodec::AV1.into() && av1_useable
                    || s.prefer == PreferCodec::H264.into() && h264_useable
                    || s.prefer == PreferCodec::H265.into() && h265_useable
            })
            .map(|(_, s)| s.prefer)
            .collect();
        *USABLE_ENCODING.lock().unwrap() = Some(SupportedEncoding {
            vp8: vp8_useable,
            av1: av1_useable,
            h264: h264_useable,
            h265: h265_useable,
            ..Default::default()
        });
        // find the most frequent preference
        let mut counts = Vec::new();
        for pref in &preferences {
            match counts.iter_mut().find(|(p, _)| p == pref) {
                Some((_, count)) => *count += 1,
                None => counts.push((pref.clone(), 1)),
            }
        }
        let max_count = counts.iter().map(|(_, count)| *count).max().unwrap_or(0);
        let (most_frequent, _) = counts
            .into_iter()
            .find(|(_, count)| *count == max_count)
            .unwrap_or((PreferCodec::Auto.into(), 0));
        let preference = most_frequent.enum_value_or(PreferCodec::Auto);

        // auto: h265 > h264 > av1/vp9/vp8
        let av1_test = Config::get_option(base::config::keys::OPTION_AV1_TEST) != "N";
        let mut auto_codec = if av1_useable && av1_test {
            CodecFormat::AV1
        } else {
            CodecFormat::VP9
        };
        if h264_useable {
            auto_codec = CodecFormat::H264;
        }
        if h265_useable {
            auto_codec = CodecFormat::H265;
        }
        if auto_codec == CodecFormat::VP9 || auto_codec == CodecFormat::AV1 {
            let mut system = System::new();
            system.refresh_memory();
            if vp8_useable && system.total_memory() <= 4 * 1024 * 1024 * 1024 {
                // 4 Gb
                auto_codec = CodecFormat::VP8
            }
        }

        *format = match preference {
            PreferCodec::VP8 => CodecFormat::VP8,
            PreferCodec::VP9 => CodecFormat::VP9,
            PreferCodec::AV1 => CodecFormat::AV1,
            PreferCodec::H264 => {
                if h264vram_encoding || h264hw_encoding.is_some() {
                    CodecFormat::H264
                } else {
                    auto_codec
                }
            }
            PreferCodec::H265 => {
                if h265vram_encoding || h265hw_encoding.is_some() {
                    CodecFormat::H265
                } else {
                    auto_codec
                }
            }
            PreferCodec::Auto => auto_codec,
        };
        if decodings.len() > 0 {
            log::info!(
                "usable: vp8={vp8_useable}, av1={av1_useable}, h264={h264_useable}, h265={h265_useable}",
            );
            log::info!(
                "connection count: {}, used preference: {:?}, encoder: {:?}",
                decodings.len(),
                preference,
                *format
            )
        }
    }

    #[inline]
    pub fn negotiated_codec() -> CodecFormat {
        ENCODE_CODEC_FORMAT.lock().unwrap().clone()
    }

    pub fn supported_encoding() -> SupportedEncoding {
        #[allow(unused_mut)]
        let mut encoding = SupportedEncoding {
            vp8: true,
            av1: !disable_av1(),
            i444: Some(CodecAbility {
                vp9: true,
                av1: true,
                ..Default::default()
            })
            .into(),
            ..Default::default()
        };
        #[cfg(feature = "hwcodec")]
        if enable_hwcodec_option() {
            encoding.h264 |= HwRamEncoder::try_get(CodecFormat::H264).is_some();
            encoding.h265 |= HwRamEncoder::try_get(CodecFormat::H265).is_some();
        }
        #[cfg(feature = "vram")]
        if enable_vram_option(true) {
            encoding.h264 |= VRamEncoder::available(CodecFormat::H264).len() > 0;
            encoding.h265 |= VRamEncoder::available(CodecFormat::H265).len() > 0;
        }
        #[cfg(target_os = "macos")]
        if macos_vt_zerocopy_enabled() {
            encoding.h264 |= MacVtEncoder::is_available(CodecFormat::H264);
            encoding.h265 |= MacVtEncoder::is_available(CodecFormat::H265);
        }
        encoding
    }

    pub fn usable_encoding() -> Option<SupportedEncoding> {
        USABLE_ENCODING.lock().unwrap().clone()
    }

    pub fn set_fallback(config: &EncoderCfg) {
        let format = match config {
            EncoderCfg::VPX(vpx) => match vpx.codec {
                VpxVideoCodecId::VP8 => CodecFormat::VP8,
                VpxVideoCodecId::VP9 => CodecFormat::VP9,
            },
            EncoderCfg::AOM(_) => CodecFormat::AV1,
            #[cfg(feature = "hwcodec")]
            EncoderCfg::HWRAM(hw) => {
                let name = hw.name.to_lowercase();
                if name.contains("vp8") {
                    CodecFormat::VP8
                } else if name.contains("vp9") {
                    CodecFormat::VP9
                } else if name.contains("av1") {
                    CodecFormat::AV1
                } else if name.contains("h264") {
                    CodecFormat::H264
                } else {
                    CodecFormat::H265
                }
            }
            #[cfg(feature = "vram")]
            EncoderCfg::VRAM(vram) => match vram.feature.data_format {
                hwcodec::common::DataFormat::H264 => CodecFormat::H264,
                hwcodec::common::DataFormat::H265 => CodecFormat::H265,
                _ => {
                    log::error!(
                        "should not reach here, vram not support {:?}",
                        vram.feature.data_format
                    );
                    return;
                }
            },
            #[cfg(target_os = "macos")]
            EncoderCfg::MacVt(vt) => vt.format,
        };
        let current = ENCODE_CODEC_FORMAT.lock().unwrap().clone();
        if current != format {
            log::info!("codec fallback: {:?} -> {:?}", current, format);
            *ENCODE_CODEC_FORMAT.lock().unwrap() = format;
        }
    }

    pub fn use_i444(config: &EncoderCfg) -> bool {
        let decodings = PEER_DECODINGS.lock().unwrap().clone();
        let prefer_i444 = decodings
            .iter()
            .all(|d| d.1.prefer_chroma == Chroma::I444.into());
        let i444_useable = match config {
            EncoderCfg::VPX(vpx) => match vpx.codec {
                VpxVideoCodecId::VP8 => false,
                VpxVideoCodecId::VP9 => decodings.iter().all(|d| d.1.i444.vp9),
            },
            EncoderCfg::AOM(_) => decodings.iter().all(|d| d.1.i444.av1),
            #[cfg(feature = "hwcodec")]
            EncoderCfg::HWRAM(_) => false,
            #[cfg(feature = "vram")]
            EncoderCfg::VRAM(_) => false,
            #[cfg(target_os = "macos")]
            EncoderCfg::MacVt(_) => false,
        };
        prefer_i444 && i444_useable && !decodings.is_empty()
    }
}

impl Decoder {
    pub fn supported_decodings(
        id_for_perfer: Option<&str>,
        _use_texture_render: bool,
        _luid: Option<i64>,
        mark_unsupported: &Vec<CodecFormat>,
    ) -> SupportedDecoding {
        let (prefer, prefer_chroma) = Self::preference(id_for_perfer);

        #[allow(unused_mut)]
        let mut decoding = SupportedDecoding {
            ability_vp8: 1,
            ability_vp9: 1,
            ability_av1: if disable_av1() { 0 } else { 1 },
            i444: Some(CodecAbility {
                vp9: true,
                av1: true,
                ..Default::default()
            })
            .into(),
            prefer: prefer.into(),
            prefer_chroma: prefer_chroma.into(),
            ..Default::default()
        };
        #[cfg(feature = "hwcodec")]
        {
            decoding.ability_h264 |= if HwRamDecoder::try_get(CodecFormat::H264).is_some() {
                1
            } else {
                0
            };
            decoding.ability_h265 |= if HwRamDecoder::try_get(CodecFormat::H265).is_some() {
                1
            } else {
                0
            };
        }
        #[cfg(feature = "vram")]
        if enable_vram_option(false) && _use_texture_render {
            decoding.ability_h264 |= if VRamDecoder::available(CodecFormat::H264, _luid).len() > 0 {
                1
            } else {
                0
            };
            decoding.ability_h265 |= if VRamDecoder::available(CodecFormat::H265, _luid).len() > 0 {
                1
            } else {
                0
            };
        }
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        if apple_vt_zerocopy_decode_enabled()
            && _use_texture_render
            && _luid.unwrap_or_default() != 0
        {
            decoding.ability_h264 |= 1;
            decoding.ability_h265 |= 1;
        }
        #[cfg(target_os = "android")]
        if _use_texture_render && _luid.unwrap_or_default() != 0 && android_gl_canvas_enabled() {
            if has_hw_decoder(CodecFormat::H264) {
                decoding.ability_h264 |= 1;
            }
            if has_hw_decoder(CodecFormat::H265) {
                decoding.ability_h265 |= 1;
            }
        }
        #[cfg(feature = "mediacodec")]
        if enable_hwcodec_option() {
            decoding.ability_h264 =
                if H264_DECODER_SUPPORT.load(std::sync::atomic::Ordering::SeqCst) {
                    1
                } else {
                    0
                };
            decoding.ability_h265 =
                if H265_DECODER_SUPPORT.load(std::sync::atomic::Ordering::SeqCst) {
                    1
                } else {
                    0
                };
        }
        for unsupported in mark_unsupported {
            match unsupported {
                CodecFormat::VP8 => decoding.ability_vp8 = 0,
                CodecFormat::VP9 => decoding.ability_vp9 = 0,
                CodecFormat::AV1 => decoding.ability_av1 = 0,
                CodecFormat::H264 => decoding.ability_h264 = 0,
                CodecFormat::H265 => decoding.ability_h265 = 0,
                _ => {}
            }
        }
        decoding
    }

    pub fn new(format: CodecFormat, _luid: Option<i64>) -> Decoder {
        log::info!("try create new decoder, format: {format:?}, _luid: {_luid:?}");
        let (mut vp8, mut vp9, mut av1) = (None, None, None);
        #[cfg(feature = "hwcodec")]
        let (mut h264_ram, mut h265_ram) = (None, None);
        #[cfg(feature = "vram")]
        let (mut h264_vram, mut h265_vram) = (None, None);
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        let (mut h264_mac_vt, mut h265_mac_vt) = (None, None);
        #[cfg(feature = "mediacodec")]
        let (mut h264_media_codec, mut h265_media_codec) = (None, None);
        #[cfg(target_os = "android")]
        let (mut h264_android_mc, mut h265_android_mc, mut av1_android_mc) = (None, None, None);
        #[cfg(target_os = "android")]
        let android_gl_yuv = _luid.unwrap_or_default() != 0 && android_gl_canvas_enabled();
        let mut valid = false;

        match format {
            CodecFormat::VP8 => {
                match VpxDecoder::new(VpxDecoderConfig {
                    codec: VpxVideoCodecId::VP8,
                }) {
                    Ok(v) => vp8 = Some(v),
                    Err(e) => log::error!("create VP8 decoder failed: {}", e),
                }
                valid = vp8.is_some();
            }
            CodecFormat::VP9 => {
                match VpxDecoder::new(VpxDecoderConfig {
                    codec: VpxVideoCodecId::VP9,
                }) {
                    Ok(v) => vp9 = Some(v),
                    Err(e) => log::error!("create VP9 decoder failed: {}", e),
                }
                valid = vp9.is_some();
            }
            CodecFormat::AV1 => {
                #[cfg(target_os = "android")]
                if !valid && android_gl_yuv && has_hw_decoder(CodecFormat::AV1) {
                    av1_android_mc = AndroidMcDecoder::new(CodecFormat::AV1);
                    valid = av1_android_mc.is_some();
                }
                if !valid {
                    match AomDecoder::new() {
                        Ok(v) => av1 = Some(v),
                        Err(e) => log::error!("create AV1 decoder failed: {}", e),
                    }
                    valid = av1.is_some();
                }
            }
            CodecFormat::H264 => {
                #[cfg(feature = "vram")]
                if !valid && enable_vram_option(false) && _luid.clone().unwrap_or_default() != 0 {
                    match VRamDecoder::new(format, _luid) {
                        Ok(v) => h264_vram = Some(v),
                        Err(e) => log::error!("create H264 vram decoder failed: {}", e),
                    }
                    valid = h264_vram.is_some();
                }
                #[cfg(any(target_os = "macos", target_os = "ios"))]
                if !valid && _luid.unwrap_or_default() != 0 && apple_vt_zerocopy_decode_enabled() {
                    #[cfg(target_os = "ios")]
                    let res =
                        MacVtDecoder::new_with_format(format, MacVtDecodePixelFormat::Nv12_420v);
                    #[cfg(target_os = "macos")]
                    let res = MacVtDecoder::new(format);
                    match res {
                        Ok(v) => h264_mac_vt = Some(v),
                        Err(e) => log::error!("create H264 mac_vt decoder failed: {}", e),
                    }
                    valid = h264_mac_vt.is_some();
                }
                #[cfg(target_os = "android")]
                if !valid && android_gl_yuv {
                    h264_android_mc = AndroidMcDecoder::new(format);
                    if h264_android_mc.is_none() {
                        log::warn!("create H264 android_mc decoder failed");
                    }
                    valid = h264_android_mc.is_some();
                }
                #[cfg(feature = "hwcodec")]
                if !valid {
                    match HwRamDecoder::new(format) {
                        Ok(v) => h264_ram = Some(v),
                        Err(e) => log::error!("create H264 ram decoder failed: {}", e),
                    }
                    valid = h264_ram.is_some();
                }
                #[cfg(feature = "mediacodec")]
                if !valid && enable_hwcodec_option() {
                    h264_media_codec = MediaCodecDecoder::new(format);
                    if h264_media_codec.is_none() {
                        log::error!("create H264 media codec decoder failed");
                    }
                    valid = h264_media_codec.is_some();
                }
            }
            CodecFormat::H265 => {
                #[cfg(feature = "vram")]
                if !valid && enable_vram_option(false) && _luid.clone().unwrap_or_default() != 0 {
                    match VRamDecoder::new(format, _luid) {
                        Ok(v) => h265_vram = Some(v),
                        Err(e) => log::error!("create H265 vram decoder failed: {}", e),
                    }
                    valid = h265_vram.is_some();
                }
                #[cfg(any(target_os = "macos", target_os = "ios"))]
                if !valid && _luid.unwrap_or_default() != 0 && apple_vt_zerocopy_decode_enabled() {
                    #[cfg(target_os = "ios")]
                    let res =
                        MacVtDecoder::new_with_format(format, MacVtDecodePixelFormat::Nv12_420v);
                    #[cfg(target_os = "macos")]
                    let res = MacVtDecoder::new(format);
                    match res {
                        Ok(v) => h265_mac_vt = Some(v),
                        Err(e) => log::error!("create H265 mac_vt decoder failed: {}", e),
                    }
                    valid = h265_mac_vt.is_some();
                }
                #[cfg(target_os = "android")]
                if !valid && android_gl_yuv {
                    h265_android_mc = AndroidMcDecoder::new(format);
                    if h265_android_mc.is_none() {
                        log::warn!("create H265 android_mc decoder failed");
                    }
                    valid = h265_android_mc.is_some();
                }
                #[cfg(feature = "hwcodec")]
                if !valid {
                    match HwRamDecoder::new(format) {
                        Ok(v) => h265_ram = Some(v),
                        Err(e) => log::error!("create H265 ram decoder failed: {}", e),
                    }
                    valid = h265_ram.is_some();
                }
                #[cfg(feature = "mediacodec")]
                if !valid && enable_hwcodec_option() {
                    h265_media_codec = MediaCodecDecoder::new(format);
                    if h265_media_codec.is_none() {
                        log::error!("create H265 media codec decoder failed");
                    }
                    valid = h265_media_codec.is_some();
                }
            }
            CodecFormat::Unknown => {
                log::error!("unknown codec format, cannot create decoder");
            }
        }
        if !valid {
            log::error!("failed to create {format:?} decoder");
        } else {
            log::info!("create {format:?} decoder success");
        }
        Decoder {
            vp8,
            vp9,
            av1,
            #[cfg(feature = "hwcodec")]
            h264_ram,
            #[cfg(feature = "hwcodec")]
            h265_ram,
            #[cfg(feature = "vram")]
            h264_vram,
            #[cfg(feature = "vram")]
            h265_vram,
            #[cfg(any(target_os = "macos", target_os = "ios"))]
            h264_mac_vt,
            #[cfg(any(target_os = "macos", target_os = "ios"))]
            h265_mac_vt,
            #[cfg(any(target_os = "macos", target_os = "ios"))]
            mac_vt_err_count: 0,
            #[cfg(any(target_os = "macos", target_os = "ios"))]
            mac_vt_decoded_any: false,
            #[cfg(all(any(target_os = "macos", target_os = "ios"), feature = "hwcodec"))]
            mac_vt_fallback_awaiting_keyframe: false,
            #[cfg(feature = "mediacodec")]
            h264_media_codec,
            #[cfg(feature = "mediacodec")]
            h265_media_codec,
            #[cfg(target_os = "android")]
            h264_android_mc,
            #[cfg(target_os = "android")]
            h265_android_mc,
            #[cfg(target_os = "android")]
            av1_android_mc,
            #[cfg(target_os = "android")]
            android_mc_fallback: AndroidMcFallbackTracker::new(),
            #[cfg(target_os = "android")]
            android_gl_yuv,
            format,
            valid,
            #[cfg(feature = "hwcodec")]
            i420: vec![],
        }
    }

    pub fn format(&self) -> CodecFormat {
        self.format
    }

    #[cfg(any(target_os = "macos", target_os = "ios"))]
    #[inline]
    pub fn set_mac_vt_pixel_format(&mut self, pixel_format: MacVtDecodePixelFormat) -> bool {
        match self.format {
            CodecFormat::H264 => self
                .h264_mac_vt
                .as_mut()
                .map_or(false, |d| d.set_output_format(pixel_format)),
            CodecFormat::H265 => self
                .h265_mac_vt
                .as_mut()
                .map_or(false, |d| d.set_output_format(pixel_format)),
            _ => false,
        }
    }

    pub fn valid(&self) -> bool {
        self.valid
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    pub fn handle_video_frame(
        &mut self,
        frame: &video_frame::Union,
        rgb: &mut ImageRgb,
        _texture: &mut ImageTexture,
        _pixelbuffer: &mut bool,
        chroma: &mut Option<Chroma>,
    ) -> ResultType<bool> {
        match frame {
            video_frame::Union::Vp8s(vp8s) => {
                if let Some(vp8) = &mut self.vp8 {
                    #[cfg(target_os = "android")]
                    let android_gl_yuv = self.android_gl_yuv;
                    #[cfg(not(target_os = "android"))]
                    let android_gl_yuv = false;
                    Decoder::handle_vpxs_video_frame(
                        vp8,
                        vp8s,
                        rgb,
                        _texture,
                        _pixelbuffer,
                        chroma,
                        android_gl_yuv,
                    )
                } else {
                    bail!("vp8 decoder not available");
                }
            }
            video_frame::Union::Vp9s(vp9s) => {
                if let Some(vp9) = &mut self.vp9 {
                    #[cfg(target_os = "android")]
                    let android_gl_yuv = self.android_gl_yuv;
                    #[cfg(not(target_os = "android"))]
                    let android_gl_yuv = false;
                    Decoder::handle_vpxs_video_frame(
                        vp9,
                        vp9s,
                        rgb,
                        _texture,
                        _pixelbuffer,
                        chroma,
                        android_gl_yuv,
                    )
                } else {
                    bail!("vp9 decoder not available");
                }
            }
            video_frame::Union::Av1s(av1s) => {
                #[cfg(target_os = "android")]
                if self.av1_android_mc.is_some() {
                    *chroma = Some(Chroma::I420);
                    return self.handle_android_mc_video_frame(
                        CodecFormat::AV1,
                        av1s,
                        rgb,
                        _texture,
                        _pixelbuffer,
                        chroma,
                    );
                }
                if let Some(av1) = &mut self.av1 {
                    Decoder::handle_av1s_video_frame(av1, av1s, rgb, chroma)
                } else {
                    bail!("av1 decoder not available");
                }
            }
            #[cfg(any(
                feature = "hwcodec",
                feature = "vram",
                target_os = "macos",
                target_os = "ios",
                target_os = "android"
            ))]
            video_frame::Union::H264s(h264s) => {
                *chroma = Some(Chroma::I420);
                #[cfg(feature = "vram")]
                if let Some(decoder) = &mut self.h264_vram {
                    *_pixelbuffer = false;
                    return Decoder::handle_vram_video_frame(decoder, h264s, _texture);
                }
                #[cfg(any(target_os = "macos", target_os = "ios"))]
                if self.h264_mac_vt.is_some() {
                    return self.handle_mac_vt_video_frame(
                        CodecFormat::H264,
                        h264s,
                        rgb,
                        _texture,
                        _pixelbuffer,
                    );
                }
                #[cfg(target_os = "android")]
                if self.h264_android_mc.is_some() {
                    return self.handle_android_mc_video_frame(
                        CodecFormat::H264,
                        h264s,
                        rgb,
                        _texture,
                        _pixelbuffer,
                        chroma,
                    );
                }
                #[cfg(feature = "hwcodec")]
                if self.h264_ram.is_some() {
                    return self.handle_hwram_with_mac_vt_fallback_guard(
                        CodecFormat::H264,
                        h264s,
                        rgb,
                    );
                }
                Err(anyhow!("don't support h264!"))
            }
            #[cfg(any(
                feature = "hwcodec",
                feature = "vram",
                target_os = "macos",
                target_os = "ios",
                target_os = "android"
            ))]
            video_frame::Union::H265s(h265s) => {
                *chroma = Some(Chroma::I420);
                #[cfg(feature = "vram")]
                if let Some(decoder) = &mut self.h265_vram {
                    *_pixelbuffer = false;
                    return Decoder::handle_vram_video_frame(decoder, h265s, _texture);
                }
                #[cfg(any(target_os = "macos", target_os = "ios"))]
                if self.h265_mac_vt.is_some() {
                    return self.handle_mac_vt_video_frame(
                        CodecFormat::H265,
                        h265s,
                        rgb,
                        _texture,
                        _pixelbuffer,
                    );
                }
                #[cfg(target_os = "android")]
                if self.h265_android_mc.is_some() {
                    return self.handle_android_mc_video_frame(
                        CodecFormat::H265,
                        h265s,
                        rgb,
                        _texture,
                        _pixelbuffer,
                        chroma,
                    );
                }
                #[cfg(feature = "hwcodec")]
                if self.h265_ram.is_some() {
                    return self.handle_hwram_with_mac_vt_fallback_guard(
                        CodecFormat::H265,
                        h265s,
                        rgb,
                    );
                }
                Err(anyhow!("don't support h265!"))
            }
            #[cfg(all(feature = "mediacodec", not(target_os = "android")))]
            video_frame::Union::H264s(h264s) => {
                *chroma = Some(Chroma::I420);
                if let Some(decoder) = &mut self.h264_media_codec {
                    Decoder::handle_mediacodec_video_frame(decoder, h264s, rgb)
                } else {
                    Err(anyhow!("don't support h264!"))
                }
            }
            #[cfg(all(feature = "mediacodec", not(target_os = "android")))]
            video_frame::Union::H265s(h265s) => {
                *chroma = Some(Chroma::I420);
                if let Some(decoder) = &mut self.h265_media_codec {
                    Decoder::handle_mediacodec_video_frame(decoder, h265s, rgb)
                } else {
                    Err(anyhow!("don't support h265!"))
                }
            }
            _ => Err(anyhow!("unsupported video frame type!")),
        }
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    fn handle_vpxs_video_frame(
        decoder: &mut VpxDecoder,
        vpxs: &EncodedVideoFrames,
        rgb: &mut ImageRgb,
        #[allow(unused_variables)] texture: &mut ImageTexture,
        #[allow(unused_variables)] pixelbuffer: &mut bool,
        chroma: &mut Option<Chroma>,
        #[allow(unused_variables)] android_gl_yuv: bool,
    ) -> ResultType<bool> {
        let mut last_frame = vpxcodec::Image::new();
        for vpx in vpxs.frames.iter() {
            for frame in decoder.decode(&vpx.data)? {
                drop(last_frame);
                last_frame = frame;
            }
        }
        for frame in decoder.flush()? {
            drop(last_frame);
            last_frame = frame;
        }
        if last_frame.is_null() {
            Ok(false)
        } else {
            let frame_chroma = last_frame.chroma();
            *chroma = Some(frame_chroma);
            #[cfg(target_os = "android")]
            if android_gl_yuv {
                let inner = last_frame.inner();
                let is_i444 = inner.fmt == crate::common::vpx::vpx_img_fmt::VPX_IMG_FMT_I444;
                let is_i420 = inner.fmt == crate::common::vpx::vpx_img_fmt::VPX_IMG_FMT_I420;
                if (is_i444 || is_i420)
                    && inner.d_w > 0
                    && inner.d_h > 0
                    && inner.stride[0] > 0
                    && inner.stride[1] > 0
                    && inner.stride[2] > 0
                {
                    let w = inner.d_w;
                    let h = inner.d_h;
                    let (chroma_w, chroma_h) = if is_i444 {
                        (w, h)
                    } else {
                        ((w + 1) / 2, (h + 1) / 2)
                    };
                    let (ycbcr_matrix, gamut_mode, full_range) =
                        map_vpx_color_metadata(inner.cs as u32, inner.range as u32);
                    // Synchronous tight copy into C++ Triple-Buffered Mailbox while
                    // `last_frame` is alive on the decode thread — zero UAF, zero CPU RGBA.
                    let published = publish_android_yuv_frame(
                        inner.planes[0] as *const u8,
                        inner.stride[0] as u32,
                        inner.planes[1] as *const u8,
                        inner.stride[1] as u32,
                        inner.planes[2] as *const u8,
                        inner.stride[2] as u32,
                        w,
                        h,
                        chroma_w,
                        chroma_h,
                        ycbcr_matrix,
                        gamut_mode,
                        full_range,
                        is_i444,
                    );
                    if published {
                        *pixelbuffer = false;
                        texture.texture = ANDROID_GL_YUV_FRAME_TOKEN as *mut std::ffi::c_void;
                        texture.w = w as usize;
                        texture.h = h as usize;
                        return Ok(true);
                    }
                }
            }
            last_frame.to(rgb);
            Ok(true)
        }
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    fn handle_av1s_video_frame(
        decoder: &mut AomDecoder,
        av1s: &EncodedVideoFrames,
        rgb: &mut ImageRgb,
        chroma: &mut Option<Chroma>,
    ) -> ResultType<bool> {
        let mut last_frame = aom::Image::new();
        for av1 in av1s.frames.iter() {
            for frame in decoder.decode(&av1.data)? {
                drop(last_frame);
                last_frame = frame;
            }
        }
        for frame in decoder.flush()? {
            drop(last_frame);
            last_frame = frame;
        }
        if last_frame.is_null() {
            Ok(false)
        } else {
            *chroma = Some(last_frame.chroma());
            last_frame.to(rgb);
            Ok(true)
        }
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    #[cfg(feature = "hwcodec")]
    fn handle_hwram_video_frame(
        decoder: &mut HwRamDecoder,
        frames: &EncodedVideoFrames,
        rgb: &mut ImageRgb,
        i420: &mut Vec<u8>,
    ) -> ResultType<bool> {
        let mut ret = false;
        for h264 in frames.frames.iter() {
            for image in decoder.decode(&h264.data)? {
                // TODO: just process the last frame
                if image.to_fmt(rgb, i420).is_ok() {
                    ret = true;
                }
            }
        }
        return Ok(ret);
    }

    #[cfg(feature = "hwcodec")]
    fn handle_hwram_with_mac_vt_fallback_guard(
        &mut self,
        format: CodecFormat,
        frames: &EncodedVideoFrames,
        rgb: &mut ImageRgb,
    ) -> ResultType<bool> {
        let ram = match format {
            CodecFormat::H264 => self.h264_ram.as_mut(),
            CodecFormat::H265 => self.h265_ram.as_mut(),
            _ => None,
        };
        let Some(ram) = ram else {
            return Err(anyhow!("don't support {:?}!", format));
        };
        let res = Decoder::handle_hwram_video_frame(ram, frames, rgb, &mut self.i420);
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        if self.mac_vt_fallback_awaiting_keyframe {
            match res {
                Ok(true) => {
                    self.mac_vt_fallback_awaiting_keyframe = false;
                    return Ok(true);
                }
                Ok(false) => {
                    return Err(anyhow!("mac_vt_need_keyframe"));
                }
                Err(e) => {
                    let has_key = frames.frames.iter().any(|f| f.key);
                    if !has_key {
                        return Err(anyhow!("mac_vt_need_keyframe"));
                    }
                    self.mac_vt_fallback_awaiting_keyframe = false;
                    return Err(e);
                }
            }
        }
        res
    }

    #[cfg(any(target_os = "macos", target_os = "ios"))]
    fn handle_mac_vt_video_frame(
        &mut self,
        format: CodecFormat,
        frames: &EncodedVideoFrames,
        #[allow(unused_variables)] rgb: &mut ImageRgb,
        texture: &mut ImageTexture,
        pixelbuffer: &mut bool,
    ) -> ResultType<bool> {
        let status = match format {
            CodecFormat::H264 => self
                .h264_mac_vt
                .as_mut()
                .map(|d| d.decode(frames, texture)),
            CodecFormat::H265 => self
                .h265_mac_vt
                .as_mut()
                .map(|d| d.decode(frames, texture)),
            _ => None,
        };
        let Some(status) = status else {
            return Err(anyhow!("don't support {:?}!", format));
        };
        match status {
            MacVtDecodeStatus::Frame => {
                *pixelbuffer = false;
                self.mac_vt_err_count = 0;
                self.mac_vt_decoded_any = true;
                Ok(true)
            }
            MacVtDecodeStatus::NoOutput => Ok(false),
            MacVtDecodeStatus::NeedKeyframe => Err(anyhow!("mac_vt_need_keyframe")),
            MacVtDecodeStatus::HardwareError(code) => {
                self.mac_vt_err_count = self.mac_vt_err_count.saturating_add(1);
                hbb_common::throttled_log!(
                    std::time::Duration::from_secs(2),
                    warn,
                    "mac_vt {:?} decode error (code={}, count={}, decoded_any={})",
                    format,
                    code,
                    self.mac_vt_err_count,
                    self.mac_vt_decoded_any
                );
                // Fall back immediately on first-frame hardware failure (so VideoHandler::first_frame
                // never blacklists H.264/H.265 before HwRamDecoder is tried) and after 2 consecutive
                // mid-stream errors (strictly below MAX_DECODE_FAIL_COUNTER = 3).
                if !self.mac_vt_decoded_any || self.mac_vt_err_count >= 2 {
                    log::warn!(
                        "mac_vt {:?} falling back to HwRamDecoder (err_count={}, decoded_any={})",
                        format,
                        self.mac_vt_err_count,
                        self.mac_vt_decoded_any
                    );
                    match format {
                        CodecFormat::H264 => self.h264_mac_vt = None,
                        CodecFormat::H265 => self.h265_mac_vt = None,
                        _ => {}
                    }
                    #[cfg(feature = "hwcodec")]
                    {
                        let ram_slot = match format {
                            CodecFormat::H264 => &mut self.h264_ram,
                            CodecFormat::H265 => &mut self.h265_ram,
                            _ => return Err(anyhow!("don't support {:?}!", format)),
                        };
                        if ram_slot.is_none() {
                            *ram_slot = HwRamDecoder::new(format).ok();
                        }
                        if ram_slot.is_some() {
                            *pixelbuffer = true;
                            self.mac_vt_fallback_awaiting_keyframe = true;
                            return self.handle_hwram_with_mac_vt_fallback_guard(
                                format, frames, rgb,
                            );
                        }
                    }
                }
                Err(anyhow!("mac_vt {:?} decode failed: {}", format, code))
            }
        }
    }

    #[cfg(target_os = "android")]
    fn handle_android_mc_video_frame(
        &mut self,
        format: CodecFormat,
        frames: &EncodedVideoFrames,
        rgb: &mut ImageRgb,
        texture: &mut ImageTexture,
        pixelbuffer: &mut bool,
        chroma: &mut Option<Chroma>,
    ) -> ResultType<bool> {
        let status = match format {
            CodecFormat::H264 => self
                .h264_android_mc
                .as_mut()
                .map(|d| d.decode(frames, texture)),
            CodecFormat::H265 => self
                .h265_android_mc
                .as_mut()
                .map(|d| d.decode(frames, texture)),
            CodecFormat::AV1 => self
                .av1_android_mc
                .as_mut()
                .map(|d| d.decode(frames, texture)),
            _ => None,
        };
        let Some(status) = status else {
            return Err(anyhow!("don't support {:?}!", format));
        };

        match self.android_mc_fallback.record(status) {
            AndroidMcFallbackDecision::ContinueFrame => {
                *pixelbuffer = false;
                Ok(true)
            }
            AndroidMcFallbackDecision::ContinueNoOutput => Ok(false),
            AndroidMcFallbackDecision::RequestKeyframe => {
                Err(anyhow!("android_mc_need_keyframe"))
            }
            AndroidMcFallbackDecision::RetryHardwareError => {
                hbb_common::throttled_log!(
                    std::time::Duration::from_secs(2),
                    warn,
                    "android_mc {:?} transient decode error (count={}, decoded_any={})",
                    format,
                    self.android_mc_fallback.consecutive_errors(),
                    self.android_mc_fallback.decoded_any()
                );
                Err(anyhow!("android_mc {:?} transient decode error", format))
            }
            AndroidMcFallbackDecision::DegradeToSoftware => {
                log::warn!(
                    "android_mc {:?} degrading to software decode (err_count={}, decoded_any={})",
                    format,
                    self.android_mc_fallback.consecutive_errors(),
                    self.android_mc_fallback.decoded_any()
                );
                match format {
                    CodecFormat::H264 => {
                        self.h264_android_mc = None;
                        self.valid = false;
                    }
                    CodecFormat::H265 => {
                        self.h265_android_mc = None;
                        self.valid = false;
                    }
                    CodecFormat::AV1 => {
                        self.av1_android_mc = None;
                        if self.av1.is_none() {
                            self.av1 = AomDecoder::new().ok();
                        }
                        if let Some(av1) = &mut self.av1 {
                            *pixelbuffer = true;
                            return Decoder::handle_av1s_video_frame(av1, frames, rgb, chroma);
                        }
                        self.valid = false;
                    }
                    _ => {}
                }
                Err(anyhow!("android_mc {:?} degraded to software", format))
            }
        }
    }

    #[cfg(feature = "vram")]
    fn handle_vram_video_frame(
        decoder: &mut VRamDecoder,
        frames: &EncodedVideoFrames,
        texture: &mut ImageTexture,
    ) -> ResultType<bool> {
        let mut ret = false;
        for h26x in frames.frames.iter() {
            for image in decoder.decode(&h26x.data)? {
                *texture = ImageTexture {
                    texture: image.frame.texture,
                    w: image.frame.width as _,
                    h: image.frame.height as _,
                };
                ret = true;
            }
        }
        return Ok(ret);
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    #[cfg(feature = "mediacodec")]
    fn handle_mediacodec_video_frame(
        decoder: &mut MediaCodecDecoder,
        frames: &EncodedVideoFrames,
        rgb: &mut ImageRgb,
    ) -> ResultType<bool> {
        let mut ret = false;
        for h264 in frames.frames.iter() {
            return decoder.decode(&h264.data, rgb);
        }
        return Ok(false);
    }

    fn preference(id: Option<&str>) -> (PreferCodec, Chroma) {
        let id = id.unwrap_or_default();
        if id.is_empty() {
            return (PreferCodec::Auto, Chroma::I420);
        }
        let options = PeerConfig::load(id).options;
        Self::preference_from_options(&options)
    }

    fn preference_from_options(options: &HashMap<String, String>) -> (PreferCodec, Chroma) {
        let codec_str = options
            .get("codec-preference")
            .map(String::as_str)
            .unwrap_or("");
        let i444_str = options.get("i444").map(String::as_str).unwrap_or("");
        let codec = match codec_str {
            "vp8" => PreferCodec::VP8,
            "vp9" => PreferCodec::VP9,
            "av1" => PreferCodec::AV1,
            "h264" => PreferCodec::H264,
            "h265" => PreferCodec::H265,
            _ => PreferCodec::Auto,
        };
        let chroma = if i444_str == "Y" {
            Chroma::I444
        } else {
            Chroma::I420
        };
        (codec, chroma)
    }
}

#[cfg(any(feature = "hwcodec", feature = "mediacodec"))]
pub fn enable_hwcodec_option() -> bool {
    use base::config::keys::OPTION_ENABLE_HWCODEC;

    if !cfg!(target_os = "ios") {
        return option2bool(
            OPTION_ENABLE_HWCODEC,
            &Config::get_option(OPTION_ENABLE_HWCODEC),
        );
    }
    false
}
#[cfg(feature = "vram")]
pub fn enable_vram_option(encode: bool) -> bool {
    use base::config::keys::OPTION_ENABLE_HWCODEC;

    if cfg!(windows) {
        let enable = option2bool(
            OPTION_ENABLE_HWCODEC,
            &Config::get_option(OPTION_ENABLE_HWCODEC),
        );
        if encode {
            enable && enable_directx_capture()
        } else {
            enable && allow_d3d_render()
        }
    } else {
        false
    }
}

#[cfg(windows)]
pub fn enable_directx_capture() -> bool {
    use base::config::keys::OPTION_ENABLE_DIRECTX_CAPTURE as OPTION;
    option2bool(OPTION, &Config::get_option(OPTION))
}

#[cfg(windows)]
pub fn allow_d3d_render() -> bool {
    use base::config::keys::OPTION_ALLOW_D3D_RENDER as OPTION;
    option2bool(OPTION, &hbb_common::config::LocalConfig::get_option(OPTION))
}

pub const MIN_SAFE_BITRATE_KBPS: u32 = 100;

#[inline]
pub fn apply_max_bitrate(target_kbps: u32, max_kbps: Option<u32>) -> u32 {
    match max_kbps {
        Some(cap) => {
            let safe_cap = cap.max(MIN_SAFE_BITRATE_KBPS);
            target_kbps
                .min(safe_cap)
                .max(MIN_SAFE_BITRATE_KBPS.min(target_kbps))
        }
        None => target_kbps,
    }
}

pub const BR_BEST: f32 = 1.5;
pub const BR_BALANCED: f32 = 0.67;
pub const BR_SPEED: f32 = 0.5;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Quality {
    Best,
    Balanced,
    Low,
    Custom(f32),
}

impl Default for Quality {
    fn default() -> Self {
        Self::Balanced
    }
}

impl Quality {
    pub fn is_custom(&self) -> bool {
        match self {
            Quality::Custom(_) => true,
            _ => false,
        }
    }

    pub fn ratio(&self) -> f32 {
        match self {
            Quality::Best => BR_BEST,
            Quality::Balanced => BR_BALANCED,
            Quality::Low => BR_SPEED,
            Quality::Custom(v) => *v,
        }
    }
}

pub fn base_bitrate(width: u32, height: u32) -> u32 {
    const RESOLUTION_PRESETS: &[(u32, u32, u32)] = &[
        (640, 480, 400),     // VGA, 307k pixels
        (800, 600, 500),     // SVGA, 480k pixels
        (1024, 768, 800),    // XGA, 786k pixels
        (1280, 720, 1000),   // 720p, 921k pixels
        (1366, 768, 1100),   // HD, 1049k pixels
        (1440, 900, 1300),   // WXGA+, 1296k pixels
        (1600, 900, 1500),   // HD+, 1440k pixels
        (1920, 1080, 2073),  // 1080p, 2073k pixels
        (2048, 1080, 2200),  // 2K DCI, 2211k pixels
        (2560, 1440, 3000),  // 2K QHD, 3686k pixels
        (3440, 1440, 4000),  // UWQHD, 4953k pixels
        (3840, 2160, 5000),  // 4K UHD, 8294k pixels
        (7680, 4320, 12000), // 8K UHD, 33177k pixels
    ];
    let pixels = width * height;

    let (preset_pixels, preset_bitrate) = RESOLUTION_PRESETS
        .iter()
        .map(|(w, h, bitrate)| (w * h, bitrate))
        .min_by_key(|(preset_pixels, _)| {
            if *preset_pixels >= pixels {
                preset_pixels - pixels
            } else {
                pixels - preset_pixels
            }
        })
        .unwrap_or(((1920 * 1080) as u32, &2073)); // default 1080p

    let bitrate = (*preset_bitrate as f32 * (pixels as f32 / preset_pixels as f32)).round() as u32;

    #[cfg(target_os = "android")]
    {
        let fix = crate::Display::fix_quality() as u32;
        log::debug!("Android screen, fix quality:{}", fix);
        bitrate * fix
    }
    #[cfg(not(target_os = "android"))]
    {
        bitrate
    }
}

fn clamp_codec_threads_for_platform(
    mut res: usize,
    max: usize,
    avail_mem_gb: u64,
    total_mem_gb: u64,
    limit: usize,
    is_macos: bool,
    is_android: bool,
) -> usize {
    if is_android {
        // On Android big.LITTLE SoCs, `/proc/loadavg` and cgroup `available_memory`
        // frequently skew low and collapse VP9 software decoding to 1 thread.
        // Keep a pragmatic [2, 4] thread floor/cap while still honoring `limit`.
        return res.clamp(2, 4).min(limit.max(1));
    }
    let effective_mem_gb = if is_macos && avail_mem_gb == 0 {
        total_mem_gb
    } else {
        avail_mem_gb
    };
    res = std::cmp::min(res, max / 2);
    res = std::cmp::min(res, effective_mem_gb as usize / 2);
    if is_macos {
        // On macOS unified memory + high developer loadavg, avoid collapsing
        // software decoding/encoding (e.g. 5K VP9 I444) to a single thread.
        let floor = std::cmp::min(max / 2, 4).max(1);
        res = std::cmp::max(res, floor);
    }
    //  Use common thread count
    res = match res {
        _ if res >= 64 => 64,
        _ if res >= 32 => 32,
        _ if res >= 16 => 16,
        _ if res >= 8 => 8,
        _ if res >= 4 => 4,
        _ if res >= 2 => 2,
        _ => 1,
    };
    std::cmp::min(res, limit)
}

pub fn codec_thread_num(limit: usize) -> usize {
    let max: usize = num_cpus::get();
    let mut res;
    let info;
    let mut s = System::new();
    s.refresh_memory();
    let memory = s.available_memory() / 1024 / 1024 / 1024;
    let total_memory = s.total_memory() / 1024 / 1024 / 1024;
    #[cfg(windows)]
    {
        res = 0;
        let percent = base::platform::windows::cpu_uage_one_minute();
        info = format!("cpu usage: {:?}", percent);
        if let Some(pecent) = percent {
            if pecent < 100.0 {
                res = ((100.0 - pecent) * (max as f64) / 200.0).round() as usize;
            }
        }
    }
    #[cfg(not(windows))]
    {
        s.refresh_cpu_usage();
        // https://man7.org/linux/man-pages/man3/getloadavg.3.html
        let avg = s.load_average();
        info = format!("cpu loadavg: {}", avg.one);
        res = (((max as f64) - avg.one) * 0.5).round() as usize;
    }
    // https://aomedia.googlesource.com/aom/+/refs/heads/main/av1/av1_cx_iface.c#677
    // https://aomedia.googlesource.com/aom/+/refs/heads/main/aom_util/aom_thread.h#26
    // https://chromium.googlesource.com/webm/libvpx/+/refs/heads/main/vp8/vp8_cx_iface.c#148
    // https://chromium.googlesource.com/webm/libvpx/+/refs/heads/main/vp9/vp9_cx_iface.c#190
    // https://github.com/FFmpeg/FFmpeg/blob/7c16bf0829802534004326c8e65fb6cdbdb634fa/libavcodec/pthread.c#L65
    // https://github.com/FFmpeg/FFmpeg/blob/7c16bf0829802534004326c8e65fb6cdbdb634fa/libavcodec/pthread_internal.h#L26
    // libaom: MAX_NUM_THREADS = 64
    // libvpx: MAX_NUM_THREADS = 64
    // ffmpeg: MAX_AUTO_THREADS = 16
    res = clamp_codec_threads_for_platform(
        res,
        max,
        memory,
        total_memory,
        limit,
        cfg!(target_os = "macos"),
        cfg!(target_os = "android"),
    );
    // avoid frequent log
    let log = match THREAD_LOG_TIME.lock().unwrap().clone() {
        Some(instant) => instant.elapsed().as_secs() > 1,
        None => true,
    };
    if log {
        log::info!("cpu num: {max}, {info}, available memory: {memory}G, codec thread: {res}");
        *THREAD_LOG_TIME.lock().unwrap() = Some(Instant::now());
    }
    res
}

fn disable_av1() -> bool {
    // aom is very slow for x86 sciter version on windows x64
    // disable it for all 32 bit platforms
    std::mem::size_of::<usize>() == 4
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub fn test_av1() {
    use base::config::keys::OPTION_AV1_TEST;
    use hbb_common::rand::Rng;
    use std::{sync::Once, time::Duration};

    if disable_av1() || !Config::get_option(OPTION_AV1_TEST).is_empty() {
        log::info!("skip test av1");
        return;
    }

    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        let f = || {
            let (width, height, quality, keyframe_interval, i444) = (1920, 1080, 1.0, None, false);
            let frame_count = 10;
            let block_size = 300;
            let move_step = 50;
            let generate_fake_data =
                |frame_index: u32, dst_fmt: EncodeYuvFormat| -> ResultType<Vec<u8>> {
                    let mut rng = hbb_common::rand::thread_rng();
                    let mut bgra = vec![0u8; (width * height * 4) as usize];
                    let gradient = frame_index as f32 / frame_count as f32;
                    // floating block
                    let x0 = (frame_index * move_step) % (width - block_size);
                    let y0 = (frame_index * move_step) % (height - block_size);
                    // Fill the block with random colors
                    for y in 0..block_size {
                        for x in 0..block_size {
                            let index = (((y0 + y) * width + x0 + x) * 4) as usize;
                            if index + 3 < bgra.len() {
                                let noise = rng.gen_range(0..255) as f32 / 255.0;
                                let value = (255.0 * gradient + noise * 50.0) as u8;
                                bgra[index] = value;
                                bgra[index + 1] = value;
                                bgra[index + 2] = value;
                                bgra[index + 3] = 255;
                            }
                        }
                    }
                    let dst_stride_y = dst_fmt.stride[0];
                    let dst_stride_uv = dst_fmt.stride[1];
                    let mut dst = vec![0u8; (dst_fmt.h * dst_stride_y * 2) as usize];
                    let dst_y = dst.as_mut_ptr();
                    let dst_u = dst[dst_fmt.u..].as_mut_ptr();
                    let dst_v = dst[dst_fmt.v..].as_mut_ptr();
                    let res = unsafe {
                        crate::ARGBToI420(
                            bgra.as_ptr(),
                            (width * 4) as _,
                            dst_y,
                            dst_stride_y as _,
                            dst_u,
                            dst_stride_uv as _,
                            dst_v,
                            dst_stride_uv as _,
                            width as _,
                            height as _,
                        )
                    };
                    if res != 0 {
                        bail!("ARGBToI420 failed: {}", res);
                    }
                    Ok(dst)
                };
            let Ok(mut av1) = AomEncoder::new(
                EncoderCfg::AOM(AomEncoderConfig {
                    width,
                    height,
                    quality,
                    keyframe_interval,
                }),
                i444,
            ) else {
                return false;
            };
            let mut key_frame_time = Duration::ZERO;
            let mut non_key_frame_time_sum = Duration::ZERO;
            let pts = Instant::now();
            let yuvfmt = av1.yuvfmt();
            for i in 0..frame_count {
                let Ok(yuv) = generate_fake_data(i, yuvfmt.clone()) else {
                    return false;
                };
                let start = Instant::now();
                if av1
                    .encode(pts.elapsed().as_millis() as _, &yuv, super::STRIDE_ALIGN)
                    .is_err()
                {
                    log::debug!("av1 encode failed");
                    if i == 0 {
                        return false;
                    }
                }
                if i == 0 {
                    key_frame_time = start.elapsed();
                } else {
                    non_key_frame_time_sum += start.elapsed();
                }
            }
            let non_key_frame_time = non_key_frame_time_sum / (frame_count - 1);
            log::info!(
                "av1 time: key: {:?}, non-key: {:?}, consume: {:?}",
                key_frame_time,
                non_key_frame_time,
                pts.elapsed()
            );
            key_frame_time < Duration::from_millis(90)
                && non_key_frame_time < Duration::from_millis(30)
        };
        std::thread::spawn(move || {
            let v = f();
            Config::set_option(
                OPTION_AV1_TEST.to_string(),
                if v { "Y" } else { "N" }.to_string(),
            );
        });
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn apply_max_bitrate_caps_and_preserves_none() {
        assert_eq!(apply_max_bitrate(7500, None), 7500);
        assert_eq!(apply_max_bitrate(7500, Some(1000)), 1000);
        assert_eq!(apply_max_bitrate(7500, Some(30_000)), 7500);
        assert_eq!(apply_max_bitrate(7500, Some(0)), MIN_SAFE_BITRATE_KBPS);
        assert_eq!(apply_max_bitrate(50, Some(1000)), 50);
    }

    #[test]
    fn decoder_preference_empty_id_remains_auto_i420() {
        assert_eq!(Decoder::preference(None), (PreferCodec::Auto, Chroma::I420));
        assert_eq!(
            Decoder::preference(Some("")),
            (PreferCodec::Auto, Chroma::I420)
        );
    }

    #[test]
    fn decoder_preference_from_options_defaults_and_overrides() {
        let empty = HashMap::new();
        let peer_default = PeerConfig::default().options;
        assert_eq!(
            Decoder::preference_from_options(&empty),
            (PreferCodec::Auto, Chroma::I420)
        );
        assert_eq!(
            Decoder::preference_from_options(&peer_default),
            (PreferCodec::Auto, Chroma::I420)
        );

        let code_clarity = HashMap::from([
            (
                base::config::keys::OPTION_VIBE_QUALITY_PRESET.to_owned(),
                "code_clarity".to_owned(),
            ),
            ("codec-preference".to_owned(), "vp9".to_owned()),
            ("i444".to_owned(), "Y".to_owned()),
        ]);
        assert_eq!(
            Decoder::preference_from_options(&code_clarity),
            (PreferCodec::VP9, Chroma::I444)
        );

        let explicit_h265 = HashMap::from([("codec-preference".to_owned(), "h265".to_owned())]);
        assert_eq!(
            Decoder::preference_from_options(&explicit_h265),
            (PreferCodec::H265, Chroma::I420)
        );

        let explicit_i444_off = HashMap::from([("i444".to_owned(), "N".to_owned())]);
        assert_eq!(
            Decoder::preference_from_options(&explicit_i444_off),
            (PreferCodec::Auto, Chroma::I420)
        );
    }

    #[test]
    fn macos_codec_threads_do_not_collapse_to_one_under_high_load_or_zero_avail_mem() {
        assert_eq!(
            clamp_codec_threads_for_platform(0, 12, 0, 48, 16, true, false),
            4
        );
        assert_eq!(
            clamp_codec_threads_for_platform(6, 12, 0, 48, 16, true, false),
            4
        );
        assert_eq!(
            clamp_codec_threads_for_platform(8, 16, 0, 48, 16, true, false),
            8
        );
        assert_eq!(
            clamp_codec_threads_for_platform(0, 12, 0, 48, 2, true, false),
            2
        );
        // Non-macOS/non-Android keeps upstream behavior.
        assert_eq!(
            clamp_codec_threads_for_platform(0, 12, 0, 48, 16, false, false),
            1
        );
    }

    #[test]
    fn android_codec_threads_clamp_between_two_and_four() {
        // Low/collapsed estimate raises to floor 2.
        assert_eq!(
            clamp_codec_threads_for_platform(0, 8, 0, 6, 64, false, true),
            2
        );
        assert_eq!(
            clamp_codec_threads_for_platform(1, 8, 1, 8, 64, false, true),
            2
        );
        // Mid-range stays in [2, 4].
        assert_eq!(
            clamp_codec_threads_for_platform(3, 8, 2, 8, 64, false, true),
            3
        );
        // High core count caps at 4 to preserve big.LITTLE efficiency.
        assert_eq!(
            clamp_codec_threads_for_platform(12, 16, 8, 12, 64, false, true),
            4
        );
        // Explicit caller limit below 2 is still respected.
        assert_eq!(
            clamp_codec_threads_for_platform(4, 8, 4, 8, 1, false, true),
            1
        );
    }
}

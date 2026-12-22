use base::message_proto::{video_frame, EncodedVideoFrames, VideoFrame};
use scrap::{
    codec::{EncoderApi, EncoderCfg, BR_BALANCED, BR_BEST},
    macos_vt::{
        reset_mac_vt_encode_disabled_for_test, MacCvPixelBuffer, MacVtDecodePixelFormat,
        MacVtDecodeStatus, MacVtDecoder, MacVtEncoder, MacVtEncoderConfig,
    },
    quartz::ffi::{
        kCFTypeDictionaryKeyCallBacks, kCFTypeDictionaryValueCallBacks, CFAllocatorRef,
        CFDictionaryCreate, CFDictionaryRef, CFNumberCreate, CFNumberType, CFRelease, CFStringRef,
        IOSurfaceGetBaseAddressOfPlane, IOSurfaceGetBytesPerRowOfPlane, IOSurfaceLock,
        IOSurfaceRef, IOSurfaceUnlock,
    },
    CodecFormat, EncodeInput, ImageTexture,
};
use std::{
    ffi::{c_char, c_int, c_void, CStr, CString},
    fs,
    path::PathBuf,
    ptr, slice, thread,
    time::{Duration, Instant},
};

const PROBE_WIDTH: usize = 2560;
const PROBE_HEIGHT: usize = 1600;
const PROBE_FPS: u32 = 60;
const EXP1_SHOT_COUNT: u32 = 20;
const EXP1_SHOT_INTERVAL_MS: u32 = 200;
const EXP1_BASELINE_SECS: f64 = 2.0;

// Go/No-Go hard thresholds (SSOT: docs/viberemote/outline.md Task E2b-0)
const GATE1_CAPTURE_P95_MAX_MS: f64 = 15.0;
const GATE2_COMPRESS_MAX_MS: f64 = 25.0;
const GATE2_FULLSCREEN_MAX_KB: f64 = 250.0;
const GATE2_DIRTY_MAX_KB: f64 = 120.0;
const GATE3_DECODE_UPLOAD_MAX_MS: f64 = 5.0;
const GATE4_FLAT_MEAN_DLUMA_MAX: f64 = 1.0; // out of 255
const GATE4_FLAT_MEAN_DE76_MAX: f64 = 1.5;

const PIXFMT_420V: u32 = u32::from_be_bytes(*b"420v");
const GLYPH_W: usize = 8;
const GLYPH_H: usize = 16;
const LINE_H: usize = 20;
const ROI_EDGE_DIFF_THRESHOLD: u8 = 24;
const PSNR_MAX_DB: f64 = 99.99;
const SSIM_C1: f64 = 6.5025;
const SSIM_C2: f64 = 58.5225;

// Link Metal and ImageIO ONLY inside #[cfg(all(test, feature = "e2b0-probe"))] to keep production link flags untouched.
#[link(name = "Metal", kind = "framework")]
#[link(name = "ImageIO", kind = "framework")]
#[link(name = "IOSurface", kind = "framework")]
#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    static kIOSurfaceWidth: CFStringRef;
    static kIOSurfaceHeight: CFStringRef;
    static kIOSurfacePixelFormat: CFStringRef;
    static kIOSurfacePlaneInfo: CFStringRef;
    static kIOSurfacePlaneWidth: CFStringRef;
    static kIOSurfacePlaneHeight: CFStringRef;
    static kIOSurfacePlaneBytesPerRow: CFStringRef;
    static kIOSurfacePlaneBytesPerElement: CFStringRef;
    static kIOSurfacePlaneOffset: CFStringRef;
    static kIOSurfacePlaneSize: CFStringRef;
    static kIOSurfaceAllocSize: CFStringRef;
    static kCFTypeArrayCallBacks: c_void;

    fn CFArrayCreate(
        allocator: CFAllocatorRef,
        values: *const *const c_void,
        num_values: isize,
        callbacks: *const c_void,
    ) -> *mut c_void;
    fn IOSurfaceCreate(properties: CFDictionaryRef) -> IOSurfaceRef;

    fn dlopen(filename: *const c_char, flag: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    fn dlclose(handle: *mut c_void) -> c_int;

    fn E2b0RunExperiment1(
        width: u32,
        height: u32,
        shot_count: u32,
        interval_ms: u32,
        baseline_secs: f64,
        out_baseline_intervals: *mut f64,
        max_intervals: u32,
        out_interf_img_intervals: *mut f64,
        out_interf_sb_intervals: *mut f64,
        out_img_shots: *mut E2b0ShotSample,
        out_sb_shots: *mut E2b0ShotSample,
        out_real_bgra_image: *mut u8,
        out_real_bgra_samplebuf: *mut u8,
        out_real_nv12_y: *mut u8,
        out_real_nv12_uv: *mut u8,
        out_result: *mut E2b0Exp1Result,
    ) -> bool;

    fn E2b0ImageIoPngEncode(
        bgra: *const u8,
        width: u32,
        height: u32,
        stride: u32,
        out_data: *mut *mut u8,
        out_len: *mut usize,
    ) -> bool;
    fn E2b0FreeBytes(ptr: *mut u8);
    fn E2b0ImageIoPngDecode(
        png_data: *const u8,
        png_len: usize,
        expected_width: u32,
        expected_height: u32,
        out_bgra: *mut u8,
    ) -> bool;

    fn E2b0MetalContextCreate(shader_source: *const c_char, shader_len: usize) -> *mut c_void;
    fn E2b0MetalContextDestroy(ctx: *mut c_void);

    fn E2b0MetalBenchBgraUploadRender(
        ctx: *mut c_void,
        bgra: *const u8,
        tex_width: u32,
        tex_height: u32,
        region_x: u32,
        region_y: u32,
        region_w: u32,
        region_h: u32,
        upload_mode: i32,
        warmup_iters: u32,
        timed_iters: u32,
        out_upload_only_ms: *mut f64,
        out_total_ms: *mut f64,
    ) -> bool;

    fn E2b0MetalRenderNv12PixelBuffer(
        ctx: *mut c_void,
        cv_pixel_buffer: *mut c_void,
        width: u32,
        height: u32,
        ycbcr_matrix: u32,
        gamut_mode: u32,
        out_bgra: *mut u8,
        out_gpu_ms: *mut f64,
    ) -> bool;

    fn E2b0MetalRenderNv12Planes(
        ctx: *mut c_void,
        y_plane: *const u8,
        y_stride: u32,
        uv_plane: *const u8,
        uv_stride: u32,
        width: u32,
        height: u32,
        ycbcr_matrix: u32,
        gamut_mode: u32,
        out_bgra: *mut u8,
        out_gpu_ms: *mut f64,
    ) -> bool;

    fn E2b0MetalRenderBgraBuffer(
        ctx: *mut c_void,
        bgra: *const u8,
        width: u32,
        height: u32,
        gamut_mode: u32,
        out_bgra: *mut u8,
        out_gpu_ms: *mut f64,
    ) -> bool;

    fn E2b0InspectPixelBufferColor(
        cv_pixel_buffer: *mut c_void,
        out_ycbcr_matrix: *mut u32,
        out_gamut_mode: *mut u32,
        out_desc: *mut c_char,
        out_desc_cap: usize,
    );
}

#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
struct E2b0ShotSample {
    api_ms: f64,
    readback_ms: f64,
    total_ms: f64,
    ok: i32,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct E2b0Exp1Result {
    ok: i32,
    error_code: i32,
    display_width: u32,
    display_height: u32,
    animator_active: i32,
    capture_image_colorspace: [c_char; 64],
    capture_image_layout: [c_char; 64],
    sample_buffer_primaries: [c_char; 64],
    sample_buffer_transfer: [c_char; 64],
    scstream_primaries: [c_char; 64],
    scstream_transfer: [c_char; 64],
    scstream_matrix: [c_char; 64],
    cold_img_total_ms: f64,
    cold_sb_total_ms: f64,
    baseline_frame_count: u32,
    baseline_duration_ms: f64,
    baseline_intervals_count: u32,
    interf_img_frame_count: u32,
    interf_img_duration_ms: f64,
    interf_img_intervals_count: u32,
    interf_sb_frame_count: u32,
    interf_sb_duration_ms: f64,
    interf_sb_intervals_count: u32,
    img_shot_count: u32,
    sb_shot_count: u32,
    has_real_frames: i32,
}

impl Default for E2b0Exp1Result {
    fn default() -> Self {
        unsafe { std::mem::zeroed() }
    }
}

fn cbuf_to_string(buf: &[c_char]) -> String {
    let bytes: Vec<u8> = buf
        .iter()
        .take_while(|&&c| c != 0)
        .map(|&c| c as u8)
        .collect();
    String::from_utf8_lossy(&bytes).into_owned()
}

// ============================================================================
// Statistics & Percentiles
// ============================================================================

#[derive(Debug, Clone, Copy, Default)]
struct StatsSummary {
    count: usize,
    mean: f64,
    p50: f64,
    p95: f64,
    p99: f64,
    max: f64,
}

fn percentile_sorted(sorted: &[f64], p: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    let idx = p.clamp(0.0, 1.0) * (sorted.len() - 1) as f64;
    let lo = idx.floor() as usize;
    let hi = idx.ceil() as usize;
    let frac = idx - lo as f64;
    sorted[lo] * (1.0 - frac) + sorted[hi] * frac
}

fn summarize_stats(samples: &[f64]) -> StatsSummary {
    let mut clean: Vec<f64> = samples.iter().copied().filter(|v| v.is_finite()).collect();
    if clean.is_empty() {
        return StatsSummary::default();
    }
    clean.sort_by(|a, b| a.total_cmp(b));
    let sum: f64 = clean.iter().sum();
    StatsSummary {
        count: clean.len(),
        mean: sum / clean.len() as f64,
        p50: percentile_sorted(&clean, 0.50),
        p95: percentile_sorted(&clean, 0.95),
        p99: percentile_sorted(&clean, 0.99),
        max: *clean.last().unwrap_or(&0.0),
    }
}

// ============================================================================
// Runtime dlopen wrapper for libwebp (zero Cargo.toml dependency)
// ============================================================================

const RTLD_LAZY: c_int = 0x1;
const WEBP_ENCODER_ABI_VERSIONS: [c_int; 2] = [0x0210, 0x020f];

#[repr(C)]
struct WebPConfig {
    lossless: c_int,
    quality: f32,
    method: c_int,
    image_hint: c_int,
    target_size: c_int,
    target_psnr: f32,
    segments: c_int,
    sns_strength: c_int,
    filter_strength: c_int,
    filter_sharpness: c_int,
    filter_type: c_int,
    autofilter: c_int,
    alpha_compression: c_int,
    alpha_filtering: c_int,
    alpha_quality: c_int,
    pass: c_int,
    show_compressed: c_int,
    preprocessing: c_int,
    partitions: c_int,
    partition_limit: c_int,
    emulate_jpeg_size: c_int,
    thread_level: c_int,
    low_memory: c_int,
    near_lossless: c_int,
    exact: c_int,
    use_delta_palette: c_int,
    use_sharp_yuv: c_int,
    qmin: c_int,
    qmax: c_int,
}

#[repr(C)]
struct WebPMemoryWriter {
    mem: *mut u8,
    size: usize,
    max_size: usize,
    pad: [u32; 1],
}

type WebPWriterFn = unsafe extern "C" fn(*const u8, usize, *const WebPPicture) -> c_int;

#[repr(C)]
struct WebPPicture {
    use_argb: c_int,
    colorspace: c_int,
    width: c_int,
    height: c_int,
    y: *mut u8,
    u: *mut u8,
    v: *mut u8,
    y_stride: c_int,
    uv_stride: c_int,
    a: *mut u8,
    a_stride: c_int,
    pad1: [u32; 2],
    argb: *mut u32,
    argb_stride: c_int,
    pad2: [u32; 3],
    writer: Option<WebPWriterFn>,
    custom_ptr: *mut c_void,
    extra_info_type: c_int,
    extra_info: *mut u8,
    stats: *mut c_void,
    error_code: c_int,
    progress_hook: *const c_void,
    user_data: *mut c_void,
    pad3: [u32; 3],
    pad4: *mut u8,
    pad5: *mut u8,
    pad6: [u32; 8],
    memory_: *mut c_void,
    memory_argb_: *mut c_void,
    pad7: [*mut c_void; 2],
}

type FnWebPGetEncoderVersion = unsafe extern "C" fn() -> c_int;
type FnWebPConfigInitInternal = unsafe extern "C" fn(*mut WebPConfig, c_int, f32, c_int) -> c_int;
type FnWebPConfigLosslessPreset = unsafe extern "C" fn(*mut WebPConfig, c_int) -> c_int;
type FnWebPValidateConfig = unsafe extern "C" fn(*const WebPConfig) -> c_int;
type FnWebPPictureInitInternal = unsafe extern "C" fn(*mut WebPPicture, c_int) -> c_int;
type FnWebPPictureImportBGRA =
    unsafe extern "C" fn(*mut WebPPicture, *const u8, c_int) -> c_int;
type FnWebPPictureFree = unsafe extern "C" fn(*mut WebPPicture);
type FnWebPMemoryWriterInit = unsafe extern "C" fn(*mut WebPMemoryWriter);
type FnWebPMemoryWriterClear = unsafe extern "C" fn(*mut WebPMemoryWriter);
type FnWebPEncode = unsafe extern "C" fn(*const WebPConfig, *mut WebPPicture) -> c_int;
type FnWebPDecodeBGRAInto =
    unsafe extern "C" fn(*const u8, usize, *mut u8, usize, c_int) -> *mut u8;

struct LibWebp {
    handle: *mut c_void,
    path: String,
    version: i32,
    abi_version: c_int,
    config_init: FnWebPConfigInitInternal,
    config_lossless_preset: FnWebPConfigLosslessPreset,
    validate_config: FnWebPValidateConfig,
    picture_init: FnWebPPictureInitInternal,
    picture_import_bgra: FnWebPPictureImportBGRA,
    picture_free: FnWebPPictureFree,
    mem_writer_init: FnWebPMemoryWriterInit,
    mem_writer_clear: FnWebPMemoryWriterClear,
    mem_write: WebPWriterFn,
    encode: FnWebPEncode,
    decode_bgra_into: FnWebPDecodeBGRAInto,
}

impl LibWebp {
    fn try_load() -> Option<Self> {
        let candidates = [
            "/opt/homebrew/lib/libwebp.dylib",
            "/usr/local/lib/libwebp.dylib",
        ];
        for path in candidates {
            let Ok(cpath) = CString::new(path) else {
                continue;
            };
            let handle = unsafe { dlopen(cpath.as_ptr(), RTLD_LAZY) };
            if handle.is_null() {
                continue;
            }
            let sym = |name: &str| -> Option<*mut c_void> {
                let cname = CString::new(name).ok()?;
                let p = unsafe { dlsym(handle, cname.as_ptr()) };
                if p.is_null() {
                    None
                } else {
                    Some(p)
                }
            };

            let loaded = (|| -> Option<Self> {
                let get_ver: FnWebPGetEncoderVersion =
                    unsafe { std::mem::transmute(sym("WebPGetEncoderVersion")?) };
                let config_init: FnWebPConfigInitInternal =
                    unsafe { std::mem::transmute(sym("WebPConfigInitInternal")?) };
                let config_lossless_preset: FnWebPConfigLosslessPreset =
                    unsafe { std::mem::transmute(sym("WebPConfigLosslessPreset")?) };
                let validate_config: FnWebPValidateConfig =
                    unsafe { std::mem::transmute(sym("WebPValidateConfig")?) };
                let picture_init: FnWebPPictureInitInternal =
                    unsafe { std::mem::transmute(sym("WebPPictureInitInternal")?) };
                let picture_import_bgra: FnWebPPictureImportBGRA =
                    unsafe { std::mem::transmute(sym("WebPPictureImportBGRA")?) };
                let picture_free: FnWebPPictureFree =
                    unsafe { std::mem::transmute(sym("WebPPictureFree")?) };
                let mem_writer_init: FnWebPMemoryWriterInit =
                    unsafe { std::mem::transmute(sym("WebPMemoryWriterInit")?) };
                let mem_writer_clear: FnWebPMemoryWriterClear =
                    unsafe { std::mem::transmute(sym("WebPMemoryWriterClear")?) };
                let mem_write: WebPWriterFn =
                    unsafe { std::mem::transmute(sym("WebPMemoryWrite")?) };
                let encode: FnWebPEncode = unsafe { std::mem::transmute(sym("WebPEncode")?) };
                let decode_bgra_into: FnWebPDecodeBGRAInto =
                    unsafe { std::mem::transmute(sym("WebPDecodeBGRAInto")?) };

                let mut cfg: WebPConfig = unsafe { std::mem::zeroed() };
                let mut abi_version = 0;
                for &abi in &WEBP_ENCODER_ABI_VERSIONS {
                    if unsafe { config_init(&mut cfg, 0, 75.0, abi) } != 0 {
                        abi_version = abi;
                        break;
                    }
                }
                if abi_version == 0 {
                    return None;
                }

                let version = unsafe { get_ver() };
                Some(Self {
                    handle,
                    path: path.to_owned(),
                    version,
                    abi_version,
                    config_init,
                    config_lossless_preset,
                    validate_config,
                    picture_init,
                    picture_import_bgra,
                    picture_free,
                    mem_writer_init,
                    mem_writer_clear,
                    mem_write,
                    encode,
                    decode_bgra_into,
                })
            })();

            if let Some(lib) = loaded {
                return Some(lib);
            }
            unsafe {
                dlclose(handle);
            }
        }
        None
    }

    fn version_string(&self) -> String {
        let major = (self.version >> 16) & 0xFF;
        let minor = (self.version >> 8) & 0xFF;
        let rev = self.version & 0xFF;
        format!("{major}.{minor}.{rev}")
    }

    fn encode_lossless_bgra(
        &self,
        bgra: &[u8],
        width: usize,
        height: usize,
        preset: i32,
    ) -> Result<Vec<u8>, String> {
        let stride = width * 4;
        if bgra.len() < stride * height {
            return Err("BGRA buffer too small".into());
        }
        unsafe {
            let mut cfg: WebPConfig = std::mem::zeroed();
            if (self.config_init)(&mut cfg, 0, 75.0, self.abi_version) == 0 {
                return Err("WebPConfigInitInternal failed".into());
            }
            if (self.config_lossless_preset)(&mut cfg, preset) == 0 {
                return Err(format!("WebPConfigLosslessPreset({preset}) failed"));
            }
            cfg.exact = 1;
            if (self.validate_config)(&cfg) == 0 {
                return Err("WebPValidateConfig failed".into());
            }

            let mut pic: WebPPicture = std::mem::zeroed();
            if (self.picture_init)(&mut pic, self.abi_version) == 0 {
                return Err("WebPPictureInitInternal failed".into());
            }
            pic.use_argb = 1;
            pic.width = width as c_int;
            pic.height = height as c_int;

            // On little-endian Apple Silicon, uint32_t 0xAARRGGBB is exact [B, G, R, A] in memory.
            // Use WebPPictureImportBGRA when alignment isn't 4-byte aligned, else direct zero-copy view.
            let used_import = (bgra.as_ptr() as usize) % 4 != 0;
            if used_import {
                if (self.picture_import_bgra)(&mut pic, bgra.as_ptr(), stride as c_int) == 0 {
                    return Err("WebPPictureImportBGRA failed".into());
                }
            } else {
                pic.argb = bgra.as_ptr() as *mut u32;
                pic.argb_stride = width as c_int;
            }

            let mut writer: WebPMemoryWriter = std::mem::zeroed();
            (self.mem_writer_init)(&mut writer);
            pic.writer = Some(self.mem_write);
            pic.custom_ptr = &mut writer as *mut WebPMemoryWriter as *mut c_void;

            let ok = (self.encode)(&cfg, &mut pic) != 0;
            let err_code = pic.error_code;
            if used_import {
                (self.picture_free)(&mut pic);
            }
            if !ok {
                (self.mem_writer_clear)(&mut writer);
                return Err(format!("WebPEncode failed (error_code={err_code})"));
            }
            let out = if !writer.mem.is_null() && writer.size > 0 {
                slice::from_raw_parts(writer.mem, writer.size).to_vec()
            } else {
                Vec::new()
            };
            (self.mem_writer_clear)(&mut writer);
            Ok(out)
        }
    }

    fn decode_bgra_into(
        &self,
        encoded: &[u8],
        out_bgra: &mut [u8],
        width: usize,
        height: usize,
    ) -> Result<(), String> {
        let stride = width * 4;
        if out_bgra.len() < stride * height {
            return Err("output BGRA buffer too small".into());
        }
        let ret = unsafe {
            (self.decode_bgra_into)(
                encoded.as_ptr(),
                encoded.len(),
                out_bgra.as_mut_ptr(),
                out_bgra.len(),
                stride as c_int,
            )
        };
        if ret.is_null() {
            Err("WebPDecodeBGRAInto returned null".into())
        } else {
            Ok(())
        }
    }
}

impl Drop for LibWebp {
    fn drop(&mut self) {
        if !self.handle.is_null() {
            unsafe {
                dlclose(self.handle);
            }
            self.handle = ptr::null_mut();
        }
    }
}

// ============================================================================
// Dirty-Rect Crop & Reversible Pre-Filters for Zstd-BGRA
// ============================================================================

fn crop_bgra_rect(
    src: &[u8],
    src_w: usize,
    src_h: usize,
    x: usize,
    y: usize,
    w: usize,
    h: usize,
) -> Vec<u8> {
    assert!(x + w <= src_w && y + h <= src_h);
    assert_eq!(src.len(), src_w * src_h * 4);
    let mut out = vec![0u8; w * h * 4];
    let src_row = src_w * 4;
    let dst_row = w * 4;
    for row in 0..h {
        let s_off = (y + row) * src_row + x * 4;
        let d_off = row * dst_row;
        out[d_off..d_off + dst_row].copy_from_slice(&src[s_off..s_off + dst_row]);
    }
    out
}

/// Reversible 4-byte BGRA horizontal pixel Sub delta filter: px[x] - px[x-1] (mod 256).
fn bgra_hsub_encode(bgra: &[u8], width: usize, height: usize, out: &mut [u8]) {
    let row_bytes = width * 4;
    assert_eq!(bgra.len(), row_bytes * height);
    assert_eq!(out.len(), row_bytes * height);
    for y in 0..height {
        let base = y * row_bytes;
        let s = &bgra[base..base + row_bytes];
        let d = &mut out[base..base + row_bytes];
        if width == 0 {
            continue;
        }
        d[0] = s[0];
        d[1] = s[1];
        d[2] = s[2];
        d[3] = s[3];
        for i in 4..row_bytes {
            d[i] = s[i].wrapping_sub(s[i - 4]);
        }
    }
}

fn bgra_hsub_decode(filtered: &[u8], width: usize, height: usize, out: &mut [u8]) {
    let row_bytes = width * 4;
    assert_eq!(filtered.len(), row_bytes * height);
    assert_eq!(out.len(), row_bytes * height);
    for y in 0..height {
        let base = y * row_bytes;
        let s = &filtered[base..base + row_bytes];
        let d = &mut out[base..base + row_bytes];
        if width == 0 {
            continue;
        }
        d[0] = s[0];
        d[1] = s[1];
        d[2] = s[2];
        d[3] = s[3];
        for i in 4..row_bytes {
            d[i] = s[i].wrapping_add(d[i - 4]);
        }
    }
}

/// Reversible opaque-BGRA planar green-decorrelated Sub filter (3 bytes/px):
/// plane 0 = horizontal Sub(G), plane 1 = horizontal Sub(B - G), plane 2 = horizontal Sub(R - G).
/// Drops constant 0xFF alpha (restored to 0xFF on decode) for 25% smaller raw input + stronger Zstd entropy coding.
fn bgra_planar_subg_encode(bgra: &[u8], width: usize, height: usize, out: &mut [u8]) {
    let npx = width * height;
    assert_eq!(bgra.len(), npx * 4);
    assert_eq!(out.len(), npx * 3);
    let (p_g, rest) = out.split_at_mut(npx);
    let (p_bg, p_rg) = rest.split_at_mut(npx);

    for y in 0..height {
        let row_px = y * width;
        let row_src = &bgra[row_px * 4..(row_px + width) * 4];
        let g_row = &mut p_g[row_px..row_px + width];
        let bg_row = &mut p_bg[row_px..row_px + width];
        let rg_row = &mut p_rg[row_px..row_px + width];

        let mut prev_g = 0u8;
        let mut prev_bg = 0u8;
        let mut prev_rg = 0u8;
        for x in 0..width {
            let off = x * 4;
            let b = row_src[off];
            let g = row_src[off + 1];
            let r = row_src[off + 2];
            let bg = b.wrapping_sub(g);
            let rg = r.wrapping_sub(g);
            g_row[x] = g.wrapping_sub(prev_g);
            bg_row[x] = bg.wrapping_sub(prev_bg);
            rg_row[x] = rg.wrapping_sub(prev_rg);
            prev_g = g;
            prev_bg = bg;
            prev_rg = rg;
        }
    }
}

fn bgra_planar_subg_decode(filtered: &[u8], width: usize, height: usize, out_bgra: &mut [u8]) {
    let npx = width * height;
    assert_eq!(filtered.len(), npx * 3);
    assert_eq!(out_bgra.len(), npx * 4);
    let p_g = &filtered[..npx];
    let p_bg = &filtered[npx..npx * 2];
    let p_rg = &filtered[npx * 2..npx * 3];

    for y in 0..height {
        let row_px = y * width;
        let row_dst = &mut out_bgra[row_px * 4..(row_px + width) * 4];
        let g_row = &p_g[row_px..row_px + width];
        let bg_row = &p_bg[row_px..row_px + width];
        let rg_row = &p_rg[row_px..row_px + width];

        let mut prev_g = 0u8;
        let mut prev_bg = 0u8;
        let mut prev_rg = 0u8;
        for x in 0..width {
            let g = prev_g.wrapping_add(g_row[x]);
            let bg = prev_bg.wrapping_add(bg_row[x]);
            let rg = prev_rg.wrapping_add(rg_row[x]);
            prev_g = g;
            prev_bg = bg;
            prev_rg = rg;
            let off = x * 4;
            row_dst[off] = bg.wrapping_add(g);
            row_dst[off + 1] = g;
            row_dst[off + 2] = rg.wrapping_add(g);
            row_dst[off + 3] = 0xFF;
        }
    }
}

fn bgra_rgb_exact_equal(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() || a.len() % 4 != 0 {
        return false;
    }
    for (pa, pb) in a.chunks_exact(4).zip(b.chunks_exact(4)) {
        if pa[0] != pb[0] || pa[1] != pb[1] || pa[2] != pb[2] {
            return false;
        }
    }
    true
}

fn bgra_to_rgba(bgra: &[u8], rgba: &mut [u8]) {
    assert_eq!(bgra.len(), rgba.len());
    for (s, d) in bgra.chunks_exact(4).zip(rgba.chunks_exact_mut(4)) {
        d[0] = s[2];
        d[1] = s[1];
        d[2] = s[0];
        d[3] = 0xFF;
    }
}

fn bgra_to_rgb(bgra: &[u8]) -> Vec<u8> {
    let mut rgb = vec![0u8; (bgra.len() / 4) * 3];
    for (s, d) in bgra.chunks_exact(4).zip(rgb.chunks_exact_mut(3)) {
        d[0] = s[2];
        d[1] = s[1];
        d[2] = s[0];
    }
    rgb
}

fn rgb_to_bgra(rgb: &[u8]) -> Vec<u8> {
    let mut bgra = vec![0u8; (rgb.len() / 3) * 4];
    for (s, d) in rgb.chunks_exact(3).zip(bgra.chunks_exact_mut(4)) {
        d[0] = s[2];
        d[1] = s[1];
        d[2] = s[0];
        d[3] = 0xFF;
    }
    bgra
}

// ============================================================================
// Color Alignment, ΔLuma & CIE ΔE76 (Display P3 D65)
// ============================================================================

#[inline]
fn srgb_to_linear_f64(c: f64) -> f64 {
    let x = c.clamp(0.0, 1.0);
    if x <= 0.04045 {
        x / 12.92
    } else {
        ((x + 0.055) / 1.055).powf(2.4)
    }
}

#[inline]
fn lab_f(t: f64) -> f64 {
    const DELTA: f64 = 6.0 / 29.0;
    const DELTA3: f64 = DELTA * DELTA * DELTA;
    if t > DELTA3 {
        t.cbrt()
    } else {
        t / (3.0 * DELTA * DELTA) + 4.0 / 29.0
    }
}

/// Converts Display P3 (sRGB transfer, D65 primaries) 8-bit RGB to CIE L*a*b* (D65).
fn display_p3_rgb_to_lab(r: u8, g: u8, b: u8) -> (f64, f64, f64) {
    let rl = srgb_to_linear_f64(r as f64 / 255.0);
    let gl = srgb_to_linear_f64(g as f64 / 255.0);
    let bl = srgb_to_linear_f64(b as f64 / 255.0);

    // Linear Display P3 (D65) -> CIE XYZ (D65)
    let x = 0.48657095 * rl + 0.26566769 * gl + 0.19821729 * bl;
    let y = 0.22897456 * rl + 0.69173852 * gl + 0.07928691 * bl;
    let z = 0.04511338 * gl + 1.04394437 * bl;

    // Exact white point column sums so (255,255,255) -> (L*=100, a*=0, b*=0).
    const XN: f64 = 0.48657095 + 0.26566769 + 0.19821729;
    const YN: f64 = 0.22897456 + 0.69173852 + 0.07928691;
    const ZN: f64 = 0.04511338 + 1.04394437;

    let fx = lab_f(x / XN);
    let fy = lab_f(y / YN);
    let fz = lab_f(z / ZN);
    (116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))
}

fn delta_e76_p3(rgb_a: [u8; 3], rgb_b: [u8; 3]) -> f64 {
    let (l1, a1, b1) = display_p3_rgb_to_lab(rgb_a[0], rgb_a[1], rgb_a[2]);
    let (l2, a2, b2) = display_p3_rgb_to_lab(rgb_b[0], rgb_b[1], rgb_b[2]);
    let dl = l1 - l2;
    let da = a1 - a2;
    let db = b1 - b2;
    (dl * dl + da * da + db * db).sqrt()
}

#[inline]
fn bt709_luma_255(r: u8, g: u8, b: u8) -> f64 {
    0.2126 * r as f64 + 0.7152 * g as f64 + 0.0722 * b as f64
}

#[derive(Debug, Clone, Copy)]
struct FlatPatch {
    name: &'static str,
    x: usize,
    y: usize,
    w: usize,
    h: usize,
}

#[derive(Debug, Clone, Copy, Default)]
struct FlatColorDiffStats {
    pixel_count: usize,
    mean_abs_dr: f64,
    mean_abs_dg: f64,
    mean_abs_db: f64,
    signed_mean_dluma: f64,
    mean_abs_dluma: f64,
    p99_abs_dluma: f64,
    max_abs_drgb: u8,
    mean_delta_e76: f64,
    p99_delta_e76: f64,
}

fn compute_flat_rect_diff(
    bgra_dyn: &[u8],
    bgra_stat: &[u8],
    width: usize,
    height: usize,
    patch: FlatPatch,
) -> FlatColorDiffStats {
    let x1 = (patch.x + patch.w).min(width);
    let y1 = (patch.y + patch.h).min(height);
    if patch.x >= x1 || patch.y >= y1 {
        return FlatColorDiffStats::default();
    }
    let count = (x1 - patch.x) * (y1 - patch.y);
    let mut dluma_abs_vals = Vec::with_capacity(count);
    let mut de76_vals = Vec::with_capacity(count);
    let mut sum_dr = 0.0_f64;
    let mut sum_dg = 0.0_f64;
    let mut sum_db = 0.0_f64;
    let mut sum_signed_dluma = 0.0_f64;
    let mut sum_abs_dluma = 0.0_f64;
    let mut sum_de76 = 0.0_f64;
    let mut max_drgb = 0u8;

    for y in patch.y..y1 {
        for x in patch.x..x1 {
            let off = (y * width + x) * 4;
            let bd = bgra_dyn[off];
            let gd = bgra_dyn[off + 1];
            let rd = bgra_dyn[off + 2];
            let bs = bgra_stat[off];
            let gs = bgra_stat[off + 1];
            let rs = bgra_stat[off + 2];

            let dr = rd.abs_diff(rs);
            let dg = gd.abs_diff(gs);
            let db = bd.abs_diff(bs);
            max_drgb = max_drgb.max(dr).max(dg).max(db);
            sum_dr += dr as f64;
            sum_dg += dg as f64;
            sum_db += db as f64;

            let dluma = bt709_luma_255(rd, gd, bd) - bt709_luma_255(rs, gs, bs);
            let abs_dluma = dluma.abs();
            sum_signed_dluma += dluma;
            sum_abs_dluma += abs_dluma;
            dluma_abs_vals.push(abs_dluma);

            let de = delta_e76_p3([rd, gd, bd], [rs, gs, bs]);
            sum_de76 += de;
            de76_vals.push(de);
        }
    }

    dluma_abs_vals.sort_by(|a, b| a.total_cmp(b));
    de76_vals.sort_by(|a, b| a.total_cmp(b));
    let n = count as f64;
    FlatColorDiffStats {
        pixel_count: count,
        mean_abs_dr: sum_dr / n,
        mean_abs_dg: sum_dg / n,
        mean_abs_db: sum_db / n,
        signed_mean_dluma: sum_signed_dluma / n,
        mean_abs_dluma: sum_abs_dluma / n,
        p99_abs_dluma: percentile_sorted(&dluma_abs_vals, 0.99),
        max_abs_drgb: max_drgb,
        mean_delta_e76: sum_de76 / n,
        p99_delta_e76: percentile_sorted(&de76_vals, 0.99),
    }
}

/// Automatically detects flat-field pixels (3x3 neighborhood max channel variation <= 1 in `bgra_stat`)
/// on an arbitrary real desktop frame (subsampled stride=2 for speed), excluding a margin around
/// bottom-left `(0..exclude_corner, height-exclude_corner..height)` just in case.
fn compute_auto_flat_diff(
    bgra_dyn: &[u8],
    bgra_stat: &[u8],
    width: usize,
    height: usize,
    exclude_corner: usize,
) -> FlatColorDiffStats {
    let mut dluma_abs_vals = Vec::with_capacity((width * height) / 8);
    let mut de76_vals = Vec::with_capacity((width * height) / 8);
    let mut sum_dr = 0.0_f64;
    let mut sum_dg = 0.0_f64;
    let mut sum_db = 0.0_f64;
    let mut sum_signed_dluma = 0.0_f64;
    let mut sum_abs_dluma = 0.0_f64;
    let mut sum_de76 = 0.0_f64;
    let mut max_drgb = 0u8;
    let mut count = 0usize;

    let row_bytes = width * 4;
    // Also exclude top 32px macOS menu bar clock/battery area where real-time ticks can occur.
    let y_start = 36usize.min(height.saturating_sub(2));
    let y_end = height.saturating_sub(2);
    for y in (y_start..y_end).step_by(2) {
        for x in (2..width.saturating_sub(2)).step_by(2) {
            if x < exclude_corner && y >= height.saturating_sub(exclude_corner) {
                continue;
            }
            let off = y * row_bytes + x * 4;
            let b0 = bgra_stat[off];
            let g0 = bgra_stat[off + 1];
            let r0 = bgra_stat[off + 2];

            // Check 4-connected neighbors (+/-2px to stay safely away from 4:2:0 2x2 chroma edges)
            let mut flat = true;
            for &(nx, ny) in &[
                (x - 2, y),
                (x + 2, y),
                (x, y - 2),
                (x, y + 2),
                (x - 1, y),
                (x + 1, y),
                (x, y - 1),
                (x, y + 1),
            ] {
                let noff = ny * row_bytes + nx * 4;
                if bgra_stat[noff].abs_diff(b0) > 1
                    || bgra_stat[noff + 1].abs_diff(g0) > 1
                    || bgra_stat[noff + 2].abs_diff(r0) > 1
                {
                    flat = false;
                    break;
                }
            }
            if !flat {
                continue;
            }

            let bd = bgra_dyn[off];
            let gd = bgra_dyn[off + 1];
            let rd = bgra_dyn[off + 2];
            let dr = rd.abs_diff(r0);
            let dg = gd.abs_diff(g0);
            let db = bd.abs_diff(b0);
            max_drgb = max_drgb.max(dr).max(dg).max(db);
            sum_dr += dr as f64;
            sum_dg += dg as f64;
            sum_db += db as f64;

            let dluma = bt709_luma_255(rd, gd, bd) - bt709_luma_255(r0, g0, b0);
            let abs_dluma = dluma.abs();
            sum_signed_dluma += dluma;
            sum_abs_dluma += abs_dluma;
            dluma_abs_vals.push(abs_dluma);

            let de = delta_e76_p3([rd, gd, bd], [r0, g0, b0]);
            sum_de76 += de;
            de76_vals.push(de);
            count += 1;
        }
    }

    if count == 0 {
        return FlatColorDiffStats::default();
    }
    dluma_abs_vals.sort_by(|a, b| a.total_cmp(b));
    de76_vals.sort_by(|a, b| a.total_cmp(b));
    let n = count as f64;
    FlatColorDiffStats {
        pixel_count: count,
        mean_abs_dr: sum_dr / n,
        mean_abs_dg: sum_dg / n,
        mean_abs_db: sum_db / n,
        signed_mean_dluma: sum_signed_dluma / n,
        mean_abs_dluma: sum_abs_dluma / n,
        p99_abs_dluma: percentile_sorted(&dluma_abs_vals, 0.99),
        max_abs_drgb: max_drgb,
        mean_delta_e76: sum_de76 / n,
        p99_delta_e76: percentile_sorted(&de76_vals, 0.99),
    }
}

// ============================================================================
// 1px Colored Code ROI Clarity Metrics (aligned with bench_l2_codec.rs)
// ============================================================================

#[inline]
fn rgb_to_y_full_709(r: f64, g: f64, b: f64) -> f64 {
    0.2126 * r + 0.7152 * g + 0.0722 * b
}

#[inline]
fn rgb_to_cbcr_full_709(r: f64, g: f64, b: f64) -> (f64, f64) {
    let cb = 128.0 - 0.114572106 * r - 0.385427894 * g + 0.5 * b;
    let cr = 128.0 + 0.5 * r - 0.454152908 * g - 0.045847092 * b;
    (cb, cr)
}

#[inline]
fn psnr_from_sse(sse: f64, count: u64) -> f64 {
    if count == 0 {
        return 0.0;
    }
    let mse = sse / count as f64;
    if !mse.is_finite() {
        return 0.0;
    }
    if mse <= 1e-12 {
        return PSNR_MAX_DB;
    }
    (10.0 * ((255.0 * 255.0) / mse).log10()).min(PSNR_MAX_DB)
}

#[inline]
fn wang_ssim_64(sum_x: f64, sum_y: f64, sum_x2: f64, sum_y2: f64, sum_xy: f64) -> f64 {
    const INV_N: f64 = 1.0 / 64.0;
    let mu_x = sum_x * INV_N;
    let mu_y = sum_y * INV_N;
    let var_x = (sum_x2 * INV_N - mu_x * mu_x).max(0.0);
    let var_y = (sum_y2 * INV_N - mu_y * mu_y).max(0.0);
    let cov_xy = sum_xy * INV_N - mu_x * mu_y;
    let num = (2.0 * mu_x * mu_y + SSIM_C1) * (2.0 * cov_xy + SSIM_C2);
    let den = (mu_x * mu_x + mu_y * mu_y + SSIM_C1) * (var_x + var_y + SSIM_C2);
    if den <= 0.0 || !num.is_finite() || !den.is_finite() {
        0.0
    } else {
        (num / den).clamp(-1.0, 1.0)
    }
}

#[inline]
fn max_rgb_diff(a: &[u8], b: &[u8]) -> u8 {
    a[0].abs_diff(b[0])
        .max(a[1].abs_diff(b[1]))
        .max(a[2].abs_diff(b[2]))
}

#[inline]
fn is_high_contrast_edge(rgb: &[u8], width: usize, height: usize, x: usize, y: usize) -> bool {
    let off = (y * width + x) * 3;
    let cur = &rgb[off..off + 3];
    if x + 1 < width && max_rgb_diff(cur, &rgb[off + 3..off + 6]) >= ROI_EDGE_DIFF_THRESHOLD {
        return true;
    }
    if x > 0 && max_rgb_diff(cur, &rgb[off - 3..off]) >= ROI_EDGE_DIFF_THRESHOLD {
        return true;
    }
    if y + 1 < height {
        let dn = off + width * 3;
        if max_rgb_diff(cur, &rgb[dn..dn + 3]) >= ROI_EDGE_DIFF_THRESHOLD {
            return true;
        }
    }
    if y > 0 {
        let up = off - width * 3;
        if max_rgb_diff(cur, &rgb[up..up + 3]) >= ROI_EDGE_DIFF_THRESHOLD {
            return true;
        }
    }
    false
}

#[derive(Debug, Clone, Copy)]
struct RoiClarityMetrics {
    y_psnr_db: f64,
    y_ssim: f64,
    roi_rgb_edge_ssim: f64,
    roi_cb_psnr_db: f64,
    roi_cr_psnr_db: f64,
    roi_pixels: u64,
    roi_edge_blocks: u64,
}

fn compute_roi_clarity(
    ref_rgb: &[u8],
    dec_rgb: &[u8],
    roi_mask: &[u8],
    width: usize,
    height: usize,
) -> RoiClarityMetrics {
    let total_px = width * height;
    let bx_count = width / 8;
    let by_count = height / 8;

    let mut y_sse = 0.0_f64;
    let mut y_ssim_sum = 0.0_f64;
    let mut roi_rgb_edge_ssim_sum = 0.0_f64;
    let mut roi_edge_blocks: u64 = 0;
    let mut roi_cb_sse = 0.0_f64;
    let mut roi_cr_sse = 0.0_f64;
    let mut roi_pixels: u64 = 0;

    for by in 0..by_count {
        let y0 = by * 8;
        for bx in 0..bx_count {
            let x0 = bx * 8;
            let mut sum_yr = 0.0_f64;
            let mut sum_yd = 0.0_f64;
            let mut sum_yr2 = 0.0_f64;
            let mut sum_yd2 = 0.0_f64;
            let mut sum_yryd = 0.0_f64;
            let mut block_has_roi_edge = false;

            for dy in 0..8 {
                let y = y0 + dy;
                let row_px = y * width + x0;
                let row_rgb = row_px * 3;
                for dx in 0..8 {
                    let px = row_px + dx;
                    let off = row_rgb + dx * 3;
                    let rr = ref_rgb[off] as f64;
                    let rg = ref_rgb[off + 1] as f64;
                    let rb = ref_rgb[off + 2] as f64;
                    let dr = dec_rgb[off] as f64;
                    let dg = dec_rgb[off + 1] as f64;
                    let db = dec_rgb[off + 2] as f64;

                    let yr = rgb_to_y_full_709(rr, rg, rb);
                    let yd = rgb_to_y_full_709(dr, dg, db);
                    let ydiff = yr - yd;
                    y_sse += ydiff * ydiff;
                    sum_yr += yr;
                    sum_yd += yd;
                    sum_yr2 += yr * yr;
                    sum_yd2 += yd * yd;
                    sum_yryd += yr * yd;

                    if roi_mask[px] != 0 {
                        roi_pixels += 1;
                        let (cbr, crr) = rgb_to_cbcr_full_709(rr, rg, rb);
                        let (cbd, crd) = rgb_to_cbcr_full_709(dr, dg, db);
                        let dcb = cbr - cbd;
                        let dcr = crr - crd;
                        roi_cb_sse += dcb * dcb;
                        roi_cr_sse += dcr * dcr;
                        if !block_has_roi_edge
                            && is_high_contrast_edge(ref_rgb, width, height, x0 + dx, y)
                        {
                            block_has_roi_edge = true;
                        }
                    }
                }
            }

            y_ssim_sum += wang_ssim_64(sum_yr, sum_yd, sum_yr2, sum_yd2, sum_yryd);
            if block_has_roi_edge {
                let mut sum_r = [0.0_f64; 3];
                let mut sum_d = [0.0_f64; 3];
                let mut sum_r2 = [0.0_f64; 3];
                let mut sum_d2 = [0.0_f64; 3];
                let mut sum_rd = [0.0_f64; 3];
                for dy in 0..8 {
                    let row_rgb = ((y0 + dy) * width + x0) * 3;
                    for dx in 0..8 {
                        let off = row_rgb + dx * 3;
                        for c in 0..3 {
                            let rv = ref_rgb[off + c] as f64;
                            let dv = dec_rgb[off + c] as f64;
                            sum_r[c] += rv;
                            sum_d[c] += dv;
                            sum_r2[c] += rv * rv;
                            sum_d2[c] += dv * dv;
                            sum_rd[c] += rv * dv;
                        }
                    }
                }
                let sr = wang_ssim_64(sum_r[0], sum_d[0], sum_r2[0], sum_d2[0], sum_rd[0]);
                let sg = wang_ssim_64(sum_r[1], sum_d[1], sum_r2[1], sum_d2[1], sum_rd[1]);
                let sb = wang_ssim_64(sum_r[2], sum_d[2], sum_r2[2], sum_d2[2], sum_rd[2]);
                roi_rgb_edge_ssim_sum += (sr + sg + sb) / 3.0;
                roi_edge_blocks += 1;
            }
        }
    }

    let y_blocks = (bx_count * by_count) as f64;
    RoiClarityMetrics {
        y_psnr_db: psnr_from_sse(y_sse, total_px as u64),
        y_ssim: if y_blocks > 0.0 {
            y_ssim_sum / y_blocks
        } else {
            0.0
        },
        roi_rgb_edge_ssim: if roi_edge_blocks > 0 {
            roi_rgb_edge_ssim_sum / roi_edge_blocks as f64
        } else {
            0.0
        },
        roi_cb_psnr_db: psnr_from_sse(roi_cb_sse, roi_pixels),
        roi_cr_psnr_db: psnr_from_sse(roi_cr_sse, roi_pixels),
        roi_pixels,
        roi_edge_blocks,
    }
}

// ============================================================================
// Deterministic 2560x1600 Dark IDE Synthetic Frame Generator (with Flat Swatches)
// ============================================================================

const FONT_8X16: [[u8; GLYPH_H]; 95] = [
    [0x00; 16],
    [0x00, 0x00, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x28, 0x28, 0x28, 0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x24, 0x24, 0x24, 0x7E, 0x24, 0x24, 0x24, 0x7E, 0x24, 0x24, 0x24, 0x00, 0x00, 0x00],
    [0x00, 0x10, 0x3C, 0x52, 0x50, 0x50, 0x3C, 0x12, 0x12, 0x12, 0x52, 0x3C, 0x10, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x62, 0x64, 0x04, 0x08, 0x08, 0x10, 0x10, 0x20, 0x26, 0x46, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x18, 0x24, 0x24, 0x24, 0x18, 0x28, 0x46, 0x44, 0x44, 0x3A, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x10, 0x10, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x08, 0x10, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x10, 0x08, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x20, 0x10, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x10, 0x20, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x10, 0x54, 0x38, 0x7C, 0x38, 0x54, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x7C, 0x10, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x20, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x7E, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x02, 0x04, 0x04, 0x08, 0x08, 0x10, 0x10, 0x20, 0x20, 0x40, 0x40, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x42, 0x46, 0x4A, 0x52, 0x62, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x10, 0x30, 0x50, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x7C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x02, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x40, 0x7E, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x02, 0x02, 0x04, 0x18, 0x04, 0x02, 0x02, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x04, 0x0C, 0x14, 0x24, 0x44, 0x44, 0x7E, 0x04, 0x04, 0x04, 0x04, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x7E, 0x40, 0x40, 0x40, 0x7C, 0x02, 0x02, 0x02, 0x02, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x40, 0x40, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x7E, 0x02, 0x04, 0x04, 0x08, 0x08, 0x10, 0x10, 0x20, 0x20, 0x20, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x42, 0x42, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x3E, 0x02, 0x02, 0x02, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x00, 0x00, 0x00, 0x10, 0x10, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x00, 0x00, 0x00, 0x10, 0x10, 0x20, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x04, 0x08, 0x10, 0x20, 0x40, 0x20, 0x10, 0x08, 0x04, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x7E, 0x00, 0x00, 0x7E, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x40, 0x20, 0x10, 0x08, 0x04, 0x08, 0x10, 0x20, 0x40, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x02, 0x02, 0x04, 0x08, 0x10, 0x10, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x82, 0x9E, 0xA2, 0xA2, 0xA2, 0x9E, 0x80, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x18, 0x24, 0x24, 0x42, 0x42, 0x7E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x78, 0x44, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x44, 0x78, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x7E, 0x40, 0x40, 0x40, 0x40, 0x7C, 0x40, 0x40, 0x40, 0x40, 0x7E, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x7E, 0x40, 0x40, 0x40, 0x40, 0x7C, 0x40, 0x40, 0x40, 0x40, 0x40, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x40, 0x40, 0x40, 0x4E, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x42, 0x42, 0x42, 0x42, 0x42, 0x7E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x38, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x38, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x44, 0x44, 0x38, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x42, 0x44, 0x48, 0x50, 0x60, 0x60, 0x50, 0x48, 0x44, 0x42, 0x42, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x7E, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x82, 0xC6, 0xAA, 0x92, 0x82, 0x82, 0x82, 0x82, 0x82, 0x82, 0x82, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x42, 0x62, 0x52, 0x4A, 0x46, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x40, 0x40, 0x40, 0x40, 0x40, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x4A, 0x44, 0x3A, 0x02, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x48, 0x44, 0x44, 0x42, 0x42, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x3C, 0x42, 0x40, 0x40, 0x30, 0x0C, 0x02, 0x02, 0x02, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x7C, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x24, 0x24, 0x24, 0x18, 0x18, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x82, 0x82, 0x82, 0x82, 0x82, 0x82, 0x92, 0x92, 0xAA, 0xC6, 0x82, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x42, 0x42, 0x24, 0x24, 0x18, 0x18, 0x24, 0x24, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x44, 0x44, 0x28, 0x28, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x7E, 0x02, 0x04, 0x04, 0x08, 0x10, 0x10, 0x20, 0x20, 0x40, 0x7E, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x38, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x38, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x40, 0x20, 0x20, 0x10, 0x10, 0x08, 0x08, 0x04, 0x04, 0x02, 0x02, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x38, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x38, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x10, 0x28, 0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x7E, 0x00, 0x00],
    [0x00, 0x00, 0x20, 0x10, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x02, 0x02, 0x3E, 0x42, 0x42, 0x42, 0x3E, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x40, 0x40, 0x40, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x42, 0x40, 0x40, 0x40, 0x40, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x02, 0x02, 0x02, 0x3E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3E, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x42, 0x42, 0x7E, 0x40, 0x40, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x0C, 0x12, 0x10, 0x10, 0x3C, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3E, 0x02, 0x42, 0x3C, 0x00],
    [0x00, 0x00, 0x40, 0x40, 0x40, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x10, 0x00, 0x00, 0x30, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x38, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x08, 0x00, 0x00, 0x18, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x48, 0x30, 0x00],
    [0x00, 0x00, 0x40, 0x40, 0x40, 0x44, 0x48, 0x50, 0x60, 0x50, 0x48, 0x44, 0x42, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x30, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x38, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0xEC, 0x92, 0x92, 0x92, 0x92, 0x92, 0x92, 0x92, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x40, 0x40, 0x40, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3E, 0x02, 0x02, 0x02, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x5C, 0x62, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x42, 0x40, 0x3C, 0x02, 0x02, 0x42, 0x3C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x10, 0x10, 0x10, 0x3C, 0x10, 0x10, 0x10, 0x10, 0x10, 0x12, 0x0C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x46, 0x3A, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x42, 0x42, 0x42, 0x24, 0x24, 0x24, 0x18, 0x18, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x82, 0x82, 0x82, 0x92, 0x92, 0xAA, 0xC6, 0x82, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x42, 0x24, 0x24, 0x18, 0x18, 0x24, 0x24, 0x42, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3E, 0x02, 0x42, 0x3C, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x7E, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x7E, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x0C, 0x10, 0x10, 0x10, 0x10, 0x60, 0x10, 0x10, 0x10, 0x10, 0x0C, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x30, 0x08, 0x08, 0x08, 0x08, 0x06, 0x08, 0x08, 0x08, 0x08, 0x30, 0x00, 0x00, 0x00],
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x22, 0x54, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
];

const DARK_BG: [u8; 3] = [0x1E, 0x1E, 0x1E];
const DARK_CHROME: [u8; 3] = [0x25, 0x25, 0x26];
const DARK_STATUS: [u8; 3] = [0x00, 0x7A, 0xCC];
const DARK_BORDER: [u8; 3] = [0x3C, 0x3C, 0x3C];
const DARK_GRID: [u8; 3] = [0x2D, 0x2D, 0x30];
const DARK_GUTTER_TXT: [u8; 3] = [0x85, 0x85, 0x85];
const DARK_PUNCT: [u8; 3] = [0xD4, 0xD4, 0xD4];
const DARK_RED: [u8; 3] = [0xF4, 0x47, 0x47];
const DARK_BLUE: [u8; 3] = [0x56, 0x9C, 0xD6];
const DARK_GREEN: [u8; 3] = [0x6A, 0x99, 0x55];
const DARK_TEAL: [u8; 3] = [0x4E, 0xC9, 0xB0];
const DARK_ORANGE: [u8; 3] = [0xFF, 0x9E, 0x3B];
const DARK_YELLOW: [u8; 3] = [0xDC, 0xDC, 0xAA];
const DARK_CYAN: [u8; 3] = [0x9C, 0xDC, 0xFE];
const DARK_PURPLE: [u8; 3] = [0xC5, 0x86, 0xC0];
const DARK_CORAL: [u8; 3] = [0xCE, 0x91, 0x78];

struct SyntheticIdeFrame {
    rgb: Vec<u8>,
    bgra: Vec<u8>,
    roi_mask: Vec<u8>,
    flat_patches: Vec<FlatPatch>,
}

fn fill_rect_rgb(
    rgb: &mut [u8],
    width: usize,
    height: usize,
    x: usize,
    y: usize,
    w: usize,
    h: usize,
    color: [u8; 3],
) {
    let x0 = x.min(width);
    let y0 = y.min(height);
    let x1 = (x + w).min(width);
    let y1 = (y + h).min(height);
    for row in y0..y1 {
        let start = (row * width + x0) * 3;
        let end = (row * width + x1) * 3;
        for px in rgb[start..end].chunks_exact_mut(3) {
            px[0] = color[0];
            px[1] = color[1];
            px[2] = color[2];
        }
    }
}

fn draw_text_rgb(
    rgb: &mut [u8],
    roi_mask: &mut [u8],
    width: usize,
    height: usize,
    mut x: isize,
    y: isize,
    text: &str,
    color: [u8; 3],
    clip: (usize, usize, usize, usize),
    mark_roi: bool,
) -> isize {
    let (cx0, cy0, cx1, cy1) = clip;
    for byte in text.bytes() {
        let gx = x;
        x += GLYPH_W as isize;
        if byte == b' ' {
            continue;
        }
        if gx + GLYPH_W as isize <= cx0 as isize
            || gx >= cx1 as isize
            || y + GLYPH_H as isize <= cy0 as isize
            || y >= cy1 as isize
        {
            continue;
        }
        let idx = if (0x20..=0x7E).contains(&byte) {
            (byte - 0x20) as usize
        } else {
            (b'?' - 0x20) as usize
        };
        let glyph = &FONT_8X16[idx];
        for (gy, &bits) in glyph.iter().enumerate() {
            if bits == 0 {
                continue;
            }
            let py = y + gy as isize;
            if py < cy0 as isize || py >= cy1 as isize || py >= height as isize {
                continue;
            }
            let row_base = py as usize * width;
            for col in 0..GLYPH_W {
                if (bits & (0x80 >> col)) == 0 {
                    continue;
                }
                let px = gx + col as isize;
                if px < cx0 as isize || px >= cx1 as isize || px >= width as isize {
                    continue;
                }
                let off = (row_base + px as usize) * 3;
                rgb[off] = color[0];
                rgb[off + 1] = color[1];
                rgb[off + 2] = color[2];
            }
        }
        if mark_roi {
            let rx0 = (gx - 1).max(cx0 as isize) as usize;
            let rx1 = (gx + GLYPH_W as isize + 1).min(cx1 as isize) as usize;
            let ry0 = (y - 1).max(cy0 as isize) as usize;
            let ry1 = (y + GLYPH_H as isize + 1).min(cy1 as isize) as usize;
            for row in ry0..ry1 {
                roi_mask[row * width + rx0..row * width + rx1].fill(1);
            }
        }
    }
    x
}

fn generate_synthetic_dark_ide(width: usize, height: usize) -> SyntheticIdeFrame {
    let mut rgb = vec![0u8; width * height * 3];
    let mut roi_mask = vec![0u8; width * height];
    fill_rect_rgb(&mut rgb, width, height, 0, 0, width, height, DARK_BG);

    let tab_h = (height / 28).clamp(16, 44);
    let status_h = (height / 50).clamp(16, 28);
    let content_top = tab_h;
    let content_bottom = height - status_h;
    let content_h = content_bottom - content_top;
    let sidebar_w = (width / 7).clamp(120, 320);
    let inspector_w = (width / 4).clamp(180, 620);
    let editor_x = sidebar_w;
    let editor_end_x = width - inspector_w;
    let editor_w = editor_end_x - editor_x;
    let gutter_w = 52;
    let code_x = editor_x + gutter_w + 8;

    // Top tab bar
    fill_rect_rgb(&mut rgb, width, height, 0, 0, width, tab_h, DARK_CHROME);
    fill_rect_rgb(&mut rgb, width, height, 0, tab_h - 1, width, 1, DARK_BORDER);
    fill_rect_rgb(
        &mut rgb,
        width,
        height,
        sidebar_w,
        0,
        220,
        tab_h - 1,
        DARK_BG,
    );
    fill_rect_rgb(&mut rgb, width, height, sidebar_w, 0, 220, 2, DARK_STATUS);
    draw_text_rgb(
        &mut rgb,
        &mut roi_mask,
        width,
        height,
        (sidebar_w + 14) as isize,
        ((tab_h - GLYPH_H) / 2) as isize,
        "video_service.rs   macos_vt_zerocopy.mm   e2b0_probe.rs",
        DARK_PUNCT,
        (0, 0, width, tab_h - 1),
        false,
    );

    // Status bar
    fill_rect_rgb(
        &mut rgb,
        width,
        height,
        0,
        content_bottom,
        width,
        status_h,
        DARK_STATUS,
    );
    draw_text_rgb(
        &mut rgb,
        &mut roi_mask,
        width,
        height,
        12,
        (content_bottom + (status_h - GLYPH_H) / 2) as isize,
        "main*  UTF-8  Rust  Ln 142, Col 28  60fps  DisplayP3  E2b-0",
        [0xFF, 0xFF, 0xFF],
        (0, content_bottom, width, height),
        false,
    );

    // Left sidebar
    fill_rect_rgb(
        &mut rgb,
        width,
        height,
        0,
        content_top,
        sidebar_w,
        content_h,
        DARK_CHROME,
    );
    fill_rect_rgb(
        &mut rgb,
        width,
        height,
        sidebar_w - 1,
        content_top,
        1,
        content_h,
        DARK_BORDER,
    );
    let tree: &[(&str, [u8; 3])] = &[
        ("EXPLORER: VIBEREMOTE", DARK_GUTTER_TXT),
        ("v src/", DARK_CYAN),
        ("  v platform/", DARK_CYAN),
        ("    macos.rs", DARK_ORANGE),
        ("    macos_vt_zerocopy.mm", DARK_BLUE),
        ("    macos_sck.mm", DARK_BLUE),
        ("    e2b0_static444_probe.rs", DARK_GREEN),
        ("  v server/", DARK_CYAN),
        ("    video_service.rs", DARK_YELLOW),
        ("    video_qos.rs", DARK_TEAL),
        ("    static_refresh.rs", DARK_PURPLE),
        ("  v vibe_p2p/", DARK_CYAN),
        ("    fec.rs", DARK_CORAL),
        ("    fast_input.rs", DARK_RED),
    ];
    for (i, &(label, color)) in tree.iter().enumerate() {
        let y = content_top + 10 + i * LINE_H;
        draw_text_rgb(
            &mut rgb,
            &mut roi_mask,
            width,
            height,
            12,
            y as isize,
            label,
            color,
            (4, content_top, sidebar_w - 4, content_bottom),
            false,
        );
    }

    // Dedicated flat color swatches in the empty lower half of the sidebar for Exp 3 color alignment audit.
    let swatch_y0 = content_top + 420;
    let swatches: &[(&'static str, [u8; 3])] = &[
        ("dark_bg_#1E1E1E", DARK_BG),
        ("sidebar_#252526", DARK_CHROME),
        ("neutral_gray_#808080", [0x80, 0x80, 0x80]),
        ("pure_red_#D03030", [0xD0, 0x30, 0x30]),
        ("pure_green_#30B050", [0x30, 0xB0, 0x50]),
        ("pure_blue_#3070E0", [0x30, 0x70, 0xE0]),
    ];
    let mut flat_patches = Vec::with_capacity(swatches.len() + 1);
    for (idx, &(name, color)) in swatches.iter().enumerate() {
        let sy = swatch_y0 + idx * 80;
        let sx = 32;
        let sw = 160;
        let sh = 64;
        fill_rect_rgb(&mut rgb, width, height, sx, sy, sw, sh, color);
        // Inset by 8px to stay completely away from patch edges (2x2 chroma subsampling halo).
        flat_patches.push(FlatPatch {
            name,
            x: sx + 8,
            y: sy + 8,
            w: sw - 16,
            h: sh - 16,
        });
    }

    // Main editor 1px gutter & indent guides
    fill_rect_rgb(
        &mut rgb,
        width,
        height,
        editor_x + gutter_w,
        content_top,
        1,
        content_h,
        DARK_GRID,
    );
    for step in 1..=6 {
        let gx = code_x + step * 4 * GLYPH_W;
        if gx < editor_end_x {
            fill_rect_rgb(&mut rgb, width, height, gx, content_top, 1, content_h, DARK_GRID);
        }
    }

    let editor_clip = (code_x, content_top, editor_end_x - 8, content_bottom);
    let gutter_clip = (editor_x + 2, content_top, editor_x + gutter_w - 2, content_bottom);
    let visible_lines = content_h / LINE_H;
    for line_idx in 0..visible_lines {
        let py = (content_top + line_idx * LINE_H + 2) as isize;
        if line_idx % 8 == 0 {
            fill_rect_rgb(
                &mut rgb,
                width,
                height,
                editor_x,
                py as usize,
                editor_w,
                1,
                DARK_GRID,
            );
        }
        let ln = format!("{:>4}", line_idx + 1);
        draw_text_rgb(
            &mut rgb,
            &mut roi_mask,
            width,
            height,
            (editor_x + 4) as isize,
            py,
            &ln,
            DARK_GUTTER_TXT,
            gutter_clip,
            false,
        );

        let n1 = (line_idx * 17 + 3) % 997;
        let hex = ((line_idx as u32).wrapping_mul(0x9E37) ^ 0x5A3C) & 0xFFFF;
        let s_fn = format!("render_tile_{:03}", line_idx % 256);
        let s_num = format!("{n1}");
        let s_hex = format!("0x{hex:04X}");
        let s_err = format!("\"E_STATIC444_{n1:03}: delta={}kb\"", n1 % 250);
        let tokens: &[(&str, [u8; 3])] = match line_idx % 6 {
            0 => &[
                ("pub ", DARK_BLUE),
                ("fn ", DARK_BLUE),
                (&s_fn, DARK_YELLOW),
                ("(", DARK_PUNCT),
                ("surface", DARK_CYAN),
                (": ", DARK_PUNCT),
                ("IOSurfaceRef", DARK_TEAL),
                (") -> ", DARK_PUNCT),
                ("Result", DARK_TEAL),
                ("<", DARK_PUNCT),
                ("StaticFrame", DARK_TEAL),
                ("> {", DARK_PUNCT),
            ],
            1 => &[
                ("    ", DARK_PUNCT),
                ("// 1px colored syntax strokes: red/blue/green/orange Display P3 4:4:4 vs 4:2:0", DARK_GREEN),
            ],
            2 => &[
                ("    ", DARK_PUNCT),
                ("if ", DARK_PURPLE),
                ("capture_p95_ms", DARK_CYAN),
                (" > ", DARK_PUNCT),
                ("15.0", DARK_ORANGE),
                (" || ", DARK_PUNCT),
                ("frame_kb", DARK_CYAN),
                (" > ", DARK_PUNCT),
                ("250.0", DARK_ORANGE),
                (" { ", DARK_PUNCT),
                ("bail!", DARK_RED),
                ("(", DARK_PUNCT),
                (&s_err, DARK_CORAL),
                ("); }", DARK_PUNCT),
            ],
            3 => &[
                ("    ", DARK_PUNCT),
                ("let ", DARK_BLUE),
                ("chroma_mask", DARK_CYAN),
                (": ", DARK_PUNCT),
                ("u32", DARK_TEAL),
                (" = ", DARK_PUNCT),
                (&s_hex, DARK_ORANGE),
                (" ^ ", DARK_PUNCT),
                ("0x7FFF", DARK_ORANGE),
                ("; ", DARK_PUNCT),
                ("assert_eq!", DARK_RED),
                ("(delta_luma <= 1.0, ", DARK_PUNCT),
                ("true", DARK_BLUE),
                (");", DARK_PUNCT),
            ],
            4 => &[
                ("    ", DARK_PUNCT),
                ("metal_canvas", DARK_CYAN),
                (".", DARK_PUNCT),
                ("present_444_bgra", DARK_YELLOW),
                ("(&", DARK_PUNCT),
                ("tile_buf", DARK_CYAN),
                (", ", DARK_PUNCT),
                (&s_num, DARK_ORANGE),
                (", ", DARK_PUNCT),
                ("DisplayP3", DARK_TEAL),
                (")?; ", DARK_PUNCT),
                ("// <= 5ms", DARK_GREEN),
            ],
            _ => &[
                ("} ", DARK_PUNCT),
                ("// WARN ", DARK_RED),
                ("edge_ssim ", DARK_YELLOW),
                ("cb_cr_psnr ", DARK_BLUE),
                ("delta_e76 ", DARK_ORANGE),
                ("ok=", DARK_CYAN),
                (&s_num, DARK_GREEN),
            ],
        };
        let mut cx = code_x as isize;
        for &(txt, col) in tokens {
            cx = draw_text_rgb(
                &mut rgb,
                &mut roi_mask,
                width,
                height,
                cx,
                py,
                txt,
                col,
                editor_clip,
                true,
            );
            if cx >= editor_clip.2 as isize {
                break;
            }
        }
    }

    // Right inspector pane
    fill_rect_rgb(
        &mut rgb,
        width,
        height,
        editor_end_x,
        content_top,
        1,
        content_h,
        DARK_BORDER,
    );
    fill_rect_rgb(
        &mut rgb,
        width,
        height,
        editor_end_x + 1,
        content_top,
        inspector_w - 1,
        24,
        DARK_CHROME,
    );
    fill_rect_rgb(
        &mut rgb,
        width,
        height,
        editor_end_x + 1,
        content_top + 24,
        inspector_w - 1,
        1,
        DARK_BORDER,
    );
    draw_text_rgb(
        &mut rgb,
        &mut roi_mask,
        width,
        height,
        (editor_end_x + 12) as isize,
        (content_top + 4) as isize,
        "INSPECTOR / E2b-0 STATIC 4:4:4",
        DARK_CYAN,
        (editor_end_x + 4, content_top, width - 4, content_top + 24),
        false,
    );
    let insp_clip = (editor_end_x + 8, content_top + 28, width - 8, content_bottom);
    for r in 0..40 {
        let py = (content_top + 32 + r * LINE_H) as isize;
        let line = format!("ERR  NAL#{:04X}  cb_psnr={:.1}dB  cr_psnr={:.1}dB", (r * 0x1337) & 0xFFFF, 34.5 + (r % 9) as f64 * 0.4, 35.1 + (r % 7) as f64 * 0.3);
        let col = match r % 4 {
            0 => DARK_RED,
            1 => DARK_TEAL,
            2 => DARK_ORANGE,
            _ => DARK_GREEN,
        };
        draw_text_rgb(
            &mut rgb,
            &mut roi_mask,
            width,
            height,
            (editor_end_x + 12) as isize,
            py,
            &line,
            col,
            insp_clip,
            true,
        );
    }

    // Large clean #1E1E1E flat region in lower inspector pane
    flat_patches.push(FlatPatch {
        name: "inspector_bg_#1E1E1E",
        x: editor_end_x + 64,
        y: content_top + 960,
        w: 320,
        h: 240,
    });

    let bgra = rgb_to_bgra(&rgb);
    SyntheticIdeFrame {
        rgb,
        bgra,
        roi_mask,
        flat_patches,
    }
}

// ============================================================================
// 420v IOSurface + Real VideoToolbox HEVC Encode/Decode (Nv12_420v)
// ============================================================================

struct OwnedIoSurface420v {
    surface: IOSurfaceRef,
    width: usize,
    height: usize,
}

impl OwnedIoSurface420v {
    fn new(width: usize, height: usize) -> Self {
        let align64 = |v: usize| (v + 63) & !63;
        let y_bpr = align64(width);
        let y_size = y_bpr * height;
        let uv_w = width / 2;
        let uv_h = height / 2;
        let uv_bpr = align64(width);
        let uv_size = uv_bpr * uv_h;
        let total_size = y_size + uv_size;

        let cf_i32 = |val: i32| unsafe {
            CFNumberCreate(
                ptr::null_mut(),
                CFNumberType::SInt32,
                &val as *const i32 as *const c_void,
            )
        };

        unsafe {
            let make_plane = |pw: usize, ph: usize, bpr: usize, bpe: usize, off: usize, sz: usize| {
                let vals = [
                    cf_i32(pw as i32),
                    cf_i32(ph as i32),
                    cf_i32(bpr as i32),
                    cf_i32(bpe as i32),
                    cf_i32(off as i32),
                    cf_i32(sz as i32),
                ];
                let keys = [
                    kIOSurfacePlaneWidth,
                    kIOSurfacePlaneHeight,
                    kIOSurfacePlaneBytesPerRow,
                    kIOSurfacePlaneBytesPerElement,
                    kIOSurfacePlaneOffset,
                    kIOSurfacePlaneSize,
                ];
                let dict = CFDictionaryCreate(
                    ptr::null_mut(),
                    keys.as_ptr(),
                    vals.as_ptr(),
                    keys.len() as i64,
                    &kCFTypeDictionaryKeyCallBacks,
                    &kCFTypeDictionaryValueCallBacks,
                );
                for v in vals {
                    CFRelease(v);
                }
                dict
            };

            let p0 = make_plane(width, height, y_bpr, 1, 0, y_size);
            let p1 = make_plane(uv_w, uv_h, uv_bpr, 2, y_size, uv_size);
            let pvals: [*const c_void; 2] = [p0 as *const c_void, p1 as *const c_void];
            let planes = CFArrayCreate(ptr::null_mut(), pvals.as_ptr(), 2, &kCFTypeArrayCallBacks);
            CFRelease(p0);
            CFRelease(p1);

            let vals = [
                cf_i32(width as i32),
                cf_i32(height as i32),
                cf_i32(PIXFMT_420V as i32),
                cf_i32(total_size as i32),
                planes,
            ];
            let keys = [
                kIOSurfaceWidth,
                kIOSurfaceHeight,
                kIOSurfacePixelFormat,
                kIOSurfaceAllocSize,
                kIOSurfacePlaneInfo,
            ];
            let props = CFDictionaryCreate(
                ptr::null_mut(),
                keys.as_ptr(),
                vals.as_ptr(),
                keys.len() as i64,
                &kCFTypeDictionaryKeyCallBacks,
                &kCFTypeDictionaryValueCallBacks,
            );
            for v in vals {
                CFRelease(v);
            }
            let surface = IOSurfaceCreate(props);
            CFRelease(props);
            assert!(!surface.is_null(), "IOSurfaceCreate(420v) failed");
            Self {
                surface,
                width,
                height,
            }
        }
    }

    fn write_rgb_bt709(&self, rgb: &[u8]) {
        unsafe {
            assert_eq!(IOSurfaceLock(self.surface, 0, ptr::null_mut()), 0);
            let y_ptr = IOSurfaceGetBaseAddressOfPlane(self.surface, 0) as *mut u8;
            let y_stride = IOSurfaceGetBytesPerRowOfPlane(self.surface, 0);
            let uv_ptr = IOSurfaceGetBaseAddressOfPlane(self.surface, 1) as *mut u8;
            let uv_stride = IOSurfaceGetBytesPerRowOfPlane(self.surface, 1);
            let y_plane = slice::from_raw_parts_mut(y_ptr, y_stride * self.height);
            let uv_plane = slice::from_raw_parts_mut(uv_ptr, uv_stride * (self.height / 2));

            let row_bytes = self.width * 3;
            for by in 0..(self.height / 2) {
                let y0 = by * 2;
                let y1 = y0 + 1;
                let r0 = &rgb[y0 * row_bytes..(y0 + 1) * row_bytes];
                let r1 = &rgb[y1 * row_bytes..(y1 + 1) * row_bytes];
                let (ya, yb) = y_plane[y0 * y_stride..y1 * y_stride + self.width].split_at_mut(y_stride);
                let uv = &mut uv_plane[by * uv_stride..by * uv_stride + self.width];
                for bx in 0..(self.width / 2) {
                    let x0 = bx * 2;
                    let o0 = x0 * 3;
                    let o1 = o0 + 3;
                    let (r00, g00, b00) = (r0[o0] as f32, r0[o0 + 1] as f32, r0[o0 + 2] as f32);
                    let (r01, g01, b01) = (r0[o1] as f32, r0[o1 + 1] as f32, r0[o1 + 2] as f32);
                    let (r10, g10, b10) = (r1[o0] as f32, r1[o0 + 1] as f32, r1[o0 + 2] as f32);
                    let (r11, g11, b11) = (r1[o1] as f32, r1[o1 + 1] as f32, r1[o1 + 2] as f32);

                    let y_fn = |r: f32, g: f32, b: f32| -> u8 {
                        ((16.0_f32 + 0.18258588_f32 * r + 0.6142306_f32 * g + 0.06200706_f32 * b)
                            .round() as i32)
                            .clamp(16, 235) as u8
                    };
                    ya[x0] = y_fn(r00, g00, b00);
                    ya[x0 + 1] = y_fn(r01, g01, b01);
                    yb[x0] = y_fn(r10, g10, b10);
                    yb[x0 + 1] = y_fn(r11, g11, b11);

                    let ra = (r00 + r01 + r10 + r11) * 0.25_f32;
                    let ga = (g00 + g01 + g10 + g11) * 0.25_f32;
                    let ba = (b00 + b01 + b10 + b11) * 0.25_f32;
                    let cb = ((128.0_f32 - 0.10064373_f32 * ra - 0.33857197_f32 * ga + 0.4392157_f32 * ba)
                        .round() as i32)
                        .clamp(16, 240) as u8;
                    let cr = ((128.0_f32 + 0.4392157_f32 * ra - 0.39894217_f32 * ga - 0.040273525_f32 * ba)
                        .round() as i32)
                        .clamp(16, 240) as u8;
                    uv[x0] = cb;
                    uv[x0 + 1] = cr;
                }
            }
            let _ = IOSurfaceUnlock(self.surface, 0, ptr::null_mut());
        }
    }

    fn write_nv12_planes(&self, y_in: &[u8], uv_in: &[u8]) {
        unsafe {
            assert_eq!(IOSurfaceLock(self.surface, 0, ptr::null_mut()), 0);
            let y_ptr = IOSurfaceGetBaseAddressOfPlane(self.surface, 0) as *mut u8;
            let y_stride = IOSurfaceGetBytesPerRowOfPlane(self.surface, 0);
            let uv_ptr = IOSurfaceGetBaseAddressOfPlane(self.surface, 1) as *mut u8;
            let uv_stride = IOSurfaceGetBytesPerRowOfPlane(self.surface, 1);
            for row in 0..self.height {
                ptr::copy_nonoverlapping(
                    y_in.as_ptr().add(row * self.width),
                    y_ptr.add(row * y_stride),
                    self.width,
                );
            }
            for row in 0..(self.height / 2) {
                ptr::copy_nonoverlapping(
                    uv_in.as_ptr().add(row * self.width),
                    uv_ptr.add(row * uv_stride),
                    self.width,
                );
            }
            let _ = IOSurfaceUnlock(self.surface, 0, ptr::null_mut());
        }
    }
}

impl Drop for OwnedIoSurface420v {
    fn drop(&mut self) {
        if !self.surface.is_null() {
            unsafe {
                CFRelease(self.surface);
            }
            self.surface = ptr::null_mut();
        }
    }
}

fn take_encoded_frames(vf: VideoFrame) -> Option<EncodedVideoFrames> {
    match vf.union? {
        video_frame::Union::H264s(f) | video_frame::Union::H265s(f) => Some(f),
        _ => None,
    }
}

/// Encodes `surface` (420v Display P3 + ITU_R_709_2) through real `MacVtEncoder` (HEVC)
/// and decodes through real `MacVtDecoder` (`Nv12_420v`), returning the retained `CVPixelBuffer`
/// after `settle_frames` static frames (default 5: IDR + 4 static P-frames matching real idle).
fn run_hevc_nv12_roundtrip(
    surface: &OwnedIoSurface420v,
    quality: f32,
    max_bitrate_kbps: u32,
    settle_frames: usize,
) -> Result<(MacCvPixelBuffer, f64), String> {
    reset_mac_vt_encode_disabled_for_test();
    let cfg = EncoderCfg::MacVt(MacVtEncoderConfig {
        format: CodecFormat::H265,
        width: surface.width,
        height: surface.height,
        quality,
        keyframe_interval: None,
    });
    let mut encoder = MacVtEncoder::new(cfg, false)
        .map_err(|e| format!("MacVtEncoder::new failed: {e}"))?;
    encoder
        .set_fps(PROBE_FPS)
        .map_err(|e| format!("MacVtEncoder::set_fps failed: {e}"))?;
    encoder
        .set_max_bitrate(Some(max_bitrate_kbps))
        .map_err(|e| format!("MacVtEncoder::set_max_bitrate failed: {e}"))?;
    let mut decoder = MacVtDecoder::new_with_format(
        CodecFormat::H265,
        MacVtDecodePixelFormat::Nv12_420v,
    )
    .map_err(|e| format!("MacVtDecoder::new_with_format(Nv12_420v) failed: {e}"))?;

    let mut last_pb: Option<MacCvPixelBuffer> = None;
    let mut last_frame_kb = 0.0;
    for i in 0..settle_frames.max(1) {
        let pts_ms = ((i as i64) * 1000 + 30) / 60;
        let vf = encoder
            .encode_to_message(EncodeInput::Texture((surface.surface, 0)), pts_ms)
            .map_err(|e| format!("MacVtEncoder encode frame {i} failed: {e}"))?;
        let Some(frames) = take_encoded_frames(vf) else {
            continue;
        };
        let bytes: usize = frames.frames.iter().map(|f| f.data.len()).sum();
        if bytes > 0 {
            last_frame_kb = bytes as f64 / 1024.0;
        }
        let mut tex = ImageTexture::default();
        if decoder.decode(&frames, &mut tex) == MacVtDecodeStatus::Frame && !tex.texture.is_null() {
            last_pb = unsafe { MacCvPixelBuffer::retain(tex.texture) };
        }
    }
    let pb = last_pb.ok_or_else(|| "MacVtDecoder produced no Nv12_420v frame".to_owned())?;
    Ok((pb, last_frame_kb))
}

// ============================================================================
// Owned Metal Context Wrapper (loads real VibeMetalCanvasShaders.metal)
// ============================================================================

struct ProbeMetalCtx {
    raw: *mut c_void,
}

impl ProbeMetalCtx {
    fn from_repo_shader() -> Result<Self, String> {
        let shader_path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("flutter/macos/Runner/VibeMetalCanvasShaders.metal");
        let source = fs::read_to_string(&shader_path)
            .map_err(|e| format!("failed to read {}: {e}", shader_path.display()))?;
        let raw = unsafe { E2b0MetalContextCreate(source.as_ptr() as *const c_char, source.len()) };
        if raw.is_null() {
            return Err("E2b0MetalContextCreate failed".into());
        }
        Ok(Self { raw })
    }
}

impl Drop for ProbeMetalCtx {
    fn drop(&mut self) {
        if !self.raw.is_null() {
            unsafe {
                E2b0MetalContextDestroy(self.raw);
            }
            self.raw = ptr::null_mut();
        }
    }
}

fn imageio_png_encode(bgra: &[u8], w: usize, h: usize) -> Result<Vec<u8>, String> {
    let mut ptr: *mut u8 = ptr::null_mut();
    let mut len: usize = 0;
    let ok = unsafe {
        E2b0ImageIoPngEncode(
            bgra.as_ptr(),
            w as u32,
            h as u32,
            (w * 4) as u32,
            &mut ptr,
            &mut len,
        )
    };
    if !ok || ptr.is_null() || len == 0 {
        return Err("E2b0ImageIoPngEncode failed".into());
    }
    let out = unsafe { slice::from_raw_parts(ptr, len).to_vec() };
    unsafe {
        E2b0FreeBytes(ptr);
    }
    Ok(out)
}

fn imageio_png_decode(png: &[u8], w: usize, h: usize, out_bgra: &mut [u8]) -> Result<(), String> {
    let ok = unsafe {
        E2b0ImageIoPngDecode(
            png.as_ptr(),
            png.len(),
            w as u32,
            h as u32,
            out_bgra.as_mut_ptr(),
        )
    };
    if ok {
        Ok(())
    } else {
        Err("E2b0ImageIoPngDecode failed".into())
    }
}

// ============================================================================
// Experiment 2 Codec Benchmark Runner
// ============================================================================

#[derive(Debug, Clone)]
struct CodecBenchRow {
    image_label: &'static str,
    rect_label: &'static str,
    width: usize,
    codec: String,
    enc_p50_ms: f64,
    enc_p95_ms: f64,
    size_kb: f64,
    dec_p50_ms: f64,
    metal_upload_p50_ms: f64,
    client_total_p50_ms: f64,
    lossless_ok: bool,
}

fn bench_codecs_for_rect(
    image_label: &'static str,
    rect_label: &'static str,
    bgra: &[u8],
    width: usize,
    height: usize,
    best_metal_upload_p50_ms: f64,
    libwebp: Option<&LibWebp>,
) -> Vec<CodecBenchRow> {
    let mut rows = Vec::new();
    let iters = if width >= 2560 { 5usize } else { 7usize };
    let mut dec_buf = vec![0u8; width * height * 4];

    // 1. Lossless WebP presets 0..=4
    if let Some(webp) = libwebp {
        for preset in 0..=4 {
            // Warmup + verify lossless roundtrip
            let warm = webp.encode_lossless_bgra(bgra, width, height, preset);
            let Ok(sample_enc) = warm else {
                continue;
            };
            let dec_ok = webp
                .decode_bgra_into(&sample_enc, &mut dec_buf, width, height)
                .is_ok()
                && bgra_rgb_exact_equal(bgra, &dec_buf);

            let mut enc_ms = Vec::with_capacity(iters);
            let mut dec_ms = Vec::with_capacity(iters);
            let mut last_size = sample_enc.len();
            for _ in 0..iters {
                let t0 = Instant::now();
                let encoded = webp
                    .encode_lossless_bgra(bgra, width, height, preset)
                    .unwrap_or_default();
                enc_ms.push(t0.elapsed().as_secs_f64() * 1000.0);
                last_size = encoded.len();

                let t1 = Instant::now();
                let _ = webp.decode_bgra_into(&encoded, &mut dec_buf, width, height);
                dec_ms.push(t1.elapsed().as_secs_f64() * 1000.0);
            }
            let es = summarize_stats(&enc_ms);
            let ds = summarize_stats(&dec_ms);
            rows.push(CodecBenchRow {
                image_label,
                rect_label,
                width,
                codec: format!("WebP-Lossless-p{preset}"),
                enc_p50_ms: es.p50,
                enc_p95_ms: es.p95,
                size_kb: last_size as f64 / 1024.0,
                dec_p50_ms: ds.p50,
                metal_upload_p50_ms: best_metal_upload_p50_ms,
                client_total_p50_ms: ds.p50 + best_metal_upload_p50_ms,
                lossless_ok: dec_ok,
            });
        }
    }

    // 2a. macOS ImageIO PNG
    if let Ok(sample_png) = imageio_png_encode(bgra, width, height) {
        let dec_ok = imageio_png_decode(&sample_png, width, height, &mut dec_buf).is_ok()
            && bgra_rgb_exact_equal(bgra, &dec_buf);
        let png_iters = if width >= 2560 { 3usize } else { 5usize };
        let mut enc_ms = Vec::with_capacity(png_iters);
        let mut dec_ms = Vec::with_capacity(png_iters);
        let mut last_size = sample_png.len();
        for _ in 0..png_iters {
            let t0 = Instant::now();
            let png = imageio_png_encode(bgra, width, height).unwrap_or_default();
            enc_ms.push(t0.elapsed().as_secs_f64() * 1000.0);
            last_size = png.len();

            let t1 = Instant::now();
            let _ = imageio_png_decode(&png, width, height, &mut dec_buf);
            dec_ms.push(t1.elapsed().as_secs_f64() * 1000.0);
        }
        let es = summarize_stats(&enc_ms);
        let ds = summarize_stats(&dec_ms);
        rows.push(CodecBenchRow {
            image_label,
            rect_label,
            width,
            codec: "PNG-ImageIO".to_owned(),
            enc_p50_ms: es.p50,
            enc_p95_ms: es.p95,
            size_kb: last_size as f64 / 1024.0,
            dec_p50_ms: ds.p50,
            metal_upload_p50_ms: best_metal_upload_p50_ms,
            client_total_p50_ms: ds.p50 + best_metal_upload_p50_ms,
            lossless_ok: dec_ok,
        });
    }

    // 2b. repng (Rust PNG encoder; includes BGRA->RGBA swizzle, decoded via ImageIO PNG)
    {
        let mut rgba = vec![0u8; bgra.len()];
        let encode_repng = |src_bgra: &[u8], tmp_rgba: &mut [u8]| -> Vec<u8> {
            bgra_to_rgba(src_bgra, tmp_rgba);
            let mut png = Vec::with_capacity(src_bgra.len() / 8);
            let _ = repng::encode(&mut png, width as u32, height as u32, tmp_rgba);
            png
        };
        let sample = encode_repng(bgra, &mut rgba);
        let dec_ok = !sample.is_empty()
            && imageio_png_decode(&sample, width, height, &mut dec_buf).is_ok()
            && bgra_rgb_exact_equal(bgra, &dec_buf);
        let repng_iters = if width >= 2560 { 3usize } else { 5usize };
        let mut enc_ms = Vec::with_capacity(repng_iters);
        let mut dec_ms = Vec::with_capacity(repng_iters);
        let mut last_size = sample.len();
        for _ in 0..repng_iters {
            let t0 = Instant::now();
            let png = encode_repng(bgra, &mut rgba);
            enc_ms.push(t0.elapsed().as_secs_f64() * 1000.0);
            last_size = png.len();

            let t1 = Instant::now();
            let _ = imageio_png_decode(&png, width, height, &mut dec_buf);
            dec_ms.push(t1.elapsed().as_secs_f64() * 1000.0);
        }
        let es = summarize_stats(&enc_ms);
        let ds = summarize_stats(&dec_ms);
        rows.push(CodecBenchRow {
            image_label,
            rect_label,
            width,
            codec: "PNG-repng(default)".to_owned(),
            enc_p50_ms: es.p50,
            enc_p95_ms: es.p95,
            size_kb: last_size as f64 / 1024.0,
            dec_p50_ms: ds.p50,
            metal_upload_p50_ms: best_metal_upload_p50_ms,
            client_total_p50_ms: ds.p50 + best_metal_upload_p50_ms,
            lossless_ok: dec_ok,
        });
    }

    // 3a. Raw BGRA + Zstd levels 1, 3, 6
    for level in [1i32, 3, 6] {
        let Ok(sample) = zstd::bulk::compress(bgra, level) else {
            continue;
        };
        let dec_ok = zstd::bulk::decompress(&sample, bgra.len())
            .map(|d| d == bgra)
            .unwrap_or(false);
        let mut enc_ms = Vec::with_capacity(iters);
        let mut dec_ms = Vec::with_capacity(iters);
        let mut last_size = sample.len();
        for _ in 0..iters {
            let t0 = Instant::now();
            let c = zstd::bulk::compress(bgra, level).unwrap_or_default();
            enc_ms.push(t0.elapsed().as_secs_f64() * 1000.0);
            last_size = c.len();

            let t1 = Instant::now();
            let _ = zstd::bulk::decompress_to_buffer(&c, &mut dec_buf);
            dec_ms.push(t1.elapsed().as_secs_f64() * 1000.0);
        }
        let es = summarize_stats(&enc_ms);
        let ds = summarize_stats(&dec_ms);
        rows.push(CodecBenchRow {
            image_label,
            rect_label,
            width,
            codec: format!("Zstd-BGRA-Raw-L{level}"),
            enc_p50_ms: es.p50,
            enc_p95_ms: es.p95,
            size_kb: last_size as f64 / 1024.0,
            dec_p50_ms: ds.p50,
            metal_upload_p50_ms: best_metal_upload_p50_ms,
            client_total_p50_ms: ds.p50 + best_metal_upload_p50_ms,
            lossless_ok: dec_ok,
        });
    }

    // 3b. Horizontal Sub-delta BGRA + Zstd levels 1, 3
    {
        let mut filt = vec![0u8; bgra.len()];
        let mut unfilt = vec![0u8; bgra.len()];
        for level in [1i32, 3] {
            bgra_hsub_encode(bgra, width, height, &mut filt);
            let Ok(sample) = zstd::bulk::compress(&filt, level) else {
                continue;
            };
            let dec_ok = zstd::bulk::decompress_to_buffer(&sample, &mut unfilt)
                .map(|n| {
                    if n != filt.len() {
                        return false;
                    }
                    bgra_hsub_decode(&unfilt, width, height, &mut dec_buf);
                    dec_buf == bgra
                })
                .unwrap_or(false);

            let mut enc_ms = Vec::with_capacity(iters);
            let mut dec_ms = Vec::with_capacity(iters);
            let mut last_size = sample.len();
            for _ in 0..iters {
                let t0 = Instant::now();
                bgra_hsub_encode(bgra, width, height, &mut filt);
                let c = zstd::bulk::compress(&filt, level).unwrap_or_default();
                enc_ms.push(t0.elapsed().as_secs_f64() * 1000.0);
                last_size = c.len();

                let t1 = Instant::now();
                let _ = zstd::bulk::decompress_to_buffer(&c, &mut unfilt);
                bgra_hsub_decode(&unfilt, width, height, &mut dec_buf);
                dec_ms.push(t1.elapsed().as_secs_f64() * 1000.0);
            }
            let es = summarize_stats(&enc_ms);
            let ds = summarize_stats(&dec_ms);
            rows.push(CodecBenchRow {
                image_label,
                rect_label,
                width,
                codec: format!("Zstd-BGRA-HSub-L{level}"),
                enc_p50_ms: es.p50,
                enc_p95_ms: es.p95,
                size_kb: last_size as f64 / 1024.0,
                dec_p50_ms: ds.p50,
                metal_upload_p50_ms: best_metal_upload_p50_ms,
                client_total_p50_ms: ds.p50 + best_metal_upload_p50_ms,
                lossless_ok: dec_ok,
            });
        }
    }

    // 3c. Planar Green-Decorrelated Sub BGR (3-byte opaque) + Zstd levels 1, 3
    {
        let mut filt = vec![0u8; width * height * 3];
        let mut unfilt = vec![0u8; width * height * 3];
        for level in [1i32, 3] {
            bgra_planar_subg_encode(bgra, width, height, &mut filt);
            let Ok(sample) = zstd::bulk::compress(&filt, level) else {
                continue;
            };
            let dec_ok = zstd::bulk::decompress_to_buffer(&sample, &mut unfilt)
                .map(|n| {
                    if n != filt.len() {
                        return false;
                    }
                    bgra_planar_subg_decode(&unfilt, width, height, &mut dec_buf);
                    bgra_rgb_exact_equal(bgra, &dec_buf)
                })
                .unwrap_or(false);

            let mut enc_ms = Vec::with_capacity(iters);
            let mut dec_ms = Vec::with_capacity(iters);
            let mut last_size = sample.len();
            for _ in 0..iters {
                let t0 = Instant::now();
                bgra_planar_subg_encode(bgra, width, height, &mut filt);
                let c = zstd::bulk::compress(&filt, level).unwrap_or_default();
                enc_ms.push(t0.elapsed().as_secs_f64() * 1000.0);
                last_size = c.len();

                let t1 = Instant::now();
                let _ = zstd::bulk::decompress_to_buffer(&c, &mut unfilt);
                bgra_planar_subg_decode(&unfilt, width, height, &mut dec_buf);
                dec_ms.push(t1.elapsed().as_secs_f64() * 1000.0);
            }
            let es = summarize_stats(&enc_ms);
            let ds = summarize_stats(&dec_ms);
            rows.push(CodecBenchRow {
                image_label,
                rect_label,
                width,
                codec: format!("Zstd-BGR-PlanarSubG-L{level}"),
                enc_p50_ms: es.p50,
                enc_p95_ms: es.p95,
                size_kb: last_size as f64 / 1024.0,
                dec_p50_ms: ds.p50,
                metal_upload_p50_ms: best_metal_upload_p50_ms,
                client_total_p50_ms: ds.p50 + best_metal_upload_p50_ms,
                lossless_ok: dec_ok,
            });
        }
    }

    rows
}

fn print_stream_stats(label: &str, frame_count: u32, duration_ms: f64, intervals: &[f64]) -> (f64, usize, usize) {
    let fps = if duration_ms > 0.0 && frame_count > 1 {
        ((frame_count - 1) as f64 * 1000.0) / duration_ms
    } else {
        0.0
    };
    let s = summarize_stats(intervals);
    let gt25 = intervals.iter().filter(|&&v| v > 25.0).count();
    let gt33 = intervals.iter().filter(|&&v| v > 33.3).count();
    println!(
        "| {label:<30} | {frame_count:>6} | {fps:>6.2} | {:>7.2} | {:>7.2} | {:>7.2} | {:>7.2} | {gt25:>6} | {gt33:>7} |",
        s.p50, s.p95, s.p99, s.max
    );
    (fps, gt25, gt33)
}

fn print_flat_diff_row(label: &str, s: FlatColorDiffStats) {
    println!(
        "| {label:<28} | {:>7} | {:>5.2}/{:>5.2}/{:>5.2} | {:>+7.3} | {:>6.3} | {:>6.3} | {:>4} | {:>6.3} | {:>6.3} |",
        s.pixel_count,
        s.mean_abs_dr,
        s.mean_abs_dg,
        s.mean_abs_db,
        s.signed_mean_dluma,
        s.mean_abs_dluma,
        s.p99_abs_dluma,
        s.max_abs_drgb,
        s.mean_delta_e76,
        s.p99_delta_e76,
    );
}

// ============================================================================
// Non-#[ignore] Pure & Smoke Unit Tests
// ============================================================================

#[test]
fn e2b0_stats_percentiles_and_summary() {
    let vals = [10.0, 2.0, 8.0, 4.0, 6.0, 12.0, 14.0, 16.0, 18.0, 20.0];
    let s = summarize_stats(&vals);
    assert_eq!(s.count, 10);
    assert!((s.mean - 11.0).abs() < 1e-9);
    assert!((s.p50 - 11.0).abs() < 1e-9);
    assert!((s.max - 20.0).abs() < 1e-9);
    assert!(s.p95 >= 18.0 && s.p95 <= 20.0);
    assert!(s.p99 >= s.p95 && s.p99 <= 20.0);
}

#[test]
fn e2b0_delta_e76_and_luma_math() {
    let (lw, aw, bw) = display_p3_rgb_to_lab(255, 255, 255);
    assert!((lw - 100.0).abs() < 1e-5, "white L*={lw}");
    assert!(aw.abs() < 1e-5 && bw.abs() < 1e-5, "white a*={aw} b*={bw}");

    let (lk, ak, bk) = display_p3_rgb_to_lab(0, 0, 0);
    assert!(lk.abs() < 1e-5 && ak.abs() < 1e-5 && bk.abs() < 1e-5);

    assert_eq!(delta_e76_p3([0x1E, 0x1E, 0x1E], [0x1E, 0x1E, 0x1E]), 0.0);
    let de_step = delta_e76_p3([0x1E, 0x1E, 0x1E], [0x1F, 0x1F, 0x1F]);
    assert!(de_step > 0.0 && de_step < 1.0, "1-step dark gray ΔE76={de_step}");
    let de_bw = delta_e76_p3([0, 0, 0], [255, 255, 255]);
    assert!((de_bw - 100.0).abs() < 1e-4);

    assert!((bt709_luma_255(255, 255, 255) - 255.0).abs() < 1e-6);
    assert_eq!(bt709_luma_255(0, 0, 0), 0.0);
}

#[test]
fn e2b0_crop_and_zstd_prefilters_lossless_roundtrip() {
    let (w, h) = (37usize, 19usize);
    let mut bgra = vec![0u8; w * h * 4];
    for y in 0..h {
        for x in 0..w {
            let off = (y * w + x) * 4;
            bgra[off] = ((x * 13 + y * 7) & 0xFF) as u8;
            bgra[off + 1] = ((x * 29 + y * 11 + 5) & 0xFF) as u8;
            bgra[off + 2] = ((x * 3 + y * 41 + 200) & 0xFF) as u8;
            bgra[off + 3] = 0xFF;
        }
    }

    let cropped = crop_bgra_rect(&bgra, w, h, 5, 3, 17, 9);
    assert_eq!(cropped.len(), 17 * 9 * 4);
    assert_eq!(
        &cropped[0..4],
        &bgra[(3 * w + 5) * 4..(3 * w + 5) * 4 + 4]
    );

    let mut filt4 = vec![0u8; cropped.len()];
    let mut rec4 = vec![0u8; cropped.len()];
    bgra_hsub_encode(&cropped, 17, 9, &mut filt4);
    bgra_hsub_decode(&filt4, 17, 9, &mut rec4);
    assert_eq!(rec4, cropped);

    let mut filt3 = vec![0u8; 17 * 9 * 3];
    let mut rec3 = vec![0u8; cropped.len()];
    bgra_planar_subg_encode(&cropped, 17, 9, &mut filt3);
    bgra_planar_subg_decode(&filt3, 17, 9, &mut rec3);
    assert_eq!(rec3, cropped);
}

#[test]
fn e2b0_imageio_png_and_libwebp_channel_order_roundtrip() {
    let (w, h) = (64usize, 32usize);
    let mut bgra = vec![0u8; w * h * 4];
    for y in 0..h {
        for x in 0..w {
            let off = (y * w + x) * 4;
            bgra[off] = ((x * 4) & 0xFF) as u8;     // B
            bgra[off + 1] = ((y * 8) & 0xFF) as u8; // G
            bgra[off + 2] = 0xC3;                   // R (distinct!)
            bgra[off + 3] = 0xFF;                   // A
        }
    }

    let png = imageio_png_encode(&bgra, w, h).expect("ImageIO PNG encode");
    let mut dec_png = vec![0u8; bgra.len()];
    imageio_png_decode(&png, w, h, &mut dec_png).expect("ImageIO PNG decode");
    assert!(
        bgra_rgb_exact_equal(&bgra, &dec_png),
        "ImageIO PNG roundtrip must be bit-exact on RGB"
    );

    if let Some(webp) = LibWebp::try_load() {
        let encoded = webp
            .encode_lossless_bgra(&bgra, w, h, 0)
            .expect("libwebp lossless encode");
        let mut dec_webp = vec![0u8; bgra.len()];
        webp.decode_bgra_into(&encoded, &mut dec_webp, w, h)
            .expect("libwebp decode");
        assert_eq!(
            dec_webp, bgra,
            "libwebp BGRA lossless roundtrip must preserve exact channel order"
        );
    }
}

#[test]
fn e2b0_metal_shader_loads_and_bgra_identity() {
    let ctx = ProbeMetalCtx::from_repo_shader().expect("load production Metal shader");
    let (w, h) = (128usize, 64usize);
    let mut bgra = vec![0u8; w * h * 4];
    for y in 0..h {
        for x in 0..w {
            let off = (y * w + x) * 4;
            bgra[off] = (x * 2) as u8;
            bgra[off + 1] = (y * 4) as u8;
            bgra[off + 2] = ((x + y) & 0xFF) as u8;
            bgra[off + 3] = 0xFF;
        }
    }
    let mut out = vec![0u8; bgra.len()];
    let mut gpu_ms = 0.0;
    let ok = unsafe {
        E2b0MetalRenderBgraBuffer(
            ctx.raw,
            bgra.as_ptr(),
            w as u32,
            h as u32,
            0, // gamutMode=0 Display P3 passthrough
            out.as_mut_ptr(),
            &mut gpu_ms,
        )
    };
    assert!(ok, "E2b0MetalRenderBgraBuffer must succeed");
    assert!(
        bgra_rgb_exact_equal(&bgra, &out),
        "1:1 Metal vibeMetalCanvasFragmentBGRA must be upright bit-exact identity"
    );
}

// ============================================================================
// #[ignore] Full End-to-End Go/No-Go Probe (Release Mode)
// ============================================================================

#[test]
#[ignore]
fn e2b0_static_444_go_nogo_probe() {
    println!("================================================================================");
    println!("VibeRemote Task E2b-0: Static True 4:4:4 Capture / Codec / Flicker Go/No-Go Probe");
    println!("Target Resolution: {PROBE_WIDTH}x{PROBE_HEIGHT} (Display P3, 32BGRA vs 420v HEVC)");
    println!("================================================================================");

    // ------------------------------------------------------------------------
    // EXPERIMENT 1: SCScreenshotManager Latency & 60fps 420v SCStream Interference
    // ------------------------------------------------------------------------
    println!("\n### Experiment 1: SCScreenshotManager Capture Latency & 60fps 420v SCStream Interference");
    let max_intervals: usize = 2048;
    let mut base_iv = vec![0.0_f64; max_intervals];
    let mut interf_img_iv = vec![0.0_f64; max_intervals];
    let mut interf_sb_iv = vec![0.0_f64; max_intervals];
    let mut img_shots = vec![E2b0ShotSample::default(); EXP1_SHOT_COUNT as usize];
    let mut sb_shots = vec![E2b0ShotSample::default(); EXP1_SHOT_COUNT as usize];

    let mut real_bgra_img = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT * 4];
    let mut real_bgra_sb = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT * 4];
    let mut real_nv12_y = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT];
    let mut real_nv12_uv = vec![0u8; PROBE_WIDTH * (PROBE_HEIGHT / 2)];
    let mut exp1 = E2b0Exp1Result::default();

    let exp1_ok = unsafe {
        E2b0RunExperiment1(
            PROBE_WIDTH as u32,
            PROBE_HEIGHT as u32,
            EXP1_SHOT_COUNT,
            EXP1_SHOT_INTERVAL_MS,
            EXP1_BASELINE_SECS,
            base_iv.as_mut_ptr(),
            max_intervals as u32,
            interf_img_iv.as_mut_ptr(),
            interf_sb_iv.as_mut_ptr(),
            img_shots.as_mut_ptr(),
            sb_shots.as_mut_ptr(),
            real_bgra_img.as_mut_ptr(),
            real_bgra_sb.as_mut_ptr(),
            real_nv12_y.as_mut_ptr(),
            real_nv12_uv.as_mut_ptr(),
            &mut exp1,
        )
    };

    let mut gate1_pass = false;
    let gate1_reason: String;
    let has_real_frames = exp1_ok && exp1.ok != 0 && exp1.has_real_frames != 0;

    if !exp1_ok || exp1.ok == 0 {
        gate1_reason = format!(
            "ScreenCaptureKit failed (error_code={}; check macOS Screen Recording permission)",
            exp1.error_code
        );
        println!("ERROR: {gate1_reason}");
    } else {
        println!(
            "Display logical size: {}x{} | Animator active: {} | Paired static frames: {}",
            exp1.display_width,
            exp1.display_height,
            exp1.animator_active != 0,
            has_real_frames
        );
        println!(
            "Color Metadata:\n  - captureImage:        cs={} | layout={}\n  - captureSampleBuffer: primaries={} | transfer={}\n  - SCStream 420v:       primaries={} | transfer={} | matrix={}",
            cbuf_to_string(&exp1.capture_image_colorspace),
            cbuf_to_string(&exp1.capture_image_layout),
            cbuf_to_string(&exp1.sample_buffer_primaries),
            cbuf_to_string(&exp1.sample_buffer_transfer),
            cbuf_to_string(&exp1.scstream_primaries),
            cbuf_to_string(&exp1.scstream_transfer),
            cbuf_to_string(&exp1.scstream_matrix),
        );

        let img_api: Vec<f64> = img_shots.iter().filter(|s| s.ok != 0).map(|s| s.api_ms).collect();
        let img_rb: Vec<f64> = img_shots.iter().filter(|s| s.ok != 0).map(|s| s.readback_ms).collect();
        let img_tot: Vec<f64> = img_shots.iter().filter(|s| s.ok != 0).map(|s| s.total_ms).collect();
        let sb_api: Vec<f64> = sb_shots.iter().filter(|s| s.ok != 0).map(|s| s.api_ms).collect();
        let sb_rb: Vec<f64> = sb_shots.iter().filter(|s| s.ok != 0).map(|s| s.readback_ms).collect();
        let sb_tot: Vec<f64> = sb_shots.iter().filter(|s| s.ok != 0).map(|s| s.total_ms).collect();

        let s_img_api = summarize_stats(&img_api);
        let s_img_rb = summarize_stats(&img_rb);
        let s_img_tot = summarize_stats(&img_tot);
        let s_sb_api = summarize_stats(&sb_api);
        let s_sb_rb = summarize_stats(&sb_rb);
        let s_sb_tot = summarize_stats(&sb_tot);

        println!("\n#### 1A. SCScreenshotManager Capture Latency (2560x1600 Display P3 32BGRA, N={EXP1_SHOT_COUNT})");
        println!("| API Method                     | Cold ms | API p50 | Read p50 | Total p50 | Total p95 | Total max | OK  |");
        println!("| ------------------------------ | ------- | ------- | -------- | --------- | --------- | --------- | --- |");
        println!(
            "| captureImage (CGImage->BGRA)   | {:>7.2} | {:>7.2} | {:>8.2} | {:>9.2} | {:>9.2} | {:>9.2} | {:>2}/{} |",
            exp1.cold_img_total_ms, s_img_api.p50, s_img_rb.p50, s_img_tot.p50, s_img_tot.p95, s_img_tot.max, img_tot.len(), EXP1_SHOT_COUNT
        );
        println!(
            "| captureSampleBuffer (CVPB->BG) | {:>7.2} | {:>7.2} | {:>8.2} | {:>9.2} | {:>9.2} | {:>9.2} | {:>2}/{} |",
            exp1.cold_sb_total_ms, s_sb_api.p50, s_sb_rb.p50, s_sb_tot.p50, s_sb_tot.p95, s_sb_tot.max, sb_tot.len(), EXP1_SHOT_COUNT
        );

        println!("\n#### 1B. Background 60fps 420v SCStream Frame Interval & Drop Interference");
        println!("| Phase                          | Frames |    FPS |  p50 ms |  p95 ms |  p99 ms |  max ms | >25ms | >33.3ms |");
        println!("| ------------------------------ | ------ | ------ | ------- | ------- | ------- | ------- | ----- | ------- |");
        let base_slice = &base_iv[..exp1.baseline_intervals_count as usize];
        let img_slice = &interf_img_iv[..exp1.interf_img_intervals_count as usize];
        let sb_slice = &interf_sb_iv[..exp1.interf_sb_intervals_count as usize];
        let (base_fps, base_gt25, base_gt33) =
            print_stream_stats("Baseline (no screenshot)", exp1.baseline_frame_count, exp1.baseline_duration_ms, base_slice);
        let (img_fps, img_gt25, img_gt33) =
            print_stream_stats("During 20x captureImage", exp1.interf_img_frame_count, exp1.interf_img_duration_ms, img_slice);
        let (sb_fps, sb_gt25, sb_gt33) =
            print_stream_stats("During 20x captureSampleBuffer", exp1.interf_sb_frame_count, exp1.interf_sb_duration_ms, sb_slice);

        // Evaluate Gate #1: best method p95 <= 15 ms AND no drop regression (>33.3ms drop rate vs baseline).
        let base_drop_rate = if base_slice.is_empty() { 0.0 } else { base_gt33 as f64 / base_slice.len() as f64 };
        let img_drop_rate = if img_slice.is_empty() { 1.0 } else { img_gt33 as f64 / img_slice.len() as f64 };
        let sb_drop_rate = if sb_slice.is_empty() { 1.0 } else { sb_gt33 as f64 / sb_slice.len() as f64 };

        let img_no_drop = img_fps >= base_fps * 0.95 && img_gt33 <= base_gt33 + 1 && (img_drop_rate - base_drop_rate) <= 0.01;
        let sb_no_drop = sb_fps >= base_fps * 0.95 && sb_gt33 <= base_gt33 + 1 && (sb_drop_rate - base_drop_rate) <= 0.01;
        let img_ok = !img_tot.is_empty() && s_img_tot.p95 <= GATE1_CAPTURE_P95_MAX_MS && img_no_drop;
        let sb_ok = !sb_tot.is_empty() && s_sb_tot.p95 <= GATE1_CAPTURE_P95_MAX_MS && sb_no_drop;
        gate1_pass = base_fps >= 45.0 && (img_ok || sb_ok);
        gate1_reason = format!(
            "base={base_fps:.1}fps (>25ms:{base_gt25}, >33.3ms:{base_gt33}); captureImage p95={:.2}ms ({img_fps:.1}fps, >25ms:{img_gt25}, >33.3ms:{img_gt33}); captureSampleBuffer p95={:.2}ms ({sb_fps:.1}fps, >25ms:{sb_gt25}, >33.3ms:{sb_gt33})",
            s_img_tot.p95, s_sb_tot.p95
        );
    }

    // ------------------------------------------------------------------------
    // EXPERIMENT 2: Lossless WebP / PNG / Zstd-BGRA + Metal Upload
    // ------------------------------------------------------------------------
    println!("\n### Experiment 2: Lossless Codecs & Metal Upload (Synthetic Dark IDE + Real Desktop)");
    let metal_ctx = ProbeMetalCtx::from_repo_shader().expect("ProbeMetalCtx::from_repo_shader");
    let libwebp = LibWebp::try_load();
    match &libwebp {
        Some(w) => println!("libwebp loaded: {} (v{}, ABI=0x{:04x})", w.path, w.version_string(), w.abi_version),
        None => println!("libwebp: NOT FOUND (skipped WebP rows; checked /opt/homebrew/lib & /usr/local/lib)"),
    }

    let synth = generate_synthetic_dark_ide(PROBE_WIDTH, PROBE_HEIGHT);
    let rects: [(&'static str, usize, usize, usize, usize); 3] = [
        ("2560x1600 (100%)", 0, 0, PROBE_WIDTH, PROBE_HEIGHT),
        ("1280x800 (25%)", 380, 120, 1280, 800),
        ("640x400 (6.25%)", 400, 200, 640, 400),
    ];

    println!("\n#### 2A. Metal Texture Upload + 1 Render Pass (vibeMetalCanvasFragmentBGRA, 2560x1600 Target, 20 iters)");
    println!("| Rect             | Upload Path                         | Upload p50 | Total p50 | Total p95 | Total max |");
    println!("| ---------------- | ----------------------------------- | ---------- | --------- | --------- | --------- |");
    let mut best_upload_total_p50 = [f64::INFINITY; 3];
    let upload_modes: [(i32, &str); 3] = [
        (0, "MTLTexture.replaceRegion (Shared)"),
        (1, "IOSurface Zero-Copy + memcpy"),
        (2, "MTLBuffer + Blit -> Private Tex"),
    ];
    for (ri, &(rlabel, rx, ry, rw, rh)) in rects.iter().enumerate() {
        let crop = if rw == PROBE_WIDTH && rh == PROBE_HEIGHT {
            synth.bgra.clone()
        } else {
            crop_bgra_rect(&synth.bgra, PROBE_WIDTH, PROBE_HEIGHT, rx, ry, rw, rh)
        };
        for &(mode, mlabel) in &upload_modes {
            let mut up_ms = vec![0.0_f64; 20];
            let mut tot_ms = vec![0.0_f64; 20];
            let ok = unsafe {
                E2b0MetalBenchBgraUploadRender(
                    metal_ctx.raw,
                    crop.as_ptr(),
                    PROBE_WIDTH as u32,
                    PROBE_HEIGHT as u32,
                    rx as u32,
                    ry as u32,
                    rw as u32,
                    rh as u32,
                    mode,
                    3,
                    20,
                    up_ms.as_mut_ptr(),
                    tot_ms.as_mut_ptr(),
                )
            };
            assert!(ok, "Metal upload benchmark failed for mode {mode}");
            let us = summarize_stats(&up_ms);
            let ts = summarize_stats(&tot_ms);
            if ts.p50 < best_upload_total_p50[ri] {
                best_upload_total_p50[ri] = ts.p50;
            }
            println!(
                "| {rlabel:<16} | {mlabel:<35} | {:>7.3} ms | {:>6.3} ms | {:>6.3} ms | {:>6.3} ms |",
                us.p50, ts.p50, ts.p95, ts.max
            );
        }
    }

    let mut all_codec_rows = Vec::new();
    for (ri, &(rlabel, rx, ry, rw, rh)) in rects.iter().enumerate() {
        let crop_synth = if rw == PROBE_WIDTH && rh == PROBE_HEIGHT {
            synth.bgra.clone()
        } else {
            crop_bgra_rect(&synth.bgra, PROBE_WIDTH, PROBE_HEIGHT, rx, ry, rw, rh)
        };
        all_codec_rows.extend(bench_codecs_for_rect(
            "Synth-DarkIDE",
            rlabel,
            &crop_synth,
            rw,
            rh,
            best_upload_total_p50[ri],
            libwebp.as_ref(),
        ));
    }
    if has_real_frames {
        for (ri, &(rlabel, rx, ry, rw, rh)) in rects.iter().enumerate() {
            let crop_real = if rw == PROBE_WIDTH && rh == PROBE_HEIGHT {
                real_bgra_sb.clone()
            } else {
                crop_bgra_rect(&real_bgra_sb, PROBE_WIDTH, PROBE_HEIGHT, rx, ry, rw, rh)
            };
            all_codec_rows.extend(bench_codecs_for_rect(
                "Real-Desktop",
                rlabel,
                &crop_real,
                rw,
                rh,
                best_upload_total_p50[ri],
                libwebp.as_ref(),
            ));
        }
    }

    println!("\n#### 2B. Lossless Codec Benchmark (All Rows Verified Bit-Exact RGB Roundtrip)");
    println!("| Source        | Rect             | Codec                       | Enc p50 | Enc p95 | Size KB  | Dec p50 | Metal p50 | Client p50 | Exact |");
    println!("| ------------- | ---------------- | --------------------------- | ------- | ------- | -------- | ------- | --------- | ---------- | ----- |");
    for r in &all_codec_rows {
        println!(
            "| {:<13} | {:<16} | {:<27} | {:>7.2} | {:>7.2} | {:>8.1} | {:>7.2} | {:>9.3} | {:>10.2} | {:<5} |",
            r.image_label,
            r.rect_label,
            r.codec,
            r.enc_p50_ms,
            r.enc_p95_ms,
            r.size_kb,
            r.dec_p50_ms,
            r.metal_upload_p50_ms,
            r.client_total_p50_ms,
            if r.lossless_ok { "OK" } else { "FAIL" }
        );
    }

    // Evaluate Gate #2 & Gate #3 on Synthetic Dark IDE (primary contract) and report Real Desktop too.
    let synth_full_pass_g2: Vec<&CodecBenchRow> = all_codec_rows
        .iter()
        .filter(|r| {
            r.image_label == "Synth-DarkIDE"
                && r.width == PROBE_WIDTH
                && r.lossless_ok
                && r.enc_p50_ms <= GATE2_COMPRESS_MAX_MS
                && r.size_kb <= GATE2_FULLSCREEN_MAX_KB
        })
        .collect();
    let synth_dirty_pass_g2: Vec<&CodecBenchRow> = all_codec_rows
        .iter()
        .filter(|r| {
            r.image_label == "Synth-DarkIDE"
                && r.width < PROBE_WIDTH
                && r.lossless_ok
                && r.enc_p50_ms <= GATE2_COMPRESS_MAX_MS
                && r.size_kb <= GATE2_DIRTY_MAX_KB
        })
        .collect();
    let real_full_pass_g2: Vec<&CodecBenchRow> = all_codec_rows
        .iter()
        .filter(|r| {
            r.image_label == "Real-Desktop"
                && r.width == PROBE_WIDTH
                && r.lossless_ok
                && r.enc_p50_ms <= GATE2_COMPRESS_MAX_MS
                && r.size_kb <= GATE2_FULLSCREEN_MAX_KB
        })
        .collect();

    // A single codec must satisfy Gate #2 on BOTH fullscreen and dirty rects (and Gate #3 on fullscreen + dirty!).
    let mut gate2_winners = Vec::new();
    let mut gate23_joint_winners = Vec::new();
    let unique_codecs: Vec<String> = {
        let mut v = Vec::new();
        for r in &all_codec_rows {
            if !v.contains(&r.codec) {
                v.push(r.codec.clone());
            }
        }
        v
    };
    for cname in &unique_codecs {
        let synth_rows: Vec<&CodecBenchRow> = all_codec_rows
            .iter()
            .filter(|r| r.image_label == "Synth-DarkIDE" && &r.codec == cname)
            .collect();
        if synth_rows.len() != 3 {
            continue;
        }
        let g2_ok = synth_rows.iter().all(|r| {
            let kb_limit = if r.width == PROBE_WIDTH {
                GATE2_FULLSCREEN_MAX_KB
            } else {
                GATE2_DIRTY_MAX_KB
            };
            r.lossless_ok && r.enc_p50_ms <= GATE2_COMPRESS_MAX_MS && r.size_kb <= kb_limit
        });
        let g3_ok = synth_rows
            .iter()
            .all(|r| r.lossless_ok && r.client_total_p50_ms <= GATE3_DECODE_UPLOAD_MAX_MS);
        if g2_ok {
            gate2_winners.push(cname.clone());
        }
        if g2_ok && g3_ok {
            gate23_joint_winners.push(cname.clone());
        }
    }

    let synth_g3_full_winners: Vec<String> = all_codec_rows
        .iter()
        .filter(|r| {
            r.image_label == "Synth-DarkIDE"
                && r.width == PROBE_WIDTH
                && r.lossless_ok
                && r.client_total_p50_ms <= GATE3_DECODE_UPLOAD_MAX_MS
        })
        .map(|r| format!("{} ({:.2}ms)", r.codec, r.client_total_p50_ms))
        .collect();

    let gate2_pass = !gate2_winners.is_empty();
    let gate3_pass = !synth_g3_full_winners.is_empty();
    println!(
        "\nExp 2 Summary:\n  - Synth-DarkIDE Gate #2 fullscreen winners (<=25ms & <=250KB): {:?}\n  - Synth-DarkIDE Gate #2 all-rects winners: {:?}\n  - Real-Desktop  Gate #2 fullscreen winners (<=25ms & <=250KB): {:?}\n  - Synth-DarkIDE Gate #3 fullscreen winners (dec+Metal <=5ms): {:?}\n  - Joint Gate #2 + #3 winners on Synth-DarkIDE: {:?}",
        synth_full_pass_g2.iter().map(|r| format!("{} ({:.1}ms, {:.1}KB)", r.codec, r.enc_p50_ms, r.size_kb)).collect::<Vec<_>>(),
        gate2_winners,
        real_full_pass_g2.iter().map(|r| format!("{} ({:.1}ms, {:.1}KB)", r.codec, r.enc_p50_ms, r.size_kb)).collect::<Vec<_>>(),
        synth_g3_full_winners,
        gate23_joint_winners,
    );
    let _ = synth_dirty_pass_g2;

    // ------------------------------------------------------------------------
    // EXPERIMENT 3: E2a Production Metal Shader Dynamic<->Static Color Alignment & 200ms Flicker
    // ------------------------------------------------------------------------
    println!("\n### Experiment 3: E2a Production Metal Shader Color Alignment & 200ms Flicker Proof");
    let synth_surface = OwnedIoSurface420v::new(PROBE_WIDTH, PROBE_HEIGHT);
    synth_surface.write_rgb_bt709(&synth.rgb);

    // Static path: 4:4:4 BGRA Display P3 -> real vibeMetalCanvasFragmentBGRA (kFlagOneToOne, gamutMode=0)
    let mut synth_metal_bgra = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT * 4];
    let mut bgra_gpu_ms = 0.0;
    assert!(unsafe {
        E2b0MetalRenderBgraBuffer(
            metal_ctx.raw,
            synth.bgra.as_ptr(),
            PROBE_WIDTH as u32,
            PROBE_HEIGHT as u32,
            0,
            synth_metal_bgra.as_mut_ptr(),
            &mut bgra_gpu_ms,
        )
    });
    assert!(
        bgra_rgb_exact_equal(&synth.bgra, &synth_metal_bgra),
        "2560x1600 Metal BGRA 1:1 passthrough must be bit-exact"
    );

    // Dynamic path: HEVC 12 Mbps Balanced & HEVC 30 Mbps Best -> MacVtDecoder(Nv12_420v) -> real vibeMetalCanvasFragmentNV12
    let (pb_hevc_12m, hevc_12m_kb) =
        run_hevc_nv12_roundtrip(&synth_surface, BR_BALANCED, 12_000, 5)
            .expect("HEVC 12Mbps roundtrip");
    let (pb_hevc_30m, hevc_30m_kb) =
        run_hevc_nv12_roundtrip(&synth_surface, BR_BEST, 30_000, 5)
            .expect("HEVC 30Mbps roundtrip");

    let mut ycbcr_m = 0u32;
    let mut gamut_m = 0u32;
    let mut desc_buf = [0 as c_char; 160];
    unsafe {
        E2b0InspectPixelBufferColor(
            pb_hevc_12m.as_ptr(),
            &mut ycbcr_m,
            &mut gamut_m,
            desc_buf.as_mut_ptr(),
            desc_buf.len(),
        );
    }
    println!(
        "Decoded HEVC 420v CVPixelBuffer attachments: {} -> resolved ycbcrMatrix={}, gamutMode={}",
        cbuf_to_string(&desc_buf),
        ycbcr_m,
        gamut_m
    );

    let mut synth_metal_nv12_12m = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT * 4];
    let mut synth_metal_nv12_30m = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT * 4];
    let mut nv12_12m_gpu_ms = 0.0;
    let mut nv12_30m_gpu_ms = 0.0;
    assert!(unsafe {
        E2b0MetalRenderNv12PixelBuffer(
            metal_ctx.raw,
            pb_hevc_12m.as_ptr(),
            PROBE_WIDTH as u32,
            PROBE_HEIGHT as u32,
            ycbcr_m,
            gamut_m,
            synth_metal_nv12_12m.as_mut_ptr(),
            &mut nv12_12m_gpu_ms,
        )
    });
    assert!(unsafe {
        E2b0MetalRenderNv12PixelBuffer(
            metal_ctx.raw,
            pb_hevc_30m.as_ptr(),
            PROBE_WIDTH as u32,
            PROBE_HEIGHT as u32,
            ycbcr_m,
            gamut_m,
            synth_metal_nv12_30m.as_mut_ptr(),
            &mut nv12_30m_gpu_ms,
        )
    });

    println!("\n#### 3A. Synthetic Dark IDE Flat-Field Color Alignment (Dynamic NV12 HEVC 12M/30M vs Static BGRA 4:4:4)");
    println!("| Flat Patch                   |  Pixels | |dR|/|dG|/|dB|    |  dLuma  | |dLuma| | p99|dL| | max  |  dE76  | p99dE  |");
    println!("| ---------------------------- | ------- | ----------------- | ------- | ------- | ------- | ---- | ------ | ------ |");
    let mut synth_flat_worst_dluma = 0.0_f64;
    let mut synth_flat_worst_de76 = 0.0_f64;
    for &patch in &synth.flat_patches {
        let s12 = compute_flat_rect_diff(
            &synth_metal_nv12_12m,
            &synth_metal_bgra,
            PROBE_WIDTH,
            PROBE_HEIGHT,
            patch,
        );
        print_flat_diff_row(&format!("12M:{}", patch.name), s12);
        synth_flat_worst_dluma = synth_flat_worst_dluma.max(s12.mean_abs_dluma);
        synth_flat_worst_de76 = synth_flat_worst_de76.max(s12.mean_delta_e76);
    }
    let synth_all_flat_12m = compute_auto_flat_diff(
        &synth_metal_nv12_12m,
        &synth_metal_bgra,
        PROBE_WIDTH,
        PROBE_HEIGHT,
        0,
    );
    let synth_all_flat_30m = compute_auto_flat_diff(
        &synth_metal_nv12_30m,
        &synth_metal_bgra,
        PROBE_WIDTH,
        PROBE_HEIGHT,
        0,
    );
    print_flat_diff_row("12M:ALL_AUTO_FLAT", synth_all_flat_12m);
    print_flat_diff_row("30M:ALL_AUTO_FLAT", synth_all_flat_30m);

    // 3B. 1px Colored Code ROI Clarity Gain (4:2:0 HEVC vs 4:4:4 BGRA vs Ground Truth)
    let rgb_nv12_12m = bgra_to_rgb(&synth_metal_nv12_12m);
    let rgb_nv12_30m = bgra_to_rgb(&synth_metal_nv12_30m);
    let rgb_stat_444 = bgra_to_rgb(&synth_metal_bgra);
    let q_12m = compute_roi_clarity(&synth.rgb, &rgb_nv12_12m, &synth.roi_mask, PROBE_WIDTH, PROBE_HEIGHT);
    let q_30m = compute_roi_clarity(&synth.rgb, &rgb_nv12_30m, &synth.roi_mask, PROBE_WIDTH, PROBE_HEIGHT);
    let q_444 = compute_roi_clarity(&synth.rgb, &rgb_stat_444, &synth.roi_mask, PROBE_WIDTH, PROBE_HEIGHT);

    println!("\n#### 3B. 1px Colored Code ROI Clarity (Metal Offscreen Output vs Ground Truth)");
    println!("| Path                          | Frame KB | Y PSNR dB | Y SSIM | ROI RGB Edge SSIM | ROI Cb PSNR | ROI Cr PSNR |");
    println!("| ----------------------------- | -------- | --------- | ------ | ----------------- | ----------- | ----------- |");
    println!(
        "| HEVC 4:2:0 12Mbps (NV12)      | {:>8.1} | {:>9.2} | {:>6.4} | {:>17.4} | {:>11.2} | {:>11.2} |",
        hevc_12m_kb, q_12m.y_psnr_db, q_12m.y_ssim, q_12m.roi_rgb_edge_ssim, q_12m.roi_cb_psnr_db, q_12m.roi_cr_psnr_db
    );
    println!(
        "| HEVC 4:2:0 30Mbps (NV12)      | {:>8.1} | {:>9.2} | {:>6.4} | {:>17.4} | {:>11.2} | {:>11.2} |",
        hevc_30m_kb, q_30m.y_psnr_db, q_30m.y_ssim, q_30m.roi_rgb_edge_ssim, q_30m.roi_cb_psnr_db, q_30m.roi_cr_psnr_db
    );
    println!(
        "| Static 4:4:4 Lossless (BGRA)  |   varies | {:>9.2} | {:>6.4} | {:>17.4} | {:>11.2} | {:>11.2} |",
        q_444.y_psnr_db, q_444.y_ssim, q_444.roi_rgb_edge_ssim, q_444.roi_cb_psnr_db, q_444.roi_cr_psnr_db
    );
    println!(
        "Clarity Gain (4:4:4 vs 12Mbps HEVC): +{:.4} ROI RGB Edge SSIM, +{:.2} dB Cb PSNR, +{:.2} dB Cr PSNR (ROI pixels={}, edge blocks={})",
        q_444.roi_rgb_edge_ssim - q_12m.roi_rgb_edge_ssim,
        q_444.roi_cb_psnr_db - q_12m.roi_cb_psnr_db,
        q_444.roi_cr_psnr_db - q_12m.roi_cr_psnr_db,
        q_12m.roi_pixels,
        q_12m.roi_edge_blocks
    );

    // 3C. Real Captured Cross-Path (SCStream 420v vs SCScreenshotManager 32BGRA)
    let mut real_cross_pass = true;
    let mut real_cross_summary = "N/A (no real desktop capture)".to_owned();
    if has_real_frames {
        println!("\n#### 3C. Real Desktop Cross-Path (SCStream 420v [raw & HEVC] vs SCScreenshotManager 32BGRA)");
        println!("| Comparison                   |  Pixels | |dR|/|dG|/|dB|    |  dLuma  | |dLuma| | p99|dL| | max  |  dE76  | p99dE  |");
        println!("| ---------------------------- | ------- | ----------------- | ------- | ------- | ------- | ---- | ------ | ------ |");

        let mut real_metal_bgra_img = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT * 4];
        let mut real_metal_bgra_sb = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT * 4];
        let mut real_metal_nv12_raw = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT * 4];
        let mut tmp_ms = 0.0;
        assert!(unsafe {
            E2b0MetalRenderBgraBuffer(
                metal_ctx.raw,
                real_bgra_img.as_ptr(),
                PROBE_WIDTH as u32,
                PROBE_HEIGHT as u32,
                0,
                real_metal_bgra_img.as_mut_ptr(),
                &mut tmp_ms,
            )
        });
        assert!(unsafe {
            E2b0MetalRenderBgraBuffer(
                metal_ctx.raw,
                real_bgra_sb.as_ptr(),
                PROBE_WIDTH as u32,
                PROBE_HEIGHT as u32,
                0,
                real_metal_bgra_sb.as_mut_ptr(),
                &mut tmp_ms,
            )
        });
        assert!(unsafe {
            E2b0MetalRenderNv12Planes(
                metal_ctx.raw,
                real_nv12_y.as_ptr(),
                PROBE_WIDTH as u32,
                real_nv12_uv.as_ptr(),
                PROBE_WIDTH as u32,
                PROBE_WIDTH as u32,
                PROBE_HEIGHT as u32,
                0, // BT.709
                0, // Display P3 passthrough
                real_metal_nv12_raw.as_mut_ptr(),
                &mut tmp_ms,
            )
        });

        let real_surf = OwnedIoSurface420v::new(PROBE_WIDTH, PROBE_HEIGHT);
        real_surf.write_nv12_planes(&real_nv12_y, &real_nv12_uv);
        let (pb_real_12m, _) = run_hevc_nv12_roundtrip(&real_surf, BR_BALANCED, 12_000, 5)
            .expect("Real desktop HEVC 12Mbps roundtrip");
        let mut real_metal_nv12_hevc = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT * 4];
        assert!(unsafe {
            E2b0MetalRenderNv12PixelBuffer(
                metal_ctx.raw,
                pb_real_12m.as_ptr(),
                PROBE_WIDTH as u32,
                PROBE_HEIGHT as u32,
                0,
                0,
                real_metal_nv12_hevc.as_mut_ptr(),
                &mut tmp_ms,
            )
        });

        let d_img_vs_sb = compute_auto_flat_diff(
            &real_metal_bgra_img,
            &real_metal_bgra_sb,
            PROBE_WIDTH,
            PROBE_HEIGHT,
            64,
        );
        let d_raw_vs_img = compute_auto_flat_diff(
            &real_metal_nv12_raw,
            &real_metal_bgra_img,
            PROBE_WIDTH,
            PROBE_HEIGHT,
            64,
        );
        let d_raw_vs_sb = compute_auto_flat_diff(
            &real_metal_nv12_raw,
            &real_metal_bgra_sb,
            PROBE_WIDTH,
            PROBE_HEIGHT,
            64,
        );
        let d_hevc_vs_img = compute_auto_flat_diff(
            &real_metal_nv12_hevc,
            &real_metal_bgra_img,
            PROBE_WIDTH,
            PROBE_HEIGHT,
            64,
        );
        let d_hevc_vs_sb = compute_auto_flat_diff(
            &real_metal_nv12_hevc,
            &real_metal_bgra_sb,
            PROBE_WIDTH,
            PROBE_HEIGHT,
            64,
        );

        print_flat_diff_row("captureImage vs captureSB", d_img_vs_sb);
        print_flat_diff_row("SCStreamRaw vs captureImage", d_raw_vs_img);
        print_flat_diff_row("SCStreamRaw vs captureSB", d_raw_vs_sb);
        print_flat_diff_row("SCStreamHEVC vs captureImage", d_hevc_vs_img);
        print_flat_diff_row("SCStreamHEVC vs captureSB", d_hevc_vs_sb);

        let row_mean_luma = |bgra: &[u8], row: usize| -> f64 {
            let start = row * PROBE_WIDTH * 4;
            let mut sum = 0.0;
            for px in bgra[start..start + PROBE_WIDTH * 4].chunks_exact(4) {
                sum += bt709_luma_255(px[2], px[1], px[0]);
            }
            sum / PROBE_WIDTH as f64
        };
        println!(
            "Real Geometry Check (row 10 / 800 / 1590 mean luma):\n  - captureImage:        {:.1} / {:.1} / {:.1}\n  - captureSampleBuffer: {:.1} / {:.1} / {:.1}\n  - SCStreamRaw 420v:    {:.1} / {:.1} / {:.1}",
            row_mean_luma(&real_metal_bgra_img, 10),
            row_mean_luma(&real_metal_bgra_img, 800),
            row_mean_luma(&real_metal_bgra_img, 1590),
            row_mean_luma(&real_metal_bgra_sb, 10),
            row_mean_luma(&real_metal_bgra_sb, 800),
            row_mean_luma(&real_metal_bgra_sb, 1590),
            row_mean_luma(&real_metal_nv12_raw, 10),
            row_mean_luma(&real_metal_nv12_raw, 800),
            row_mean_luma(&real_metal_nv12_raw, 1590),
        );

        let best_real = if d_hevc_vs_sb.mean_delta_e76 <= d_hevc_vs_img.mean_delta_e76 {
            d_hevc_vs_sb
        } else {
            d_hevc_vs_img
        };
        real_cross_pass = best_real.pixel_count > 0
            && best_real.mean_abs_dluma <= GATE4_FLAT_MEAN_DLUMA_MAX
            && best_real.mean_delta_e76 <= GATE4_FLAT_MEAN_DE76_MAX;
        real_cross_summary = format!(
            "SCStreamRaw vs captureSB: dLuma={:+.3} |dLuma|={:.3} dE76={:.3}; SCStreamHEVC vs captureSB: |dLuma|={:.3} dE76={:.3}",
            d_raw_vs_sb.signed_mean_dluma,
            d_raw_vs_sb.mean_abs_dluma,
            d_raw_vs_sb.mean_delta_e76,
            d_hevc_vs_sb.mean_abs_dluma,
            d_hevc_vs_sb.mean_delta_e76,
        );
    }

    // 3D. 200ms Continuous Alternating Render (10 rounds: NV12 <-> BGRA)
    println!("\n#### 3D. 200ms Continuous Alternating Metal Render (10 rounds, NV12 <-> BGRA)");
    let mut alt_nv12_ms = Vec::with_capacity(10);
    let mut alt_bgra_ms = Vec::with_capacity(10);
    let mut alt_buf = vec![0u8; PROBE_WIDTH * PROBE_HEIGHT * 4];
    let mut alt_errors = 0usize;
    let mut alt_deterministic = true;

    for round in 0..10 {
        let mut g_ms = 0.0;
        let ok_n = unsafe {
            E2b0MetalRenderNv12PixelBuffer(
                metal_ctx.raw,
                pb_hevc_12m.as_ptr(),
                PROBE_WIDTH as u32,
                PROBE_HEIGHT as u32,
                ycbcr_m,
                gamut_m,
                alt_buf.as_mut_ptr(),
                &mut g_ms,
            )
        };
        if !ok_n {
            alt_errors += 1;
        } else {
            alt_nv12_ms.push(g_ms);
            if alt_buf != synth_metal_nv12_12m {
                alt_deterministic = false;
            }
        }
        thread::sleep(Duration::from_millis(200));

        let ok_b = unsafe {
            E2b0MetalRenderBgraBuffer(
                metal_ctx.raw,
                synth.bgra.as_ptr(),
                PROBE_WIDTH as u32,
                PROBE_HEIGHT as u32,
                0,
                alt_buf.as_mut_ptr(),
                &mut g_ms,
            )
        };
        if !ok_b {
            alt_errors += 1;
        } else {
            alt_bgra_ms.push(g_ms);
            if alt_buf != synth_metal_bgra {
                alt_deterministic = false;
            }
        }
        if round + 1 < 10 {
            thread::sleep(Duration::from_millis(200));
        }
    }
    let sn = summarize_stats(&alt_nv12_ms);
    let sb = summarize_stats(&alt_bgra_ms);
    println!(
        "10-round 200ms NV12<->BGRA alternating render: errors={alt_errors}, bit-deterministic={alt_deterministic}\n  - NV12 GPU ms: p50={:.3}, p95={:.3}, max={:.3}\n  - BGRA GPU ms: p50={:.3}, p95={:.3}, max={:.3}",
        sn.p50, sn.p95, sn.max, sb.p50, sb.p95, sb.max
    );

    let synth_color_pass = synth_all_flat_12m.mean_abs_dluma <= GATE4_FLAT_MEAN_DLUMA_MAX
        && synth_all_flat_12m.mean_delta_e76 <= GATE4_FLAT_MEAN_DE76_MAX
        && synth_flat_worst_dluma <= GATE4_FLAT_MEAN_DLUMA_MAX
        && synth_flat_worst_de76 <= GATE4_FLAT_MEAN_DE76_MAX;
    let gate4_pass = synth_color_pass && real_cross_pass && alt_errors == 0 && alt_deterministic;

    // ------------------------------------------------------------------------
    // Final Go / No-Go Gate Verdict Table
    // ------------------------------------------------------------------------
    println!("\n================================================================================");
    println!("### E2b-0 Go / No-Go Hard Gate Verdict");
    println!("================================================================================");
    println!(
        "Gate #1 [Capture p95 <= 15ms & 0 SCStream drop]: {} — {}",
        if gate1_pass { "PASS" } else { "FAIL" },
        gate1_reason
    );
    println!(
        "Gate #2 [Encode <= 25ms & Full <= 250KB / Dirty <= 120KB]: {} — synth winners={:?} (real full winners={})",
        if gate2_pass { "PASS" } else { "FAIL" },
        gate2_winners,
        real_full_pass_g2.len()
    );
    println!(
        "Gate #3 [Client Decode + Metal Upload <= 5ms]: {} — full winners={:?} | joint G2+G3={:?}",
        if gate3_pass { "PASS" } else { "FAIL" },
        synth_g3_full_winners,
        gate23_joint_winners
    );
    println!(
        "Gate #4 [Dynamic<->Static Color Alignment & Zero Flicker]: {} — synth flat |dLuma|={:.3} (worst patch {:.3}), dE76={:.3} (worst patch {:.3}); real: {}",
        if gate4_pass { "PASS" } else { "FAIL" },
        synth_all_flat_12m.mean_abs_dluma,
        synth_flat_worst_dluma,
        synth_all_flat_12m.mean_delta_e76,
        synth_flat_worst_de76,
        real_cross_summary
    );

    let all_pass = gate1_pass && gate2_pass && gate3_pass && gate4_pass && !gate23_joint_winners.is_empty();
    println!("--------------------------------------------------------------------------------");
    println!(
        "FINAL VERDICT: {} (Gate1={}, Gate2={}, Gate3={}, Gate4={}, JointCodecG2+G3={})",
        if all_pass { "GO -> Eligible for E2b-1" } else { "NO-GO -> Do NOT open E2b-1 (stay on E2a HEVC Display P3)" },
        if gate1_pass { "PASS" } else { "FAIL" },
        if gate2_pass { "PASS" } else { "FAIL" },
        if gate3_pass { "PASS" } else { "FAIL" },
        if gate4_pass { "PASS" } else { "FAIL" },
        !gate23_joint_winners.is_empty(),
    );
    println!("================================================================================");
    let _ = (bgra_gpu_ms, nv12_12m_gpu_ms, nv12_30m_gpu_ms, CStr::from_bytes_with_nul);
}

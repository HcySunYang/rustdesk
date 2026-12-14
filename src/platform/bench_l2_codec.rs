use base::message_proto::{video_frame, EncodedVideoFrames, VideoFrame};
use scrap::{
    codec::{EncoderApi, EncoderCfg, BR_BALANCED, BR_BEST},
    macos_vt::{
        reset_mac_vt_encode_disabled_for_test, MacVtDecodeStatus, MacVtDecoder, MacVtEncoder,
        MacVtEncoderConfig,
    },
    quartz::ffi::{
        kCFTypeDictionaryKeyCallBacks, kCFTypeDictionaryValueCallBacks, CFAllocatorRef,
        CFDictionaryCreate, CFDictionaryRef, CFNumberCreate, CFNumberType, CFRelease, CFStringRef,
        IOSurfaceGetBaseAddressOfPlane, IOSurfaceGetBytesPerRowOfPlane, IOSurfaceLock,
        IOSurfaceRef, IOSurfaceUnlock,
    },
    CodecFormat, EncodeInput, ImageTexture,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    ffi::c_void,
    fs,
    path::Path,
    ptr, slice, thread,
    time::{Duration, Instant},
};

const L2_SCHEMA_VERSION: u32 = 1;
const DEFAULT_L2_TRIALS: u32 = 3;
const MAX_L2_TRIALS: u32 = 15;
const DISPERSION_WARN_PSNR_DB: f64 = 0.5;
const DISPERSION_WARN_ROI_SSIM: f64 = 0.005;
const CANONICAL_WIDTH: usize = 2560;
const CANONICAL_HEIGHT: usize = 1600;
const CANONICAL_FPS: u32 = 60;
const SCROLL_STEP_PX: usize = 24;
const S0_STATIC_FRAMES: usize = 30;
const S1_WARMUP_FRAMES: usize = 10;
const S1_SCROLL_FRAMES: usize = 120;
const S2_SEGMENT_FRAMES: usize = 10;
const SCENE_CUT_SSIM_TOLERANCE: f64 = 0.005;
const ROI_EDGE_DIFF_THRESHOLD: u8 = 24;
const PSNR_MAX_DB: f64 = 99.99;
const SSIM_C1: f64 = 6.5025;
const SSIM_C2: f64 = 58.5225;

const PIXFMT_32BGRA: u32 = u32::from_be_bytes(*b"BGRA");
const PIXFMT_420V: u32 = u32::from_be_bytes(*b"420v");
const CV_PIXEL_BUFFER_LOCK_READ_ONLY: u64 = 1;

const GLYPH_W: usize = 8;
const GLYPH_H: usize = 16;
const LINE_H: usize = 20;

#[link(name = "IOSurface", kind = "framework")]
#[link(name = "CoreVideo", kind = "framework")]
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

    fn CVPixelBufferGetWidth(pb: *mut c_void) -> usize;
    fn CVPixelBufferGetHeight(pb: *mut c_void) -> usize;
    fn CVPixelBufferGetPixelFormatType(pb: *mut c_void) -> u32;
    fn CVPixelBufferLockBaseAddress(pb: *mut c_void, flags: u64) -> i32;
    fn CVPixelBufferUnlockBaseAddress(pb: *mut c_void, flags: u64) -> i32;
    fn CVPixelBufferGetBaseAddress(pb: *mut c_void) -> *mut c_void;
    fn CVPixelBufferGetBytesPerRow(pb: *mut c_void) -> usize;
}

fn round3(v: f64) -> f64 {
    if !v.is_finite() {
        0.0
    } else {
        (v * 1_000.0).round() / 1_000.0
    }
}

fn round4(v: f64) -> f64 {
    if !v.is_finite() {
        0.0
    } else {
        (v * 10_000.0).round() / 10_000.0
    }
}

fn percentile_sorted(sorted: &[f64], p: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    let clamped = p.clamp(0.0, 1.0);
    let idx = clamped * (sorted.len() - 1) as f64;
    let lo = idx.floor() as usize;
    let hi = idx.ceil() as usize;
    let frac = idx - lo as f64;
    round3(sorted[lo] * (1.0 - frac) + sorted[hi] * frac)
}

fn summarize_latencies(samples: &[f64]) -> L2LatencySummary {
    let mut clean: Vec<f64> = samples.iter().copied().filter(|v| v.is_finite()).collect();
    if clean.is_empty() {
        return L2LatencySummary {
            p50: 0.0,
            p95: 0.0,
            p99: 0.0,
            max: 0.0,
        };
    }
    clean.sort_by(|a, b| a.total_cmp(b));
    L2LatencySummary {
        p50: percentile_sorted(&clean, 0.50),
        p95: percentile_sorted(&clean, 0.95),
        p99: percentile_sorted(&clean, 0.99),
        max: round3(*clean.last().unwrap_or(&0.0)),
    }
}

#[inline]
fn pts_for_frame(idx: usize) -> i64 {
    ((idx as i64) * 1000 + 30) / 60
}

fn compute_burst_100ms_ratio(frames: &[(i64, usize)], target_bitrate_kbps: u32) -> f64 {
    if frames.is_empty() || target_bitrate_kbps == 0 {
        return 0.0;
    }
    let budget_bytes = target_bitrate_kbps as f64 * 12.5;
    if !budget_bytes.is_finite() || budget_bytes <= 0.0 {
        return 0.0;
    }
    let mut max_window_bytes: u64 = 0;
    let mut j = 0usize;
    let mut window_bytes: u64 = 0;
    for i in 0..frames.len() {
        let start_pts = frames[i].0;
        let end_pts = start_pts.saturating_add(100);
        if j < i {
            j = i;
            window_bytes = 0;
        }
        while j < frames.len() && frames[j].0 < end_pts {
            window_bytes = window_bytes.saturating_add(frames[j].1 as u64);
            j += 1;
        }
        if window_bytes > max_window_bytes {
            max_window_bytes = window_bytes;
        }
        window_bytes = window_bytes.saturating_sub(frames[i].1 as u64);
    }
    round3(max_window_bytes as f64 / budget_bytes)
}

fn segment_recovery_frames(seg: &[f64], tolerance: f64) -> u32 {
    if seg.is_empty() {
        return 0;
    }
    let steady = seg[seg.len() - 1];
    if !steady.is_finite() {
        return (seg.len() - 1) as u32;
    }
    let threshold = steady - tolerance;
    for (k, &v) in seg.iter().enumerate() {
        if v.is_finite() && v >= threshold {
            return k as u32;
        }
    }
    (seg.len() - 1) as u32
}

fn compute_scene_cut_recovery(segments: &[&[f64]], tolerance: f64) -> Option<u32> {
    segments
        .iter()
        .filter(|s| !s.is_empty())
        .map(|s| segment_recovery_frames(s, tolerance))
        .max()
}

fn median_f64_raw(vals: &[f64]) -> f64 {
    let mut sorted: Vec<f64> = vals.iter().copied().filter(|v| v.is_finite()).collect();
    if sorted.is_empty() {
        return 0.0;
    }
    sorted.sort_by(|a, b| a.total_cmp(b));
    let mid = sorted.len() / 2;
    if sorted.len() % 2 == 1 {
        sorted[mid]
    } else {
        (sorted[mid - 1] + sorted[mid]) / 2.0
    }
}

fn median_f64_round3(vals: &[f64]) -> f64 {
    round3(median_f64_raw(vals))
}

fn median_f64_round4(vals: &[f64]) -> f64 {
    round4(median_f64_raw(vals))
}

fn median_u32(vals: &[u32]) -> u32 {
    if vals.is_empty() {
        return 0;
    }
    let mut sorted = vals.to_vec();
    sorted.sort_unstable();
    let mid = sorted.len() / 2;
    if sorted.len() % 2 == 1 {
        sorted[mid]
    } else {
        let a = sorted[mid - 1];
        let b = sorted[mid];
        a + (b - a) / 2
    }
}

fn median_u64(vals: &[u64]) -> u64 {
    if vals.is_empty() {
        return 0;
    }
    let mut sorted = vals.to_vec();
    sorted.sort_unstable();
    let mid = sorted.len() / 2;
    if sorted.len() % 2 == 1 {
        sorted[mid]
    } else {
        let a = sorted[mid - 1];
        let b = sorted[mid];
        a + (b - a) / 2
    }
}

fn median_opt_u32(vals: &[Option<u32>]) -> Option<u32> {
    if vals.is_empty() {
        return None;
    }
    let mut clean = Vec::with_capacity(vals.len());
    for &v in vals {
        clean.push(v?);
    }
    Some(median_u32(&clean))
}

fn range_f64_with(vals: &[f64], round: fn(f64) -> f64) -> L2MetricRange {
    let mut min_v = f64::INFINITY;
    let mut max_v = f64::NEG_INFINITY;
    for &v in vals {
        if v.is_finite() {
            if v < min_v {
                min_v = v;
            }
            if v > max_v {
                max_v = v;
            }
        }
    }
    if !min_v.is_finite() || !max_v.is_finite() {
        L2MetricRange { min: 0.0, max: 0.0 }
    } else {
        L2MetricRange {
            min: round(min_v),
            max: round(max_v),
        }
    }
}

fn parse_bench_trials() -> u32 {
    std::env::var("VR_BENCH_TRIALS")
        .ok()
        .and_then(|raw| raw.trim().parse::<u32>().ok())
        .filter(|&n| n > 0)
        .map(|n| n.clamp(1, MAX_L2_TRIALS))
        .unwrap_or(DEFAULT_L2_TRIALS)
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L2Resolution {
    width: usize,
    height: usize,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L2LatencySummary {
    p50: f64,
    p95: f64,
    p99: f64,
    max: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L2MetricRange {
    min: f64,
    max: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L2TrialDispersion {
    y_psnr_db: L2MetricRange,
    roi_rgb_edge_ssim: L2MetricRange,
    roi_cb_psnr_db: L2MetricRange,
    roi_cr_psnr_db: L2MetricRange,
    burst_100ms_ratio: L2MetricRange,
    encode_ms_p50: L2MetricRange,
    decode_ms_p50: L2MetricRange,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L2ProfileConfigSnapshot {
    codec: String,
    quality: f64,
    max_bitrate_kbps: u32,
    target_bitrate_kbps: u32,
    fps: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L2ScenarioReport {
    scenario_id: String,
    trials: u32,
    frames_total: u32,
    frames_encoded: u32,
    frames_decoded: u32,
    frames_dropped_rc: u32,
    keyframes_emitted: u32,
    roi_pixels_avg: u64,
    roi_edge_blocks_avg: u64,
    achieved_encode_fps: f64,
    y_psnr_db: f64,
    y_ssim: f64,
    roi_rgb_edge_ssim: f64,
    roi_cb_psnr_db: f64,
    roi_cr_psnr_db: f64,
    frame_kb_p50: f64,
    frame_kb_p95: f64,
    frame_kb_max: f64,
    avg_bitrate_mbps: f64,
    burst_100ms_ratio: f64,
    scene_cut_recovery_frames: Option<u32>,
    encode_ms: L2LatencySummary,
    decode_ms: L2LatencySummary,
    trial_dispersion: L2TrialDispersion,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L2ProfileReport {
    profile_id: String,
    config: L2ProfileConfigSnapshot,
    scenarios: BTreeMap<String, L2ScenarioReport>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct L2BenchmarkReport {
    schema_version: u32,
    layer: String,
    trials: u32,
    resolution: L2Resolution,
    fps: u32,
    pixel_format: String,
    color_matrix: String,
    profiles: BTreeMap<String, L2ProfileReport>,
}

fn aggregate_scenario_trials(trials: &[L2ScenarioReport]) -> L2ScenarioReport {
    assert!(
        !trials.is_empty(),
        "aggregate_scenario_trials requires >= 1 trial"
    );
    let first = &trials[0];

    let frames_totals: Vec<u32> = trials.iter().map(|t| t.frames_total).collect();
    let frames_encodeds: Vec<u32> = trials.iter().map(|t| t.frames_encoded).collect();
    let frames_decodeds: Vec<u32> = trials.iter().map(|t| t.frames_decoded).collect();
    let frames_droppeds: Vec<u32> = trials.iter().map(|t| t.frames_dropped_rc).collect();
    let keyframes: Vec<u32> = trials.iter().map(|t| t.keyframes_emitted).collect();
    let roi_pixels: Vec<u64> = trials.iter().map(|t| t.roi_pixels_avg).collect();
    let roi_blocks: Vec<u64> = trials.iter().map(|t| t.roi_edge_blocks_avg).collect();
    let achieved_fps: Vec<f64> = trials.iter().map(|t| t.achieved_encode_fps).collect();

    let y_psnrs: Vec<f64> = trials.iter().map(|t| t.y_psnr_db).collect();
    let y_ssims: Vec<f64> = trials.iter().map(|t| t.y_ssim).collect();
    let roi_ssims: Vec<f64> = trials.iter().map(|t| t.roi_rgb_edge_ssim).collect();
    let cb_psnrs: Vec<f64> = trials.iter().map(|t| t.roi_cb_psnr_db).collect();
    let cr_psnrs: Vec<f64> = trials.iter().map(|t| t.roi_cr_psnr_db).collect();

    let kb_p50s: Vec<f64> = trials.iter().map(|t| t.frame_kb_p50).collect();
    let kb_p95s: Vec<f64> = trials.iter().map(|t| t.frame_kb_p95).collect();
    let kb_maxs: Vec<f64> = trials.iter().map(|t| t.frame_kb_max).collect();
    let avg_mbs: Vec<f64> = trials.iter().map(|t| t.avg_bitrate_mbps).collect();
    let bursts: Vec<f64> = trials.iter().map(|t| t.burst_100ms_ratio).collect();
    let rec_frames: Vec<Option<u32>> = trials.iter().map(|t| t.scene_cut_recovery_frames).collect();

    let enc_p50s: Vec<f64> = trials.iter().map(|t| t.encode_ms.p50).collect();
    let enc_p95s: Vec<f64> = trials.iter().map(|t| t.encode_ms.p95).collect();
    let enc_p99s: Vec<f64> = trials.iter().map(|t| t.encode_ms.p99).collect();
    let enc_maxs: Vec<f64> = trials.iter().map(|t| t.encode_ms.max).collect();

    let dec_p50s: Vec<f64> = trials.iter().map(|t| t.decode_ms.p50).collect();
    let dec_p95s: Vec<f64> = trials.iter().map(|t| t.decode_ms.p95).collect();
    let dec_p99s: Vec<f64> = trials.iter().map(|t| t.decode_ms.p99).collect();
    let dec_maxs: Vec<f64> = trials.iter().map(|t| t.decode_ms.max).collect();

    L2ScenarioReport {
        scenario_id: first.scenario_id.clone(),
        trials: trials.len() as u32,
        frames_total: median_u32(&frames_totals),
        frames_encoded: median_u32(&frames_encodeds),
        frames_decoded: median_u32(&frames_decodeds),
        frames_dropped_rc: median_u32(&frames_droppeds),
        keyframes_emitted: median_u32(&keyframes),
        roi_pixels_avg: median_u64(&roi_pixels),
        roi_edge_blocks_avg: median_u64(&roi_blocks),
        achieved_encode_fps: median_f64_round3(&achieved_fps),
        y_psnr_db: median_f64_round3(&y_psnrs),
        y_ssim: median_f64_round4(&y_ssims),
        roi_rgb_edge_ssim: median_f64_round4(&roi_ssims),
        roi_cb_psnr_db: median_f64_round3(&cb_psnrs),
        roi_cr_psnr_db: median_f64_round3(&cr_psnrs),
        frame_kb_p50: median_f64_round3(&kb_p50s),
        frame_kb_p95: median_f64_round3(&kb_p95s),
        frame_kb_max: median_f64_round3(&kb_maxs),
        avg_bitrate_mbps: median_f64_round3(&avg_mbs),
        burst_100ms_ratio: median_f64_round3(&bursts),
        scene_cut_recovery_frames: median_opt_u32(&rec_frames),
        encode_ms: L2LatencySummary {
            p50: median_f64_round3(&enc_p50s),
            p95: median_f64_round3(&enc_p95s),
            p99: median_f64_round3(&enc_p99s),
            max: median_f64_round3(&enc_maxs),
        },
        decode_ms: L2LatencySummary {
            p50: median_f64_round3(&dec_p50s),
            p95: median_f64_round3(&dec_p95s),
            p99: median_f64_round3(&dec_p99s),
            max: median_f64_round3(&dec_maxs),
        },
        trial_dispersion: L2TrialDispersion {
            y_psnr_db: range_f64_with(&y_psnrs, round3),
            roi_rgb_edge_ssim: range_f64_with(&roi_ssims, round4),
            roi_cb_psnr_db: range_f64_with(&cb_psnrs, round3),
            roi_cr_psnr_db: range_f64_with(&cr_psnrs, round3),
            burst_100ms_ratio: range_f64_with(&bursts, round3),
            encode_ms_p50: range_f64_with(&enc_p50s, round3),
            decode_ms_p50: range_f64_with(&dec_p50s, round3),
        },
    }
}

#[derive(Debug, Clone, Copy)]
struct CodecProfileSpec {
    id: &'static str,
    format: CodecFormat,
    quality: f32,
    max_bitrate_kbps: u32,
    fps: u32,
}

fn codec_name(format: CodecFormat) -> &'static str {
    match format {
        CodecFormat::H265 => "H265",
        CodecFormat::H264 => "H264",
        _ => "Unknown",
    }
}

fn canonical_profiles() -> Vec<CodecProfileSpec> {
    vec![
        CodecProfileSpec {
            id: "H265_Balanced_12Mbps",
            format: CodecFormat::H265,
            quality: BR_BALANCED,
            max_bitrate_kbps: 12_000,
            fps: CANONICAL_FPS,
        },
        CodecProfileSpec {
            id: "H265_Best_30Mbps",
            format: CodecFormat::H265,
            quality: BR_BEST,
            max_bitrate_kbps: 30_000,
            fps: CANONICAL_FPS,
        },
        CodecProfileSpec {
            id: "H264_Balanced_12Mbps",
            format: CodecFormat::H264,
            quality: BR_BALANCED,
            max_bitrate_kbps: 12_000,
            fps: CANONICAL_FPS,
        },
    ]
}

#[derive(Debug, Clone, Copy)]
enum ScenarioKind {
    StaticDarkIde {
        frames: usize,
    },
    ScrollIde {
        warmup_frames: usize,
        scroll_frames: usize,
    },
    SceneCut {
        segment_frames: usize,
    },
}

impl ScenarioKind {
    fn id(self) -> &'static str {
        match self {
            ScenarioKind::StaticDarkIde { .. } => "S0_StaticDarkIde",
            ScenarioKind::ScrollIde { .. } => "S1_ScrollIde",
            ScenarioKind::SceneCut { .. } => "S2_SceneCut",
        }
    }
}

fn canonical_scenarios() -> [ScenarioKind; 3] {
    [
        ScenarioKind::StaticDarkIde {
            frames: S0_STATIC_FRAMES,
        },
        ScenarioKind::ScrollIde {
            warmup_frames: S1_WARMUP_FRAMES,
            scroll_frames: S1_SCROLL_FRAMES,
        },
        ScenarioKind::SceneCut {
            segment_frames: S2_SEGMENT_FRAMES,
        },
    ]
}

// Crisp 1px-stroke 8x16 ASCII bitmap font covering 0x20..=0x7E.
// MSB (0x80) is leftmost pixel; bit 0 (0x01) is kept blank for >=1px inter-glyph spacing.
const FONT_8X16: [[u8; GLYPH_H]; 95] = [
    // 0x20 ' '
    [0x00; 16],
    // 0x21 '!'
    [0x00, 0x00, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00],
    // 0x22 '"'
    [0x00, 0x00, 0x28, 0x28, 0x28, 0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    // 0x23 '#'
    [0x00, 0x00, 0x24, 0x24, 0x24, 0x7E, 0x24, 0x24, 0x24, 0x7E, 0x24, 0x24, 0x24, 0x00, 0x00, 0x00],
    // 0x24 '$'
    [0x00, 0x10, 0x3C, 0x52, 0x50, 0x50, 0x3C, 0x12, 0x12, 0x12, 0x52, 0x3C, 0x10, 0x00, 0x00, 0x00],
    // 0x25 '%'
    [0x00, 0x00, 0x62, 0x64, 0x04, 0x08, 0x08, 0x10, 0x10, 0x20, 0x26, 0x46, 0x00, 0x00, 0x00, 0x00],
    // 0x26 '&'
    [0x00, 0x00, 0x18, 0x24, 0x24, 0x24, 0x18, 0x28, 0x46, 0x44, 0x44, 0x3A, 0x00, 0x00, 0x00, 0x00],
    // 0x27 '\''
    [0x00, 0x00, 0x10, 0x10, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    // 0x28 '('
    [0x00, 0x00, 0x08, 0x10, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x10, 0x08, 0x00, 0x00, 0x00],
    // 0x29 ')'
    [0x00, 0x00, 0x20, 0x10, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x10, 0x20, 0x00, 0x00, 0x00],
    // 0x2A '*'
    [0x00, 0x00, 0x00, 0x00, 0x10, 0x54, 0x38, 0x7C, 0x38, 0x54, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00],
    // 0x2B '+'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x7C, 0x10, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    // 0x2C ','
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x20, 0x00, 0x00],
    // 0x2D '-'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x7E, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    // 0x2E '.'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x00, 0x00, 0x00],
    // 0x2F '/'
    [0x00, 0x00, 0x02, 0x04, 0x04, 0x08, 0x08, 0x10, 0x10, 0x20, 0x20, 0x40, 0x40, 0x00, 0x00, 0x00],
    // 0x30 '0'
    [0x00, 0x00, 0x3C, 0x42, 0x42, 0x46, 0x4A, 0x52, 0x62, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x31 '1'
    [0x00, 0x00, 0x10, 0x30, 0x50, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x7C, 0x00, 0x00, 0x00],
    // 0x32 '2'
    [0x00, 0x00, 0x3C, 0x42, 0x02, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x40, 0x7E, 0x00, 0x00, 0x00],
    // 0x33 '3'
    [0x00, 0x00, 0x3C, 0x42, 0x02, 0x02, 0x04, 0x18, 0x04, 0x02, 0x02, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x34 '4'
    [0x00, 0x00, 0x04, 0x0C, 0x14, 0x24, 0x44, 0x44, 0x7E, 0x04, 0x04, 0x04, 0x04, 0x00, 0x00, 0x00],
    // 0x35 '5'
    [0x00, 0x00, 0x7E, 0x40, 0x40, 0x40, 0x7C, 0x02, 0x02, 0x02, 0x02, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x36 '6'
    [0x00, 0x00, 0x3C, 0x42, 0x40, 0x40, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x37 '7'
    [0x00, 0x00, 0x7E, 0x02, 0x04, 0x04, 0x08, 0x08, 0x10, 0x10, 0x20, 0x20, 0x20, 0x00, 0x00, 0x00],
    // 0x38 '8'
    [0x00, 0x00, 0x3C, 0x42, 0x42, 0x42, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x39 '9'
    [0x00, 0x00, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x3E, 0x02, 0x02, 0x02, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x3A ':'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x00, 0x00, 0x00, 0x10, 0x10, 0x00, 0x00, 0x00, 0x00],
    // 0x3B ';'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x00, 0x00, 0x00, 0x10, 0x10, 0x20, 0x00, 0x00, 0x00],
    // 0x3C '<'
    [0x00, 0x00, 0x00, 0x04, 0x08, 0x10, 0x20, 0x40, 0x20, 0x10, 0x08, 0x04, 0x00, 0x00, 0x00, 0x00],
    // 0x3D '='
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x7E, 0x00, 0x00, 0x7E, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    // 0x3E '>'
    [0x00, 0x00, 0x00, 0x40, 0x20, 0x10, 0x08, 0x04, 0x08, 0x10, 0x20, 0x40, 0x00, 0x00, 0x00, 0x00],
    // 0x3F '?'
    [0x00, 0x00, 0x3C, 0x42, 0x02, 0x02, 0x04, 0x08, 0x10, 0x10, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00],
    // 0x40 '@'
    [0x00, 0x00, 0x3C, 0x42, 0x82, 0x9E, 0xA2, 0xA2, 0xA2, 0x9E, 0x80, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x41 'A'
    [0x00, 0x00, 0x18, 0x24, 0x24, 0x42, 0x42, 0x7E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    // 0x42 'B'
    [0x00, 0x00, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x00, 0x00, 0x00],
    // 0x43 'C'
    [0x00, 0x00, 0x3C, 0x42, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x44 'D'
    [0x00, 0x00, 0x78, 0x44, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x44, 0x78, 0x00, 0x00, 0x00],
    // 0x45 'E'
    [0x00, 0x00, 0x7E, 0x40, 0x40, 0x40, 0x40, 0x7C, 0x40, 0x40, 0x40, 0x40, 0x7E, 0x00, 0x00, 0x00],
    // 0x46 'F'
    [0x00, 0x00, 0x7E, 0x40, 0x40, 0x40, 0x40, 0x7C, 0x40, 0x40, 0x40, 0x40, 0x40, 0x00, 0x00, 0x00],
    // 0x47 'G'
    [0x00, 0x00, 0x3C, 0x42, 0x40, 0x40, 0x40, 0x4E, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x48 'H'
    [0x00, 0x00, 0x42, 0x42, 0x42, 0x42, 0x42, 0x7E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    // 0x49 'I'
    [0x00, 0x00, 0x38, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x38, 0x00, 0x00, 0x00],
    // 0x4A 'J'
    [0x00, 0x00, 0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x44, 0x44, 0x38, 0x00, 0x00, 0x00],
    // 0x4B 'K'
    [0x00, 0x00, 0x42, 0x44, 0x48, 0x50, 0x60, 0x60, 0x50, 0x48, 0x44, 0x42, 0x42, 0x00, 0x00, 0x00],
    // 0x4C 'L'
    [0x00, 0x00, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x7E, 0x00, 0x00, 0x00],
    // 0x4D 'M'
    [0x00, 0x00, 0x82, 0xC6, 0xAA, 0x92, 0x82, 0x82, 0x82, 0x82, 0x82, 0x82, 0x82, 0x00, 0x00, 0x00],
    // 0x4E 'N'
    [0x00, 0x00, 0x42, 0x62, 0x52, 0x4A, 0x46, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    // 0x4F 'O'
    [0x00, 0x00, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x50 'P'
    [0x00, 0x00, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x40, 0x40, 0x40, 0x40, 0x40, 0x00, 0x00, 0x00],
    // 0x51 'Q'
    [0x00, 0x00, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x4A, 0x44, 0x3A, 0x02, 0x00, 0x00, 0x00],
    // 0x52 'R'
    [0x00, 0x00, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x48, 0x44, 0x44, 0x42, 0x42, 0x00, 0x00, 0x00],
    // 0x53 'S'
    [0x00, 0x00, 0x3C, 0x42, 0x40, 0x40, 0x30, 0x0C, 0x02, 0x02, 0x02, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x54 'T'
    [0x00, 0x00, 0x7C, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x00, 0x00],
    // 0x55 'U'
    [0x00, 0x00, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x56 'V'
    [0x00, 0x00, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x24, 0x24, 0x24, 0x18, 0x18, 0x00, 0x00, 0x00],
    // 0x57 'W'
    [0x00, 0x00, 0x82, 0x82, 0x82, 0x82, 0x82, 0x82, 0x92, 0x92, 0xAA, 0xC6, 0x82, 0x00, 0x00, 0x00],
    // 0x58 'X'
    [0x00, 0x00, 0x42, 0x42, 0x24, 0x24, 0x18, 0x18, 0x24, 0x24, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    // 0x59 'Y'
    [0x00, 0x00, 0x44, 0x44, 0x28, 0x28, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x00, 0x00],
    // 0x5A 'Z'
    [0x00, 0x00, 0x7E, 0x02, 0x04, 0x04, 0x08, 0x10, 0x10, 0x20, 0x20, 0x40, 0x7E, 0x00, 0x00, 0x00],
    // 0x5B '['
    [0x00, 0x00, 0x38, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x38, 0x00, 0x00, 0x00],
    // 0x5C '\\'
    [0x00, 0x00, 0x40, 0x20, 0x20, 0x10, 0x10, 0x08, 0x08, 0x04, 0x04, 0x02, 0x02, 0x00, 0x00, 0x00],
    // 0x5D ']'
    [0x00, 0x00, 0x38, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x38, 0x00, 0x00, 0x00],
    // 0x5E '^'
    [0x00, 0x00, 0x10, 0x28, 0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    // 0x5F '_'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x7E, 0x00, 0x00],
    // 0x60 '`'
    [0x00, 0x00, 0x20, 0x10, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    // 0x61 'a'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x02, 0x02, 0x3E, 0x42, 0x42, 0x42, 0x3E, 0x00, 0x00, 0x00],
    // 0x62 'b'
    [0x00, 0x00, 0x40, 0x40, 0x40, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x00, 0x00, 0x00],
    // 0x63 'c'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x42, 0x40, 0x40, 0x40, 0x40, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x64 'd'
    [0x00, 0x00, 0x02, 0x02, 0x02, 0x3E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3E, 0x00, 0x00, 0x00],
    // 0x65 'e'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x42, 0x42, 0x7E, 0x40, 0x40, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x66 'f'
    [0x00, 0x00, 0x0C, 0x12, 0x10, 0x10, 0x3C, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x00, 0x00],
    // 0x67 'g'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3E, 0x02, 0x42, 0x3C, 0x00],
    // 0x68 'h'
    [0x00, 0x00, 0x40, 0x40, 0x40, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    // 0x69 'i'
    [0x00, 0x00, 0x10, 0x00, 0x00, 0x30, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x38, 0x00, 0x00, 0x00],
    // 0x6A 'j'
    [0x00, 0x00, 0x08, 0x00, 0x00, 0x18, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x48, 0x30, 0x00],
    // 0x6B 'k'
    [0x00, 0x00, 0x40, 0x40, 0x40, 0x44, 0x48, 0x50, 0x60, 0x50, 0x48, 0x44, 0x42, 0x00, 0x00, 0x00],
    // 0x6C 'l'
    [0x00, 0x00, 0x30, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x38, 0x00, 0x00, 0x00],
    // 0x6D 'm'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0xEC, 0x92, 0x92, 0x92, 0x92, 0x92, 0x92, 0x92, 0x00, 0x00, 0x00],
    // 0x6E 'n'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x00, 0x00, 0x00],
    // 0x6F 'o'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x70 'p'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x7C, 0x42, 0x42, 0x42, 0x42, 0x42, 0x7C, 0x40, 0x40, 0x40, 0x00],
    // 0x71 'q'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3E, 0x02, 0x02, 0x02, 0x00],
    // 0x72 'r'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x5C, 0x62, 0x40, 0x40, 0x40, 0x40, 0x40, 0x40, 0x00, 0x00, 0x00],
    // 0x73 's'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x42, 0x40, 0x3C, 0x02, 0x02, 0x42, 0x3C, 0x00, 0x00, 0x00],
    // 0x74 't'
    [0x00, 0x00, 0x10, 0x10, 0x10, 0x3C, 0x10, 0x10, 0x10, 0x10, 0x10, 0x12, 0x0C, 0x00, 0x00, 0x00],
    // 0x75 'u'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x46, 0x3A, 0x00, 0x00, 0x00],
    // 0x76 'v'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x42, 0x42, 0x42, 0x24, 0x24, 0x24, 0x18, 0x18, 0x00, 0x00, 0x00],
    // 0x77 'w'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x82, 0x82, 0x82, 0x92, 0x92, 0xAA, 0xC6, 0x82, 0x00, 0x00, 0x00],
    // 0x78 'x'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x42, 0x24, 0x24, 0x18, 0x18, 0x24, 0x24, 0x42, 0x00, 0x00, 0x00],
    // 0x79 'y'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x42, 0x42, 0x42, 0x42, 0x42, 0x42, 0x3E, 0x02, 0x42, 0x3C, 0x00],
    // 0x7A 'z'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x7E, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x7E, 0x00, 0x00, 0x00],
    // 0x7B '{'
    [0x00, 0x00, 0x0C, 0x10, 0x10, 0x10, 0x10, 0x60, 0x10, 0x10, 0x10, 0x10, 0x0C, 0x00, 0x00, 0x00],
    // 0x7C '|'
    [0x00, 0x00, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x00, 0x00],
    // 0x7D '}'
    [0x00, 0x00, 0x60, 0x10, 0x10, 0x10, 0x10, 0x0C, 0x10, 0x10, 0x10, 0x10, 0x60, 0x00, 0x00, 0x00],
    // 0x7E '~'
    [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x32, 0x4C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
];

#[derive(Debug, Clone, Copy)]
struct ClipRect {
    x0: usize,
    y0: usize,
    x1: usize,
    y1: usize,
}

struct IdeCanvas<'a> {
    width: usize,
    height: usize,
    rgb: &'a mut [u8],
    roi_mask: &'a mut [u8],
}

impl<'a> IdeCanvas<'a> {
    fn new(width: usize, height: usize, rgb: &'a mut [u8], roi_mask: &'a mut [u8]) -> Self {
        assert_eq!(rgb.len(), width * height * 3);
        assert_eq!(roi_mask.len(), width * height);
        Self {
            width,
            height,
            rgb,
            roi_mask,
        }
    }

    fn clear(&mut self, color: [u8; 3]) {
        self.roi_mask.fill(0);
        for px in self.rgb.chunks_exact_mut(3) {
            px[0] = color[0];
            px[1] = color[1];
            px[2] = color[2];
        }
    }

    fn fill_rect(&mut self, x: usize, y: usize, w: usize, h: usize, color: [u8; 3]) {
        let x0 = x.min(self.width);
        let y0 = y.min(self.height);
        let x1 = x.saturating_add(w).min(self.width);
        let y1 = y.saturating_add(h).min(self.height);
        if x0 >= x1 || y0 >= y1 {
            return;
        }
        for row in y0..y1 {
            let start = (row * self.width + x0) * 3;
            let end = (row * self.width + x1) * 3;
            for px in self.rgb[start..end].chunks_exact_mut(3) {
                px[0] = color[0];
                px[1] = color[1];
                px[2] = color[2];
            }
        }
    }

    fn hline(&mut self, x: usize, y: usize, len: usize, color: [u8; 3]) {
        self.fill_rect(x, y, len, 1, color);
    }

    fn vline(&mut self, x: usize, y: usize, len: usize, color: [u8; 3]) {
        self.fill_rect(x, y, 1, len, color);
    }

    fn draw_text_clipped(
        &mut self,
        x: isize,
        y: isize,
        text: &str,
        color: [u8; 3],
        clip: ClipRect,
        mark_roi: bool,
    ) -> isize {
        let mut cx = x;
        for byte in text.bytes() {
            let gx = cx;
            cx += GLYPH_W as isize;
            if byte == b' ' {
                continue;
            }
            if gx + (GLYPH_W as isize) <= clip.x0 as isize
                || gx >= clip.x1 as isize
                || y + (GLYPH_H as isize) <= clip.y0 as isize
                || y >= clip.y1 as isize
            {
                continue;
            }
            let glyph_idx = if (0x20..=0x7E).contains(&byte) {
                (byte - 0x20) as usize
            } else {
                (b'?' - 0x20) as usize
            };
            let glyph = &FONT_8X16[glyph_idx];

            for (gy, &bits) in glyph.iter().enumerate() {
                if bits == 0 {
                    continue;
                }
                let py = y + gy as isize;
                if py < clip.y0 as isize || py >= clip.y1 as isize {
                    continue;
                }
                let row_base = (py as usize) * self.width;
                for col in 0..GLYPH_W {
                    if (bits & (0x80 >> col)) == 0 {
                        continue;
                    }
                    let px = gx + col as isize;
                    if px < clip.x0 as isize || px >= clip.x1 as isize {
                        continue;
                    }
                    let off = (row_base + px as usize) * 3;
                    self.rgb[off] = color[0];
                    self.rgb[off + 1] = color[1];
                    self.rgb[off + 2] = color[2];
                }
            }

            if mark_roi {
                // Dilate glyph cell by 1px to capture both 1px colored strokes and 4:2:0 chroma bleed.
                let rx0 = (gx - 1).max(clip.x0 as isize) as usize;
                let rx1 = (gx + GLYPH_W as isize + 1).min(clip.x1 as isize) as usize;
                let ry0 = (y - 1).max(clip.y0 as isize) as usize;
                let ry1 = (y + GLYPH_H as isize + 1).min(clip.y1 as isize) as usize;
                if rx0 < rx1 && ry0 < ry1 {
                    for row in ry0..ry1 {
                        let start = row * self.width + rx0;
                        let end = row * self.width + rx1;
                        self.roi_mask[start..end].fill(1);
                    }
                }
            }
        }
        cx
    }
}

// VS Code Dark+ palette (exact colors from L2 contract)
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

// Bright Webpage / DevTools palette
const BRIGHT_BG: [u8; 3] = [0xFF, 0xFF, 0xFF];
const BRIGHT_PANEL: [u8; 3] = [0xF8, 0xFA, 0xFC];
const BRIGHT_BAR: [u8; 3] = [0xF1, 0xF5, 0xF9];
const BRIGHT_GRID: [u8; 3] = [0xCB, 0xD5, 0xE1];
const BRIGHT_TEXT: [u8; 3] = [0x1F, 0x29, 0x37];
const BRIGHT_BLUE: [u8; 3] = [0x25, 0x63, 0xEB];
const BRIGHT_RED: [u8; 3] = [0xDC, 0x26, 0x26];
const BRIGHT_GREEN: [u8; 3] = [0x16, 0xA3, 0x4A];
const BRIGHT_ORANGE: [u8; 3] = [0xEA, 0x58, 0x0C];

fn draw_code_tokens(
    canvas: &mut IdeCanvas<'_>,
    mut x: isize,
    y: isize,
    clip: ClipRect,
    tokens: &[(&str, [u8; 3])],
) {
    for &(txt, color) in tokens {
        x = canvas.draw_text_clipped(x, y, txt, color, clip, true);
        if x >= clip.x1 as isize {
            break;
        }
    }
}

fn draw_deterministic_code_line(
    canvas: &mut IdeCanvas<'_>,
    x: isize,
    y: isize,
    line_idx: usize,
    clip: ClipRect,
) {
    let n1 = (line_idx * 17 + 3) % 997;
    let n2 = (line_idx * 31 + 11) % 600 + 100;
    let hex = ((line_idx as u32).wrapping_mul(0x9E37) ^ 0x5A3C) & 0xFFFF;
    let s_num1 = format!("{n1}");
    let s_num2 = format!("{n2}");
    let s_hex = format!("0x{hex:04X}");
    let s_fn = format!("encode_tile_{:03}", line_idx % 256);
    let s_var = format!("chroma_l{line_idx:03}");
    let s_str = format!("\"ITU_R_709_2::420v::slot_{line_idx:03}\"");
    let s_err = format!("\"E_BURST_{n1:03}: delta={}kb > cap\"", n2);
    let s_cmt = format!("// line {line_idx:04}: BT.709 video-range luma [16..235] & 2x2 chroma [{hex:04X}]");

    match line_idx % 12 {
        0 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("pub ", DARK_BLUE),
                ("async ", DARK_BLUE),
                ("fn ", DARK_BLUE),
                (&s_fn, DARK_YELLOW),
                ("(", DARK_PUNCT),
                ("enc", DARK_CYAN),
                (": &", DARK_PUNCT),
                ("mut ", DARK_BLUE),
                ("MacVtEncoder", DARK_TEAL),
                (", ", DARK_PUNCT),
                (&s_var, DARK_CYAN),
                (": ", DARK_PUNCT),
                ("IOSurfaceRef", DARK_TEAL),
                (") -> ", DARK_PUNCT),
                ("Result", DARK_TEAL),
                ("<", DARK_PUNCT),
                ("VideoFrame", DARK_TEAL),
                ("> {", DARK_PUNCT),
            ],
        ),
        1 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("    ", DARK_PUNCT),
                (&s_cmt, DARK_GREEN),
            ],
        ),
        2 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("    ", DARK_PUNCT),
                ("let ", DARK_BLUE),
                ("mut ", DARK_BLUE),
                (&s_var, DARK_CYAN),
                (" = ", DARK_PUNCT),
                ("MacVtEncoder", DARK_TEAL),
                ("::", DARK_PUNCT),
                ("calc_bitrate", DARK_YELLOW),
                ("(", DARK_PUNCT),
                ("2560", DARK_ORANGE),
                (", ", DARK_PUNCT),
                ("1600", DARK_ORANGE),
                (", ", DARK_PUNCT),
                ("0.67", DARK_ORANGE),
                (", ", DARK_PUNCT),
                ("Some", DARK_TEAL),
                ("(", DARK_PUNCT),
                (&s_num2, DARK_ORANGE),
                ("00)); ", DARK_PUNCT),
                ("// kbps", DARK_GREEN),
            ],
        ),
        3 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("    ", DARK_PUNCT),
                ("if ", DARK_PURPLE),
                ("burst_ratio", DARK_CYAN),
                (" > ", DARK_PUNCT),
                ("1.20", DARK_ORANGE),
                (" || ", DARK_PUNCT),
                ("roi_ssim", DARK_CYAN),
                (" < ", DARK_PUNCT),
                ("0.985", DARK_ORANGE),
                (" { ", DARK_PUNCT),
                ("bail!", DARK_RED),
                ("(", DARK_PUNCT),
                (&s_err, DARK_CORAL),
                ("); }", DARK_PUNCT),
            ],
        ),
        4 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("    ", DARK_PUNCT),
                ("const ", DARK_BLUE),
                ("COLOR_TAG", DARK_ORANGE),
                (": &", DARK_PUNCT),
                ("str", DARK_TEAL),
                (" = ", DARK_PUNCT),
                (&s_str, DARK_CORAL),
                ("; ", DARK_PUNCT),
                ("let ", DARK_BLUE),
                ("mask", DARK_CYAN),
                (" = ", DARK_PUNCT),
                (&s_hex, DARK_ORANGE),
                (" & ", DARK_PUNCT),
                ("0x7FFF", DARK_ORANGE),
                (";", DARK_PUNCT),
            ],
        ),
        5 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("    ", DARK_PUNCT),
                ("for ", DARK_PURPLE),
                ("blk", DARK_CYAN),
                (" ", DARK_PUNCT),
                ("in ", DARK_PURPLE),
                ("0", DARK_ORANGE),
                ("..", DARK_PUNCT),
                (&s_num1, DARK_ORANGE),
                (" { ", DARK_PUNCT),
                ("ssim_acc", DARK_CYAN),
                (" += ", DARK_PUNCT),
                ("wang_ssim_8x8", DARK_YELLOW),
                ("(", DARK_PUNCT),
                ("ref_rgb", DARK_CYAN),
                (", ", DARK_PUNCT),
                ("dec_rgb", DARK_CYAN),
                (", ", DARK_PUNCT),
                ("blk", DARK_CYAN),
                ("); }", DARK_PUNCT),
            ],
        ),
        6 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("    ", DARK_PUNCT),
                ("match ", DARK_PURPLE),
                ("decoder", DARK_CYAN),
                (".", DARK_PUNCT),
                ("decode", DARK_YELLOW),
                ("(&", DARK_PUNCT),
                ("frames", DARK_CYAN),
                (", &", DARK_PUNCT),
                ("mut ", DARK_BLUE),
                ("tex", DARK_CYAN),
                (") { ", DARK_PUNCT),
                ("MacVtDecodeStatus", DARK_TEAL),
                ("::Frame => ", DARK_PUNCT),
                ("Ok", DARK_TEAL),
                ("(", DARK_PUNCT),
                (&s_num1, DARK_ORANGE),
                ("), _ => ", DARK_PUNCT),
                ("Err", DARK_RED),
                ("(", DARK_PUNCT),
                (&s_hex, DARK_ORANGE),
                (") }", DARK_PUNCT),
            ],
        ),
        7 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("        ", DARK_PUNCT),
                ("#[inline(always)] ", DARK_ORANGE),
                ("let ", DARK_BLUE),
                ("cb_err", DARK_CYAN),
                (" = ", DARK_PUNCT),
                ("(", DARK_PUNCT),
                ("cb_ref", DARK_CYAN),
                (" - ", DARK_PUNCT),
                ("cb_dec", DARK_CYAN),
                (").", DARK_PUNCT),
                ("powi", DARK_YELLOW),
                ("(", DARK_PUNCT),
                ("2", DARK_ORANGE),
                ("); ", DARK_PUNCT),
                ("assert!", DARK_RED),
                ("(cb_err.is_finite());", DARK_PUNCT),
            ],
        ),
        8 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("        ", DARK_PUNCT),
                ("let ", DARK_BLUE),
                ("pts_ms", DARK_CYAN),
                (": ", DARK_PUNCT),
                ("i64", DARK_TEAL),
                (" = ((", DARK_PUNCT),
                (&s_num1, DARK_ORANGE),
                (" * ", DARK_PUNCT),
                ("1000", DARK_ORANGE),
                (" + ", DARK_PUNCT),
                ("30", DARK_ORANGE),
                (") / ", DARK_PUNCT),
                ("60", DARK_ORANGE),
                ("); ", DARK_PUNCT),
                ("window", DARK_CYAN),
                (".", DARK_PUNCT),
                ("push_back", DARK_YELLOW),
                ("((pts_ms, ", DARK_PUNCT),
                (&s_num2, DARK_ORANGE),
                ("));", DARK_PUNCT),
            ],
        ),
        9 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("    ", DARK_PUNCT),
                ("return ", DARK_PURPLE),
                ("Ok", DARK_TEAL),
                ("(", DARK_PUNCT),
                ("FrameMetrics", DARK_TEAL),
                (" { ", DARK_PUNCT),
                ("y_psnr", DARK_CYAN),
                (": ", DARK_PUNCT),
                ("44.2", DARK_ORANGE),
                (", ", DARK_PUNCT),
                ("cb_psnr", DARK_CYAN),
                (": ", DARK_PUNCT),
                ("36.8", DARK_ORANGE),
                (", ", DARK_PUNCT),
                ("tag", DARK_CYAN),
                (": ", DARK_PUNCT),
                (&s_str, DARK_CORAL),
                (" });", DARK_PUNCT),
            ],
        ),
        10 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("}", DARK_PUNCT),
                (" // end ", DARK_GREEN),
                (&s_fn, DARK_GREEN),
                (" | ", DARK_PUNCT),
                ("WARN", DARK_RED),
                (": ", DARK_PUNCT),
                ("check_chroma_420v", DARK_YELLOW),
                ("(", DARK_PUNCT),
                (&s_hex, DARK_ORANGE),
                (") != ", DARK_PUNCT),
                ("0", DARK_ORANGE),
            ],
        ),
        _ => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("struct ", DARK_BLUE),
                ("TileSpec", DARK_TEAL),
                ("<'a> { ", DARK_PUNCT),
                ("id", DARK_CYAN),
                (": ", DARK_PUNCT),
                ("u32", DARK_TEAL),
                (", ", DARK_PUNCT),
                ("label", DARK_CYAN),
                (": &'a ", DARK_PUNCT),
                ("str", DARK_TEAL),
                (", ", DARK_PUNCT),
                ("budget_kb", DARK_CYAN),
                (": ", DARK_PUNCT),
                ("f64", DARK_TEAL),
                (" } ", DARK_PUNCT),
                ("// idx=", DARK_GREEN),
                (&s_num1, DARK_ORANGE),
            ],
        ),
    }
}

fn draw_deterministic_inspector_line(
    canvas: &mut IdeCanvas<'_>,
    x: isize,
    y: isize,
    line_idx: usize,
    clip: ClipRect,
) {
    let val = (line_idx * 47 + 19) % 1000;
    let hex = ((line_idx as u32).wrapping_mul(0x3D1B) ^ 0xBEEF) & 0xFFFF;
    let s_key = format!("\"metric_{line_idx:03}\"");
    let s_val = format!("{:.2}", (val as f64) * 0.13);
    let s_tag = format!("NAL#{hex:04X}");
    match line_idx % 4 {
        0 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("ERR ", DARK_RED),
                (&s_tag, DARK_ORANGE),
                (" ", DARK_PUNCT),
                (&s_key, DARK_CYAN),
                (": ", DARK_PUNCT),
                (&s_val, DARK_YELLOW),
                (" dB", DARK_GREEN),
            ],
        ),
        1 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("VT  ", DARK_TEAL),
                ("VUI=", DARK_BLUE),
                ("\"709/sRGB/P3\"", DARK_CORAL),
                (" qp=", DARK_CYAN),
                (&s_val, DARK_ORANGE),
            ],
        ),
        2 => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("ROI ", DARK_PURPLE),
                (&s_key, DARK_CYAN),
                (" => ", DARK_PUNCT),
                ("edge_ssim", DARK_YELLOW),
                ("(", DARK_PUNCT),
                (&s_val, DARK_ORANGE),
                (")", DARK_PUNCT),
            ],
        ),
        _ => draw_code_tokens(
            canvas,
            x,
            y,
            clip,
            &[
                ("OK  ", DARK_GREEN),
                (&s_tag, DARK_TEAL),
                (" cb/cr ", DARK_RED),
                ("delta=", DARK_CYAN),
                (&s_val, DARK_ORANGE),
            ],
        ),
    }
}

#[derive(Debug, Clone, Copy)]
struct DarkIdeLayout {
    width: usize,
    height: usize,
    tab_h: usize,
    status_h: usize,
    content_top: usize,
    content_bottom: usize,
    content_h: usize,
    sidebar_w: usize,
    inspector_w: usize,
    editor_x: usize,
    editor_end_x: usize,
    editor_w: usize,
    gutter_w: usize,
    code_x: usize,
    hdr_h: usize,
    body_top: usize,
    body_h: usize,
}

impl DarkIdeLayout {
    fn new(width: usize, height: usize) -> Self {
        let tab_h = (height / 28).clamp(16, 44);
        let status_h = (height / 50).clamp(16, 28);
        let content_top = tab_h;
        let content_bottom = height.saturating_sub(status_h).max(content_top + 1);
        let content_h = content_bottom - content_top;
        let sidebar_w = if width >= 480 {
            (width / 7).clamp(120, 320)
        } else {
            0
        };
        let inspector_w = if width >= 640 {
            (width / 4).clamp(180, 620)
        } else {
            0
        };
        let editor_x = sidebar_w;
        let editor_end_x = width.saturating_sub(inspector_w);
        let editor_w = editor_end_x.saturating_sub(editor_x);
        let gutter_w = if editor_w >= 200 { 52 } else { 32 };
        let code_x = editor_x + gutter_w + 8;
        let hdr_h = LINE_H + 4;
        let body_top = if inspector_w > 0 {
            (content_top + hdr_h + 1).min(content_bottom)
        } else {
            content_top
        };
        let body_h = content_bottom.saturating_sub(body_top);
        Self {
            width,
            height,
            tab_h,
            status_h,
            content_top,
            content_bottom,
            content_h,
            sidebar_w,
            inspector_w,
            editor_x,
            editor_end_x,
            editor_w,
            gutter_w,
            code_x,
            hdr_h,
            body_top,
            body_h,
        }
    }
}

fn render_dark_ide_frame(
    width: usize,
    height: usize,
    scroll_y: usize,
    rgb: &mut [u8],
    roi_mask: &mut [u8],
) {
    let mut canvas = IdeCanvas::new(width, height, rgb, roi_mask);
    canvas.clear(DARK_BG);

    let layout = DarkIdeLayout::new(width, height);
    let tab_h = layout.tab_h;
    let status_h = layout.status_h;
    let content_top = layout.content_top;
    let content_bottom = layout.content_bottom;
    let content_h = layout.content_h;
    let sidebar_w = layout.sidebar_w;
    let inspector_w = layout.inspector_w;
    let editor_x = layout.editor_x;
    let editor_end_x = layout.editor_end_x;
    let editor_w = layout.editor_w;
    let gutter_w = layout.gutter_w;

    // Top tab bar
    canvas.fill_rect(0, 0, width, tab_h, DARK_CHROME);
    canvas.hline(0, tab_h.saturating_sub(1), width, DARK_BORDER);
    let active_tab_w = (width / 5).clamp(96, 220);
    canvas.fill_rect(sidebar_w, 0, active_tab_w, tab_h.saturating_sub(1), DARK_BG);
    canvas.fill_rect(sidebar_w, 0, active_tab_w, 2, DARK_STATUS);
    canvas.vline(sidebar_w + active_tab_w, 0, tab_h, DARK_GRID);
    let tab_clip = ClipRect {
        x0: 0,
        y0: 0,
        x1: width,
        y1: tab_h.saturating_sub(1),
    };
    let tab_ty = (tab_h.saturating_sub(GLYPH_H) / 2) as isize;
    canvas.draw_text_clipped(
        (sidebar_w + 12) as isize,
        tab_ty,
        "video_service.rs",
        DARK_PUNCT,
        tab_clip,
        false,
    );
    if sidebar_w + active_tab_w + 140 < width {
        canvas.draw_text_clipped(
            (sidebar_w + active_tab_w + 14) as isize,
            tab_ty,
            "macos_vt_zerocopy.mm   kcp_stream.rs",
            DARK_GUTTER_TXT,
            tab_clip,
            false,
        );
    }

    // Bottom status bar
    canvas.fill_rect(0, content_bottom, width, status_h, DARK_STATUS);
    let status_clip = ClipRect {
        x0: 0,
        y0: content_bottom,
        x1: width,
        y1: height,
    };
    let status_ty = (content_bottom + status_h.saturating_sub(GLYPH_H) / 2) as isize;
    canvas.draw_text_clipped(
        10,
        status_ty,
        "main*  UTF-8  Rust  Ln 142, Col 28  60fps  VT-420v-709",
        BRIGHT_BG,
        status_clip,
        false,
    );

    // Left file-tree sidebar (anchored chrome)
    if sidebar_w > 0 {
        canvas.fill_rect(0, content_top, sidebar_w, content_h, DARK_CHROME);
        canvas.vline(sidebar_w.saturating_sub(1), content_top, content_h, DARK_BORDER);
        let sb_clip = ClipRect {
            x0: 4,
            y0: content_top + 4,
            x1: sidebar_w.saturating_sub(4),
            y1: content_bottom.saturating_sub(4),
        };
        let tree_items: &[(&str, [u8; 3])] = &[
            ("EXPLORER: VIBEREMOTE", DARK_GUTTER_TXT),
            ("v src/", DARK_CYAN),
            ("  v platform/", DARK_CYAN),
            ("    macos.rs", DARK_ORANGE),
            ("    macos_vt_zerocopy.mm", DARK_BLUE),
            ("    macos_sck.mm", DARK_BLUE),
            ("    bench_l2_codec.rs", DARK_GREEN),
            ("  v server/", DARK_CYAN),
            ("    video_service.rs", DARK_YELLOW),
            ("    video_qos.rs", DARK_TEAL),
            ("    static_refresh.rs", DARK_PURPLE),
            ("  v vibe_p2p/", DARK_CYAN),
            ("    fec.rs", DARK_CORAL),
            ("    fast_input.rs", DARK_RED),
            ("    bench_l1_transport.rs", DARK_GREEN),
            ("v libs/scrap/", DARK_CYAN),
            ("    macos_vt.rs", DARK_ORANGE),
        ];
        for (i, &(label, color)) in tree_items.iter().enumerate() {
            let y = content_top + 8 + i * LINE_H;
            if y >= content_bottom {
                break;
            }
            if i == 8 {
                canvas.fill_rect(0, y, sidebar_w.saturating_sub(1), LINE_H, DARK_GRID);
            }
            canvas.draw_text_clipped(10, y as isize, label, color, sb_clip, false);
        }
        // 1px vertical indent guides in sidebar
        canvas.vline(18, content_top + 28, content_h.saturating_sub(36), DARK_GRID);
        canvas.vline(34, content_top + 48, content_h.saturating_sub(56), DARK_GRID);
    }

    // Main code editor: 1px gutter separator, indent guides, subtle horizontal grid
    let code_x = layout.code_x;
    canvas.vline(editor_x + gutter_w, content_top, content_h, DARK_GRID);
    for col_step in 1..=6 {
        let gx = code_x + col_step * 4 * GLYPH_W;
        if gx < editor_end_x {
            canvas.vline(gx, content_top, content_h, DARK_GRID);
        }
    }
    let ruler_x = code_x + 100 * GLYPH_W;
    if ruler_x < editor_end_x {
        canvas.vline(ruler_x, content_top, content_h, DARK_BORDER);
    }

    let gutter_clip = ClipRect {
        x0: editor_x + 2,
        y0: content_top,
        x1: (editor_x + gutter_w).saturating_sub(2),
        y1: content_bottom,
    };
    let editor_clip = ClipRect {
        x0: code_x,
        y0: content_top,
        x1: editor_end_x.saturating_sub(4),
        y1: content_bottom,
    };

    let first_line = scroll_y / LINE_H;
    let y_offset = (scroll_y % LINE_H) as isize;
    let visible_lines = content_h / LINE_H + 2;
    for vis in 0..visible_lines {
        let line_idx = first_line + vis;
        let py = (content_top + vis * LINE_H) as isize - y_offset + 2;
        if py >= content_bottom as isize {
            break;
        }
        // Subtle 1px horizontal code grid every 8 lines
        if line_idx % 8 == 0 && py >= content_top as isize {
            canvas.hline(editor_x, py as usize, editor_w, DARK_GRID);
        }
        let ln_str = format!("{:>4}", line_idx + 1);
        canvas.draw_text_clipped(
            (editor_x + 4) as isize,
            py,
            &ln_str,
            DARK_GUTTER_TXT,
            gutter_clip,
            false,
        );
        draw_deterministic_code_line(&mut canvas, code_x as isize, py, line_idx, editor_clip);
    }

    // Right inspector / diagnostics pane (scrolls synchronously with editor in S1_ScrollIde)
    if inspector_w > 0 {
        let insp_x = editor_end_x;
        canvas.vline(insp_x, content_top, content_h, DARK_BORDER);
        let hdr_h = layout.hdr_h;
        canvas.fill_rect(insp_x + 1, content_top, inspector_w.saturating_sub(1), hdr_h, DARK_CHROME);
        canvas.hline(insp_x + 1, content_top + hdr_h, inspector_w.saturating_sub(1), DARK_BORDER);
        let hdr_clip = ClipRect {
            x0: insp_x + 8,
            y0: content_top,
            x1: width.saturating_sub(4),
            y1: (content_top + hdr_h).min(content_bottom),
        };
        canvas.draw_text_clipped(
            (insp_x + 10) as isize,
            (content_top + 4) as isize,
            "INSPECTOR / VT TELEMETRY",
            DARK_CYAN,
            hdr_clip,
            false,
        );
        let body_top = layout.body_top;
        let body_h = layout.body_h;
        let insp_clip = ClipRect {
            x0: insp_x + 8,
            y0: body_top,
            x1: width.saturating_sub(4),
            y1: content_bottom,
        };
        let insp_lines = body_h / LINE_H + 2;
        for vis in 0..insp_lines {
            let line_idx = first_line + vis;
            let py = (body_top + vis * LINE_H) as isize - y_offset + 2;
            if py >= content_bottom as isize {
                break;
            }
            if py >= body_top as isize {
                canvas.hline(insp_x + 1, py as usize, inspector_w.saturating_sub(1), DARK_GRID);
            }
            draw_deterministic_inspector_line(
                &mut canvas,
                (insp_x + 10) as isize,
                py,
                line_idx,
                insp_clip,
            );
        }
    }
}

fn render_bright_devtools_frame(
    width: usize,
    height: usize,
    frame_idx: usize,
    rgb: &mut [u8],
    roi_mask: &mut [u8],
) {
    let mut canvas = IdeCanvas::new(width, height, rgb, roi_mask);
    canvas.clear(BRIGHT_BG);

    let bar_h = (height / 26).clamp(20, 48);
    let content_top = bar_h;
    let content_h = height.saturating_sub(content_top);
    let devtools_w = if width >= 480 {
        (width * 2) / 5
    } else {
        width / 2
    };
    let page_w = width.saturating_sub(devtools_w);

    // Top browser URL bar
    canvas.fill_rect(0, 0, width, bar_h, BRIGHT_BAR);
    canvas.hline(0, bar_h.saturating_sub(1), width, BRIGHT_GRID);
    let pill_w = (width * 2 / 3).min(width.saturating_sub(24));
    let pill_h = bar_h.saturating_sub(8).max(12);
    canvas.fill_rect(12, 4, pill_w, pill_h, BRIGHT_BG);
    canvas.hline(12, 4, pill_w, BRIGHT_GRID);
    canvas.hline(12, 4 + pill_h.saturating_sub(1), pill_w, BRIGHT_GRID);
    canvas.vline(12, 4, pill_h, BRIGHT_GRID);
    canvas.vline(12 + pill_w.saturating_sub(1), 4, pill_h, BRIGHT_GRID);
    let bar_clip = ClipRect {
        x0: 16,
        y0: 4,
        x1: 12 + pill_w.saturating_sub(4),
        y1: bar_h.saturating_sub(2),
    };
    canvas.draw_text_clipped(
        18,
        (bar_h.saturating_sub(GLYPH_H) / 2) as isize,
        "http://localhost:3000/dashboard/metrics?view=devtools",
        BRIGHT_TEXT,
        bar_clip,
        false,
    );

    // Left Webpage preview with bright panel, badges, and 1px #CBD5E1 table grid
    canvas.fill_rect(0, content_top, page_w, content_h, BRIGHT_PANEL);
    let page_clip = ClipRect {
        x0: 8,
        y0: content_top + 4,
        x1: page_w.saturating_sub(8),
        y1: height.saturating_sub(4),
    };
    let header_y = (content_top + 8) as isize;
    canvas.draw_text_clipped(
        12,
        header_y,
        "VibeRemote Live Preview - Deployment & Latency Table",
        BRIGHT_TEXT,
        page_clip,
        true,
    );

    // Colored UI status badges
    let badge_y = content_top + 30;
    if badge_y + 18 < height {
        let badges: &[(&str, [u8; 3])] = &[
            ("[ACTIVE 60FPS]", BRIGHT_GREEN),
            ("[BT.709 420V]", BRIGHT_BLUE),
            ("[BURST CHECK]", BRIGHT_ORANGE),
            ("[ERROR 0]", BRIGHT_RED),
        ];
        let mut bx = 12isize;
        for &(label, color) in badges {
            bx = canvas.draw_text_clipped(bx, badge_y as isize, label, color, page_clip, true);
            bx += 10;
        }
    }

    // 1px #CBD5E1 table grid & rows
    let table_top = content_top + 54;
    if table_top + LINE_H < height {
        let table_w = page_w.saturating_sub(24);
        let table_h = height.saturating_sub(table_top + 8);
        canvas.fill_rect(12, table_top, table_w, table_h, BRIGHT_BG);
        canvas.hline(12, table_top, table_w, BRIGHT_GRID);
        canvas.vline(12, table_top, table_h, BRIGHT_GRID);
        canvas.vline(12 + table_w.saturating_sub(1), table_top, table_h, BRIGHT_GRID);
        if table_w > 240 {
            canvas.vline(12 + table_w / 3, table_top, table_h, BRIGHT_GRID);
            canvas.vline(12 + (table_w * 2) / 3, table_top, table_h, BRIGHT_GRID);
        }
        let rows = table_h / LINE_H;
        for r in 0..rows {
            let ry = table_top + r * LINE_H;
            canvas.hline(12, ry, table_w, BRIGHT_GRID);
            let idx = r + frame_idx * 3;
            let row_str = format!("svc_{idx:03}  200 OK   {:.1}ms  #{:04X}", (idx % 40) as f64 * 0.4 + 1.2, (idx * 73) & 0xFFFF);
            let col = match r % 4 {
                0 => BRIGHT_TEXT,
                1 => BRIGHT_BLUE,
                2 => BRIGHT_GREEN,
                _ => BRIGHT_ORANGE,
            };
            canvas.draw_text_clipped(18, (ry + 2) as isize, &row_str, col, page_clip, true);
        }
    }

    // Right DevTools DOM & Styles Inspector
    let dt_x = page_w;
    canvas.fill_rect(dt_x, content_top, devtools_w, content_h, BRIGHT_BG);
    canvas.vline(dt_x, content_top, content_h, BRIGHT_GRID);
    let dt_clip = ClipRect {
        x0: dt_x + 8,
        y0: content_top + 4,
        x1: width.saturating_sub(4),
        y1: height.saturating_sub(4),
    };
    let dt_rows = content_h / LINE_H;
    for r in 0..dt_rows {
        let ry = content_top + 6 + r * LINE_H;
        if ry >= height {
            break;
        }
        canvas.hline(dt_x + 1, ry.saturating_sub(1), devtools_w.saturating_sub(1), BRIGHT_GRID);
        let id = r + frame_idx * 2;
        let s_id = format!("\"node-{id:03}\"");
        let s_px = format!("{}px", (id % 64) + 12);
        match r % 4 {
            0 => draw_code_tokens(
                &mut canvas,
                (dt_x + 10) as isize,
                ry as isize,
                dt_clip,
                &[
                    ("<section ", BRIGHT_BLUE),
                    ("id=", BRIGHT_ORANGE),
                    (&s_id, BRIGHT_RED),
                    (" class=", BRIGHT_ORANGE),
                    ("\"grid-card\"", BRIGHT_RED),
                    (">", BRIGHT_BLUE),
                ],
            ),
            1 => draw_code_tokens(
                &mut canvas,
                (dt_x + 10) as isize,
                ry as isize,
                dt_clip,
                &[
                    ("  font-size: ", BRIGHT_TEXT),
                    (&s_px, BRIGHT_GREEN),
                    ("; color: ", BRIGHT_TEXT),
                    ("#1F2937", BRIGHT_BLUE),
                    ("; border: ", BRIGHT_TEXT),
                    ("1px solid #CBD5E1", BRIGHT_ORANGE),
                ],
            ),
            2 => draw_code_tokens(
                &mut canvas,
                (dt_x + 10) as isize,
                ry as isize,
                dt_clip,
                &[
                    ("  <span ", BRIGHT_BLUE),
                    ("data-state=", BRIGHT_ORANGE),
                    ("\"ok\"", BRIGHT_GREEN),
                    (">", BRIGHT_BLUE),
                    ("Retina sharp text", BRIGHT_TEXT),
                    ("</span>", BRIGHT_BLUE),
                ],
            ),
            _ => draw_code_tokens(
                &mut canvas,
                (dt_x + 10) as isize,
                ry as isize,
                dt_clip,
                &[
                    ("  POST /api/metrics -> ", BRIGHT_TEXT),
                    ("200", BRIGHT_GREEN),
                    (" | ", BRIGHT_TEXT),
                    ("WARN", BRIGHT_RED),
                    (" payload=", BRIGHT_ORANGE),
                    (&s_px, BRIGHT_BLUE),
                ],
            ),
        }
    }
}

struct OwnedIoSurface {
    surface: IOSurfaceRef,
    width: usize,
    height: usize,
}

impl OwnedIoSurface {
    fn new_420v(width: usize, height: usize) -> Self {
        assert!(
            width >= 64 && height >= 64 && width % 2 == 0 && height % 2 == 0,
            "L2 IOSurface requires even dimensions >= 64, got {}x{}",
            width,
            height
        );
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
            let make_plane_dict =
                |pw: usize, ph: usize, bpr: usize, bpe: usize, off: usize, sz: usize| {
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

            let plane0 = make_plane_dict(width, height, y_bpr, 1, 0, y_size);
            let plane1 = make_plane_dict(uv_w, uv_h, uv_bpr, 2, y_size, uv_size);
            let planes_vals: [*const c_void; 2] =
                [plane0 as *const c_void, plane1 as *const c_void];
            let planes = CFArrayCreate(
                ptr::null_mut(),
                planes_vals.as_ptr(),
                2,
                &kCFTypeArrayCallBacks,
            );
            CFRelease(plane0);
            CFRelease(plane1);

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

    #[inline]
    fn as_raw(&self) -> IOSurfaceRef {
        self.surface
    }
}

impl Drop for OwnedIoSurface {
    fn drop(&mut self) {
        if !self.surface.is_null() {
            unsafe {
                CFRelease(self.surface);
            }
            self.surface = ptr::null_mut();
        }
    }
}

struct IoSurfaceLockGuard {
    surface: IOSurfaceRef,
    options: u32,
}

impl IoSurfaceLockGuard {
    fn lock_write(surface: IOSurfaceRef) -> Self {
        let rc = unsafe { IOSurfaceLock(surface, 0, ptr::null_mut()) };
        assert_eq!(rc, 0, "IOSurfaceLock failed with {rc}");
        Self {
            surface,
            options: 0,
        }
    }
}

impl Drop for IoSurfaceLockGuard {
    fn drop(&mut self) {
        unsafe {
            let _ = IOSurfaceUnlock(self.surface, self.options, ptr::null_mut());
        }
    }
}

struct CvPixelBufferReadGuard {
    pb: *mut c_void,
}

impl CvPixelBufferReadGuard {
    fn lock(pb: *mut c_void) -> Self {
        assert!(!pb.is_null(), "decoded CVPixelBuffer is null");
        let rc = unsafe { CVPixelBufferLockBaseAddress(pb, CV_PIXEL_BUFFER_LOCK_READ_ONLY) };
        assert_eq!(rc, 0, "CVPixelBufferLockBaseAddress failed with {rc}");
        Self { pb }
    }
}

impl Drop for CvPixelBufferReadGuard {
    fn drop(&mut self) {
        unsafe {
            let _ = CVPixelBufferUnlockBaseAddress(self.pb, CV_PIXEL_BUFFER_LOCK_READ_ONLY);
        }
    }
}

// BT.709 Video Range (Y in 16..=235, Cb/Cr in 16..=240) exact coefficients:
//   Y_video  = 16  + (219/255) * (0.2126*R + 0.7152*G + 0.0722*B)
//   Cb_video = 128 + (224/255) * (-0.114572106*R - 0.385427894*G + 0.5*B)
//   Cr_video = 128 + (224/255) * (0.5*R - 0.454152908*G - 0.045847092*B)
#[inline]
fn rgb_to_y_video_709(r: f32, g: f32, b: f32) -> u8 {
    let y = 16.0_f32 + 0.18258588_f32 * r + 0.6142306_f32 * g + 0.06200706_f32 * b;
    (y.round() as i32).clamp(16, 235) as u8
}

#[inline]
fn rgb_to_cbcr_video_709(r: f32, g: f32, b: f32) -> (u8, u8) {
    let cb = 128.0_f32 - 0.10064373_f32 * r - 0.33857197_f32 * g + 0.4392157_f32 * b;
    let cr = 128.0_f32 + 0.4392157_f32 * r - 0.39894217_f32 * g - 0.040273525_f32 * b;
    (
        (cb.round() as i32).clamp(16, 240) as u8,
        (cr.round() as i32).clamp(16, 240) as u8,
    )
}

fn write_rgb_to_nv12_planes(
    rgb: &[u8],
    width: usize,
    height: usize,
    y_plane: &mut [u8],
    y_stride: usize,
    uv_plane: &mut [u8],
    uv_stride: usize,
) {
    let row_bytes = width * 3;
    for by in 0..(height / 2) {
        let y0 = by * 2;
        let y1 = y0 + 1;
        let rgb_row0 = &rgb[y0 * row_bytes..(y0 + 1) * row_bytes];
        let rgb_row1 = &rgb[y1 * row_bytes..(y1 + 1) * row_bytes];
        let y_pair = &mut y_plane[y0 * y_stride..y1 * y_stride + width];
        let (y_first, y_second) = y_pair.split_at_mut(y_stride);
        let y_out0 = &mut y_first[..width];
        let y_out1 = &mut y_second[..width];
        let uv_out = &mut uv_plane[by * uv_stride..by * uv_stride + width];

        for bx in 0..(width / 2) {
            let x0 = bx * 2;
            let o0 = x0 * 3;
            let o1 = o0 + 3;

            let r00 = rgb_row0[o0] as f32;
            let g00 = rgb_row0[o0 + 1] as f32;
            let b00 = rgb_row0[o0 + 2] as f32;
            let r01 = rgb_row0[o1] as f32;
            let g01 = rgb_row0[o1 + 1] as f32;
            let b01 = rgb_row0[o1 + 2] as f32;
            let r10 = rgb_row1[o0] as f32;
            let g10 = rgb_row1[o0 + 1] as f32;
            let b10 = rgb_row1[o0 + 2] as f32;
            let r11 = rgb_row1[o1] as f32;
            let g11 = rgb_row1[o1 + 1] as f32;
            let b11 = rgb_row1[o1 + 2] as f32;

            y_out0[x0] = rgb_to_y_video_709(r00, g00, b00);
            y_out0[x0 + 1] = rgb_to_y_video_709(r01, g01, b01);
            y_out1[x0] = rgb_to_y_video_709(r10, g10, b10);
            y_out1[x0 + 1] = rgb_to_y_video_709(r11, g11, b11);

            let r_avg = (r00 + r01 + r10 + r11) * 0.25_f32;
            let g_avg = (g00 + g01 + g10 + g11) * 0.25_f32;
            let b_avg = (b00 + b01 + b10 + b11) * 0.25_f32;
            let (cb, cr) = rgb_to_cbcr_video_709(r_avg, g_avg, b_avg);
            uv_out[x0] = cb;
            uv_out[x0 + 1] = cr;
        }
    }
}

fn write_rgb_to_nv12_iosurface(rgb: &[u8], surface: &OwnedIoSurface) {
    let _guard = IoSurfaceLockGuard::lock_write(surface.as_raw());
    unsafe {
        let y_ptr = IOSurfaceGetBaseAddressOfPlane(surface.as_raw(), 0) as *mut u8;
        let y_stride = IOSurfaceGetBytesPerRowOfPlane(surface.as_raw(), 0);
        let uv_ptr = IOSurfaceGetBaseAddressOfPlane(surface.as_raw(), 1) as *mut u8;
        let uv_stride = IOSurfaceGetBytesPerRowOfPlane(surface.as_raw(), 1);
        assert!(!y_ptr.is_null() && !uv_ptr.is_null());
        assert!(y_stride >= surface.width && uv_stride >= surface.width);
        let y_plane = slice::from_raw_parts_mut(y_ptr, y_stride * surface.height);
        let uv_plane = slice::from_raw_parts_mut(uv_ptr, uv_stride * (surface.height / 2));
        write_rgb_to_nv12_planes(
            rgb,
            surface.width,
            surface.height,
            y_plane,
            y_stride,
            uv_plane,
            uv_stride,
        );
    }
}

fn read_bgra_pixelbuffer_to_rgb(
    pb: *mut c_void,
    expected_w: usize,
    expected_h: usize,
    out_rgb: &mut [u8],
) {
    assert_eq!(out_rgb.len(), expected_w * expected_h * 3);
    unsafe {
        assert_eq!(CVPixelBufferGetWidth(pb), expected_w, "decoded width mismatch");
        assert_eq!(
            CVPixelBufferGetHeight(pb),
            expected_h,
            "decoded height mismatch"
        );
        assert_eq!(
            CVPixelBufferGetPixelFormatType(pb),
            PIXFMT_32BGRA,
            "decoded CVPixelBuffer must be 32BGRA"
        );
    }
    let _guard = CvPixelBufferReadGuard::lock(pb);
    unsafe {
        let base = CVPixelBufferGetBaseAddress(pb) as *const u8;
        let bpr = CVPixelBufferGetBytesPerRow(pb);
        assert!(!base.is_null(), "decoded CVPixelBuffer base address is null");
        assert!(
            bpr >= expected_w * 4,
            "decoded CVPixelBuffer bytesPerRow ({bpr}) < width*4 ({})",
            expected_w * 4
        );
        let row_rgb_len = expected_w * 3;
        for y in 0..expected_h {
            let src = slice::from_raw_parts(base.add(y * bpr), expected_w * 4);
            let dst = &mut out_rgb[y * row_rgb_len..(y + 1) * row_rgb_len];
            for (s, d) in src.chunks_exact(4).zip(dst.chunks_exact_mut(3)) {
                d[0] = s[2];
                d[1] = s[1];
                d[2] = s[0];
            }
        }
    }
}

fn software_rgb_420v_roundtrip(rgb: &[u8], width: usize, height: usize) -> Vec<u8> {
    let mut y_plane = vec![0u8; width * height];
    let mut uv_plane = vec![0u8; width * (height / 2)];
    write_rgb_to_nv12_planes(rgb, width, height, &mut y_plane, width, &mut uv_plane, width);

    let mut out = vec![0u8; width * height * 3];
    for y in 0..height {
        let uv_row = (y / 2) * width;
        let y_row = y * width;
        let out_row = y * width * 3;
        for x in 0..width {
            let yv = (y_plane[y_row + x] as f64 - 16.0) * (255.0 / 219.0);
            let uv_col = (x / 2) * 2;
            let cb = (uv_plane[uv_row + uv_col] as f64 - 128.0) * (255.0 / 224.0);
            let cr = (uv_plane[uv_row + uv_col + 1] as f64 - 128.0) * (255.0 / 224.0);

            let r = yv + 1.5748 * cr;
            let g = yv - 0.187324273 * cb - 0.468124273 * cr;
            let b = yv + 1.8556 * cb;
            let off = out_row + x * 3;
            out[off] = (r.round() as i32).clamp(0, 255) as u8;
            out[off + 1] = (g.round() as i32).clamp(0, 255) as u8;
            out[off + 2] = (b.round() as i32).clamp(0, 255) as u8;
        }
    }
    out
}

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
struct FrameQuality {
    y_psnr_db: f64,
    y_ssim: f64,
    roi_rgb_edge_ssim: f64,
    roi_cb_psnr_db: f64,
    roi_cr_psnr_db: f64,
    roi_pixels: u64,
    roi_edge_blocks: u64,
}

fn compute_frame_quality(
    ref_rgb: &[u8],
    dec_rgb: &[u8],
    roi_mask: &[u8],
    width: usize,
    height: usize,
) -> FrameQuality {
    let total_px = width * height;
    assert_eq!(ref_rgb.len(), total_px * 3);
    assert_eq!(dec_rgb.len(), total_px * 3);
    assert_eq!(roi_mask.len(), total_px);

    let bx_count = width / 8;
    let by_count = height / 8;
    let covered_w = bx_count * 8;
    let covered_h = by_count * 8;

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
                let ssim_r = wang_ssim_64(sum_r[0], sum_d[0], sum_r2[0], sum_d2[0], sum_rd[0]);
                let ssim_g = wang_ssim_64(sum_r[1], sum_d[1], sum_r2[1], sum_d2[1], sum_rd[1]);
                let ssim_b = wang_ssim_64(sum_r[2], sum_d[2], sum_r2[2], sum_d2[2], sum_rd[2]);
                roi_rgb_edge_ssim_sum += (ssim_r + ssim_g + ssim_b) / 3.0;
                roi_edge_blocks += 1;
            }
        }
    }

    // Account for any non-multiple-of-8 border strips in PSNR metrics.
    if covered_w < width || covered_h < height {
        for y in 0..height {
            let x_start = if y < covered_h { covered_w } else { 0 };
            for x in x_start..width {
                let px = y * width + x;
                let off = px * 3;
                let rr = ref_rgb[off] as f64;
                let rg = ref_rgb[off + 1] as f64;
                let rb = ref_rgb[off + 2] as f64;
                let dr = dec_rgb[off] as f64;
                let dg = dec_rgb[off + 1] as f64;
                let db = dec_rgb[off + 2] as f64;
                let yr = rgb_to_y_full_709(rr, rg, rb);
                let yd = rgb_to_y_full_709(dr, dg, db);
                y_sse += (yr - yd) * (yr - yd);
                if roi_mask[px] != 0 {
                    roi_pixels += 1;
                    let (cbr, crr) = rgb_to_cbcr_full_709(rr, rg, rb);
                    let (cbd, crd) = rgb_to_cbcr_full_709(dr, dg, db);
                    roi_cb_sse += (cbr - cbd) * (cbr - cbd);
                    roi_cr_sse += (crr - crd) * (crr - crd);
                }
            }
        }
    }

    let y_blocks = (bx_count * by_count) as f64;
    FrameQuality {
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

fn extract_encoded_frames_opt(vf: &VideoFrame) -> Option<&EncodedVideoFrames> {
    match vf.union.as_ref()? {
        video_frame::Union::H264s(frames) | video_frame::Union::H265s(frames) => Some(frames),
        other => panic!("unexpected VideoFrame union in L2 benchmark: {other:?}"),
    }
}

fn take_encoded_frames_opt(vf: VideoFrame) -> Option<EncodedVideoFrames> {
    match vf.union? {
        video_frame::Union::H264s(frames) | video_frame::Union::H265s(frames) => Some(frames),
        other => panic!("unexpected VideoFrame union in L2 benchmark: {other:?}"),
    }
}

fn compute_mixed_uv_row(row0_rgb: &[u8], row1_rgb: &[u8], pixel_count: usize, out_uv: &mut [u8]) {
    assert_eq!(pixel_count % 2, 0);
    assert_eq!(row0_rgb.len(), pixel_count * 3);
    assert_eq!(row1_rgb.len(), pixel_count * 3);
    assert_eq!(out_uv.len(), pixel_count);
    for bx in 0..(pixel_count / 2) {
        let x0 = bx * 2;
        let o0 = x0 * 3;
        let o1 = o0 + 3;
        let r_avg = (row0_rgb[o0] as f32
            + row0_rgb[o1] as f32
            + row1_rgb[o0] as f32
            + row1_rgb[o1] as f32)
            * 0.25_f32;
        let g_avg = (row0_rgb[o0 + 1] as f32
            + row0_rgb[o1 + 1] as f32
            + row1_rgb[o0 + 1] as f32
            + row1_rgb[o1 + 1] as f32)
            * 0.25_f32;
        let b_avg = (row0_rgb[o0 + 2] as f32
            + row0_rgb[o1 + 2] as f32
            + row1_rgb[o0 + 2] as f32
            + row1_rgb[o1 + 2] as f32)
            * 0.25_f32;
        let (cb, cr) = rgb_to_cbcr_video_709(r_avg, g_avg, b_avg);
        out_uv[x0] = cb;
        out_uv[x0 + 1] = cr;
    }
}

struct PrecomputedUvSeam {
    by: usize,
    x_start: usize,
    width: usize,
    uv_rows: Vec<u8>,
}

struct ScrollIdeStrip {
    layout: DarkIdeLayout,
    max_scroll_y: usize,
    strip_x0: usize,
    strip_w: usize,
    strip_y_origin: usize,
    insp_uv_x0: usize,
    base_y: Vec<u8>,
    base_uv: Vec<u8>,
    strip_y: Vec<u8>,
    strip_uv: Vec<u8>,
    uv_seams: Vec<PrecomputedUvSeam>,
}

impl ScrollIdeStrip {
    fn new(width: usize, height: usize, max_scroll_y: usize) -> Self {
        assert!(
            width >= 64 && height >= 64 && width % 2 == 0 && height % 2 == 0,
            "ScrollIdeStrip requires even dimensions >= 64, got {}x{}",
            width,
            height
        );
        assert_eq!(
            max_scroll_y % 2,
            0,
            "ScrollIdeStrip requires even max_scroll_y, got {max_scroll_y}"
        );

        let layout = DarkIdeLayout::new(width, height);
        let strip_x0 = layout.editor_x & !1;
        let strip_w = width - strip_x0;
        let strip_y_origin = layout.content_top & !1;
        let strip_h = ((layout.content_bottom - strip_y_origin + max_scroll_y) + 1) & !1;
        let insp_uv_x0 = if layout.inspector_w > 0 {
            (layout.editor_end_x + 1) & !1
        } else {
            width
        };

        let mut base_rgb = vec![0u8; width * height * 3];
        let mut base_roi = vec![0u8; width * height];
        render_dark_ide_frame(width, height, 0, &mut base_rgb, &mut base_roi);
        drop(base_roi);

        let mut base_y = vec![0u8; width * height];
        let mut base_uv = vec![0u8; width * (height / 2)];
        write_rgb_to_nv12_planes(
            &base_rgb,
            width,
            height,
            &mut base_y,
            width,
            &mut base_uv,
            width,
        );

        let mut strip_rgb = vec![0u8; strip_w * strip_h * 3];
        let mut strip_roi = vec![0u8; strip_w * strip_h];
        {
            let mut canvas = IdeCanvas::new(strip_w, strip_h, &mut strip_rgb, &mut strip_roi);
            canvas.clear(DARK_BG);

            if strip_x0 < layout.editor_x {
                canvas.vline(0, 0, strip_h, DARK_BORDER);
            }

            let ed_x = layout.editor_x - strip_x0;
            let ed_end_x = layout.editor_end_x - strip_x0;
            let code_x = layout.code_x - strip_x0;
            canvas.vline(ed_x + layout.gutter_w, 0, strip_h, DARK_GRID);
            for col_step in 1..=6 {
                let gx = code_x + col_step * 4 * GLYPH_W;
                if gx < ed_end_x {
                    canvas.vline(gx, 0, strip_h, DARK_GRID);
                }
            }
            let ruler_x = code_x + 100 * GLYPH_W;
            if ruler_x < ed_end_x {
                canvas.vline(ruler_x, 0, strip_h, DARK_BORDER);
            }

            let gutter_clip = ClipRect {
                x0: ed_x + 2,
                y0: 0,
                x1: (ed_x + layout.gutter_w).saturating_sub(2),
                y1: strip_h,
            };
            let editor_clip = ClipRect {
                x0: code_x,
                y0: 0,
                x1: ed_end_x.saturating_sub(4),
                y1: strip_h,
            };
            let ed_y_base = (layout.content_top - strip_y_origin) as isize;
            let total_lines = strip_h / LINE_H + 2;
            for line_idx in 0..total_lines {
                let py = ed_y_base + (line_idx * LINE_H) as isize + 2;
                if py >= strip_h as isize {
                    break;
                }
                if line_idx % 8 == 0 && py >= 0 {
                    canvas.hline(ed_x, py as usize, layout.editor_w, DARK_GRID);
                }
                let ln_str = format!("{:>4}", line_idx + 1);
                canvas.draw_text_clipped(
                    (ed_x + 4) as isize,
                    py,
                    &ln_str,
                    DARK_GUTTER_TXT,
                    gutter_clip,
                    false,
                );
                draw_deterministic_code_line(&mut canvas, code_x as isize, py, line_idx, editor_clip);
            }

            if layout.inspector_w > 0 {
                let insp_x = layout.editor_end_x - strip_x0;
                canvas.vline(insp_x, 0, strip_h, DARK_BORDER);
                let insp_clip = ClipRect {
                    x0: insp_x + 8,
                    y0: 0,
                    x1: strip_w.saturating_sub(4),
                    y1: strip_h,
                };
                let insp_y_base = (layout.body_top - strip_y_origin) as isize;
                for line_idx in 0..total_lines {
                    let py = insp_y_base + (line_idx * LINE_H) as isize + 2;
                    if py >= strip_h as isize {
                        break;
                    }
                    if py >= 0 {
                        canvas.hline(
                            insp_x + 1,
                            py as usize,
                            layout.inspector_w.saturating_sub(1),
                            DARK_GRID,
                        );
                    }
                    draw_deterministic_inspector_line(
                        &mut canvas,
                        (insp_x + 10) as isize,
                        py,
                        line_idx,
                        insp_clip,
                    );
                }
            }
        }
        drop(strip_roi);

        let mut strip_y = vec![0u8; strip_w * strip_h];
        let mut strip_uv = vec![0u8; strip_w * (strip_h / 2)];
        write_rgb_to_nv12_planes(
            &strip_rgb,
            strip_w,
            strip_h,
            &mut strip_y,
            strip_w,
            &mut strip_uv,
            strip_w,
        );

        let scroll_slots = max_scroll_y / 2 + 1;
        let mut uv_seams = Vec::new();
        let build_seam =
            |by: usize, x_start: usize, x_end: usize, top_is_static: bool| -> PrecomputedUvSeam {
                let seg_w = x_end - x_start;
                let y0 = by * 2;
                let y1 = y0 + 1;
                let sx0 = x_start - strip_x0;
                let mut uv_rows = vec![0u8; scroll_slots * seg_w];
                for k in 0..scroll_slots {
                    let scroll_y = k * 2;
                    let dst = &mut uv_rows[k * seg_w..(k + 1) * seg_w];
                    if top_is_static {
                        let b0 = (y0 * width + x_start) * 3;
                        let sy1 = (y1 - strip_y_origin) + scroll_y;
                        let s1 = (sy1 * strip_w + sx0) * 3;
                        compute_mixed_uv_row(
                            &base_rgb[b0..b0 + seg_w * 3],
                            &strip_rgb[s1..s1 + seg_w * 3],
                            seg_w,
                            dst,
                        );
                    } else {
                        let sy0 = (y0 - strip_y_origin) + scroll_y;
                        let s0 = (sy0 * strip_w + sx0) * 3;
                        let b1 = (y1 * width + x_start) * 3;
                        compute_mixed_uv_row(
                            &strip_rgb[s0..s0 + seg_w * 3],
                            &base_rgb[b1..b1 + seg_w * 3],
                            seg_w,
                            dst,
                        );
                    }
                }
                PrecomputedUvSeam {
                    by,
                    x_start,
                    width: seg_w,
                    uv_rows,
                }
            };

        // Odd seam rows where a 2x2 chroma cell straddles static chrome and scrolling content.
        if layout.content_top % 2 == 1 && insp_uv_x0 > strip_x0 {
            uv_seams.push(build_seam(layout.content_top / 2, strip_x0, insp_uv_x0, true));
        }
        if layout.content_bottom % 2 == 1 && insp_uv_x0 > strip_x0 {
            uv_seams.push(build_seam(
                layout.content_bottom / 2,
                strip_x0,
                insp_uv_x0,
                false,
            ));
        }
        if layout.inspector_w > 0 && insp_uv_x0 < width && layout.body_top < layout.content_bottom {
            if layout.body_top % 2 == 1 {
                uv_seams.push(build_seam(layout.body_top / 2, insp_uv_x0, width, true));
            }
            if layout.content_bottom % 2 == 1 {
                uv_seams.push(build_seam(
                    layout.content_bottom / 2,
                    insp_uv_x0,
                    width,
                    false,
                ));
            }
        }

        Self {
            layout,
            max_scroll_y,
            strip_x0,
            strip_w,
            strip_y_origin,
            insp_uv_x0,
            base_y,
            base_uv,
            strip_y,
            strip_uv,
            uv_seams,
        }
    }

    fn write_base_to_nv12_planes(
        &self,
        y_plane: &mut [u8],
        y_stride: usize,
        uv_plane: &mut [u8],
        uv_stride: usize,
    ) {
        let w = self.layout.width;
        let h = self.layout.height;
        for y in 0..h {
            y_plane[y * y_stride..y * y_stride + w]
                .copy_from_slice(&self.base_y[y * w..(y + 1) * w]);
        }
        for by in 0..(h / 2) {
            uv_plane[by * uv_stride..by * uv_stride + w]
                .copy_from_slice(&self.base_uv[by * w..(by + 1) * w]);
        }
    }

    fn write_scroll_delta_to_nv12_planes(
        &self,
        scroll_y: usize,
        y_plane: &mut [u8],
        y_stride: usize,
        uv_plane: &mut [u8],
        uv_stride: usize,
    ) {
        assert!(
            scroll_y % 2 == 0 && scroll_y <= self.max_scroll_y,
            "scroll_y ({scroll_y}) must be even and <= max_scroll_y ({})",
            self.max_scroll_y
        );
        let l = self.layout;
        let ed_src_x = l.editor_x - self.strip_x0;
        let ed_y_end = if l.inspector_w > 0 {
            l.editor_end_x
        } else {
            l.width
        };
        let ed_y_len = ed_y_end - l.editor_x;
        let full_y_len = l.width - l.editor_x;

        if l.inspector_w > 0 {
            for y in l.content_top..l.body_top {
                let sy = (y - self.strip_y_origin) + scroll_y;
                let src_off = sy * self.strip_w + ed_src_x;
                let dst_off = y * y_stride + l.editor_x;
                y_plane[dst_off..dst_off + ed_y_len]
                    .copy_from_slice(&self.strip_y[src_off..src_off + ed_y_len]);
            }
            for y in l.body_top..l.content_bottom {
                let sy = (y - self.strip_y_origin) + scroll_y;
                let src_off = sy * self.strip_w + ed_src_x;
                let dst_off = y * y_stride + l.editor_x;
                y_plane[dst_off..dst_off + full_y_len]
                    .copy_from_slice(&self.strip_y[src_off..src_off + full_y_len]);
            }
        } else {
            for y in l.content_top..l.content_bottom {
                let sy = (y - self.strip_y_origin) + scroll_y;
                let src_off = sy * self.strip_w + ed_src_x;
                let dst_off = y * y_stride + l.editor_x;
                y_plane[dst_off..dst_off + full_y_len]
                    .copy_from_slice(&self.strip_y[src_off..src_off + full_y_len]);
            }
        }

        let ed_by_start = (l.content_top + 1) / 2;
        let ed_by_end = l.content_bottom / 2;
        let insp_by_start = if l.inspector_w > 0 {
            (l.body_top + 1) / 2
        } else {
            ed_by_start
        };
        let ed_uv_len = self.insp_uv_x0 - self.strip_x0;
        let origin_by = self.strip_y_origin / 2;
        let scroll_by = scroll_y / 2;

        // Pure scrolling editor rows above inspector body
        let split_by = insp_by_start.clamp(ed_by_start, ed_by_end);
        for by in ed_by_start..split_by {
            let sby = by - origin_by + scroll_by;
            let src_off = sby * self.strip_w;
            let dst_off = by * uv_stride + self.strip_x0;
            uv_plane[dst_off..dst_off + ed_uv_len]
                .copy_from_slice(&self.strip_uv[src_off..src_off + ed_uv_len]);
        }

        // Pure scrolling editor + inspector rows
        for by in split_by..ed_by_end {
            let sby = by - origin_by + scroll_by;
            let src_off = sby * self.strip_w;
            let dst_off = by * uv_stride + self.strip_x0;
            uv_plane[dst_off..dst_off + self.strip_w]
                .copy_from_slice(&self.strip_uv[src_off..src_off + self.strip_w]);
        }

        // Precomputed odd-row chroma seams
        let slot = scroll_y / 2;
        for seam in &self.uv_seams {
            let src_off = slot * seam.width;
            let dst_off = seam.by * uv_stride + seam.x_start;
            uv_plane[dst_off..dst_off + seam.width]
                .copy_from_slice(&seam.uv_rows[src_off..src_off + seam.width]);
        }
    }

    fn write_base_to_iosurface(&self, surface: &OwnedIoSurface) {
        assert_eq!(surface.width, self.layout.width);
        assert_eq!(surface.height, self.layout.height);
        let _guard = IoSurfaceLockGuard::lock_write(surface.as_raw());
        unsafe {
            let y_ptr = IOSurfaceGetBaseAddressOfPlane(surface.as_raw(), 0) as *mut u8;
            let y_stride = IOSurfaceGetBytesPerRowOfPlane(surface.as_raw(), 0);
            let uv_ptr = IOSurfaceGetBaseAddressOfPlane(surface.as_raw(), 1) as *mut u8;
            let uv_stride = IOSurfaceGetBytesPerRowOfPlane(surface.as_raw(), 1);
            assert!(!y_ptr.is_null() && !uv_ptr.is_null());
            let y_plane = slice::from_raw_parts_mut(y_ptr, y_stride * surface.height);
            let uv_plane = slice::from_raw_parts_mut(uv_ptr, uv_stride * (surface.height / 2));
            self.write_base_to_nv12_planes(y_plane, y_stride, uv_plane, uv_stride);
        }
    }

    fn write_scroll_delta_to_iosurface(&self, scroll_y: usize, surface: &OwnedIoSurface) {
        assert_eq!(surface.width, self.layout.width);
        assert_eq!(surface.height, self.layout.height);
        let _guard = IoSurfaceLockGuard::lock_write(surface.as_raw());
        unsafe {
            let y_ptr = IOSurfaceGetBaseAddressOfPlane(surface.as_raw(), 0) as *mut u8;
            let y_stride = IOSurfaceGetBytesPerRowOfPlane(surface.as_raw(), 0);
            let uv_ptr = IOSurfaceGetBaseAddressOfPlane(surface.as_raw(), 1) as *mut u8;
            let uv_stride = IOSurfaceGetBytesPerRowOfPlane(surface.as_raw(), 1);
            assert!(!y_ptr.is_null() && !uv_ptr.is_null());
            let y_plane = slice::from_raw_parts_mut(y_ptr, y_stride * surface.height);
            let uv_plane = slice::from_raw_parts_mut(uv_ptr, uv_stride * (surface.height / 2));
            self.write_scroll_delta_to_nv12_planes(scroll_y, y_plane, y_stride, uv_plane, uv_stride);
        }
    }
}

struct PreparedStaticFrame {
    ref_rgb: Vec<u8>,
    roi_mask: Vec<u8>,
    surface: OwnedIoSurface,
}

impl PreparedStaticFrame {
    fn from_dark_ide(width: usize, height: usize, scroll_y: usize) -> Self {
        let mut ref_rgb = vec![0u8; width * height * 3];
        let mut roi_mask = vec![0u8; width * height];
        render_dark_ide_frame(width, height, scroll_y, &mut ref_rgb, &mut roi_mask);
        let surface = OwnedIoSurface::new_420v(width, height);
        write_rgb_to_nv12_iosurface(&ref_rgb, &surface);
        Self {
            ref_rgb,
            roi_mask,
            surface,
        }
    }

    fn from_bright_devtools(width: usize, height: usize, frame_idx: usize) -> Self {
        let mut ref_rgb = vec![0u8; width * height * 3];
        let mut roi_mask = vec![0u8; width * height];
        render_bright_devtools_frame(width, height, frame_idx, &mut ref_rgb, &mut roi_mask);
        let surface = OwnedIoSurface::new_420v(width, height);
        write_rgb_to_nv12_iosurface(&ref_rgb, &surface);
        Self {
            ref_rgb,
            roi_mask,
            surface,
        }
    }
}

struct PreparedL2Fixtures {
    width: usize,
    height: usize,
    dark_ide_0: PreparedStaticFrame,
    bright_devtools_0: PreparedStaticFrame,
    dark_ide_cut2: PreparedStaticFrame,
    scroll_strip: ScrollIdeStrip,
    scroll_surface: OwnedIoSurface,
    dec_rgb: Vec<u8>,
    scratch_ref_rgb: Vec<u8>,
    scratch_roi_mask: Vec<u8>,
}

impl PreparedL2Fixtures {
    fn new(width: usize, height: usize, max_scroll_frames: usize) -> Self {
        let max_scroll_y = max_scroll_frames * SCROLL_STEP_PX;
        Self {
            width,
            height,
            dark_ide_0: PreparedStaticFrame::from_dark_ide(width, height, 0),
            bright_devtools_0: PreparedStaticFrame::from_bright_devtools(width, height, 0),
            dark_ide_cut2: PreparedStaticFrame::from_dark_ide(
                width,
                height,
                60 * SCROLL_STEP_PX,
            ),
            scroll_strip: ScrollIdeStrip::new(width, height, max_scroll_y),
            scroll_surface: OwnedIoSurface::new_420v(width, height),
            dec_rgb: vec![0u8; width * height * 3],
            scratch_ref_rgb: vec![0u8; width * height * 3],
            scratch_roi_mask: vec![0u8; width * height],
        }
    }
}

struct CachedEncodedStep {
    pts_ms: i64,
    frames: Option<EncodedVideoFrames>,
    enc_ms: f64,
}

struct ReusableBuffers {
    ref_rgb: Vec<u8>,
    dec_rgb: Vec<u8>,
    roi_mask: Vec<u8>,
    surface: OwnedIoSurface,
}

impl ReusableBuffers {
    fn new(width: usize, height: usize) -> Self {
        Self {
            ref_rgb: vec![0u8; width * height * 3],
            dec_rgb: vec![0u8; width * height * 3],
            roi_mask: vec![0u8; width * height],
            surface: OwnedIoSurface::new_420v(width, height),
        }
    }
}

fn create_configured_encoder(
    profile: CodecProfileSpec,
    width: usize,
    height: usize,
) -> (MacVtEncoder, u32) {
    let mut encoder = MacVtEncoder::new(
        EncoderCfg::MacVt(MacVtEncoderConfig {
            format: profile.format,
            width,
            height,
            quality: profile.quality,
            keyframe_interval: None,
        }),
        false,
    )
    .expect("create MacVtEncoder");
    encoder.set_fps(profile.fps).expect("encoder.set_fps");
    encoder
        .set_max_bitrate(Some(profile.max_bitrate_kbps))
        .expect("encoder.set_max_bitrate");
    let target_bitrate_kbps = encoder.bitrate();
    (encoder, target_bitrate_kbps)
}

fn warmup_vt_xpc_daemon() {
    let w = 256usize;
    let h = 256usize;
    let mut bufs = ReusableBuffers::new(w, h);
    render_dark_ide_frame(w, h, 0, &mut bufs.ref_rgb, &mut bufs.roi_mask);
    write_rgb_to_nv12_iosurface(&bufs.ref_rgb, &bufs.surface);
    for format in [CodecFormat::H265, CodecFormat::H264] {
        if !MacVtEncoder::is_available(format) {
            continue;
        }
        let spec = CodecProfileSpec {
            id: "warmup",
            format,
            quality: BR_BALANCED,
            max_bitrate_kbps: 12_000,
            fps: CANONICAL_FPS,
        };
        let (mut enc, _) = create_configured_encoder(spec, w, h);
        let mut dec = MacVtDecoder::new(format).expect("warmup MacVtDecoder");
        let mut tex = ImageTexture::default();
        for idx in 0..2 {
            if let Ok(vf) = enc.encode_to_message(
                EncodeInput::Texture((bufs.surface.as_raw(), 0)),
                pts_for_frame(idx),
            ) {
                if let Some(frames) = extract_encoded_frames_opt(&vf) {
                    let _ = dec.decode(frames, &mut tex);
                }
            }
        }
    }
    thread::sleep(Duration::from_millis(100));
}

fn run_scenario(
    profile: CodecProfileSpec,
    scenario: ScenarioKind,
    pace_realtime: bool,
    fixtures: &mut PreparedL2Fixtures,
) -> (L2ScenarioReport, u32) {
    let width = fixtures.width;
    let height = fixtures.height;
    let fps_u64 = profile.fps.max(1) as u64;

    let (warmup_frames, measured_frames) = match scenario {
        ScenarioKind::StaticDarkIde { frames } => (0, frames),
        ScenarioKind::ScrollIde {
            warmup_frames,
            scroll_frames,
        } => (warmup_frames, scroll_frames),
        ScenarioKind::SceneCut { segment_frames } => (0, segment_frames * 3),
    };
    let total_steps = warmup_frames + measured_frames;

    // -------------------------------------------------------------------------
    // Phase 1: Pure real-time 60.0 fps VideoToolbox encode (zero rendering,
    // zero decoding, zero quality metrics, zero media-engine contention).
    // -------------------------------------------------------------------------
    let mut cached_steps: Vec<CachedEncodedStep> = Vec::with_capacity(total_steps);
    let mut first_measured_enc_start: Option<Instant> = None;
    let mut last_measured_enc_start: Option<Instant> = None;

    let target_bitrate_kbps = {
        let (mut encoder, target_bitrate_kbps) =
            create_configured_encoder(profile, width, height);

        if matches!(scenario, ScenarioKind::ScrollIde { .. }) {
            fixtures
                .scroll_strip
                .write_base_to_iosurface(&fixtures.scroll_surface);
        }

        let phase1_t0 = Instant::now();
        for step in 0..total_steps {
            let is_warmup = step < warmup_frames;
            let measured_idx = step.saturating_sub(warmup_frames);
            let pts_ms = pts_for_frame(step);

            let surface_raw = match scenario {
                ScenarioKind::StaticDarkIde { .. } => fixtures.dark_ide_0.surface.as_raw(),
                ScenarioKind::ScrollIde { .. } => {
                    if !is_warmup {
                        let scroll_y = (measured_idx + 1) * SCROLL_STEP_PX;
                        fixtures
                            .scroll_strip
                            .write_scroll_delta_to_iosurface(scroll_y, &fixtures.scroll_surface);
                    }
                    fixtures.scroll_surface.as_raw()
                }
                ScenarioKind::SceneCut { segment_frames } => {
                    if step < segment_frames {
                        fixtures.dark_ide_0.surface.as_raw()
                    } else if step < segment_frames * 2 {
                        fixtures.bright_devtools_0.surface.as_raw()
                    } else {
                        fixtures.dark_ide_cut2.surface.as_raw()
                    }
                }
            };

            if pace_realtime && step > 0 {
                let deadline_us = ((step as u64) * 1_000_000 + (fps_u64 / 2)) / fps_u64;
                let deadline = phase1_t0 + Duration::from_micros(deadline_us);
                let now = Instant::now();
                if now < deadline {
                    thread::sleep(deadline - now);
                }
            }

            let enc_t0 = Instant::now();
            if !is_warmup {
                if first_measured_enc_start.is_none() {
                    first_measured_enc_start = Some(enc_t0);
                }
                last_measured_enc_start = Some(enc_t0);
            }
            let vf = encoder
                .encode_to_message(EncodeInput::Texture((surface_raw, 0)), pts_ms)
                .expect("MacVtEncoder encode_to_message failed");
            let enc_ms = enc_t0.elapsed().as_secs_f64() * 1000.0;

            cached_steps.push(CachedEncodedStep {
                pts_ms,
                frames: take_encoded_frames_opt(vf),
                enc_ms,
            });
        }
        // Drop `encoder` here before Phase 2 starts so VTEncoderXPCService and
        // VTDecoderXPCService never contend on the Apple Silicon media engine.
        target_bitrate_kbps
    };

    let achieved_encode_fps = match (first_measured_enc_start, last_measured_enc_start) {
        (Some(t0), Some(t1)) if measured_frames >= 2 => {
            let span_s = t1.saturating_duration_since(t0).as_secs_f64();
            if span_s > 0.0 {
                round3((measured_frames - 1) as f64 / span_s)
            } else {
                0.0
            }
        }
        _ => {
            let first_ms = cached_steps
                .get(warmup_frames)
                .map(|s| s.enc_ms)
                .unwrap_or(0.0);
            if first_ms > 0.0 {
                round3(1000.0 / first_ms)
            } else {
                0.0
            }
        }
    };

    // -------------------------------------------------------------------------
    // Phase 2: Offline uncontended VideoToolbox decode + full quality metrics.
    // -------------------------------------------------------------------------
    let mut decoder = MacVtDecoder::new(profile.format).expect("create MacVtDecoder");
    let mut tex = ImageTexture::default();
    fixtures.dec_rgb.fill(0);
    let mut has_decoded_frame = false;

    let last_warmup_decoded_idx = (0..warmup_frames)
        .rev()
        .find(|&idx| cached_steps[idx].frames.is_some());

    let mut frames_encoded: u32 = 0;
    let mut frames_decoded: u32 = 0;
    let mut frames_dropped_rc: u32 = 0;
    let mut keyframes_emitted: u32 = 0;
    let mut total_encoded_bytes: u64 = 0;
    let mut burst_samples: Vec<(i64, usize)> = Vec::with_capacity(measured_frames);
    let mut frame_kbs: Vec<f64> = Vec::with_capacity(measured_frames);
    let mut encode_ms_samples: Vec<f64> = Vec::with_capacity(measured_frames);
    let mut decode_ms_samples: Vec<f64> = Vec::with_capacity(measured_frames);
    let mut roi_edge_ssim_seq: Vec<f64> = Vec::with_capacity(measured_frames);

    let mut y_psnr_sum = 0.0_f64;
    let mut y_ssim_sum = 0.0_f64;
    let mut roi_edge_ssim_sum = 0.0_f64;
    let mut roi_cb_psnr_sum = 0.0_f64;
    let mut roi_cr_psnr_sum = 0.0_f64;
    let mut roi_pixels_sum: u64 = 0;
    let mut roi_edge_blocks_sum: u64 = 0;

    for (step, cached) in cached_steps.iter().enumerate() {
        let is_warmup = step < warmup_frames;
        let measured_idx = step.saturating_sub(warmup_frames);

        let encoded_bytes = if let Some(ref frames) = cached.frames {
            let bytes: usize = frames.frames.iter().map(|f| f.data.len()).sum();
            let is_key = frames.frames.iter().any(|f| f.key);
            if !is_warmup {
                frames_encoded += 1;
                total_encoded_bytes = total_encoded_bytes.saturating_add(bytes as u64);
                if is_key {
                    keyframes_emitted += 1;
                }
            }

            let dec_t0 = Instant::now();
            let status = decoder.decode(frames, &mut tex);
            let dec_ms = dec_t0.elapsed().as_secs_f64() * 1000.0;
            assert_eq!(
                status,
                MacVtDecodeStatus::Frame,
                "MacVtDecoder failed on {} step {}: {:?}",
                scenario.id(),
                step,
                status
            );
            assert_eq!(tex.w, width);
            assert_eq!(tex.h, height);

            if !is_warmup || Some(step) == last_warmup_decoded_idx {
                read_bgra_pixelbuffer_to_rgb(tex.texture, width, height, &mut fixtures.dec_rgb);
                has_decoded_frame = true;
            }

            if !is_warmup {
                frames_decoded += 1;
                decode_ms_samples.push(dec_ms);
            }
            bytes
        } else {
            if !is_warmup {
                frames_dropped_rc += 1;
            }
            0
        };

        if !is_warmup {
            assert!(
                has_decoded_frame,
                "first measured frame had no decoded reference on {}",
                scenario.id()
            );
            encode_ms_samples.push(cached.enc_ms);
            burst_samples.push((cached.pts_ms, encoded_bytes));
            frame_kbs.push(encoded_bytes as f64 / 1024.0);

            let (ref_rgb, roi_mask): (&[u8], &[u8]) = match scenario {
                ScenarioKind::StaticDarkIde { .. } => {
                    (&fixtures.dark_ide_0.ref_rgb, &fixtures.dark_ide_0.roi_mask)
                }
                ScenarioKind::ScrollIde { .. } => {
                    let scroll_y = (measured_idx + 1) * SCROLL_STEP_PX;
                    render_dark_ide_frame(
                        width,
                        height,
                        scroll_y,
                        &mut fixtures.scratch_ref_rgb,
                        &mut fixtures.scratch_roi_mask,
                    );
                    (&fixtures.scratch_ref_rgb, &fixtures.scratch_roi_mask)
                }
                ScenarioKind::SceneCut { segment_frames } => {
                    if step < segment_frames {
                        (&fixtures.dark_ide_0.ref_rgb, &fixtures.dark_ide_0.roi_mask)
                    } else if step < segment_frames * 2 {
                        (
                            &fixtures.bright_devtools_0.ref_rgb,
                            &fixtures.bright_devtools_0.roi_mask,
                        )
                    } else {
                        (
                            &fixtures.dark_ide_cut2.ref_rgb,
                            &fixtures.dark_ide_cut2.roi_mask,
                        )
                    }
                }
            };

            let q = compute_frame_quality(ref_rgb, &fixtures.dec_rgb, roi_mask, width, height);
            y_psnr_sum += q.y_psnr_db;
            y_ssim_sum += q.y_ssim;
            roi_edge_ssim_sum += q.roi_rgb_edge_ssim;
            roi_cb_psnr_sum += q.roi_cb_psnr_db;
            roi_cr_psnr_sum += q.roi_cr_psnr_db;
            roi_pixels_sum += q.roi_pixels;
            roi_edge_blocks_sum += q.roi_edge_blocks;
            roi_edge_ssim_seq.push(q.roi_rgb_edge_ssim);
        }
    }

    let n = measured_frames.max(1) as f64;
    frame_kbs.sort_by(|a, b| a.total_cmp(b));
    let duration_secs = measured_frames as f64 / profile.fps as f64;
    let avg_bitrate_mbps = if duration_secs > 0.0 {
        round3((total_encoded_bytes as f64 * 8.0) / (duration_secs * 1_000_000.0))
    } else {
        0.0
    };
    let burst_100ms_ratio = compute_burst_100ms_ratio(&burst_samples, target_bitrate_kbps);

    let scene_cut_recovery_frames = match scenario {
        ScenarioKind::SceneCut { segment_frames } => {
            let cut1 = &roi_edge_ssim_seq[segment_frames..segment_frames * 2];
            let cut2 = &roi_edge_ssim_seq[segment_frames * 2..segment_frames * 3];
            compute_scene_cut_recovery(&[cut1, cut2], SCENE_CUT_SSIM_TOLERANCE)
        }
        _ => None,
    };

    let y_psnr_db = round3(y_psnr_sum / n);
    let y_ssim = round4(y_ssim_sum / n);
    let roi_rgb_edge_ssim = round4(roi_edge_ssim_sum / n);
    let roi_cb_psnr_db = round3(roi_cb_psnr_sum / n);
    let roi_cr_psnr_db = round3(roi_cr_psnr_sum / n);
    let encode_ms = summarize_latencies(&encode_ms_samples);
    let decode_ms = summarize_latencies(&decode_ms_samples);

    let report = L2ScenarioReport {
        scenario_id: scenario.id().to_owned(),
        trials: 1,
        frames_total: measured_frames as u32,
        frames_encoded,
        frames_decoded,
        frames_dropped_rc,
        keyframes_emitted,
        roi_pixels_avg: roi_pixels_sum / measured_frames.max(1) as u64,
        roi_edge_blocks_avg: roi_edge_blocks_sum / measured_frames.max(1) as u64,
        achieved_encode_fps,
        y_psnr_db,
        y_ssim,
        roi_rgb_edge_ssim,
        roi_cb_psnr_db,
        roi_cr_psnr_db,
        frame_kb_p50: percentile_sorted(&frame_kbs, 0.50),
        frame_kb_p95: percentile_sorted(&frame_kbs, 0.95),
        frame_kb_max: round3(*frame_kbs.last().unwrap_or(&0.0)),
        avg_bitrate_mbps,
        burst_100ms_ratio,
        scene_cut_recovery_frames,
        trial_dispersion: L2TrialDispersion {
            y_psnr_db: L2MetricRange {
                min: y_psnr_db,
                max: y_psnr_db,
            },
            roi_rgb_edge_ssim: L2MetricRange {
                min: roi_rgb_edge_ssim,
                max: roi_rgb_edge_ssim,
            },
            roi_cb_psnr_db: L2MetricRange {
                min: roi_cb_psnr_db,
                max: roi_cb_psnr_db,
            },
            roi_cr_psnr_db: L2MetricRange {
                min: roi_cr_psnr_db,
                max: roi_cr_psnr_db,
            },
            burst_100ms_ratio: L2MetricRange {
                min: burst_100ms_ratio,
                max: burst_100ms_ratio,
            },
            encode_ms_p50: L2MetricRange {
                min: encode_ms.p50,
                max: encode_ms.p50,
            },
            decode_ms_p50: L2MetricRange {
                min: decode_ms.p50,
                max: decode_ms.p50,
            },
        },
        encode_ms,
        decode_ms,
    };
    (report, target_bitrate_kbps)
}

fn run_profile(
    profile: CodecProfileSpec,
    scenarios: &[ScenarioKind],
    pace_realtime: bool,
    trials: u32,
    fixtures: &mut PreparedL2Fixtures,
) -> L2ProfileReport {
    let trial_count = trials.max(1) as usize;
    let mut per_scenario_trials: BTreeMap<String, Vec<L2ScenarioReport>> = BTreeMap::new();
    let mut target_bitrate_kbps = 0u32;
    let mut run_idx = 0usize;

    for _trial in 0..trial_count {
        for &scenario in scenarios {
            if pace_realtime && run_idx > 0 {
                thread::sleep(Duration::from_millis(150));
            }
            run_idx += 1;
            let (scen_report, actual_kbps) =
                run_scenario(profile, scenario, pace_realtime, fixtures);
            target_bitrate_kbps = actual_kbps;
            per_scenario_trials
                .entry(scen_report.scenario_id.clone())
                .or_default()
                .push(scen_report);
        }
    }

    let mut scenario_map = BTreeMap::new();
    for (scen_id, scen_trials) in per_scenario_trials {
        scenario_map.insert(scen_id, aggregate_scenario_trials(&scen_trials));
    }

    L2ProfileReport {
        profile_id: profile.id.to_owned(),
        config: L2ProfileConfigSnapshot {
            codec: codec_name(profile.format).to_owned(),
            quality: round3(profile.quality as f64),
            max_bitrate_kbps: profile.max_bitrate_kbps,
            target_bitrate_kbps,
            fps: profile.fps,
        },
        scenarios: scenario_map,
    }
}

fn build_report(
    width: usize,
    height: usize,
    fps: u32,
    trials: u32,
    profiles: BTreeMap<String, L2ProfileReport>,
) -> L2BenchmarkReport {
    L2BenchmarkReport {
        schema_version: L2_SCHEMA_VERSION,
        layer: "l2_codec".to_owned(),
        trials,
        resolution: L2Resolution { width, height },
        fps,
        pixel_format: "420v".to_owned(),
        color_matrix: "ITU_R_709_2".to_owned(),
        profiles,
    }
}

fn box_blur_3x3(rgb: &[u8], width: usize, height: usize) -> Vec<u8> {
    let mut out = vec![0u8; rgb.len()];
    for y in 0..height {
        for x in 0..width {
            let mut acc = [0u32; 3];
            let mut cnt = 0u32;
            let y0 = y.saturating_sub(1);
            let y1 = (y + 1).min(height - 1);
            let x0 = x.saturating_sub(1);
            let x1 = (x + 1).min(width - 1);
            for ny in y0..=y1 {
                for nx in x0..=x1 {
                    let off = (ny * width + nx) * 3;
                    acc[0] += rgb[off] as u32;
                    acc[1] += rgb[off + 1] as u32;
                    acc[2] += rgb[off + 2] as u32;
                    cnt += 1;
                }
            }
            let off = (y * width + x) * 3;
            out[off] = (acc[0] / cnt) as u8;
            out[off + 1] = (acc[1] / cnt) as u8;
            out[off + 2] = (acc[2] / cnt) as u8;
        }
    }
    out
}

#[test]
fn l2_metrics_identity_blur_and_420v_chroma_sensitivity() {
    let w = 320usize;
    let h = 200usize;
    let mut ref_rgb = vec![0u8; w * h * 3];
    let mut roi_mask = vec![0u8; w * h];
    render_dark_ide_frame(w, h, 0, &mut ref_rgb, &mut roi_mask);

    // 1. Identity frame checks
    let id_q = compute_frame_quality(&ref_rgb, &ref_rgb, &roi_mask, w, h);
    assert!(id_q.roi_pixels > 1_000, "expected dense ROI text pixels, got {}", id_q.roi_pixels);
    assert!(
        id_q.roi_edge_blocks > 50,
        "expected many 8x8 ROI text edge blocks, got {}",
        id_q.roi_edge_blocks
    );
    assert_eq!(round3(id_q.y_psnr_db), PSNR_MAX_DB);
    assert!(id_q.y_ssim >= 0.9999, "identity y_ssim={}", id_q.y_ssim);
    assert!(
        id_q.roi_rgb_edge_ssim >= 0.9999,
        "identity roi_rgb_edge_ssim={}",
        id_q.roi_rgb_edge_ssim
    );
    assert_eq!(round3(id_q.roi_cb_psnr_db), PSNR_MAX_DB);
    assert_eq!(round3(id_q.roi_cr_psnr_db), PSNR_MAX_DB);

    // 2. 3x3 box blur checks: ROI RGB edge SSIM must drop strongly and more than global Y-SSIM.
    let blurred = box_blur_3x3(&ref_rgb, w, h);
    let blur_q = compute_frame_quality(&ref_rgb, &blurred, &roi_mask, w, h);
    let roi_drop = 1.0 - blur_q.roi_rgb_edge_ssim;
    let global_drop = 1.0 - blur_q.y_ssim;
    assert!(
        roi_drop > 0.05,
        "3x3 blur roi_rgb_edge_ssim drop {roi_drop:.4} must exceed 0.05 (ssim={:.4})",
        blur_q.roi_rgb_edge_ssim
    );
    assert!(
        roi_drop > global_drop,
        "ROI edge SSIM drop ({roi_drop:.4}) must strictly exceed global Y-SSIM drop ({global_drop:.4})"
    );
    assert!(
        PSNR_MAX_DB - blur_q.y_psnr_db > 5.0 && blur_q.y_psnr_db < 40.0,
        "3x3 blur y_psnr_db ({:.3}) must drop > 5 dB",
        blur_q.y_psnr_db
    );

    // 3. Software RGB -> 420v (BT.709 Video Range 2x2 chroma) -> RGB roundtrip sensitivity:
    //    1px colored strokes on Dark IDE must expose chroma half-sampling (< 42 dB).
    let rt_ide = software_rgb_420v_roundtrip(&ref_rgb, w, h);
    let rt_q = compute_frame_quality(&ref_rgb, &rt_ide, &roi_mask, w, h);
    assert!(
        rt_q.roi_cb_psnr_db < 42.0,
        "4:2:0 roundtrip roi_cb_psnr_db ({:.3} dB) must drop < 42 dB on 1px colored code",
        rt_q.roi_cb_psnr_db
    );
    assert!(
        rt_q.roi_cr_psnr_db < 42.0,
        "4:2:0 roundtrip roi_cr_psnr_db ({:.3} dB) must drop < 42 dB on 1px colored code",
        rt_q.roi_cr_psnr_db
    );

    // Flat solid color patches must roundtrip cleanly (> 42 dB) with no matrix mismatch.
    let full_mask = vec![1u8; w * h];
    for (name, color) in [
        ("dark_grey", DARK_BG),
        ("syntax_blue", DARK_BLUE),
        ("syntax_red", DARK_RED),
    ] {
        let mut solid = vec![0u8; w * h * 3];
        for px in solid.chunks_exact_mut(3) {
            px.copy_from_slice(&color);
        }
        let rt_solid = software_rgb_420v_roundtrip(&solid, w, h);
        let sq = compute_frame_quality(&solid, &rt_solid, &full_mask, w, h);
        assert!(
            sq.y_psnr_db > 42.0 && sq.roi_cb_psnr_db > 42.0 && sq.roi_cr_psnr_db > 42.0,
            "solid patch {name} BT.709 420v roundtrip PSNR too low: y={:.2}, cb={:.2}, cr={:.2}",
            sq.y_psnr_db,
            sq.roi_cb_psnr_db,
            sq.roi_cr_psnr_db
        );
    }
}

#[test]
fn l2_burst_100ms_ratio_and_scene_cut_recovery_math() {
    // 1. Verify pts_for_frame yields strictly 6 frames per [t, t + 100) window at 60 fps.
    let pts: Vec<i64> = (0..60).map(pts_for_frame).collect();
    for i in 0..54 {
        let count = pts[i..]
            .iter()
            .take_while(|&&t| t < pts[i] + 100)
            .count();
        assert_eq!(
            count, 6,
            "window [pts[{i}]={}, {}) spanned {count} frames instead of 6",
            pts[i],
            pts[i] + 100
        );
    }

    // 2. Exact burst_100ms_ratio verification (target 12_000 kbps => 150_000 bytes / 100ms).
    let mut frames: Vec<(i64, usize)> = (0..30).map(|i| (pts_for_frame(i), 1_000)).collect();
    for i in 10..16 {
        frames[i].1 = 50_000; // 6 frames = 300_000 bytes => exactly 2.0x budget
    }
    assert_eq!(compute_burst_100ms_ratio(&frames, 12_000), 2.0);
    // Adding 0-byte RC-dropped frame at idx 15 reduces peak window to 250_000 + 1_000 = 251_000.
    frames[15].1 = 0;
    assert_eq!(
        compute_burst_100ms_ratio(&frames, 12_000),
        round3(251_000.0 / 150_000.0)
    );

    // Empty / zero-bitrate safety
    assert_eq!(compute_burst_100ms_ratio(&[], 12_000), 0.0);
    assert_eq!(compute_burst_100ms_ratio(&frames, 0), 0.0);

    // 3. Scene-cut recovery frame math: immediate (0), delayed (k), never-recovered bound (len-1).
    let immediate = [0.986, 0.987, 0.989, 0.990];
    assert_eq!(segment_recovery_frames(&immediate, SCENE_CUT_SSIM_TOLERANCE), 0);

    let delayed = [0.850, 0.910, 0.960, 0.986, 0.988, 0.990, 0.990, 0.990, 0.990, 0.990];
    assert_eq!(segment_recovery_frames(&delayed, SCENE_CUT_SSIM_TOLERANCE), 3);

    let never_until_end = [0.70, 0.72, 0.74, 0.76, 0.78, 0.80, 0.82, 0.84, 0.86, 0.99];
    assert_eq!(
        segment_recovery_frames(&never_until_end, SCENE_CUT_SSIM_TOLERANCE),
        9
    );

    assert_eq!(
        compute_scene_cut_recovery(&[&immediate, &delayed], SCENE_CUT_SSIM_TOLERANCE),
        Some(3)
    );
    assert_eq!(
        compute_scene_cut_recovery(&[&delayed, &never_until_end], SCENE_CUT_SSIM_TOLERANCE),
        Some(9)
    );
    assert_eq!(compute_scene_cut_recovery(&[], SCENE_CUT_SSIM_TOLERANCE), None);
}

#[test]
fn l2_smoke_vt_roundtrip_bt709_consistency_and_sanitized_json() {
    reset_mac_vt_encode_disabled_for_test();
    assert!(
        MacVtEncoder::is_available(CodecFormat::H265),
        "Apple VideoToolbox H.265 hardware encoder must be available on macOS"
    );

    let w = 320usize;
    let h = 200usize;
    let mut bufs = ReusableBuffers::new(w, h);
    let profile = CodecProfileSpec {
        id: "H265_Balanced_12Mbps",
        format: CodecFormat::H265,
        quality: BR_BALANCED,
        max_bitrate_kbps: 12_000,
        fps: CANONICAL_FPS,
    };

    // Part A: Hardware BT.709 Video Range consistency on flat solid colors.
    {
        let (mut enc, _) = create_configured_encoder(profile, w, h);
        let mut dec = MacVtDecoder::new(CodecFormat::H265).expect("create decoder");
        let mut tex = ImageTexture::default();
        let full_mask = vec![1u8; w * h];
        for (idx, (name, color)) in [
            ("dark_grey", DARK_BG),
            ("syntax_blue", DARK_BLUE),
            ("syntax_red", DARK_RED),
        ]
        .into_iter()
        .enumerate()
        {
            for px in bufs.ref_rgb.chunks_exact_mut(3) {
                px.copy_from_slice(&color);
            }
            write_rgb_to_nv12_iosurface(&bufs.ref_rgb, &bufs.surface);
            let vf = enc
                .encode_to_message(
                    EncodeInput::Texture((bufs.surface.as_raw(), 0)),
                    pts_for_frame(idx),
                )
                .expect("encode solid color");
            let frames = extract_encoded_frames_opt(&vf).expect("solid color encoded frames");
            assert_eq!(dec.decode(frames, &mut tex), MacVtDecodeStatus::Frame);
            read_bgra_pixelbuffer_to_rgb(tex.texture, w, h, &mut bufs.dec_rgb);
            let q = compute_frame_quality(&bufs.ref_rgb, &bufs.dec_rgb, &full_mask, w, h);
            assert!(
                q.y_psnr_db > 38.0 && q.roi_cb_psnr_db > 38.0 && q.roi_cr_psnr_db > 38.0,
                "VT HW BT.709 roundtrip mismatch on {name}: y={:.2} dB, cb={:.2} dB, cr={:.2} dB",
                q.y_psnr_db,
                q.roi_cb_psnr_db,
                q.roi_cr_psnr_db
            );
        }
    }

    // Part B: Compact end-to-end smoke run across all 3 scenarios + JSON sanitization check.
    let smoke_scenarios = [
        ScenarioKind::StaticDarkIde { frames: 6 },
        ScenarioKind::ScrollIde {
            warmup_frames: 4,
            scroll_frames: 12,
        },
        ScenarioKind::SceneCut { segment_frames: 4 },
    ];
    let mut fixtures = PreparedL2Fixtures::new(w, h, 12);
    let prof_report = run_profile(profile, &smoke_scenarios, false, 1, &mut fixtures);
    assert_eq!(prof_report.scenarios.len(), 3);
    assert!(prof_report.config.target_bitrate_kbps > 0);

    for (scen_id, s) in &prof_report.scenarios {
        assert_eq!(s.trials, 1, "{scen_id} trials");
        assert!(s.frames_total > 0, "{scen_id} frames_total");
        assert!(s.frames_encoded > 0, "{scen_id} frames_encoded");
        assert!(s.frames_decoded > 0, "{scen_id} frames_decoded");
        assert!(s.roi_pixels_avg > 0, "{scen_id} roi_pixels_avg");
        assert!(s.roi_edge_blocks_avg > 0, "{scen_id} roi_edge_blocks_avg");
        assert!(
            s.achieved_encode_fps.is_finite() && s.achieved_encode_fps > 0.0,
            "{scen_id} achieved_encode_fps={}",
            s.achieved_encode_fps
        );
        assert!(s.y_psnr_db.is_finite() && s.y_psnr_db > 15.0, "{scen_id} y_psnr_db={}", s.y_psnr_db);
        assert!(s.y_ssim.is_finite() && s.y_ssim > 0.5 && s.y_ssim <= 1.0, "{scen_id} y_ssim={}", s.y_ssim);
        assert!(
            s.roi_rgb_edge_ssim.is_finite()
                && s.roi_rgb_edge_ssim > 0.3
                && s.roi_rgb_edge_ssim <= 1.0,
            "{scen_id} roi_rgb_edge_ssim={}",
            s.roi_rgb_edge_ssim
        );
        assert!(s.roi_cb_psnr_db.is_finite() && s.roi_cb_psnr_db > 15.0);
        assert!(s.roi_cr_psnr_db.is_finite() && s.roi_cr_psnr_db > 15.0);
        assert!(s.frame_kb_p50 <= s.frame_kb_p95 && s.frame_kb_p95 <= s.frame_kb_max);
        assert!(s.avg_bitrate_mbps.is_finite() && s.avg_bitrate_mbps > 0.0);
        assert!(s.burst_100ms_ratio.is_finite() && s.burst_100ms_ratio >= 0.0);
        assert_eq!(s.trial_dispersion.y_psnr_db.min, s.y_psnr_db);
        assert_eq!(s.trial_dispersion.y_psnr_db.max, s.y_psnr_db);
        assert_eq!(s.trial_dispersion.roi_rgb_edge_ssim.min, s.roi_rgb_edge_ssim);
        assert_eq!(s.trial_dispersion.roi_rgb_edge_ssim.max, s.roi_rgb_edge_ssim);
        assert!(
            s.encode_ms.p50 <= s.encode_ms.p95
                && s.encode_ms.p95 <= s.encode_ms.p99
                && s.encode_ms.p99 <= s.encode_ms.max
        );
        assert!(
            s.decode_ms.p50 <= s.decode_ms.p95
                && s.decode_ms.p95 <= s.decode_ms.p99
                && s.decode_ms.p99 <= s.decode_ms.max
        );
        if scen_id == "S2_SceneCut" {
            let rec = s
                .scene_cut_recovery_frames
                .expect("S2_SceneCut must report scene_cut_recovery_frames");
            assert!(rec < 4, "recovery offset {rec} out of bounds for 4-frame segment");
        } else {
            assert_eq!(s.scene_cut_recovery_frames, None);
        }
    }

    let mut profiles_map = BTreeMap::new();
    profiles_map.insert(prof_report.profile_id.clone(), prof_report);
    let report = build_report(w, h, CANONICAL_FPS, 1, profiles_map);

    let json = serde_json::to_string_pretty(&report).expect("serialize L2 JSON");
    let decoded: L2BenchmarkReport = serde_json::from_str(&json).expect("deserialize L2 JSON");
    assert_eq!(decoded, report);
    assert_eq!(decoded.schema_version, 1);
    assert_eq!(decoded.layer, "l2_codec");
    assert_eq!(decoded.trials, 1);
    assert_eq!(decoded.pixel_format, "420v");
    assert_eq!(decoded.color_matrix, "ITU_R_709_2");

    for forbidden in ["/Users/", "/home/", "@", "192.168.", "172.", "10.0."] {
        assert!(
            !json.contains(forbidden),
            "sanitized L2 JSON must not contain {forbidden:?}"
        );
    }
}

#[test]
fn l2_scroll_strip_bit_exact_nv12_across_geometries() {
    let scroll_offsets = [0usize, 24, 48, 240];
    let max_scroll = *scroll_offsets.last().unwrap_or(&240);

    // Covers: no sidebar/inspector (320x200), sidebar+inspector with odd body_top (640x360),
    // odd content_top (1280x720), and canonical Retina with odd body_top (2560x1600).
    for (w, h, pad) in [
        (320usize, 200usize, 0usize),
        (640, 360, 64),
        (1280, 720, 64),
        (2560, 1600, 0),
    ] {
        let strip = ScrollIdeStrip::new(w, h, max_scroll);
        let y_stride = w + pad;
        let uv_stride = w + pad;

        let mut strip_y = vec![0xA5u8; y_stride * h];
        let mut strip_uv = vec![0x5Au8; uv_stride * (h / 2)];
        strip.write_base_to_nv12_planes(&mut strip_y, y_stride, &mut strip_uv, uv_stride);

        let mut ref_rgb = vec![0u8; w * h * 3];
        let mut ref_roi = vec![0u8; w * h];
        let mut ref_y = vec![0xA5u8; y_stride * h];
        let mut ref_uv = vec![0x5Au8; uv_stride * (h / 2)];

        for &scroll_y in &scroll_offsets {
            strip.write_scroll_delta_to_nv12_planes(
                scroll_y,
                &mut strip_y,
                y_stride,
                &mut strip_uv,
                uv_stride,
            );
            render_dark_ide_frame(w, h, scroll_y, &mut ref_rgb, &mut ref_roi);
            write_rgb_to_nv12_planes(
                &ref_rgb,
                w,
                h,
                &mut ref_y,
                y_stride,
                &mut ref_uv,
                uv_stride,
            );

            assert_eq!(
                strip_y, ref_y,
                "Y-plane mismatch for {w}x{h} (pad={pad}) at scroll_y={scroll_y}"
            );
            assert_eq!(
                strip_uv, ref_uv,
                "UV-plane mismatch for {w}x{h} (pad={pad}) at scroll_y={scroll_y}"
            );
        }
    }
}

#[test]
fn l2_aggregate_scenario_trials_median_and_dispersion() {
    let make_trial = |y_psnr: f64,
                      y_ssim: f64,
                      roi_ssim: f64,
                      cb: f64,
                      cr: f64,
                      burst: f64,
                      enc_p50: f64,
                      dec_p50: f64,
                      fps: f64,
                      rec: Option<u32>| {
        L2ScenarioReport {
            scenario_id: "S1_ScrollIde".to_owned(),
            trials: 1,
            frames_total: 120,
            frames_encoded: 120,
            frames_decoded: 120,
            frames_dropped_rc: 0,
            keyframes_emitted: 1,
            roi_pixels_avg: 500_000,
            roi_edge_blocks_avg: 25_000,
            achieved_encode_fps: fps,
            y_psnr_db: y_psnr,
            y_ssim,
            roi_rgb_edge_ssim: roi_ssim,
            roi_cb_psnr_db: cb,
            roi_cr_psnr_db: cr,
            frame_kb_p50: 18.0,
            frame_kb_p95: 32.0,
            frame_kb_max: 80.0,
            avg_bitrate_mbps: 11.2,
            burst_100ms_ratio: burst,
            scene_cut_recovery_frames: rec,
            encode_ms: L2LatencySummary {
                p50: enc_p50,
                p95: enc_p50 + 2.0,
                p99: enc_p50 + 3.0,
                max: enc_p50 + 5.0,
            },
            decode_ms: L2LatencySummary {
                p50: dec_p50,
                p95: dec_p50 + 1.0,
                p99: dec_p50 + 1.5,
                max: dec_p50 + 2.5,
            },
            trial_dispersion: L2TrialDispersion {
                y_psnr_db: L2MetricRange {
                    min: y_psnr,
                    max: y_psnr,
                },
                roi_rgb_edge_ssim: L2MetricRange {
                    min: roi_ssim,
                    max: roi_ssim,
                },
                roi_cb_psnr_db: L2MetricRange { min: cb, max: cb },
                roi_cr_psnr_db: L2MetricRange { min: cr, max: cr },
                burst_100ms_ratio: L2MetricRange {
                    min: burst,
                    max: burst,
                },
                encode_ms_p50: L2MetricRange {
                    min: enc_p50,
                    max: enc_p50,
                },
                decode_ms_p50: L2MetricRange {
                    min: dec_p50,
                    max: dec_p50,
                },
            },
        }
    };

    // Odd trial count (3 trials)
    let t0 = make_trial(38.1, 0.9901, 0.9412, 34.0, 33.5, 0.95, 3.1, 2.2, 59.8, Some(1));
    let t1 = make_trial(43.5, 0.9950, 0.9720, 37.2, 36.8, 1.45, 4.9, 2.6, 60.1, Some(3));
    let t2 = make_trial(38.4, 0.9912, 0.9435, 34.4, 33.9, 1.02, 3.3, 2.3, 60.0, Some(2));
    let agg3 = aggregate_scenario_trials(&[t0.clone(), t1.clone(), t2.clone()]);
    assert_eq!(agg3.trials, 3);
    assert_eq!(agg3.y_psnr_db, 38.4);
    assert_eq!(agg3.y_ssim, 0.9912);
    assert_eq!(agg3.roi_rgb_edge_ssim, 0.9435);
    assert_eq!(agg3.roi_cb_psnr_db, 34.4);
    assert_eq!(agg3.roi_cr_psnr_db, 33.9);
    assert_eq!(agg3.burst_100ms_ratio, 1.02);
    assert_eq!(agg3.achieved_encode_fps, 60.0);
    assert_eq!(agg3.encode_ms.p50, 3.3);
    assert_eq!(agg3.decode_ms.p50, 2.3);
    assert_eq!(agg3.scene_cut_recovery_frames, Some(2));
    assert_eq!(
        agg3.trial_dispersion,
        L2TrialDispersion {
            y_psnr_db: L2MetricRange {
                min: 38.1,
                max: 43.5
            },
            roi_rgb_edge_ssim: L2MetricRange {
                min: 0.9412,
                max: 0.9720
            },
            roi_cb_psnr_db: L2MetricRange {
                min: 34.0,
                max: 37.2
            },
            roi_cr_psnr_db: L2MetricRange {
                min: 33.5,
                max: 36.8
            },
            burst_100ms_ratio: L2MetricRange {
                min: 0.95,
                max: 1.45
            },
            encode_ms_p50: L2MetricRange { min: 3.1, max: 4.9 },
            decode_ms_p50: L2MetricRange { min: 2.2, max: 2.6 },
        }
    );

    // Even trial count (4 trials)
    let t3 = make_trial(38.6, 0.9916, 0.9455, 34.8, 34.1, 1.08, 3.5, 2.5, 60.2, Some(4));
    let agg4 = aggregate_scenario_trials(&[t0.clone(), t1, t2.clone(), t3]);
    assert_eq!(agg4.trials, 4);
    assert_eq!(agg4.y_psnr_db, 38.5);
    assert_eq!(agg4.y_ssim, 0.9914);
    assert_eq!(agg4.roi_rgb_edge_ssim, 0.9445);
    assert_eq!(agg4.burst_100ms_ratio, 1.05);
    assert_eq!(agg4.encode_ms.p50, 3.4);
    assert_eq!(agg4.decode_ms.p50, 2.4);
    assert_eq!(agg4.scene_cut_recovery_frames, Some(2));

    // Optional recovery frames fail closed if any trial is None
    let t_none = make_trial(38.2, 0.9905, 0.9420, 34.1, 33.6, 0.98, 3.2, 2.2, 59.9, None);
    let agg_none = aggregate_scenario_trials(&[t0, t_none, t2]);
    assert_eq!(agg_none.scene_cut_recovery_frames, None);
}

#[test]
#[ignore = "full L2 IDE codec quality & speed anti-regression benchmark; run with --release -- --ignored --nocapture"]
fn bench_l2_codec_all_profiles() {
    reset_mac_vt_encode_disabled_for_test();

    let trials = parse_bench_trials();
    let filter: Option<Vec<String>> = std::env::var("VR_BENCH_PROFILES")
        .ok()
        .map(|raw| {
            raw.split(',')
                .map(|s| s.trim().to_owned())
                .filter(|s| !s.is_empty())
                .collect::<Vec<_>>()
        })
        .filter(|v| !v.is_empty());

    let scenarios = canonical_scenarios();
    warmup_vt_xpc_daemon();
    let mut fixtures =
        PreparedL2Fixtures::new(CANONICAL_WIDTH, CANONICAL_HEIGHT, S1_SCROLL_FRAMES);
    let mut results = BTreeMap::new();

    println!(
        "\n=== VibeRemote L2 IDE Codec Quality & Speed Benchmark ({}x{} @ {}fps, 420v, ITU_R_709_2, trials={}) ===",
        CANONICAL_WIDTH, CANONICAL_HEIGHT, CANONICAL_FPS, trials
    );
    println!(
        "{:<22} {:<17} {:>6} {:>6} {:>7} {:>7} {:>7} {:>7} {:>7} {:>7} {:>6} {:>6} {:>7} {:>7} {:>4}",
        "Profile",
        "Scenario",
        "TgtMb",
        "EncFps",
        "Y-PSNR",
        "Y-SSIM",
        "ROI-SS",
        "CbPSNR",
        "CrPSNR",
        "F95KB",
        "Burst",
        "AvgMb",
        "EncP95",
        "DecP95",
        "Rec"
    );

    let mut max_psnr_span = 0.0_f64;
    let mut max_roi_span = 0.0_f64;
    let mut dispersion_warnings: Vec<String> = Vec::new();

    for profile in canonical_profiles() {
        if let Some(ref allow) = filter {
            if !allow.iter().any(|id| id == profile.id) {
                continue;
            }
        }
        assert!(
            MacVtEncoder::is_available(profile.format),
            "VideoToolbox HW encoder unavailable for {:?}",
            profile.format
        );

        if !results.is_empty() {
            thread::sleep(Duration::from_millis(150));
        }
        let prof_report = run_profile(profile, &scenarios, true, trials, &mut fixtures);
        let tgt_mbps = prof_report.config.target_bitrate_kbps as f64 / 1000.0;
        for scen in prof_report.scenarios.values() {
            let rec_str = scen
                .scene_cut_recovery_frames
                .map_or_else(|| "-".to_owned(), |k| format!("{k}"));
            println!(
                "{:<22} {:<17} {:>6.2} {:>6.2} {:>7.2} {:>7.4} {:>7.4} {:>7.2} {:>7.2} {:>7.1} {:>6.2} {:>6.2} {:>7.2} {:>7.2} {:>4}",
                prof_report.profile_id,
                scen.scenario_id,
                tgt_mbps,
                scen.achieved_encode_fps,
                scen.y_psnr_db,
                scen.y_ssim,
                scen.roi_rgb_edge_ssim,
                scen.roi_cb_psnr_db,
                scen.roi_cr_psnr_db,
                scen.frame_kb_p95,
                scen.burst_100ms_ratio,
                scen.avg_bitrate_mbps,
                scen.encode_ms.p95,
                scen.decode_ms.p95,
                rec_str,
            );
            let psnr_span =
                scen.trial_dispersion.y_psnr_db.max - scen.trial_dispersion.y_psnr_db.min;
            let roi_span = scen.trial_dispersion.roi_rgb_edge_ssim.max
                - scen.trial_dispersion.roi_rgb_edge_ssim.min;
            if psnr_span > max_psnr_span {
                max_psnr_span = psnr_span;
            }
            if roi_span > max_roi_span {
                max_roi_span = roi_span;
            }
            if psnr_span > DISPERSION_WARN_PSNR_DB || roi_span > DISPERSION_WARN_ROI_SSIM {
                dispersion_warnings.push(format!(
                    "[DISPERSION WARN] {} / {}: Y-PSNR [{:.2}..{:.2}] (d={:.2} dB), ROI-SSIM [{:.4}..{:.4}] (d={:.4}), Burst [{:.2}..{:.2}]",
                    prof_report.profile_id,
                    scen.scenario_id,
                    scen.trial_dispersion.y_psnr_db.min,
                    scen.trial_dispersion.y_psnr_db.max,
                    psnr_span,
                    scen.trial_dispersion.roi_rgb_edge_ssim.min,
                    scen.trial_dispersion.roi_rgb_edge_ssim.max,
                    roi_span,
                    scen.trial_dispersion.burst_100ms_ratio.min,
                    scen.trial_dispersion.burst_100ms_ratio.max,
                ));
            }
        }
        results.insert(prof_report.profile_id.clone(), prof_report);
    }

    assert!(
        !results.is_empty(),
        "VR_BENCH_PROFILES matched zero canonical profiles"
    );

    if !dispersion_warnings.is_empty() {
        println!();
        for w in &dispersion_warnings {
            println!("{w}");
        }
    } else if trials > 1 {
        println!(
            "\n[DISPERSION OK] All scenarios within <= {:.2} dB Y-PSNR and <= {:.4} ROI-SSIM across {} trials (max dY-PSNR={:.2} dB, max dROI-SSIM={:.4}).",
            DISPERSION_WARN_PSNR_DB,
            DISPERSION_WARN_ROI_SSIM,
            trials,
            max_psnr_span,
            max_roi_span,
        );
    }

    let full_report = build_report(
        CANONICAL_WIDTH,
        CANONICAL_HEIGHT,
        CANONICAL_FPS,
        trials,
        results,
    );
    let json = serde_json::to_string_pretty(&full_report).expect("serialize L2 report");

    if let Ok(out_path) = std::env::var("VR_BENCH_OUT") {
        let trimmed = out_path.trim();
        if !trimmed.is_empty() {
            let path = Path::new(trimmed);
            if let Some(parent) = path.parent() {
                if !parent.as_os_str().is_empty() {
                    fs::create_dir_all(parent).expect("create VR_BENCH_OUT parent dir");
                }
            }
            fs::write(path, &json).expect("write VR_BENCH_OUT json");
            println!("\nWrote L2 benchmark JSON ({} bytes).", json.len());
        }
    }
}

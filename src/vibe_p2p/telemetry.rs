use base::message_proto::{video_frame, TestDelay, VideoFrame};
use std::{
    sync::Mutex,
    time::{Duration, Instant},
};

pub const MAX_TELEMETRY_DISPLAYS: usize = 16;
pub const SERVER_STAGE_MAX_AGE: Duration = Duration::from_secs(3);

const STATIC_IDLE_PTS_MIN_MS: u64 = 1_000;
const STATIC_IDLE_JITTER_ALLOWANCE_MS: u64 = 100;
const HITCH_GT50MS_US: u32 = 50_000;
const HITCH_GT150MS_US: u32 = 150_000;

const CV_FOURCC_420V: u32 = u32::from_be_bytes(*b"420v");
const CV_FOURCC_420F: u32 = u32::from_be_bytes(*b"420f");

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RenderPipelineKind {
    MetalNv12P3,
    MetalBgraP3,
    FlutterTextureBgra,
    PixelBuffer,
}

impl RenderPipelineKind {
    #[inline]
    pub const fn as_code(self) -> &'static str {
        match self {
            RenderPipelineKind::MetalNv12P3 => "metal_nv12_p3",
            RenderPipelineKind::MetalBgraP3 => "metal_bgra_p3",
            RenderPipelineKind::FlutterTextureBgra => "flutter_texture_bgra",
            RenderPipelineKind::PixelBuffer => "pixel_buffer",
        }
    }
}

#[inline]
pub const fn classify_render_pipeline(
    pixelbuffer: bool,
    native_metal: bool,
    cv_pixel_format: u32,
) -> RenderPipelineKind {
    if pixelbuffer {
        RenderPipelineKind::PixelBuffer
    } else if native_metal {
        if cv_pixel_format == CV_FOURCC_420V || cv_pixel_format == CV_FOURCC_420F {
            RenderPipelineKind::MetalNv12P3
        } else {
            RenderPipelineKind::MetalBgraP3
        }
    } else {
        RenderPipelineKind::FlutterTextureBgra
    }
}

#[inline]
pub fn us_to_ms_f32(us: u32) -> f32 {
    (us as f32) / 1000.0
}

#[inline]
pub fn duration_to_us(d: Duration) -> u32 {
    d.as_micros().min(u32::MAX as u128) as u32
}

#[inline]
fn nearest_rank_percentile(sorted: &[u32], percentile: usize) -> u32 {
    let n = sorted.len();
    let rank = n
        .saturating_mul(percentile)
        .saturating_add(99)
        / 100;
    let idx = rank.saturating_sub(1).min(n - 1);
    sorted[idx]
}

#[derive(Clone, Debug)]
pub struct StageRing<const N: usize = 128> {
    buf: [u32; N],
    head: usize,
    len: usize,
}

impl<const N: usize> Default for StageRing<N> {
    fn default() -> Self {
        Self::new()
    }
}

impl<const N: usize> StageRing<N> {
    pub const fn new() -> Self {
        Self {
            buf: [0u32; N],
            head: 0,
            len: 0,
        }
    }

    #[inline]
    pub fn push_us(&mut self, us: u32) {
        if N == 0 {
            return;
        }
        self.buf[self.head] = us;
        self.head = (self.head + 1) % N;
        if self.len < N {
            self.len += 1;
        }
    }

    #[inline]
    pub fn push_duration(&mut self, d: Duration) {
        self.push_us(duration_to_us(d));
    }

    #[inline]
    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    #[allow(dead_code)]
    #[inline]
    pub fn len(&self) -> usize {
        self.len
    }

    #[inline]
    pub fn clear(&mut self) {
        self.head = 0;
        self.len = 0;
    }

    fn sorted_scratch(&self) -> ([u32; N], usize) {
        let mut scratch = [0u32; N];
        let n = self.len;
        if n > 0 {
            scratch[..n].copy_from_slice(&self.buf[..n]);
            scratch[..n].sort_unstable();
        }
        (scratch, n)
    }

    pub fn summary_p50_p95_us(&self) -> Option<(u32, u32)> {
        if self.len == 0 {
            return None;
        }
        let (scratch, n) = self.sorted_scratch();
        let s = &scratch[..n];
        Some((
            nearest_rank_percentile(s, 50),
            nearest_rank_percentile(s, 95),
        ))
    }

    pub fn take_p50_p95_us(&mut self) -> Option<(u32, u32)> {
        let out = self.summary_p50_p95_us();
        self.clear();
        out
    }

    pub fn take_p50_p95_p99_max_us(&mut self) -> Option<(u32, u32, u32, u32)> {
        if self.len == 0 {
            return None;
        }
        let (scratch, n) = self.sorted_scratch();
        let s = &scratch[..n];
        let out = (
            nearest_rank_percentile(s, 50),
            nearest_rank_percentile(s, 95),
            nearest_rank_percentile(s, 99),
            s[n - 1],
        );
        self.clear();
        Some(out)
    }
}

#[derive(Clone, Copy, Debug)]
pub struct ServerDisplayStageSummary {
    pub capture_wait_p50_us: Option<u32>,
    pub capture_wait_p95_us: Option<u32>,
    pub encode_p50_us: Option<u32>,
    pub encode_p95_us: Option<u32>,
    pub published_at: Instant,
}

static SERVER_DISPLAY_STAGES: Mutex<[Option<ServerDisplayStageSummary>; MAX_TELEMETRY_DISPLAYS]> =
    Mutex::new([None; MAX_TELEMETRY_DISPLAYS]);

pub fn publish_server_display_stages(display: usize, summary: ServerDisplayStageSummary) {
    if display >= MAX_TELEMETRY_DISPLAYS {
        return;
    }
    let mut slots = SERVER_DISPLAY_STAGES
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    slots[display] = Some(summary);
}

pub fn get_fresh_server_display_stages(
    display: usize,
    max_age: Duration,
) -> Option<ServerDisplayStageSummary> {
    get_fresh_server_display_stages_at(display, max_age, Instant::now())
}

fn get_fresh_server_display_stages_at(
    display: usize,
    max_age: Duration,
    now: Instant,
) -> Option<ServerDisplayStageSummary> {
    if display >= MAX_TELEMETRY_DISPLAYS {
        return None;
    }
    let slots = SERVER_DISPLAY_STAGES
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let summary = slots[display]?;
    if now.saturating_duration_since(summary.published_at) <= max_age {
        Some(summary)
    } else {
        None
    }
}

pub fn attach_server_stages_to_test_delay(
    t: &mut TestDelay,
    display_stages: Option<ServerDisplayStageSummary>,
    tx_queue: Option<(u32, u32)>,
) {
    if let Some(stages) = display_stages {
        t.capture_wait_p50_us = stages.capture_wait_p50_us;
        t.capture_wait_p95_us = stages.capture_wait_p95_us;
        t.encode_p50_us = stages.encode_p50_us;
        t.encode_p95_us = stages.encode_p95_us;
    }
    if let Some((p50, p95)) = tx_queue {
        t.tx_queue_p50_us = Some(p50);
        t.tx_queue_p95_us = Some(p95);
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ServerStagesMs {
    pub capture_wait_p50_ms: Option<f32>,
    pub capture_wait_p95_ms: Option<f32>,
    pub encode_p50_ms: Option<f32>,
    pub encode_p95_ms: Option<f32>,
    pub tx_queue_p50_ms: Option<f32>,
    pub tx_queue_p95_ms: Option<f32>,
}

pub fn extract_server_stages_from_test_delay(t: &TestDelay) -> Option<ServerStagesMs> {
    if t.capture_wait_p50_us.is_none()
        && t.capture_wait_p95_us.is_none()
        && t.encode_p50_us.is_none()
        && t.encode_p95_us.is_none()
        && t.tx_queue_p50_us.is_none()
        && t.tx_queue_p95_us.is_none()
    {
        return None;
    }
    Some(ServerStagesMs {
        capture_wait_p50_ms: t.capture_wait_p50_us.map(us_to_ms_f32),
        capture_wait_p95_ms: t.capture_wait_p95_us.map(us_to_ms_f32),
        encode_p50_ms: t.encode_p50_us.map(us_to_ms_f32),
        encode_p95_ms: t.encode_p95_us.map(us_to_ms_f32),
        tx_queue_p50_ms: t.tx_queue_p50_us.map(us_to_ms_f32),
        tx_queue_p95_ms: t.tx_queue_p95_us.map(us_to_ms_f32),
    })
}

pub fn clear_server_stages_on_test_delay(t: &mut TestDelay) {
    t.capture_wait_p50_us = None;
    t.capture_wait_p95_us = None;
    t.encode_p50_us = None;
    t.encode_p95_us = None;
    t.tx_queue_p50_us = None;
    t.tx_queue_p95_us = None;
}

pub fn extract_video_frame_pts_ms(vf: &VideoFrame) -> Option<i64> {
    use video_frame::Union::*;
    match &vf.union {
        Some(Vp8s(f)) | Some(Vp9s(f)) | Some(Av1s(f)) | Some(H264s(f)) | Some(H265s(f)) => {
            f.frames.first().map(|e| e.pts).filter(|&pts| pts > 0)
        }
        _ => None,
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ClientVideoIntervalSnapshot {
    pub decode_p50_us: Option<u32>,
    pub decode_p95_us: Option<u32>,
    pub render_interval_p50_us: Option<u32>,
    pub render_interval_p95_us: Option<u32>,
    pub render_interval_p99_us: Option<u32>,
    pub render_interval_max_us: Option<u32>,
    pub render_frames: u32,
    pub hitch_gt50ms: u32,
    pub hitch_gt150ms: u32,
    pub dropped_frames: u32,
    pub idr_frames: u32,
    pub render_pipeline: Option<RenderPipelineKind>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ClientVideoAggregatedTelemetry {
    pub decode_p50_ms: Option<f32>,
    pub decode_p95_ms: Option<f32>,
    pub render_interval_p50_ms: Option<f32>,
    pub render_interval_p95_ms: Option<f32>,
    pub render_interval_p99_ms: Option<f32>,
    pub render_interval_max_ms: Option<f32>,
    pub render_frames: Option<u32>,
    pub render_hitch_gt50ms: Option<u32>,
    pub render_hitch_gt150ms: Option<u32>,
    pub dropped_frames: Option<u32>,
    pub idr_frames: Option<u32>,
    pub render_pipeline: Option<RenderPipelineKind>,
}

#[derive(Debug, Default)]
pub struct ClientVideoTelemetryWindow {
    decode_ring: StageRing<128>,
    render_interval_ring: StageRing<128>,
    last_render_at: Option<Instant>,
    last_pts_ms: Option<i64>,
    last_render_pipeline: Option<RenderPipelineKind>,
    render_frames: u32,
    hitch_gt50ms: u32,
    hitch_gt150ms: u32,
    dropped_frames: u32,
    idr_frames: u32,
}

impl ClientVideoTelemetryWindow {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn record_decoded_frame(
        &mut self,
        decode_us: u32,
        rendered_at: Instant,
        pts_ms: Option<i64>,
        is_keyframe: bool,
    ) {
        self.decode_ring.push_us(decode_us);
        self.render_frames = self.render_frames.saturating_add(1);
        if is_keyframe {
            self.idr_frames = self.idr_frames.saturating_add(1);
        }
        if let Some(prev) = self.last_render_at {
            let dt = rendered_at.saturating_duration_since(prev);
            let dt_us_u64 = dt.as_micros().min(u64::MAX as u128) as u64;
            let pts_dt_ms = match (self.last_pts_ms, pts_ms) {
                (Some(prev_pts), Some(cur_pts)) if cur_pts > prev_pts => {
                    Some((cur_pts - prev_pts) as u64)
                }
                _ => None,
            };
            let interval_to_record_us = match (!is_keyframe, pts_dt_ms) {
                // Non-keyframe after >= 1s screen idle: `pts_dt` is static wait time,
                // not render freeze. Record only excess pipeline lag above allowance.
                (true, Some(pts_dt)) if pts_dt >= STATIC_IDLE_PTS_MIN_MS => {
                    let excess_us = dt_us_u64.saturating_sub(pts_dt.saturating_mul(1_000));
                    if excess_us > STATIC_IDLE_JITTER_ALLOWANCE_MS.saturating_mul(1_000) {
                        Some(excess_us.min(u32::MAX as u64) as u32)
                    } else {
                        None
                    }
                }
                _ => Some(dt_us_u64.min(u32::MAX as u64) as u32),
            };
            if let Some(recorded_us) = interval_to_record_us {
                self.render_interval_ring.push_us(recorded_us);
                if recorded_us > HITCH_GT50MS_US {
                    self.hitch_gt50ms = self.hitch_gt50ms.saturating_add(1);
                }
                if recorded_us > HITCH_GT150MS_US {
                    self.hitch_gt150ms = self.hitch_gt150ms.saturating_add(1);
                }
            }
        }
        self.last_render_at = Some(rendered_at);
        self.last_pts_ms = pts_ms;
    }

    pub fn record_dropped_frame(&mut self, count: u32) {
        self.dropped_frames = self.dropped_frames.saturating_add(count);
    }

    #[inline]
    pub fn record_render_pipeline(&mut self, pipeline: RenderPipelineKind) {
        self.last_render_pipeline = Some(pipeline);
    }

    pub fn drain_interval(&mut self) -> ClientVideoIntervalSnapshot {
        let decode = self.decode_ring.take_p50_p95_us();
        let render_interval = self.render_interval_ring.take_p50_p95_p99_max_us();
        let snap = ClientVideoIntervalSnapshot {
            decode_p50_us: decode.map(|(p50, _)| p50),
            decode_p95_us: decode.map(|(_, p95)| p95),
            render_interval_p50_us: render_interval.map(|(p50, _, _, _)| p50),
            render_interval_p95_us: render_interval.map(|(_, p95, _, _)| p95),
            render_interval_p99_us: render_interval.map(|(_, _, p99, _)| p99),
            render_interval_max_us: render_interval.map(|(_, _, _, max)| max),
            render_frames: self.render_frames,
            hitch_gt50ms: self.hitch_gt50ms,
            hitch_gt150ms: self.hitch_gt150ms,
            dropped_frames: self.dropped_frames,
            idr_frames: self.idr_frames,
            render_pipeline: self.last_render_pipeline,
        };
        self.render_frames = 0;
        self.hitch_gt50ms = 0;
        self.hitch_gt150ms = 0;
        self.dropped_frames = 0;
        self.idr_frames = 0;
        snap
    }
}

pub fn aggregate_client_video_snapshots(
    snapshots: &[ClientVideoIntervalSnapshot],
) -> ClientVideoAggregatedTelemetry {
    if snapshots.is_empty() {
        return ClientVideoAggregatedTelemetry::default();
    }

    let mut decode_p50s = [0u32; MAX_TELEMETRY_DISPLAYS];
    let mut decode_p50_len = 0usize;
    let mut decode_p95_max: Option<u32> = None;

    let mut render_p50s = [0u32; MAX_TELEMETRY_DISPLAYS];
    let mut render_p50_len = 0usize;
    let mut render_p95_max: Option<u32> = None;
    let mut render_p99_max: Option<u32> = None;
    let mut render_max_max: Option<u32> = None;

    let mut render_frames = 0u32;
    let mut hitch_gt50ms = 0u32;
    let mut hitch_gt150ms = 0u32;
    let mut dropped_frames = 0u32;
    let mut idr_frames = 0u32;
    let mut active_pipeline: Option<RenderPipelineKind> = None;
    let mut fallback_pipeline: Option<RenderPipelineKind> = None;

    for snap in snapshots {
        if let Some(p) = snap.render_pipeline {
            if fallback_pipeline.is_none() {
                fallback_pipeline = Some(p);
            }
            if snap.render_frames > 0 && active_pipeline.is_none() {
                active_pipeline = Some(p);
            }
        }
        if let Some(v) = snap.decode_p50_us {
            if decode_p50_len < MAX_TELEMETRY_DISPLAYS {
                decode_p50s[decode_p50_len] = v;
                decode_p50_len += 1;
            }
        }
        if let Some(v) = snap.decode_p95_us {
            decode_p95_max = Some(decode_p95_max.map_or(v, |cur| cur.max(v)));
        }
        if let Some(v) = snap.render_interval_p50_us {
            if render_p50_len < MAX_TELEMETRY_DISPLAYS {
                render_p50s[render_p50_len] = v;
                render_p50_len += 1;
            }
        }
        if let Some(v) = snap.render_interval_p95_us {
            render_p95_max = Some(render_p95_max.map_or(v, |cur| cur.max(v)));
        }
        if let Some(v) = snap.render_interval_p99_us {
            render_p99_max = Some(render_p99_max.map_or(v, |cur| cur.max(v)));
        }
        if let Some(v) = snap.render_interval_max_us {
            render_max_max = Some(render_max_max.map_or(v, |cur| cur.max(v)));
        }

        render_frames = render_frames.saturating_add(snap.render_frames);
        hitch_gt50ms = hitch_gt50ms.saturating_add(snap.hitch_gt50ms);
        hitch_gt150ms = hitch_gt150ms.saturating_add(snap.hitch_gt150ms);
        dropped_frames = dropped_frames.saturating_add(snap.dropped_frames);
        idr_frames = idr_frames.saturating_add(snap.idr_frames);
    }

    let decode_p50_us = if decode_p50_len > 0 {
        decode_p50s[..decode_p50_len].sort_unstable();
        Some(nearest_rank_percentile(&decode_p50s[..decode_p50_len], 50))
    } else {
        None
    };

    let render_p50_us = if render_p50_len > 0 {
        render_p50s[..render_p50_len].sort_unstable();
        Some(nearest_rank_percentile(&render_p50s[..render_p50_len], 50))
    } else {
        None
    };

    ClientVideoAggregatedTelemetry {
        decode_p50_ms: decode_p50_us.map(us_to_ms_f32),
        decode_p95_ms: decode_p95_max.map(us_to_ms_f32),
        render_interval_p50_ms: render_p50_us.map(us_to_ms_f32),
        render_interval_p95_ms: render_p95_max.map(us_to_ms_f32),
        render_interval_p99_ms: render_p99_max.map(us_to_ms_f32),
        render_interval_max_ms: render_max_max.map(us_to_ms_f32),
        render_frames: Some(render_frames),
        render_hitch_gt50ms: Some(hitch_gt50ms),
        render_hitch_gt150ms: Some(hitch_gt150ms),
        dropped_frames: Some(dropped_frames),
        idr_frames: Some(idr_frames),
        render_pipeline: active_pipeline.or(fallback_pipeline),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::message_proto::{EncodedVideoFrame, EncodedVideoFrames, Message};
    use hbb_common::protobuf::Message as ProtobufMessage;

    #[test]
    fn stage_ring_empty_single_percentiles_wraparound_and_extremes() {
        let mut ring = StageRing::<128>::new();
        assert!(ring.is_empty());
        assert_eq!(ring.len(), 0);
        assert_eq!(ring.summary_p50_p95_us(), None);
        assert_eq!(ring.take_p50_p95_us(), None);
        assert_eq!(ring.take_p50_p95_p99_max_us(), None);

        ring.push_us(4_200);
        assert_eq!(ring.len(), 1);
        assert_eq!(ring.summary_p50_p95_us(), Some((4_200, 4_200)));
        assert_eq!(
            ring.take_p50_p95_p99_max_us(),
            Some((4_200, 4_200, 4_200, 4_200))
        );
        assert!(ring.is_empty());

        for v in 1..=100u32 {
            ring.push_us(v * 100);
        }
        assert_eq!(ring.len(), 100);
        assert_eq!(ring.summary_p50_p95_us(), Some((5_000, 9_500)));
        assert_eq!(
            ring.take_p50_p95_p99_max_us(),
            Some((5_000, 9_500, 9_900, 10_000))
        );
        assert!(ring.is_empty());

        // Wraparound (>128 samples): oldest 50 low values overwritten by 1001..=1128.
        for v in 1..=50u32 {
            ring.push_us(v);
        }
        for v in 1_001..=1_128u32 {
            ring.push_us(v);
        }
        assert_eq!(ring.len(), 128);
        let (p50, p95, p99, max) = ring.take_p50_p95_p99_max_us().unwrap();
        assert_eq!(p50, 1_064);
        assert_eq!(p95, 1_122);
        assert_eq!(p99, 1_127);
        assert_eq!(max, 1_128);
        assert!(ring.is_empty());

        // Extreme values & saturation
        ring.push_us(0);
        ring.push_duration(Duration::from_secs(10_000));
        assert_eq!(ring.take_p50_p95_us(), Some((0, u32::MAX)));
        assert!((us_to_ms_f32(16_670) - 16.67).abs() < 1e-4);
    }

    #[test]
    fn client_video_window_static_idle_vs_real_freeze_and_idr_recovery() {
        let mut win = ClientVideoTelemetryWindow::new();
        let t0 = Instant::now();

        // Frame 1: initial anchor (no render interval yet)
        win.record_decoded_frame(1_200, t0, Some(1_000), true);

        // Frame 2: normal 60fps P-frame (16ms)
        let t1 = t0 + Duration::from_millis(16);
        win.record_decoded_frame(1_500, t1, Some(1_016), false);

        // Frame 3: static-screen idle wake-up (!is_keyframe && pts_dt >= 1000 && dt <= pts_dt + 100)
        // Must be excluded from render_interval_ring and hitch counters.
        let t2 = t1 + Duration::from_millis(2_050);
        win.record_decoded_frame(1_400, t2, Some(3_016), false);

        let snap1 = win.drain_interval();
        assert_eq!(snap1.render_frames, 3);
        assert_eq!(snap1.idr_frames, 1);
        assert_eq!(snap1.hitch_gt50ms, 0);
        assert_eq!(snap1.hitch_gt150ms, 0);
        assert_eq!(snap1.render_interval_p50_us, Some(16_000));
        assert_eq!(snap1.render_interval_max_us, Some(16_000));

        // After drain_interval, last_render_at & last_pts_ms MUST persist!
        // Frame 4: real KCP freeze (pts_dt = 16ms, dt = 2500ms) -> MUST be captured.
        let t3 = t2 + Duration::from_millis(2_500);
        win.record_decoded_frame(2_000, t3, Some(3_032), false);

        // Frame 5: server queue-drop IDR recovery (is_keyframe = true, pts_dt = 2000ms, dt = 2000ms)
        // -> MUST be captured because is_keyframe is true.
        let t4 = t3 + Duration::from_millis(2_000);
        win.record_decoded_frame(3_000, t4, Some(5_032), true);

        // Frame 6: moderate hitch (80ms > 50ms, <= 150ms)
        let t5 = t4 + Duration::from_millis(80);
        win.record_decoded_frame(1_800, t5, Some(5_112), false);

        // Frame 7: static idle wake-up with excessive pipeline lag (pts_dt = 1500ms, dt = 1700ms)
        // -> records ONLY the 200ms excess lag (not the 1500ms static screen wait).
        let t6 = t5 + Duration::from_millis(1_700);
        win.record_decoded_frame(1_600, t6, Some(6_612), false);

        win.record_dropped_frame(4);

        let snap2 = win.drain_interval();
        assert_eq!(snap2.render_frames, 4);
        assert_eq!(snap2.idr_frames, 1);
        assert_eq!(snap2.dropped_frames, 4);
        assert_eq!(snap2.hitch_gt50ms, 4);
        assert_eq!(snap2.hitch_gt150ms, 3);
        // Sorted intervals in snap2: [80ms, 200ms (Frame 7 excess), 2000ms, 2500ms]
        assert_eq!(snap2.render_interval_p50_us, Some(200_000));
        assert_eq!(snap2.render_interval_max_us, Some(2_500_000));
        assert_eq!(snap2.decode_p95_us, Some(3_000));

        // Frame 8 (3 Mbps Hangzhou Relay regression): 15s static Phase 1 -> big scroll P-frame
        // arriving 250ms late (pts_dt = 15,000ms, dt = 15,250ms). Must record 250ms excess hitch,
        // NEVER pollute render_interval_max_us with the 15,250ms static idle duration.
        let t7 = t6 + Duration::from_millis(15_250);
        win.record_decoded_frame(2_200, t7, Some(21_612), false);

        let snap_relay_wakeup = win.drain_interval();
        assert_eq!(snap_relay_wakeup.render_frames, 1);
        assert_eq!(snap_relay_wakeup.hitch_gt50ms, 1);
        assert_eq!(snap_relay_wakeup.hitch_gt150ms, 1);
        assert_eq!(snap_relay_wakeup.render_interval_p50_us, Some(250_000));
        assert_eq!(snap_relay_wakeup.render_interval_max_us, Some(250_000));

        // Frame 9: wake-up just over the 100ms allowance (pts_dt = 15,000ms, dt = 15,105ms)
        // -> records 105ms (>50ms hitch, <=150ms), continuous with no 500x jump.
        let t8 = t7 + Duration::from_millis(15_105);
        win.record_decoded_frame(1_900, t8, Some(36_612), false);

        let snap_boundary = win.drain_interval();
        assert_eq!(snap_boundary.hitch_gt50ms, 1);
        assert_eq!(snap_boundary.hitch_gt150ms, 0);
        assert_eq!(snap_boundary.render_interval_max_us, Some(105_000));

        // Empty interval after drain
        let snap3 = win.drain_interval();
        assert_eq!(snap3.render_frames, 0);
        assert_eq!(snap3.decode_p50_us, None);
        assert_eq!(snap3.render_interval_p50_us, None);
    }

    #[test]
    fn multi_display_aggregation_preserves_monotonicity_and_sums_counters() {
        assert_eq!(
            aggregate_client_video_snapshots(&[]),
            ClientVideoAggregatedTelemetry::default()
        );

        let s0 = ClientVideoIntervalSnapshot {
            decode_p50_us: Some(2_000),
            decode_p95_us: Some(4_000),
            render_interval_p50_us: Some(16_000),
            render_interval_p95_us: Some(20_000),
            render_interval_p99_us: Some(25_000),
            render_interval_max_us: Some(30_000),
            render_frames: 60,
            hitch_gt50ms: 0,
            hitch_gt150ms: 0,
            dropped_frames: 1,
            idr_frames: 1,
            render_pipeline: Some(RenderPipelineKind::MetalNv12P3),
        };
        let s1 = ClientVideoIntervalSnapshot {
            decode_p50_us: Some(3_000),
            decode_p95_us: Some(6_000),
            render_interval_p50_us: Some(33_000),
            render_interval_p95_us: Some(60_000),
            render_interval_p99_us: Some(180_000),
            render_interval_max_us: Some(200_000),
            render_frames: 30,
            hitch_gt50ms: 2,
            hitch_gt150ms: 1,
            dropped_frames: 3,
            idr_frames: 2,
            render_pipeline: Some(RenderPipelineKind::FlutterTextureBgra),
        };
        let agg = aggregate_client_video_snapshots(&[s0, s1]);
        assert_eq!(agg.render_frames, Some(90));
        assert_eq!(agg.render_hitch_gt50ms, Some(2));
        assert_eq!(agg.render_hitch_gt150ms, Some(1));
        assert_eq!(agg.dropped_frames, Some(4));
        assert_eq!(agg.idr_frames, Some(3));
        assert_eq!(agg.decode_p50_ms, Some(2.0));
        assert_eq!(agg.decode_p95_ms, Some(6.0));
        assert_eq!(agg.render_interval_p50_ms, Some(16.0));
        assert_eq!(agg.render_interval_p95_ms, Some(60.0));
        assert_eq!(agg.render_interval_p99_ms, Some(180.0));
        assert_eq!(agg.render_interval_max_ms, Some(200.0));
        assert_eq!(agg.render_pipeline, Some(RenderPipelineKind::MetalNv12P3));
    }

    #[test]
    fn render_pipeline_classification_sticky_drain_and_active_display_priority() {
        assert_eq!(
            classify_render_pipeline(true, true, CV_FOURCC_420V),
            RenderPipelineKind::PixelBuffer
        );
        assert_eq!(
            classify_render_pipeline(false, true, CV_FOURCC_420V),
            RenderPipelineKind::MetalNv12P3
        );
        assert_eq!(
            classify_render_pipeline(false, true, CV_FOURCC_420F),
            RenderPipelineKind::MetalNv12P3
        );
        assert_eq!(
            classify_render_pipeline(false, true, u32::from_be_bytes(*b"BGRA")),
            RenderPipelineKind::MetalBgraP3
        );
        assert_eq!(
            classify_render_pipeline(false, false, u32::from_be_bytes(*b"BGRA")),
            RenderPipelineKind::FlutterTextureBgra
        );
        assert_eq!(RenderPipelineKind::MetalNv12P3.as_code(), "metal_nv12_p3");
        assert_eq!(RenderPipelineKind::MetalBgraP3.as_code(), "metal_bgra_p3");
        assert_eq!(
            RenderPipelineKind::FlutterTextureBgra.as_code(),
            "flutter_texture_bgra"
        );
        assert_eq!(RenderPipelineKind::PixelBuffer.as_code(), "pixel_buffer");

        let mut win = ClientVideoTelemetryWindow::new();
        assert_eq!(win.drain_interval().render_pipeline, None);
        win.record_render_pipeline(RenderPipelineKind::MetalNv12P3);
        let s1 = win.drain_interval();
        assert_eq!(s1.render_pipeline, Some(RenderPipelineKind::MetalNv12P3));
        // Sticky across static idle drain with zero frames
        let s2 = win.drain_interval();
        assert_eq!(s2.render_frames, 0);
        assert_eq!(s2.render_pipeline, Some(RenderPipelineKind::MetalNv12P3));

        // Active display with frames takes precedence over idle display
        let idle = ClientVideoIntervalSnapshot {
            render_frames: 0,
            render_pipeline: Some(RenderPipelineKind::PixelBuffer),
            ..Default::default()
        };
        let active = ClientVideoIntervalSnapshot {
            render_frames: 15,
            render_pipeline: Some(RenderPipelineKind::MetalNv12P3),
            ..Default::default()
        };
        assert_eq!(
            aggregate_client_video_snapshots(&[idle, active]).render_pipeline,
            Some(RenderPipelineKind::MetalNv12P3)
        );
    }

    #[test]
    fn server_display_stage_store_freshness_expiry_and_bounds() {
        let display = MAX_TELEMETRY_DISPLAYS - 1;
        let published_at = Instant::now();
        publish_server_display_stages(
            display,
            ServerDisplayStageSummary {
                capture_wait_p50_us: Some(1_100),
                capture_wait_p95_us: Some(2_200),
                encode_p50_us: Some(3_300),
                encode_p95_us: Some(4_400),
                published_at,
            },
        );

        let fresh = get_fresh_server_display_stages_at(
            display,
            SERVER_STAGE_MAX_AGE,
            published_at + Duration::from_secs(3),
        )
        .expect("summary at exact max_age boundary must still be fresh");
        assert_eq!(fresh.capture_wait_p50_us, Some(1_100));
        assert_eq!(fresh.encode_p95_us, Some(4_400));

        let stale = get_fresh_server_display_stages_at(
            display,
            SERVER_STAGE_MAX_AGE,
            published_at + Duration::from_millis(3_001),
        );
        assert!(stale.is_none());

        // Out-of-bounds display must safely no-op and return None.
        publish_server_display_stages(
            MAX_TELEMETRY_DISPLAYS + 5,
            ServerDisplayStageSummary {
                capture_wait_p50_us: Some(100),
                capture_wait_p95_us: Some(200),
                encode_p50_us: Some(300),
                encode_p95_us: Some(400),
                published_at,
            },
        );
        assert!(get_fresh_server_display_stages(MAX_TELEMETRY_DISPLAYS + 5, SERVER_STAGE_MAX_AGE).is_none());
    }

    #[test]
    fn test_delay_protobuf_round_trip_preserves_old_peer_none_and_clears_echo() {
        // 1. Old peer TestDelay (no fields 5..10)
        let mut old_msg = Message::new();
        old_msg.set_test_delay(TestDelay {
            time: 42,
            from_client: false,
            last_delay: 18,
            target_bitrate: 12_000,
            ..Default::default()
        });
        let raw_old = old_msg.write_to_bytes().unwrap();
        let decoded_old = Message::parse_from_bytes(&raw_old).unwrap();
        let td_old = decoded_old.test_delay();
        assert_eq!(td_old.time, 42);
        assert_eq!(td_old.last_delay, 18);
        assert_eq!(td_old.capture_wait_p50_us, None);
        assert_eq!(td_old.encode_p95_us, None);
        assert_eq!(td_old.tx_queue_p95_us, None);
        assert_eq!(extract_server_stages_from_test_delay(td_old), None);

        // 2. New peer TestDelay with fields 5..10 populated
        let mut td_new = TestDelay {
            time: 99,
            from_client: false,
            last_delay: 25,
            target_bitrate: 15_000,
            ..Default::default()
        };
        attach_server_stages_to_test_delay(
            &mut td_new,
            Some(ServerDisplayStageSummary {
                capture_wait_p50_us: Some(1_250),
                capture_wait_p95_us: Some(2_750),
                encode_p50_us: Some(5_500),
                encode_p95_us: Some(9_250),
                published_at: Instant::now(),
            }),
            Some((3_100, 8_400)),
        );
        let mut new_msg = Message::new();
        new_msg.set_test_delay(td_new);
        let raw_new = new_msg.write_to_bytes().unwrap();
        let decoded_new = Message::parse_from_bytes(&raw_new).unwrap();
        let mut echoed = decoded_new.test_delay().clone();
        let parsed = extract_server_stages_from_test_delay(&echoed).unwrap();
        assert_eq!(parsed.capture_wait_p50_ms, Some(1.25));
        assert_eq!(parsed.capture_wait_p95_ms, Some(2.75));
        assert_eq!(parsed.encode_p50_ms, Some(5.5));
        assert_eq!(parsed.encode_p95_ms, Some(9.25));
        assert_eq!(parsed.tx_queue_p50_ms, Some(3.1));
        assert_eq!(parsed.tx_queue_p95_ms, Some(8.4));

        // 3. Clearing fields 5..10 before echoing back to server
        clear_server_stages_on_test_delay(&mut echoed);
        assert_eq!(extract_server_stages_from_test_delay(&echoed), None);
        assert_eq!(echoed.time, 99);
        assert_eq!(echoed.last_delay, 25);
        assert_eq!(echoed.target_bitrate, 15_000);
        let mut echo_msg = Message::new();
        echo_msg.set_test_delay(echoed);
        let raw_echo = echo_msg.write_to_bytes().unwrap();
        let decoded_echo = Message::parse_from_bytes(&raw_echo).unwrap();
        assert_eq!(
            extract_server_stages_from_test_delay(decoded_echo.test_delay()),
            None
        );
    }

    #[test]
    fn extract_video_frame_pts_ms_handles_codecs_and_zero_pts() {
        let mut vf = VideoFrame::new();
        assert_eq!(extract_video_frame_pts_ms(&vf), None);

        vf.set_h265s(EncodedVideoFrames {
            frames: vec![EncodedVideoFrame {
                pts: 0,
                ..Default::default()
            }],
            ..Default::default()
        });
        assert_eq!(extract_video_frame_pts_ms(&vf), None);

        vf.set_h264s(EncodedVideoFrames {
            frames: vec![EncodedVideoFrame {
                pts: 12_345,
                ..Default::default()
            }],
            ..Default::default()
        });
        assert_eq!(extract_video_frame_pts_ms(&vf), Some(12_345));
    }
}

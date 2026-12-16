use super::{GenericService, VideoFrameController, VideoSource};
use base::message_proto::Message;
use hbb_common::{bail, ResultType};
use scrap::{
    codec::{Encoder, EncoderCfg, BR_BALANCED, BR_BEST, BR_SPEED},
    record::Recorder,
    CodecFormat, EncodeInput,
};
use std::{
    collections::HashSet,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

const INITIAL_REPEAT_INTERVAL: Duration = Duration::from_millis(100);
const VT_INITIAL_REPEAT_INTERVAL: Duration = Duration::from_millis(33);
const MAX_REPEAT_FPS: u32 = 30;
const VT_MAX_REPEAT_FPS: u32 = 60;
const MAX_REPEAT_FAILURES: usize = 3;
const MAX_REPEAT_NO_OUTPUTS: usize = 100;
const STATIC_REFRESH_EARLY_STOP_BYTES: usize = 2048;
const STATIC_REFRESH_EARLY_STOP_CONSECUTIVE_BYTES: usize = 4096;
const STATIC_REFRESH_EARLY_STOP_CONSECUTIVE_FRAMES: usize = 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum HardwareBackend {
    Nvenc,
    Qsv,
    Amf,
    Vaapi,
    VideoToolbox,
    MediaCodec,
    Other,
}

fn encoded_video_frame_stats(vf: &base::message_proto::VideoFrame) -> (usize, usize, bool) {
    use base::message_proto::video_frame::Union::*;
    match &vf.union {
        Some(Vp8s(f)) | Some(Vp9s(f)) | Some(Av1s(f)) | Some(H264s(f)) | Some(H265s(f)) => {
            let count = f.frames.len();
            let bytes = f.frames.iter().map(|e| e.data.len()).sum();
            let has_key = f.frames.iter().any(|e| e.key);
            (count, bytes, has_key)
        }
        _ => (0, 0, false),
    }
}

fn max_repeat_frames(codec: CodecFormat, quality: f32, backend: HardwareBackend) -> usize {
    use HardwareBackend::*;
    // Measured entries sample quality 0.1, BR_SPEED, BR_BALANCED, and BR_BEST.
    // For measured entries, Original values come from AI-run tests. Active values
    // were adjusted by comparing 1080p screenshots captured every 10 repeat outputs.
    let (low, low_to_balanced, balanced_to_best, best) = match (codec, backend) {
        (CodecFormat::VP8, _) => (20, 20, 20, 30), // Original: (20, 20, 20, 30)
        (CodecFormat::VP9, _) => (40, 20, 20, 20), // Original: (40, 20, 20, 20)
        (CodecFormat::H264, Nvenc) => (80, 50, 60, 30), // Original: (270, 50, 60, 30)
        (CodecFormat::H264, Qsv) => (80, 70, 130, 110), // Original: (80, 70, 130, 110)
        (CodecFormat::H264, Amf) => (150, 150, 170, 110), // Original: (560, 150, 170, 110)
        (CodecFormat::H264, Vaapi) => (150, 100, 90, 60), // Original: (330, 100, 90, 60)
        (CodecFormat::H265, Nvenc) => (160, 90, 60, 30), // Original: (160, 90, 60, 30)
        (CodecFormat::H265, Qsv) => (150, 30, 30, 30), // Original: (150, 30, 30, 30)
        (CodecFormat::H265, Amf) => (200, 200, 200, 120), // Original: (580, 200, 200, 120)
        // VideoToolbox real-time encoding converges quickly; keep static tail tightly bounded.
        (CodecFormat::H264, VideoToolbox) => (10, 8, 8, 6),
        (CodecFormat::H265, VideoToolbox) => (10, 8, 8, 6),
        (CodecFormat::H264, MediaCodec) => (50, 20, 20, 10),
        (CodecFormat::H265, MediaCodec) => (90, 20, 20, 20),
        (CodecFormat::H264, _) => (90, 60, 60, 30),
        (CodecFormat::H265, _) => (90, 60, 60, 30),
        (CodecFormat::AV1 | CodecFormat::Unknown, _) => return 0,
    };
    if quality >= BR_BEST {
        best
    } else if quality >= BR_BALANCED {
        balanced_to_best
    } else if quality >= BR_SPEED {
        low_to_balanced
    } else {
        low
    }
}

#[derive(Debug)]
pub(super) struct FrameEncodeResult {
    pub(super) send_conn_ids: HashSet<i32>,
    pub(super) vpx_no_output: bool,
    pub(super) encode_us: Option<u32>,
}

pub(super) struct StaticRefresh<'a> {
    source: VideoSource,
    codec_format: CodecFormat,
    hardware_backend: HardwareBackend,
    sp: &'a GenericService,
    recorder: &'a Arc<Mutex<Option<Recorder>>>,
    display_idx: usize,
    width: usize,
    height: usize,
    last_encode: Instant,
    #[cfg(test)]
    elapsed_since_encode: Duration,
    repeat_output_counter: usize,
    repeat_output_limit: usize,
    repeat_no_outputs: usize,
    repeat_failures: usize,
    small_repeat_streak: usize,
    source_ready: bool,
    #[cfg(any(all(windows, feature = "vram"), target_os = "macos"))]
    has_texture: bool,
}

impl<'a> StaticRefresh<'a> {
    pub(super) fn new(
        source: VideoSource,
        codec_format: CodecFormat,
        encoder_config: &EncoderCfg,
        sp: &'a GenericService,
        recorder: &'a Arc<Mutex<Option<Recorder>>>,
        display_idx: usize,
        width: usize,
        height: usize,
    ) -> Self {
        let hardware_backend = match encoder_config {
            #[cfg(feature = "hwcodec")]
            EncoderCfg::HWRAM(config) => match config.name.as_str() {
                "h264_nvenc" | "hevc_nvenc" => HardwareBackend::Nvenc,
                "h264_qsv" | "hevc_qsv" => HardwareBackend::Qsv,
                "h264_amf" | "hevc_amf" => HardwareBackend::Amf,
                "h264_vaapi" => HardwareBackend::Vaapi,
                "h264_videotoolbox" | "hevc_videotoolbox" => HardwareBackend::VideoToolbox,
                "h264_mediacodec" | "hevc_mediacodec" => HardwareBackend::MediaCodec,
                _ => HardwareBackend::Other,
            },
            #[cfg(feature = "vram")]
            // The FFMPEG VRAM driver selects the encoder from the adapter vendor.
            EncoderCfg::VRAM(config) => match config.feature.vendor {
                scrap::vram::Driver::NV => HardwareBackend::Nvenc,
                scrap::vram::Driver::MFX => HardwareBackend::Qsv,
                scrap::vram::Driver::AMF => HardwareBackend::Amf,
                _ => HardwareBackend::Other,
            },
            #[cfg(target_os = "macos")]
            EncoderCfg::MacVt(_) => HardwareBackend::VideoToolbox,
            _ => HardwareBackend::Other,
        };
        Self {
            source,
            codec_format,
            hardware_backend,
            sp,
            recorder,
            display_idx,
            width,
            height,
            last_encode: Instant::now(),
            #[cfg(test)]
            elapsed_since_encode: Duration::ZERO,
            repeat_output_counter: 0,
            repeat_output_limit: 0,
            repeat_no_outputs: 0,
            repeat_failures: 0,
            small_repeat_streak: 0,
            source_ready: false,
            #[cfg(any(all(windows, feature = "vram"), target_os = "macos"))]
            has_texture: false,
        }
    }

    pub(super) fn on_frame(&mut self, _frame: &EncodeInput) {
        self.repeat_output_counter = 0;
        self.repeat_output_limit = 0;
        self.repeat_no_outputs = 0;
        self.small_repeat_streak = 0;
        self.source_ready = false;
        #[cfg(any(all(windows, feature = "vram"), target_os = "macos"))]
        {
            self.has_texture =
                matches!(_frame, EncodeInput::Texture((texture, 0)) if !texture.is_null());
        }
    }

    pub(super) fn on_frame_encoded(&mut self, result: &FrameEncodeResult) {
        // VP8/VP9 rate control may drop a frame without an encoding error.
        // The latest input is still cached, so allow repeats even without output;
        // otherwise the final update may never be sent once capture becomes idle.
        self.on_encoded(
            !result.send_conn_ids.is_empty()
                || (matches!(self.codec_format, CodecFormat::VP8 | CodecFormat::VP9)
                    && result.vpx_no_output),
        );
    }

    pub(super) fn on_encoded(&mut self, success: bool) {
        self.last_encode = Instant::now();
        #[cfg(test)]
        {
            self.elapsed_since_encode = Duration::ZERO;
        }
        if success {
            self.source_ready = true;
            self.repeat_failures = 0;
        }
    }

    pub(super) fn try_encode(
        &mut self,
        yuv: &[u8],
        spf: Duration,
        quality: f32,
        now: Instant,
        ms: i64,
        encoder: &mut Encoder,
        frame_controller: &mut VideoFrameController,
    ) -> ResultType<()> {
        let max_repeat_fps = if self.hardware_backend == HardwareBackend::VideoToolbox {
            VT_MAX_REPEAT_FPS
        } else {
            MAX_REPEAT_FPS
        };
        let initial_repeat_interval = if self.hardware_backend == HardwareBackend::VideoToolbox {
            VT_INITIAL_REPEAT_INTERVAL
        } else {
            INITIAL_REPEAT_INTERVAL
        };
        let spf = spf.max(Duration::from_secs(1) / max_repeat_fps);
        self.repeat_output_limit = self.repeat_output_limit.max(max_repeat_frames(
            self.codec_format,
            quality,
            self.hardware_backend,
        ));
        if !self.source.is_monitor()
            || self.codec_format == CodecFormat::AV1
            || !self.source_ready
            || (self.repeat_failures >= MAX_REPEAT_FAILURES
                && !matches!(
                    self.codec_format,
                    CodecFormat::VP8 | CodecFormat::VP9 | CodecFormat::AV1
                ))
            || self.repeat_no_outputs >= MAX_REPEAT_NO_OUTPUTS
            || self.repeat_output_counter >= self.repeat_output_limit
            || {
                #[cfg(not(test))]
                let elapsed = self.last_encode.elapsed();
                #[cfg(test)]
                let elapsed = self.elapsed_since_encode;
                let interval = if matches!(self.codec_format, CodecFormat::VP8 | CodecFormat::VP9)
                    || (self.repeat_output_counter == 0 && self.repeat_no_outputs == 0)
                {
                    initial_repeat_interval.max(spf)
                } else {
                    spf
                };
                elapsed < interval
            }
        {
            return Ok(());
        }
        let frame = if yuv.is_empty() {
            None
        } else {
            Some(EncodeInput::YUV(yuv))
        };
        #[cfg(any(all(windows, feature = "vram"), target_os = "macos"))]
        let frame = frame.or_else(|| self.has_texture.then_some(EncodeInput::Repeat));
        if let Some(frame) = frame {
            self.sp.snapshot(|sps| {
                if sps.has_subscribes() {
                    bail!("SWITCH");
                }
                Ok(())
            })?;

            let result = encoder.encode_to_message(frame, ms);
            self.last_encode = if matches!(self.codec_format, CodecFormat::VP8 | CodecFormat::VP9) {
                Instant::now()
            } else {
                // Align with the capture loop so encoding time does not skip the next tick.
                now
            };
            #[cfg(test)]
            {
                self.elapsed_since_encode = Duration::ZERO;
            }
            let mut vf = match result {
                Ok(vf) if vf.union.is_none() => {
                    self.repeat_no_outputs += 1;
                    return Ok(());
                }
                Ok(vf) => vf,
                Err(error) => {
                    self.repeat_no_outputs += 1;
                    self.repeat_failures += 1;
                    if error.is::<scrap::VpxNoOutput>() {
                        hbb_common::throttled_log!(
                            Duration::from_secs(60),
                            trace,
                            "static refresh produced no output: {error:?}"
                        );
                    } else {
                        hbb_common::throttled_log!(
                            Duration::from_secs(60),
                            debug,
                            "static refresh failed ({}): {error:?}",
                            self.repeat_failures
                        );
                    }
                    return Ok(());
                }
            };
            self.repeat_output_counter += 1;
            self.repeat_failures = 0;
            let (frame_count, payload_bytes, has_keyframe) = encoded_video_frame_stats(&vf);
            if frame_count > 0 && !has_keyframe && payload_bytes > 0 {
                let avg_frame_bytes = payload_bytes / frame_count;
                if avg_frame_bytes <= STATIC_REFRESH_EARLY_STOP_CONSECUTIVE_BYTES {
                    self.small_repeat_streak += 1;
                } else {
                    self.small_repeat_streak = 0;
                }
                let tiny_after_initial = self.repeat_output_counter >= 2
                    && avg_frame_bytes <= STATIC_REFRESH_EARLY_STOP_BYTES;
                let consecutive_small =
                    self.small_repeat_streak >= STATIC_REFRESH_EARLY_STOP_CONSECUTIVE_FRAMES;
                if tiny_after_initial || consecutive_small {
                    self.repeat_output_counter = self.repeat_output_limit;
                }
            } else {
                self.small_repeat_streak = 0;
            }
            vf.display = self.display_idx as _;
            let mut msg = Message::new();
            msg.set_video_frame(vf);
            self.recorder
                .lock()
                .unwrap()
                .as_mut()
                .map(|r| r.write_message(&msg, self.width, self.height));
            let send_conn_ids = self.sp.send_video_frame(msg);
            frame_controller.set_send(now, send_conn_ids);
            // Static refinement must not count as motion for adaptive bitrate.
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::server::{connection::ConnInner, service::Service};
    use base::message_proto::VideoFrame;
    use hbb_common::tokio::sync::mpsc;
    use scrap::{
        codec::{EncoderApi, EncoderCfg, BR_BALANCED},
        vpxcodec::{VpxEncoderConfig, VpxVideoCodecId},
        EncodeYuvFormat,
    };
    use std::{cell::Cell, rc::Rc};

    pub(super) fn new_refresh<'a>(
        source: VideoSource,
        codec_format: CodecFormat,
        sp: &'a GenericService,
        recorder: &'a Arc<Mutex<Option<Recorder>>>,
        display_idx: usize,
        width: usize,
        height: usize,
    ) -> StaticRefresh<'a> {
        // The mock encoders simulate each format without a hardware backend.
        let config = EncoderCfg::VPX(VpxEncoderConfig {
            width: width as _,
            height: height as _,
            quality: BR_BALANCED,
            codec: VpxVideoCodecId::VP9,
            keyframe_interval: None,
        });
        StaticRefresh::new(
            source,
            codec_format,
            &config,
            sp,
            recorder,
            display_idx,
            width,
            height,
        )
    }

    struct CountingEncoder(Rc<Cell<usize>>);

    impl EncoderApi for CountingEncoder {
        fn new(_: EncoderCfg, _: bool) -> ResultType<Self> {
            unreachable!()
        }

        fn encode_to_message(&mut self, frame: EncodeInput, _: i64) -> ResultType<VideoFrame> {
            match frame {
                EncodeInput::YUV(yuv) => assert_eq!(yuv, &[1]),
                #[cfg(any(all(windows, feature = "vram"), target_os = "macos"))]
                EncodeInput::Repeat => {}
                _ => panic!("unexpected encoder input"),
            }
            self.0.set(self.0.get() + 1);
            let mut vf = VideoFrame::new();
            vf.set_h264s(Default::default());
            Ok(vf)
        }

        fn yuvfmt(&self) -> EncodeYuvFormat {
            unreachable!()
        }

        #[cfg(feature = "vram")]
        fn input_texture(&self) -> bool {
            false
        }

        fn set_quality(&mut self, _: f32) -> ResultType<()> {
            unreachable!()
        }

        fn bitrate(&self) -> u32 {
            0
        }

        fn support_changing_quality(&self) -> bool {
            false
        }

        fn latency_free(&self) -> bool {
            true
        }

        fn is_hardware(&self) -> bool {
            false
        }

        fn disable(&self) {
            unreachable!()
        }
    }

    fn attempt(
        refresh: &mut StaticRefresh<'_>,
        calls: &Rc<Cell<usize>>,
        yuv: &[u8],
        spf: Duration,
    ) {
        let mut encoder = Encoder {
            codec: Box::new(CountingEncoder(Rc::clone(calls))),
        };
        refresh
            .try_encode(
                yuv,
                spf,
                BR_BALANCED,
                Instant::now(),
                0,
                &mut encoder,
                &mut VideoFrameController::new(0),
            )
            .unwrap();
    }

    #[test]
    fn long_network_waits_preserve_budget_and_new_frames_restart_it() {
        let sp = GenericService::new("static-refresh-test".to_owned(), false);
        let recorder = Arc::new(Mutex::new(None));
        let mut refresh = new_refresh(
            VideoSource::Monitor,
            CodecFormat::VP9,
            &sp,
            &recorder,
            0,
            1,
            1,
        );
        let calls = Rc::new(Cell::new(0));
        let spf = Duration::from_millis(100);
        refresh.on_frame(&EncodeInput::YUV(&[1]));
        refresh.on_encoded(true);
        let limit = max_repeat_frames(CodecFormat::VP9, BR_BALANCED, HardwareBackend::Other);
        for _ in 0..limit {
            refresh.elapsed_since_encode = Duration::from_secs(60);
            attempt(&mut refresh, &calls, &[1], spf);
        }
        assert_eq!(calls.get(), limit);

        refresh.elapsed_since_encode = Duration::from_secs(600);
        attempt(&mut refresh, &calls, &[1], spf);
        assert_eq!(calls.get(), limit);

        refresh.on_frame(&EncodeInput::YUV(&[1]));
        refresh.on_encoded(true);
        refresh.elapsed_since_encode = Duration::from_secs(1);
        attempt(&mut refresh, &calls, &[1], spf);
        assert_eq!(calls.get(), limit + 1);
    }

    #[test]
    fn initial_delay_repeat_interval_and_qos_limit_refresh_rate() {
        let sp = GenericService::new("static-refresh-test".to_owned(), false);
        let recorder = Arc::new(Mutex::new(None));
        let mut refresh = new_refresh(
            VideoSource::Monitor,
            CodecFormat::H264,
            &sp,
            &recorder,
            0,
            1,
            1,
        );
        let calls = Rc::new(Cell::new(0));
        refresh.on_frame(&EncodeInput::YUV(&[1]));
        refresh.on_encoded(true);
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(10));
        assert_eq!(calls.get(), 0);

        refresh.elapsed_since_encode = Duration::from_millis(50);
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(10));
        assert_eq!(calls.get(), 0);

        refresh.elapsed_since_encode = Duration::from_millis(100);
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(10));
        assert_eq!(calls.get(), 1);

        refresh.elapsed_since_encode = Duration::from_millis(33);
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(10));
        assert_eq!(calls.get(), 1);

        refresh.elapsed_since_encode = Duration::from_secs(1) / 30;
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(10));
        assert_eq!(calls.get(), 2);

        refresh.elapsed_since_encode = Duration::from_millis(49);
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(50));
        assert_eq!(calls.get(), 2);
        refresh.elapsed_since_encode = Duration::from_millis(50);
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(50));
        assert_eq!(calls.get(), 3);

        refresh.on_frame(&EncodeInput::YUV(&[1]));
        refresh.on_encoded(true);
        refresh.elapsed_since_encode = Duration::from_millis(50);
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(10));
        assert_eq!(calls.get(), 3);

        refresh.elapsed_since_encode = Duration::from_secs(1);
        attempt(&mut refresh, &calls, &[1], Duration::from_secs(2));
        assert_eq!(calls.get(), 3);

        refresh.elapsed_since_encode = Duration::from_secs(3);
        attempt(&mut refresh, &calls, &[1], Duration::from_secs(2));
        assert_eq!(calls.get(), 4);
        attempt(&mut refresh, &calls, &[1], Duration::from_secs(2));
        assert_eq!(calls.get(), 4);
        refresh.elapsed_since_encode = Duration::from_millis(1999);
        attempt(&mut refresh, &calls, &[1], Duration::from_secs(2));
        assert_eq!(calls.get(), 4);
        refresh.elapsed_since_encode = Duration::from_millis(2000);
        attempt(&mut refresh, &calls, &[1], Duration::from_secs(2));
        assert_eq!(calls.get(), 5);
    }

    #[test]
    #[cfg(any(all(windows, feature = "vram"), target_os = "macos"))]
    fn texture_frames_request_repeats_without_accessing_capture_resources() {
        let sp = GenericService::new("static-refresh-test".to_owned(), false);
        let recorder = Arc::new(Mutex::new(None));
        let mut refresh = new_refresh(
            VideoSource::Monitor,
            CodecFormat::H264,
            &sp,
            &recorder,
            0,
            1,
            1,
        );
        let calls = Rc::new(Cell::new(0));
        // Deliberately not a D3D resource: neither hook may dereference it.
        let texture = std::ptr::NonNull::<u8>::dangling().as_ptr() as _;
        for _ in 0..60 {
            refresh.on_frame(&EncodeInput::Texture((texture, 0)));
        }
        refresh.on_encoded(true);
        refresh.elapsed_since_encode = Duration::from_secs(1);
        attempt(&mut refresh, &calls, &[], Duration::from_millis(16));
        assert_eq!(calls.get(), 1);

        for frame in [
            EncodeInput::YUV(&[1]),
            EncodeInput::Texture((texture, 90)),
            EncodeInput::Texture((std::ptr::null_mut(), 0)),
        ] {
            refresh.on_frame(&frame);
            refresh.on_encoded(true);
            refresh.elapsed_since_encode = Duration::from_secs(1);
            attempt(&mut refresh, &calls, &[], Duration::from_millis(16));
            assert_eq!(calls.get(), 1);
        }
    }

    #[test]
    fn cameras_av1_and_missing_frames_are_not_refreshed() {
        let sp = GenericService::new("static-refresh-test".to_owned(), false);
        let recorder = Arc::new(Mutex::new(None));
        let calls = Rc::new(Cell::new(0));
        for (source, codec_format, yuv) in [
            (VideoSource::Camera, CodecFormat::VP9, &[1][..]),
            (VideoSource::Monitor, CodecFormat::AV1, &[1][..]),
            (VideoSource::Monitor, CodecFormat::VP9, &[][..]),
        ] {
            let mut refresh = new_refresh(source, codec_format, &sp, &recorder, 0, 1, 1);
            refresh.on_frame(&EncodeInput::YUV(yuv));
            refresh.on_encoded(true);
            refresh.elapsed_since_encode = Duration::from_secs(60);
            attempt(&mut refresh, &calls, yuv, Duration::from_millis(100));
        }
        assert_eq!(calls.get(), 0);
    }

    fn assert_output_budget(
        refresh: &mut StaticRefresh<'_>,
        sp: &GenericService,
        quality: f32,
        expected: usize,
    ) {
        let (tx, rx) = mpsc::unbounded_channel();
        sp.on_subscribe(ConnInner::new(1, None, Some(tx)));
        let mut encoder = Encoder {
            codec: Box::new(CountingEncoder(Rc::new(Cell::new(0)))),
        };
        refresh.on_frame(&EncodeInput::YUV(&[1]));
        refresh.on_encoded(true);
        for _ in 0..=expected {
            refresh.elapsed_since_encode = Duration::from_secs(1);
            refresh
                .try_encode(
                    &[1],
                    Duration::from_millis(33),
                    quality,
                    Instant::now(),
                    0,
                    &mut encoder,
                    &mut VideoFrameController::new(0),
                )
                .unwrap();
        }
        assert_eq!(rx.len(), expected);
        sp.on_unsubscribe(1);
    }

    #[test]
    fn quality_changes_preserve_the_largest_budget_until_a_new_frame() {
        let sp = GenericService::new("repeat-quality-change-test".to_owned(), false);
        let recorder = Arc::new(Mutex::new(None));
        let mut refresh = new_refresh(
            VideoSource::Monitor,
            CodecFormat::H264,
            &sp,
            &recorder,
            0,
            1,
            1,
        );
        refresh.hardware_backend = HardwareBackend::MediaCodec;
        let (tx, rx) = mpsc::unbounded_channel();
        sp.on_subscribe(ConnInner::new(1, None, Some(tx)));
        let mut encoder = Encoder {
            codec: Box::new(CountingEncoder(Rc::new(Cell::new(0)))),
        };
        for (new_frame, quality, attempts, expected) in [
            (true, BR_BALANCED, 11, 11),
            (false, BR_BEST, 20, 20),
            (false, 0.1, 50, 50),
            (false, BR_BEST, 50, 50),
            (false, 0.1, 50, 50),
            (true, BR_BEST, 20, 60),
        ] {
            if new_frame {
                refresh.on_frame(&EncodeInput::YUV(&[1]));
                refresh.on_encoded(true);
            }
            for _ in 0..attempts {
                refresh.elapsed_since_encode = Duration::from_secs(1);
                refresh
                    .try_encode(
                        &[1],
                        Duration::from_millis(33),
                        quality,
                        Instant::now(),
                        0,
                        &mut encoder,
                        &mut VideoFrameController::new(0),
                    )
                    .unwrap();
            }
            assert_eq!(rx.len(), expected);
        }
        sp.on_unsubscribe(1);
    }

    #[test]
    fn quality_bands_stop_each_backend_at_its_output_budget() {
        let sp = GenericService::new("repeat-quality-test".to_owned(), false);
        let recorder = Arc::new(Mutex::new(None));
        assert_eq!(
            [0.1, BR_SPEED, BR_BALANCED, BR_BEST]
                .map(|q| { max_repeat_frames(CodecFormat::H264, q, HardwareBackend::Vaapi) }),
            [150, 100, 90, 60]
        );
        assert_eq!(
            [0.1, BR_SPEED, BR_BALANCED, BR_BEST]
                .map(|q| { max_repeat_frames(CodecFormat::H264, q, HardwareBackend::MediaCodec) }),
            [50, 20, 20, 10]
        );
        assert_eq!(
            [0.1, BR_SPEED, BR_BALANCED, BR_BEST]
                .map(|q| { max_repeat_frames(CodecFormat::H265, q, HardwareBackend::MediaCodec) }),
            [90, 20, 20, 20]
        );
        for codec in [
            CodecFormat::VP8,
            CodecFormat::VP9,
            CodecFormat::H264,
            CodecFormat::H265,
        ] {
            for backend in [
                HardwareBackend::Nvenc,
                HardwareBackend::Qsv,
                HardwareBackend::Amf,
                HardwareBackend::Vaapi,
                HardwareBackend::VideoToolbox,
                HardwareBackend::MediaCodec,
                HardwareBackend::Other,
            ] {
                let mut refresh = new_refresh(VideoSource::Monitor, codec, &sp, &recorder, 0, 1, 1);
                refresh.hardware_backend = backend;
                for quality in [
                    0.1,
                    BR_BEST,
                    BR_SPEED,
                    BR_BALANCED,
                    BR_SPEED + 0.01,
                    BR_BEST + 0.1,
                ] {
                    let limit = max_repeat_frames(codec, quality, backend);
                    assert_output_budget(&mut refresh, &sp, quality, limit);
                }
            }
        }
    }

    #[test]
    fn speed_boundary_uses_the_speed_preset_for_all_backends() {
        for codec in [
            CodecFormat::VP8,
            CodecFormat::VP9,
            CodecFormat::H264,
            CodecFormat::H265,
        ] {
            for backend in [
                HardwareBackend::Nvenc,
                HardwareBackend::Qsv,
                HardwareBackend::Amf,
                HardwareBackend::Vaapi,
                HardwareBackend::VideoToolbox,
                HardwareBackend::MediaCodec,
                HardwareBackend::Other,
            ] {
                assert_eq!(
                    max_repeat_frames(codec, BR_SPEED, backend),
                    max_repeat_frames(codec, BR_SPEED + 0.01, backend),
                    "{codec:?} {backend:?}"
                );
            }
        }
    }

    #[test]
    #[cfg(feature = "hwcodec")]
    fn ram_config_selects_the_actual_backend_and_preserves_other_encoders() {
        let sp = GenericService::new("repeat-backend-test".to_owned(), false);
        let recorder = Arc::new(Mutex::new(None));
        for (name, expected) in [
            ("h264_nvenc", HardwareBackend::Nvenc),
            ("hevc_nvenc", HardwareBackend::Nvenc),
            ("h264_qsv", HardwareBackend::Qsv),
            ("hevc_qsv", HardwareBackend::Qsv),
            ("h264_amf", HardwareBackend::Amf),
            ("hevc_amf", HardwareBackend::Amf),
            ("h264_vaapi", HardwareBackend::Vaapi),
            ("hevc_vaapi", HardwareBackend::Other),
            ("hevc_videotoolbox", HardwareBackend::VideoToolbox),
            ("h264_videotoolbox", HardwareBackend::VideoToolbox),
            ("h264_mediacodec", HardwareBackend::MediaCodec),
            ("hevc_mediacodec", HardwareBackend::MediaCodec),
        ] {
            let config = EncoderCfg::HWRAM(scrap::hwcodec::HwRamEncoderConfig {
                name: name.to_owned(),
                mc_name: None,
                width: 1920,
                height: 1080,
                quality: BR_BALANCED,
                keyframe_interval: None,
            });
            let codec_format = if name.starts_with("hevc_") {
                CodecFormat::H265
            } else {
                CodecFormat::H264
            };
            let mut refresh = StaticRefresh::new(
                VideoSource::Monitor,
                codec_format,
                &config,
                &sp,
                &recorder,
                0,
                1920,
                1080,
            );
            for quality in [0.1, BR_SPEED, BR_BALANCED, BR_BEST] {
                let limit = max_repeat_frames(codec_format, quality, expected);
                assert_output_budget(&mut refresh, &sp, quality, limit);
            }
        }
    }

    #[test]
    fn videotoolbox_budget_is_tightly_bounded_and_small_p_frames_early_stop() {
        use base::message_proto::{EncodedVideoFrame, EncodedVideoFrames};

        for codec in [CodecFormat::H264, CodecFormat::H265] {
            let budgets = [0.1, BR_SPEED, BR_BALANCED, BR_BEST]
                .map(|q| max_repeat_frames(codec, q, HardwareBackend::VideoToolbox));
            assert_eq!(budgets, [10, 8, 8, 6]);
            assert!(budgets.iter().all(|&b| (6..=10).contains(&b)));
        }

        struct SizedFrameEncoder {
            sizes: std::collections::VecDeque<(usize, bool)>,
            calls: Rc<Cell<usize>>,
        }

        impl EncoderApi for SizedFrameEncoder {
            fn new(_: EncoderCfg, _: bool) -> ResultType<Self> {
                unreachable!()
            }

            fn encode_to_message(&mut self, _: EncodeInput, _: i64) -> ResultType<VideoFrame> {
                self.calls.set(self.calls.get() + 1);
                let (bytes, key) = self.sizes.pop_front().unwrap_or((512, false));
                let mut vf = VideoFrame::new();
                vf.set_h265s(EncodedVideoFrames {
                    frames: vec![EncodedVideoFrame {
                        data: vec![0u8; bytes].into(),
                        key,
                        ..Default::default()
                    }],
                    ..Default::default()
                });
                Ok(vf)
            }

            fn yuvfmt(&self) -> EncodeYuvFormat {
                unreachable!()
            }

            #[cfg(feature = "vram")]
            fn input_texture(&self) -> bool {
                false
            }

            fn set_quality(&mut self, _: f32) -> ResultType<()> {
                unreachable!()
            }

            fn bitrate(&self) -> u32 {
                0
            }

            fn support_changing_quality(&self) -> bool {
                false
            }

            fn latency_free(&self) -> bool {
                true
            }

            fn is_hardware(&self) -> bool {
                true
            }

            fn disable(&self) {
                unreachable!()
            }
        }

        let sp = GenericService::new("vt-early-stop-test".to_owned(), false);
        let recorder = Arc::new(Mutex::new(None));
        let mut refresh = new_refresh(
            VideoSource::Monitor,
            CodecFormat::H265,
            &sp,
            &recorder,
            0,
            1920,
            1080,
        );
        refresh.hardware_backend = HardwareBackend::VideoToolbox;

        // 1st repeat: large refinement (12 KB), 2nd repeat: tiny P-skip (900 B <= 2048 B) ->
        // sends 2nd frame and early-stops instead of burning all 8 frames.
        let calls = Rc::new(Cell::new(0));
        let mut encoder = Encoder {
            codec: Box::new(SizedFrameEncoder {
                sizes: vec![(12_000, false), (900, false), (900, false)].into(),
                calls: Rc::clone(&calls),
            }),
        };
        refresh.on_frame(&EncodeInput::YUV(&[1]));
        refresh.on_encoded(true);
        for _ in 0..8 {
            refresh.elapsed_since_encode = Duration::from_secs(1);
            refresh
                .try_encode(
                    &[1],
                    Duration::from_millis(33),
                    BR_BALANCED,
                    Instant::now(),
                    0,
                    &mut encoder,
                    &mut VideoFrameController::new(0),
                )
                .unwrap();
        }
        assert_eq!(calls.get(), 2);

        // Two consecutive <= 4096 B frames also early-stop after 2 frames, while a new motion
        // frame completely resets the budget & streak.
        let calls2 = Rc::new(Cell::new(0));
        let mut encoder2 = Encoder {
            codec: Box::new(SizedFrameEncoder {
                sizes: vec![(3_500, false), (3_200, false), (3_200, false)].into(),
                calls: Rc::clone(&calls2),
            }),
        };
        refresh.on_frame(&EncodeInput::YUV(&[1]));
        refresh.on_encoded(true);
        for _ in 0..8 {
            refresh.elapsed_since_encode = Duration::from_secs(1);
            refresh
                .try_encode(
                    &[1],
                    Duration::from_millis(33),
                    BR_BALANCED,
                    Instant::now(),
                    0,
                    &mut encoder2,
                    &mut VideoFrameController::new(0),
                )
                .unwrap();
        }
        assert_eq!(calls2.get(), 2);

        // A keyframe never triggers early-stop.
        let calls3 = Rc::new(Cell::new(0));
        let mut encoder3 = Encoder {
            codec: Box::new(SizedFrameEncoder {
                sizes: vec![(512, true), (12_000, false), (12_000, false)].into(),
                calls: Rc::clone(&calls3),
            }),
        };
        refresh.on_frame(&EncodeInput::YUV(&[1]));
        refresh.on_encoded(true);
        for _ in 0..3 {
            refresh.elapsed_since_encode = Duration::from_secs(1);
            refresh
                .try_encode(
                    &[1],
                    Duration::from_millis(33),
                    BR_BALANCED,
                    Instant::now(),
                    0,
                    &mut encoder3,
                    &mut VideoFrameController::new(0),
                )
                .unwrap();
        }
        assert_eq!(calls3.get(), 3);
    }

    #[test]
    #[cfg(feature = "vram")]
    fn vram_config_resolves_ffmpeg_to_the_actual_hardware_backend() {
        let sp = GenericService::new("repeat-vram-backend-test".to_owned(), false);
        let recorder = Arc::new(Mutex::new(None));
        for (vendor, expected) in [
            ("NV", HardwareBackend::Nvenc),
            ("MFX", HardwareBackend::Qsv),
            ("AMF", HardwareBackend::Amf),
            ("FFMPEG", HardwareBackend::Other),
        ] {
            let config = EncoderCfg::VRAM(scrap::vram::VRamEncoderConfig {
                device: Default::default(),
                width: 1920,
                height: 1080,
                quality: BR_BALANCED,
                keyframe_interval: None,
                feature: serde_json::from_value(serde_json::json!({
                    "driver": "FFMPEG",
                    "vendor": vendor,
                    "luid": 0,
                    "data_format": "H264",
                }))
                .unwrap(),
            });
            let mut refresh = StaticRefresh::new(
                VideoSource::Monitor,
                CodecFormat::H264,
                &config,
                &sp,
                &recorder,
                0,
                1920,
                1080,
            );
            for quality in [0.1, BR_SPEED, BR_BALANCED, BR_BEST] {
                let limit = max_repeat_frames(CodecFormat::H264, quality, expected);
                assert_output_budget(&mut refresh, &sp, quality, limit);
            }
        }
    }

    #[test]
    fn videotoolbox_static_refresh_starts_at_33ms_and_refines_at_60fps() {
        let sp = GenericService::new("test".to_owned(), true);
        let recorder = Arc::new(Mutex::new(None));
        let mut refresh = new_refresh(
            VideoSource::Monitor,
            CodecFormat::H265,
            &sp,
            &recorder,
            0,
            1920,
            1080,
        );
        refresh.hardware_backend = HardwareBackend::VideoToolbox;

        let calls = Rc::new(Cell::new(0));
        refresh.on_frame(&EncodeInput::YUV(&[1]));
        refresh.on_encoded(true);

        // Before 33ms, no refinement frame fires.
        refresh.elapsed_since_encode = Duration::from_millis(20);
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(16));
        assert_eq!(calls.get(), 0);

        // At 33ms (vs 100ms on non-VideoToolbox backends), first sharpening frame fires promptly.
        refresh.elapsed_since_encode = Duration::from_millis(33);
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(16));
        assert_eq!(calls.get(), 1);

        // Subsequent sharpening frames can refine at 60fps (~16.7ms).
        refresh.elapsed_since_encode = Duration::from_secs(1) / 60;
        attempt(&mut refresh, &calls, &[1], Duration::from_millis(16));
        assert_eq!(calls.get(), 2);
    }
}

#[cfg(test)]
mod error_tests;

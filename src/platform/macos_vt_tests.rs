use crate::platform::macos::{
    vibe_macos_register_zerocopy_texture_cb, vibe_macos_zerocopy_texture_has_callback,
    vibe_macos_zerocopy_texture_set_frame, ZEROCOPY_CB_TEST_LOCK,
};
use base::message_proto::{video_frame, EncodedVideoFrame, EncodedVideoFrames};
use hbb_common::bytes::Bytes;
use scrap::{
    codec::{EncoderApi, EncoderCfg},
    macos_vt::{
        mac_cv_pixel_buffer_format, reset_mac_vt_encode_disabled_for_test, MacCvPixelBuffer,
        MacVtDecodePixelFormat, MacVtDecodeStatus, MacVtDecoder, MacVtEncoder, MacVtEncoderConfig,
    },
    quartz::ffi::{
        CFAllocatorRef, CFDictionaryRef, CFNumberCreate, CFNumberType, CFRelease, CFStringRef,
        IOSurfaceGetBaseAddressOfPlane, IOSurfaceGetBytesPerRowOfPlane, IOSurfaceLock,
        IOSurfaceRef, IOSurfaceUnlock, kCFTypeDictionaryKeyCallBacks,
        kCFTypeDictionaryValueCallBacks, CFDictionaryCreate, SURFACE_LOCK_READ_ONLY,
    },
    CodecFormat, EncodeInput, ImageTexture,
};
use std::{
    ffi::c_void,
    ptr, slice,
    sync::atomic::{AtomicU64, AtomicUsize, Ordering},
    time::Instant,
};

const PIXFMT_32BGRA: u32 = u32::from_be_bytes(*b"BGRA");
const PIXFMT_420V: u32 = u32::from_be_bytes(*b"420v");
const CV_PIXEL_BUFFER_LOCK_READ_ONLY: u64 = 1;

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
    static kCVImageBufferColorPrimariesKey: CFStringRef;
    static kCVImageBufferColorPrimaries_P3_D65: CFStringRef;
    static kCVImageBufferTransferFunctionKey: CFStringRef;
    static kCVImageBufferTransferFunction_sRGB: CFStringRef;
    static kCVImageBufferYCbCrMatrixKey: CFStringRef;
    static kCVImageBufferYCbCrMatrix_ITU_R_709_2: CFStringRef;

    fn CFArrayCreate(
        allocator: CFAllocatorRef,
        values: *const *const c_void,
        num_values: isize,
        callbacks: *const c_void,
    ) -> *mut c_void;
    fn CFEqual(cf1: *const c_void, cf2: *const c_void) -> u8;
    fn IOSurfaceCreate(properties: CFDictionaryRef) -> IOSurfaceRef;

    fn CVBufferCopyAttachment(
        buffer: *mut c_void,
        key: CFStringRef,
        attachment_mode: *mut u32,
    ) -> *const c_void;
    fn CVPixelBufferGetWidth(pb: *mut c_void) -> usize;
    fn CVPixelBufferGetHeight(pb: *mut c_void) -> usize;
    fn CVPixelBufferGetPixelFormatType(pb: *mut c_void) -> u32;
    fn CVPixelBufferGetPlaneCount(pb: *mut c_void) -> usize;
    fn CVPixelBufferGetIOSurface(pb: *mut c_void) -> IOSurfaceRef;
    fn CVPixelBufferLockBaseAddress(pb: *mut c_void, flags: u64) -> i32;
    fn CVPixelBufferUnlockBaseAddress(pb: *mut c_void, flags: u64) -> i32;
    fn CVPixelBufferGetBaseAddress(pb: *mut c_void) -> *mut c_void;
    fn CVPixelBufferGetBytesPerRow(pb: *mut c_void) -> usize;
    fn CVPixelBufferGetBaseAddressOfPlane(pb: *mut c_void, plane_index: usize) -> *mut c_void;
    fn CVPixelBufferGetBytesPerRowOfPlane(pb: *mut c_void, plane_index: usize) -> usize;
}

pub(crate) struct OwnedIoSurface(pub(crate) IOSurfaceRef);

impl Drop for OwnedIoSurface {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe {
                CFRelease(self.0);
            }
            self.0 = ptr::null_mut();
        }
    }
}

fn cf_i32(val: i32) -> *mut c_void {
    unsafe {
        CFNumberCreate(
            ptr::null_mut(),
            CFNumberType::SInt32,
            &val as *const i32 as *const c_void,
        )
    }
}

pub(crate) fn create_nv12_iosurface(
    width: usize,
    height: usize,
    pattern_seed: usize,
) -> OwnedIoSurface {
    assert!(width >= 16 && height >= 16 && width % 2 == 0 && height % 2 == 0);
    let align64 = |v: usize| (v + 63) & !63;
    let y_bpr = align64(width);
    let y_size = y_bpr * height;
    let uv_w = width / 2;
    let uv_h = height / 2;
    let uv_bpr = align64(width);
    let uv_size = uv_bpr * uv_h;
    let total_size = y_size + uv_size;

    unsafe {
        let make_plane_dict = |pw: usize, ph: usize, bpr: usize, bpe: usize, off: usize, sz: usize| {
            let n_w = cf_i32(pw as i32);
            let n_h = cf_i32(ph as i32);
            let n_bpr = cf_i32(bpr as i32);
            let n_bpe = cf_i32(bpe as i32);
            let n_off = cf_i32(off as i32);
            let n_sz = cf_i32(sz as i32);
            let keys = [
                kIOSurfacePlaneWidth,
                kIOSurfacePlaneHeight,
                kIOSurfacePlaneBytesPerRow,
                kIOSurfacePlaneBytesPerElement,
                kIOSurfacePlaneOffset,
                kIOSurfacePlaneSize,
            ];
            let vals = [n_w, n_h, n_bpr, n_bpe, n_off, n_sz];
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
        let planes_arr_vals: [*const c_void; 2] = [plane0 as *const c_void, plane1 as *const c_void];
        let planes = CFArrayCreate(
            ptr::null_mut(),
            planes_arr_vals.as_ptr(),
            2,
            &kCFTypeArrayCallBacks,
        );
        CFRelease(plane0);
        CFRelease(plane1);

        let n_w = cf_i32(width as i32);
        let n_h = cf_i32(height as i32);
        let n_fmt = cf_i32(PIXFMT_420V as i32);
        let n_alloc = cf_i32(total_size as i32);

        let keys = [
            kIOSurfaceWidth,
            kIOSurfaceHeight,
            kIOSurfacePixelFormat,
            kIOSurfaceAllocSize,
            kIOSurfacePlaneInfo,
        ];
        let vals = [n_w, n_h, n_fmt, n_alloc, planes];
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
        assert!(!surface.is_null(), "IOSurfaceCreate failed");

        assert_eq!(IOSurfaceLock(surface, 0, ptr::null_mut()), 0);
        let y_ptr = IOSurfaceGetBaseAddressOfPlane(surface, 0) as *mut u8;
        let y_stride = IOSurfaceGetBytesPerRowOfPlane(surface, 0);
        let uv_ptr = IOSurfaceGetBaseAddressOfPlane(surface, 1) as *mut u8;
        let uv_stride = IOSurfaceGetBytesPerRowOfPlane(surface, 1);

        for y in 0..height {
            let row = slice::from_raw_parts_mut(y_ptr.add(y * y_stride), width);
            for (x, px) in row.iter_mut().enumerate() {
                // Video-range luma [32..220] with moving diagonal stripes.
                *px = 32 + (((x + y + pattern_seed * 7) % 188) as u8);
            }
        }
        for y in 0..uv_h {
            let row = slice::from_raw_parts_mut(uv_ptr.add(y * uv_stride), width);
            for x in (0..width).step_by(2) {
                row[x] = 96 + (((x / 2 + pattern_seed * 3) % 64) as u8);
                row[x + 1] = 160 - (((y + pattern_seed * 5) % 64) as u8);
            }
        }
        assert_eq!(IOSurfaceUnlock(surface, 0, ptr::null_mut()), 0);
        OwnedIoSurface(surface)
    }
}

fn assert_valid_metal_bgra_pixelbuffer(pb: *mut c_void, expected_w: usize, expected_h: usize) {
    assert!(!pb.is_null(), "decoded CVPixelBuffer is null");
    unsafe {
        assert_eq!(CVPixelBufferGetWidth(pb), expected_w);
        assert_eq!(CVPixelBufferGetHeight(pb), expected_h);
        assert_eq!(
            CVPixelBufferGetPixelFormatType(pb),
            PIXFMT_32BGRA,
            "CVPixelBuffer must be 32BGRA for FlutterTexture Metal"
        );
        let surface = CVPixelBufferGetIOSurface(pb);
        assert!(
            !surface.is_null(),
            "decoded CVPixelBuffer must be IOSurface-backed for zero-copy Metal rendering"
        );

        assert_eq!(
            CVPixelBufferLockBaseAddress(pb, CV_PIXEL_BUFFER_LOCK_READ_ONLY),
            0
        );
        let base = CVPixelBufferGetBaseAddress(pb) as *const u8;
        let bpr = CVPixelBufferGetBytesPerRow(pb);
        assert!(!base.is_null());
        assert!(bpr >= expected_w * 4);
        let first_row = slice::from_raw_parts(base, expected_w * 4);
        let non_zero = first_row.iter().any(|&b| b != 0);
        assert_eq!(
            CVPixelBufferUnlockBaseAddress(pb, CV_PIXEL_BUFFER_LOCK_READ_ONLY),
            0
        );
        assert!(non_zero, "decoded BGRA pixels must not be all zero");
    }
}

fn assert_valid_metal_nv12_pixelbuffer(pb: *mut c_void, expected_w: usize, expected_h: usize) {
    assert!(!pb.is_null(), "decoded NV12 CVPixelBuffer is null");
    unsafe {
        assert_eq!(CVPixelBufferGetWidth(pb), expected_w);
        assert_eq!(CVPixelBufferGetHeight(pb), expected_h);
        assert_eq!(
            CVPixelBufferGetPixelFormatType(pb),
            PIXFMT_420V,
            "CVPixelBuffer must be 420v (NV12 bi-planar video range) for native Metal Canvas"
        );
        assert_eq!(mac_cv_pixel_buffer_format(pb), PIXFMT_420V);
        assert_eq!(CVPixelBufferGetPlaneCount(pb), 2);
        let surface = CVPixelBufferGetIOSurface(pb);
        assert!(
            !surface.is_null(),
            "decoded 420v CVPixelBuffer must be IOSurface-backed for zero-copy Metal rendering"
        );

        assert_eq!(
            CVPixelBufferLockBaseAddress(pb, CV_PIXEL_BUFFER_LOCK_READ_ONLY),
            0
        );
        let y_base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) as *const u8;
        let y_bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
        let uv_base = CVPixelBufferGetBaseAddressOfPlane(pb, 1) as *const u8;
        let uv_bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
        assert!(!y_base.is_null() && !uv_base.is_null());
        assert!(y_bpr >= expected_w && uv_bpr >= expected_w);
        let y_row = slice::from_raw_parts(y_base, expected_w);
        let uv_row = slice::from_raw_parts(uv_base, expected_w);
        let y_non_zero = y_row.iter().any(|&b| b != 0);
        let uv_non_zero = uv_row.iter().any(|&b| b != 0);
        assert_eq!(
            CVPixelBufferUnlockBaseAddress(pb, CV_PIXEL_BUFFER_LOCK_READ_ONLY),
            0
        );
        assert!(y_non_zero, "decoded 420v Y plane must not be all zero");
        assert!(uv_non_zero, "decoded 420v UV plane must not be all zero");

        let assert_attachment = |key: CFStringRef, expected: CFStringRef, label: &str| {
            let val = CVBufferCopyAttachment(pb, key, ptr::null_mut());
            assert!(
                !val.is_null(),
                "decoded 420v CVPixelBuffer missing {} color attachment",
                label
            );
            let eq = CFEqual(val, expected as *const c_void) != 0;
            CFRelease(val as *mut c_void);
            assert!(
                eq,
                "decoded 420v CVPixelBuffer {} attachment did not match expected P3/sRGB/BT.709 tag",
                label
            );
        };
        assert_attachment(
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_P3_D65,
            "ColorPrimaries (P3_D65)",
        );
        assert_attachment(
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_sRGB,
            "TransferFunction (sRGB)",
        );
        assert_attachment(
            kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            "YCbCrMatrix (ITU_R_709_2)",
        );
    }
}

fn extract_encoded_frames(vf: &base::message_proto::VideoFrame) -> &EncodedVideoFrames {
    match vf.union.as_ref().expect("missing video frame union") {
        video_frame::Union::H264s(frames) | video_frame::Union::H265s(frames) => frames,
        other => panic!("unexpected video frame union: {:?}", other),
    }
}

#[test]
fn h265_and_h264_zerocopy_hardware_roundtrip() {
    reset_mac_vt_encode_disabled_for_test();
    for format in [CodecFormat::H265, CodecFormat::H264] {
        assert!(
            MacVtEncoder::is_available(format),
            "Apple VideoToolbox hardware encoder should be available for {:?}",
            format
        );

        let w = 640;
        let h = 360;
        let mut encoder = MacVtEncoder::new(
            EncoderCfg::MacVt(MacVtEncoderConfig {
                format,
                width: w,
                height: h,
                quality: 1.0,
                keyframe_interval: Some(60),
            }),
            false,
        )
        .expect("create MacVtEncoder");
        assert!(encoder.input_texture());
        assert!(encoder.latency_free());

        let mut decoder = MacVtDecoder::new(format).expect("create MacVtDecoder");
        let surface = create_nv12_iosurface(w, h, 1);

        let vf = encoder
            .encode_to_message(EncodeInput::Texture((surface.0, 0)), 0)
            .expect("encode first frame");
        let frames = extract_encoded_frames(&vf);
        assert!(!frames.frames.is_empty());
        assert!(frames.frames[0].key, "first frame must be keyframe");

        let mut tex = ImageTexture::default();
        assert_eq!(decoder.decode(frames, &mut tex), MacVtDecodeStatus::Frame);
        assert_eq!(tex.w, w);
        assert_eq!(tex.h, h);
        assert_valid_metal_bgra_pixelbuffer(tex.texture, w, h);

        // Also test dynamic bitrate update + second P-frame decode.
        encoder.set_max_bitrate(Some(12_000)).unwrap();
        let surface2 = create_nv12_iosurface(w, h, 2);
        let vf2 = encoder
            .encode_to_message(EncodeInput::Texture((surface2.0, 0)), 33)
            .expect("encode second frame");
        let frames2 = extract_encoded_frames(&vf2);
        assert_eq!(decoder.decode(frames2, &mut tex), MacVtDecodeStatus::Frame);
        assert_valid_metal_bgra_pixelbuffer(tex.texture, w, h);
    }
}

#[test]
fn decoder_live_resolution_switch_mid_stream() {
    reset_mac_vt_encode_disabled_for_test();
    for format in [CodecFormat::H265, CodecFormat::H264] {
        let mut decoder = MacVtDecoder::new(format).expect("create MacVtDecoder");
        let mut tex = ImageTexture::default();

        // Phase 1: 640x360 stream
        let mut enc_small = MacVtEncoder::new(
            EncoderCfg::MacVt(MacVtEncoderConfig {
                format,
                width: 640,
                height: 360,
                quality: 1.0,
                keyframe_interval: Some(60),
            }),
            false,
        )
        .expect("create 640x360 encoder");
        for i in 0..3 {
            let s = create_nv12_iosurface(640, 360, i);
            let vf = enc_small
                .encode_to_message(EncodeInput::Texture((s.0, 0)), (i * 33) as i64)
                .expect("encode small");
            assert_eq!(
                decoder.decode(extract_encoded_frames(&vf), &mut tex),
                MacVtDecodeStatus::Frame
            );
            assert_valid_metal_bgra_pixelbuffer(tex.texture, 640, 360);
        }

        // Phase 2: live switch to 960x540 on the SAME decoder instance
        let mut enc_large = MacVtEncoder::new(
            EncoderCfg::MacVt(MacVtEncoderConfig {
                format,
                width: 960,
                height: 540,
                quality: 1.0,
                keyframe_interval: Some(60),
            }),
            false,
        )
        .expect("create 960x540 encoder");
        for i in 0..3 {
            let s = create_nv12_iosurface(960, 540, i + 10);
            let vf = enc_large
                .encode_to_message(EncodeInput::Texture((s.0, 0)), ((i + 3) * 33) as i64)
                .expect("encode large");
            assert_eq!(
                decoder.decode(extract_encoded_frames(&vf), &mut tex),
                MacVtDecodeStatus::Frame
            );
            assert_eq!(tex.w, 960);
            assert_eq!(tex.h, 540);
            assert_valid_metal_bgra_pixelbuffer(tex.texture, 960, 540);
        }
    }
}

#[test]
fn encoder_repeat_last_for_static_refresh() {
    reset_mac_vt_encode_disabled_for_test();
    let w = 640;
    let h = 360;
    let mut encoder = MacVtEncoder::new(
        EncoderCfg::MacVt(MacVtEncoderConfig {
            format: CodecFormat::H265,
            width: w,
            height: h,
            quality: 1.0,
            keyframe_interval: Some(120),
        }),
        false,
    )
    .expect("create encoder");
    let mut decoder = MacVtDecoder::new(CodecFormat::H265).expect("create decoder");

    // Repeat before any surface was submitted yields empty VideoFrame cleanly.
    let empty_vf = encoder
        .encode_to_message(EncodeInput::Repeat, 0)
        .expect("repeat before first frame");
    assert!(empty_vf.union.is_none());

    // Submit one surface, drop our own OwnedIoSurface reference to verify encoder's SurfacePin
    // independently keeps the IOSurface alive for StaticRefresh!
    {
        let surface = create_nv12_iosurface(w, h, 42);
        let vf = encoder
            .encode_to_message(EncodeInput::Texture((surface.0, 0)), 16)
            .expect("encode initial");
        let mut tex = ImageTexture::default();
        assert_eq!(
            decoder.decode(extract_encoded_frames(&vf), &mut tex),
            MacVtDecodeStatus::Frame
        );
    }

    // Now RepeatLast encodes the pinned IOSurface cleanly.
    let repeat_vf = encoder
        .encode_to_message(EncodeInput::Repeat, 116)
        .expect("repeat last");
    let repeat_frames = extract_encoded_frames(&repeat_vf);
    assert!(!repeat_frames.frames.is_empty());
    let mut tex = ImageTexture::default();
    assert_eq!(
        decoder.decode(repeat_frames, &mut tex),
        MacVtDecodeStatus::Frame
    );
    assert_valid_metal_bgra_pixelbuffer(tex.texture, w, h);
}

#[test]
fn stress_120_frames_roundtrip_and_refcount_safety() {
    reset_mac_vt_encode_disabled_for_test();
    let w = 640;
    let h = 360;
    let mut encoder = MacVtEncoder::new(
        EncoderCfg::MacVt(MacVtEncoderConfig {
            format: CodecFormat::H265,
            width: w,
            height: h,
            quality: 1.0,
            keyframe_interval: Some(60),
        }),
        false,
    )
    .expect("create encoder");
    let mut decoder = MacVtDecoder::new(CodecFormat::H265).expect("create decoder");

    // Pre-create 4 surfaces like SCK's queue_depth=4 ring.
    let surfaces: Vec<OwnedIoSurface> = (0..4)
        .map(|i| create_nv12_iosurface(w, h, i))
        .collect();

    let started = Instant::now();
    for i in 0..120usize {
        let vf = encoder
            .encode_to_message(
                EncodeInput::Texture((surfaces[i % surfaces.len()].0, 0)),
                (i * 16) as i64,
            )
            .expect("encode stress frame");
        let mut tex = ImageTexture::default();
        assert_eq!(
            decoder.decode(extract_encoded_frames(&vf), &mut tex),
            MacVtDecodeStatus::Frame
        );
        // Exercise explicit retain / clone / release refcount pairing.
        let retained = unsafe { MacCvPixelBuffer::retain(tex.texture) }.expect("retain pb");
        let cloned = retained.clone();
        assert_eq!(retained.as_ptr(), cloned.as_ptr());
        drop(cloned);
        drop(retained);
    }
    let elapsed = started.elapsed();
    assert!(
        elapsed.as_secs() < 15,
        "120-frame HW zero-copy roundtrip unexpectedly slow: {:?}",
        elapsed
    );
}

#[test]
fn malformed_and_missing_keyframe_inputs_handled_safely() {
    reset_mac_vt_encode_disabled_for_test();
    let w = 640;
    let h = 360;
    let mut encoder = MacVtEncoder::new(
        EncoderCfg::MacVt(MacVtEncoderConfig {
            format: CodecFormat::H265,
            width: w,
            height: h,
            quality: 1.0,
            keyframe_interval: Some(120),
        }),
        false,
    )
    .expect("create encoder");

    // Encode keyframe (0) and P-frame (1).
    let s0 = create_nv12_iosurface(w, h, 0);
    let _kf = encoder
        .encode_to_message(EncodeInput::Texture((s0.0, 0)), 0)
        .expect("encode kf");
    let s1 = create_nv12_iosurface(w, h, 1);
    let pf = encoder
        .encode_to_message(EncodeInput::Texture((s1.0, 0)), 33)
        .expect("encode pf");
    let pf_frames = extract_encoded_frames(&pf);
    assert!(!pf_frames.frames[0].key, "second frame should be non-keyframe");

    // Feed P-frame into a fresh decoder without VPS/SPS/PPS -> NeedKeyframe.
    let mut fresh_decoder = MacVtDecoder::new(CodecFormat::H265).expect("fresh decoder");
    let mut tex = ImageTexture::default();
    assert_eq!(
        fresh_decoder.decode(pf_frames, &mut tex),
        MacVtDecodeStatus::NeedKeyframe
    );

    // Feed malformed / truncated / garbage Annex-B inputs -> never crash or leak.
    let garbage_samples: &[&[u8]] = &[
        &[],
        &[0x00],
        &[0x00, 0x00, 0x01],
        &[0x00, 0x00, 0x00, 0x01],
        &[0xFF, 0xFE, 0xFD, 0xFC, 0xFB],
        &[0x00, 0x00, 0x00, 0x01, 0x40, 0x01, 0xDE, 0xAD], // truncated HEVC VPS
        &[0x00, 0x00, 0x01, 0x02, 0x01, 0xAA, 0xBB],       // slice before params
    ];
    for sample in garbage_samples {
        let frames = EncodedVideoFrames {
            frames: vec![EncodedVideoFrame {
                data: Bytes::copy_from_slice(sample),
                ..Default::default()
            }],
            ..Default::default()
        };
        let status = fresh_decoder.decode(&frames, &mut tex);
        assert_ne!(status, MacVtDecodeStatus::Frame);
    }
}

#[test]
fn nv12_iosurface_to_rgba_screenshot_conversion() {
    let w = 128;
    let h = 64;
    let surface = create_nv12_iosurface(w, h, 3);
    let rgba = scrap::nv12_iosurface_to_rgba(surface.0, w, h).expect("convert NV12 to RGBA");
    assert_eq!(rgba.len(), w * h * 4);
    assert!(rgba.chunks_exact(4).all(|px| px[3] == 255));
    assert!(rgba.chunks_exact(4).any(|px| px[0] > 0 || px[1] > 0 || px[2] > 0));
    // Verify surface was cleanly unlocked by checking we can lock it read-only again.
    unsafe {
        assert_eq!(IOSurfaceLock(surface.0, SURFACE_LOCK_READ_ONLY, ptr::null_mut()), 0);
        assert_eq!(IOSurfaceUnlock(surface.0, SURFACE_LOCK_READ_ONLY, ptr::null_mut()), 0);
    }
}

#[test]
fn c_abi_texture_callback_bridge_roundtrip() {
    static LAST_HANDLE: AtomicU64 = AtomicU64::new(0);
    static CALL_COUNT: AtomicUsize = AtomicUsize::new(0);

    unsafe extern "C" fn test_cb(handle_id: u64, pb: *mut c_void) -> bool {
        LAST_HANDLE.store(handle_id, Ordering::SeqCst);
        CALL_COUNT.fetch_add(1, Ordering::SeqCst);
        !pb.is_null()
    }

    let _guard = ZEROCOPY_CB_TEST_LOCK.lock().unwrap();
    struct Reset;
    impl Drop for Reset {
        fn drop(&mut self) {
            vibe_macos_register_zerocopy_texture_cb(None);
        }
    }
    let _reset = Reset;

    vibe_macos_register_zerocopy_texture_cb(None);
    assert!(!vibe_macos_zerocopy_texture_has_callback());
    assert!(!vibe_macos_zerocopy_texture_set_frame(1, 0x100usize as *mut c_void));

    CALL_COUNT.store(0, Ordering::SeqCst);
    vibe_macos_register_zerocopy_texture_cb(Some(test_cb));
    assert!(vibe_macos_zerocopy_texture_has_callback());
    // Zero handle or null pixel buffer must return false without invoking cb.
    assert!(!vibe_macos_zerocopy_texture_set_frame(0, 0x100usize as *mut c_void));
    assert!(!vibe_macos_zerocopy_texture_set_frame(7, ptr::null_mut()));
    assert_eq!(CALL_COUNT.load(Ordering::SeqCst), 0);

    // Valid call invokes cb and forwards return value.
    assert!(vibe_macos_zerocopy_texture_set_frame(12345, 0x200usize as *mut c_void));
    assert_eq!(CALL_COUNT.load(Ordering::SeqCst), 1);
    assert_eq!(LAST_HANDLE.load(Ordering::SeqCst), 12345);
}

#[test]
fn mac_vt_encoder_yuvfmt_is_bgra_and_safe_against_fallback_pixelbuffer() {
    reset_mac_vt_encode_disabled_for_test();
    let w = 64;
    let h = 64;
    let encoder = MacVtEncoder::new(
        EncoderCfg::MacVt(MacVtEncoderConfig {
            format: CodecFormat::H265,
            width: w,
            height: h,
            quality: 1.0,
            keyframe_interval: Some(60),
        }),
        false,
    )
    .expect("create MacVtEncoder");

    let fmt = encoder.yuvfmt();
    assert_eq!(fmt.pixfmt, scrap::Pixfmt::BGRA);
    let bgra = vec![0x7Fu8; w * h * 4];
    let frame = scrap::Frame::PixelBuffer(scrap::PixelBuffer::new(&bgra, scrap::Pixfmt::BGRA, w, h));
    let mut yuv = Vec::new();
    let mut mid = Vec::new();
    // Must not panic even if invoked on a BGRA fallback frame.
    let _ = frame.to(fmt, &mut yuv, &mut mid);
}

#[test]
fn decoder_sleep_wake_invalidation_awaits_keyframe_then_recovers_zerocopy() {
    reset_mac_vt_encode_disabled_for_test();
    for format in [CodecFormat::H265, CodecFormat::H264] {
        let w = 640;
        let h = 360;
        let mut encoder = MacVtEncoder::new(
            EncoderCfg::MacVt(MacVtEncoderConfig {
                format,
                width: w,
                height: h,
                quality: 1.0,
                keyframe_interval: Some(120),
            }),
            false,
        )
        .expect("create encoder");
        let mut decoder = MacVtDecoder::new(format).expect("create decoder");
        let mut tex = ImageTexture::default();

        // Decode initial keyframe cleanly.
        let s0 = create_nv12_iosurface(w, h, 0);
        let kf0 = encoder
            .encode_to_message(EncodeInput::Texture((s0.0, 0)), 0)
            .expect("encode kf0");
        assert_eq!(
            decoder.decode(extract_encoded_frames(&kf0), &mut tex),
            MacVtDecodeStatus::Frame
        );
        assert_valid_metal_bgra_pixelbuffer(tex.texture, w, h);

        // Simulate macOS sleep/wake session invalidation.
        decoder.invalidate_session();

        // Feed 5 in-flight P-frames: every one must return NeedKeyframe (never HardwareError).
        for i in 1..=5usize {
            let sp = create_nv12_iosurface(w, h, i);
            let pf = encoder
                .encode_to_message(EncodeInput::Texture((sp.0, 0)), (i as i64) * 33)
                .expect("encode inflight p-frame");
            let pf_frames = extract_encoded_frames(&pf);
            assert!(!pf_frames.frames[0].key, "expected non-keyframe");
            assert_eq!(
                decoder.decode(pf_frames, &mut tex),
                MacVtDecodeStatus::NeedKeyframe,
                "in-flight P-frame {} after sleep/wake must request keyframe without HW error",
                i
            );
        }

        // Next fresh IDR keyframe (from a recreated/forced encoder) must seamlessly recover zero-copy.
        let mut encoder_after_refresh = MacVtEncoder::new(
            EncoderCfg::MacVt(MacVtEncoderConfig {
                format,
                width: w,
                height: h,
                quality: 1.0,
                keyframe_interval: Some(120),
            }),
            false,
        )
        .expect("create refreshed encoder");
        let s_kf = create_nv12_iosurface(w, h, 20);
        let kf1 = encoder_after_refresh
            .encode_to_message(EncodeInput::Texture((s_kf.0, 0)), 200)
            .expect("encode recovery kf");
        assert!(extract_encoded_frames(&kf1).frames[0].key);
        assert_eq!(
            decoder.decode(extract_encoded_frames(&kf1), &mut tex),
            MacVtDecodeStatus::Frame
        );
        assert_valid_metal_bgra_pixelbuffer(tex.texture, w, h);

        // Subsequent P-frame also decodes cleanly on the recovered zero-copy session.
        let s_next = create_nv12_iosurface(w, h, 21);
        let pf_next = encoder_after_refresh
            .encode_to_message(EncodeInput::Texture((s_next.0, 0)), 233)
            .expect("encode post-recovery p-frame");
        assert_eq!(
            decoder.decode(extract_encoded_frames(&pf_next), &mut tex),
            MacVtDecodeStatus::Frame
        );
        assert_valid_metal_bgra_pixelbuffer(tex.texture, w, h);
    }
}

#[test]
fn sck_dirty_rects_filter_skips_empty_and_zero_area_frames() {
    extern "C" {
        fn MacSckDirtyRectsHasAreaForTest(
            rects_xywh: *const f64,
            count: usize,
            mode: i32,
        ) -> bool;
    }

    unsafe {
        // Missing attachment (nil) fails open so we never drop frames if macOS omits the key.
        assert!(MacSckDirtyRectsHasAreaForTest(ptr::null(), 0, 0));

        // Empty array in either NSValue or CFDictionary representation -> static frame, skip!
        assert!(!MacSckDirtyRectsHasAreaForTest(ptr::null(), 0, 1));
        assert!(!MacSckDirtyRectsHasAreaForTest(ptr::null(), 0, 2));

        // Zero-area rects [{0,0,0,0}, {10,20,0,100}, {10,20,100,0}] -> static frame, skip!
        let zero_rects = [0.0, 0.0, 0.0, 0.0, 10.0, 20.0, 0.0, 100.0, 10.0, 20.0, 100.0, 0.0];
        assert!(!MacSckDirtyRectsHasAreaForTest(zero_rects.as_ptr(), 3, 1));
        assert!(!MacSckDirtyRectsHasAreaForTest(zero_rects.as_ptr(), 3, 2));

        // Non-empty rect (even alongside an empty rect) -> deliver frame!
        let dirty_rects = [0.0, 0.0, 0.0, 0.0, 100.0, 200.0, 32.0, 16.0];
        assert!(MacSckDirtyRectsHasAreaForTest(dirty_rects.as_ptr(), 2, 1));
        assert!(MacSckDirtyRectsHasAreaForTest(dirty_rects.as_ptr(), 2, 2));
    }
}

#[test]
fn quartz_frame_skips_iosurface_lock_on_zerocopy_path_and_locks_lazily_on_cpu_read() {
    let w = 128;
    let h = 64;
    let surface = create_nv12_iosurface(w, h, 9);

    // S5 hardware zero-copy path: Frame::new does not acquire IOSurfaceLock.
    let mut frame = unsafe { scrap::quartz::Frame::new(surface.0) };
    assert!(
        !frame.is_locked(),
        "Frame::new must not lock IOSurface for S5 zero-copy path"
    );
    assert_eq!(frame.iosurface(), surface.0);

    // Passing the unlocked IOSurface directly to MacVtEncoder succeeds with zero CPU lock.
    reset_mac_vt_encode_disabled_for_test();
    let mut encoder = MacVtEncoder::new(
        EncoderCfg::MacVt(MacVtEncoderConfig {
            format: CodecFormat::H265,
            width: w,
            height: h,
            quality: scrap::codec::BR_BALANCED,
            keyframe_interval: Some(60),
        }),
        false,
    )
    .expect("create H265 encoder");
    let vf = encoder
        .encode_to_message(EncodeInput::Texture((frame.iosurface(), 0)), 0)
        .expect("encode unlocked IOSurface");
    assert!(!extract_encoded_frames(&vf).frames.is_empty());
    assert!(!frame.is_locked());

    // CPU fallback lazily locks on demand and unlocks cleanly via unlock_for_hardware / Drop.
    let has_planes = frame.nv12_planes().is_some();
    assert!(has_planes);
    assert!(frame.is_locked());
    frame.unlock_for_hardware();
    assert!(!frame.is_locked());
    drop(frame);

    // Verify no leaked IOSurface lock remains.
    unsafe {
        assert_eq!(
            IOSurfaceLock(surface.0, SURFACE_LOCK_READ_ONLY, ptr::null_mut()),
            0
        );
        assert_eq!(
            IOSurfaceUnlock(surface.0, SURFACE_LOCK_READ_ONLY, ptr::null_mut()),
            0
        );
    }
}

#[test]
fn hardware_encoder_dynamic_fps_and_unlocked_bitrate_roundtrip() {
    reset_mac_vt_encode_disabled_for_test();
    let w = 640;
    let h = 360;
    for format in [CodecFormat::H265, CodecFormat::H264] {
        let mut encoder = MacVtEncoder::new(
            EncoderCfg::MacVt(MacVtEncoderConfig {
                format,
                width: w,
                height: h,
                quality: scrap::codec::BR_BALANCED,
                keyframe_interval: Some(120),
            }),
            false,
        )
        .expect("create VT encoder");
        let mut decoder = MacVtDecoder::new(format).expect("create VT decoder");

        // Smoothness-first quadratic unlock increases bitrate above legacy at Balanced
        // and reaches the full slider cap at BR_BEST.
        let legacy_bitrate = encoder.bitrate();
        encoder.set_max_bitrate(Some(30_000)).unwrap();
        assert!(encoder.bitrate() > legacy_bitrate && encoder.bitrate() < 30_000);
        encoder.set_quality(scrap::codec::BR_BEST).unwrap();
        assert_eq!(encoder.bitrate(), 30_000);
        encoder.set_quality(scrap::codec::BR_BALANCED).unwrap();
        encoder.set_fps(60).unwrap();
        assert_eq!(encoder.fps(), 60);

        let mut tex = ImageTexture::default();
        for (idx, next_fps) in [(0usize, 60u32), (1, 15), (2, 30)] {
            encoder.set_fps(next_fps).unwrap();
            assert_eq!(encoder.fps(), next_fps);
            let s = create_nv12_iosurface(w, h, idx + 50);
            let vf = encoder
                .encode_to_message(EncodeInput::Texture((s.0, 0)), (idx * 33) as i64)
                .expect("encode frame after dynamic fps update");
            assert_eq!(
                decoder.decode(extract_encoded_frames(&vf), &mut tex),
                MacVtDecodeStatus::Frame
            );
            assert_valid_metal_bgra_pixelbuffer(tex.texture, w, h);
        }

        // In-place keyframe refresh emits a real decodable IDR on Repeat without recreating
        // the encoder or ScreenCaptureKit stream.
        assert!(encoder.request_keyframe());
        let key_vf = encoder
            .encode_to_message(EncodeInput::Repeat, 120)
            .expect("repeat keyframe");
        let key_frames = extract_encoded_frames(&key_vf);
        assert!(
            key_frames.frames.iter().any(|f| f.key),
            "expected in-place refresh Repeat to emit a keyframe for {:?}",
            format
        );
        let mut fresh_decoder = MacVtDecoder::new(format).expect("create fresh VT decoder");
        assert_eq!(
            fresh_decoder.decode(key_frames, &mut tex),
            MacVtDecodeStatus::Frame
        );
        assert_valid_metal_bgra_pixelbuffer(tex.texture, w, h);
    }
}

fn run_nv12_420v_hardware_roundtrip(format: CodecFormat) {
    reset_mac_vt_encode_disabled_for_test();
    assert!(
        MacVtEncoder::is_available(format),
        "Apple VideoToolbox hardware encoder should be available for {:?}",
        format
    );

    let w = 640;
    let h = 360;
    let mut encoder = MacVtEncoder::new(
        EncoderCfg::MacVt(MacVtEncoderConfig {
            format,
            width: w,
            height: h,
            quality: 1.0,
            keyframe_interval: Some(60),
        }),
        false,
    )
    .expect("create MacVtEncoder");
    let mut decoder =
        MacVtDecoder::new_with_format(format, MacVtDecodePixelFormat::Nv12_420v)
            .expect("create 420v MacVtDecoder");
    assert_eq!(decoder.pixel_format(), MacVtDecodePixelFormat::Nv12_420v);

    let mut tex = ImageTexture::default();
    let s0 = create_nv12_iosurface(w, h, 101);
    let vf0 = encoder
        .encode_to_message(EncodeInput::Texture((s0.0, 0)), 0)
        .expect("encode IDR");
    let f0 = extract_encoded_frames(&vf0);
    assert!(f0.frames[0].key);
    assert_eq!(decoder.decode(f0, &mut tex), MacVtDecodeStatus::Frame);
    assert_valid_metal_nv12_pixelbuffer(tex.texture, w, h);
    let retained = unsafe { MacCvPixelBuffer::retain(tex.texture) }.expect("retain 420v pb");
    assert_eq!(retained.pixel_format(), PIXFMT_420V);
    drop(retained);

    let s1 = create_nv12_iosurface(w, h, 102);
    let vf1 = encoder
        .encode_to_message(EncodeInput::Texture((s1.0, 0)), 33)
        .expect("encode P-frame");
    let f1 = extract_encoded_frames(&vf1);
    assert!(!f1.frames[0].key);
    assert_eq!(decoder.decode(f1, &mut tex), MacVtDecodeStatus::Frame);
    assert_valid_metal_nv12_pixelbuffer(tex.texture, w, h);
}

#[test]
fn h265_nv12_420v_zerocopy_hardware_roundtrip() {
    run_nv12_420v_hardware_roundtrip(CodecFormat::H265);
}

#[test]
fn h264_nv12_420v_zerocopy_hardware_roundtrip() {
    run_nv12_420v_hardware_roundtrip(CodecFormat::H264);
}

#[test]
fn decoder_runtime_pixel_format_hot_switch_nv12_and_bgra() {
    extern "C" {
        fn MacVtDecoderCreateWithFormat(codec_id: i32, pixel_format: i32) -> *mut c_void;
        fn MacVtDecoderSetOutputFormat(handle: *mut c_void, pixel_format: i32) -> bool;
        fn MacCvPixelBufferGetPixelFormat(pixel_buffer: *const c_void) -> u32;
        fn MacVtDecoderDestroy(handle: *mut c_void);
    }

    // Verify C ABI bounds checks on invalid pixel format / null pointers.
    unsafe {
        assert!(MacVtDecoderCreateWithFormat(2, 99).is_null());
        assert!(MacVtDecoderCreateWithFormat(2, -1).is_null());
        assert!(!MacVtDecoderSetOutputFormat(ptr::null_mut(), 0));
        assert_eq!(MacCvPixelBufferGetPixelFormat(ptr::null()), 0);
        let raw_dec = MacVtDecoderCreateWithFormat(2, 1);
        assert!(!raw_dec.is_null());
        assert!(!MacVtDecoderSetOutputFormat(raw_dec, 42));
        MacVtDecoderDestroy(raw_dec);
    }

    reset_mac_vt_encode_disabled_for_test();
    let w = 640;
    let h = 360;
    for format in [CodecFormat::H265, CodecFormat::H264] {
        let mut encoder = MacVtEncoder::new(
            EncoderCfg::MacVt(MacVtEncoderConfig {
                format,
                width: w,
                height: h,
                quality: 1.0,
                keyframe_interval: Some(300),
            }),
            false,
        )
        .expect("create encoder");
        let mut decoder =
            MacVtDecoder::new_with_format(format, MacVtDecodePixelFormat::Nv12_420v)
                .expect("create decoder");
        let mut tex = ImageTexture::default();
        let mut pts_ms: i64 = 0;

        // Initial IDR decodes as 420v.
        let s0 = create_nv12_iosurface(w, h, 1);
        let kf0 = encoder
            .encode_to_message(EncodeInput::Texture((s0.0, 0)), pts_ms)
            .expect("encode kf0");
        assert_eq!(
            decoder.decode(extract_encoded_frames(&kf0), &mut tex),
            MacVtDecodeStatus::Frame
        );
        assert_valid_metal_nv12_pixelbuffer(tex.texture, w, h);

        // No-op switch to the same format keeps decoding P-frames without requesting keyframe.
        assert!(decoder.set_output_format(MacVtDecodePixelFormat::Nv12_420v));
        pts_ms += 16;
        let s_noop = create_nv12_iosurface(w, h, 2);
        let pf_noop = encoder
            .encode_to_message(EncodeInput::Texture((s_noop.0, 0)), pts_ms)
            .expect("encode noop p-frame");
        assert!(!extract_encoded_frames(&pf_noop).frames[0].key);
        assert_eq!(
            decoder.decode(extract_encoded_frames(&pf_noop), &mut tex),
            MacVtDecodeStatus::Frame
        );
        assert_valid_metal_nv12_pixelbuffer(tex.texture, w, h);

        // Repeatedly hot-switch between 32BGRA and 420v on the same decoder instance.
        let transitions = [
            MacVtDecodePixelFormat::Bgra32,
            MacVtDecodePixelFormat::Nv12_420v,
            MacVtDecodePixelFormat::Bgra32,
            MacVtDecodePixelFormat::Nv12_420v,
            MacVtDecodePixelFormat::Bgra32,
            MacVtDecodePixelFormat::Nv12_420v,
        ];
        for (step, target_fmt) in transitions.into_iter().enumerate() {
            assert!(decoder.set_output_format(target_fmt));
            assert_eq!(decoder.pixel_format(), target_fmt);

            // Same-GOP P-frames must return NeedKeyframe (never HardwareError).
            for p_idx in 0..3usize {
                pts_ms += 16;
                let sp = create_nv12_iosurface(w, h, 10 + step * 10 + p_idx);
                let pf = encoder
                    .encode_to_message(EncodeInput::Texture((sp.0, 0)), pts_ms)
                    .expect("encode inflight P-frame");
                let pf_frames = extract_encoded_frames(&pf);
                assert!(!pf_frames.frames[0].key);
                assert_eq!(
                    decoder.decode(pf_frames, &mut tex),
                    MacVtDecodeStatus::NeedKeyframe,
                    "{:?} step {} P-frame {} after hot-switch to {:?} must request keyframe",
                    format,
                    step,
                    p_idx,
                    target_fmt
                );
            }

            // Next IDR recovers seamlessly in the new pixel format.
            assert!(encoder.request_keyframe());
            pts_ms += 16;
            let sk = create_nv12_iosurface(w, h, 200 + step);
            let kf = encoder
                .encode_to_message(EncodeInput::Texture((sk.0, 0)), pts_ms)
                .expect("encode recovery IDR");
            let kf_frames = extract_encoded_frames(&kf);
            assert!(kf_frames.frames[0].key);
            assert_eq!(
                decoder.decode(kf_frames, &mut tex),
                MacVtDecodeStatus::Frame
            );
            match target_fmt {
                MacVtDecodePixelFormat::Bgra32 => {
                    assert_valid_metal_bgra_pixelbuffer(tex.texture, w, h)
                }
                MacVtDecodePixelFormat::Nv12_420v => {
                    assert_valid_metal_nv12_pixelbuffer(tex.texture, w, h)
                }
            }

            // Following P-frame continues decoding cleanly in the new pixel format.
            pts_ms += 16;
            let sp_after = create_nv12_iosurface(w, h, 300 + step);
            let pf_after = encoder
                .encode_to_message(EncodeInput::Texture((sp_after.0, 0)), pts_ms)
                .expect("encode post-recovery P-frame");
            assert!(!extract_encoded_frames(&pf_after).frames[0].key);
            assert_eq!(
                decoder.decode(extract_encoded_frames(&pf_after), &mut tex),
                MacVtDecodeStatus::Frame
            );
            match target_fmt {
                MacVtDecodePixelFormat::Bgra32 => {
                    assert_valid_metal_bgra_pixelbuffer(tex.texture, w, h)
                }
                MacVtDecodePixelFormat::Nv12_420v => {
                    assert_valid_metal_nv12_pixelbuffer(tex.texture, w, h)
                }
            }
        }
    }
}

#[test]
fn benchmark_decode_latency_420v_vs_32bgra() {
    reset_mac_vt_encode_disabled_for_test();
    const W: usize = 2560;
    const H: usize = 1600;
    const WARMUP: usize = 5;
    const MEASURED: usize = 60;
    const TOTAL: usize = WARMUP + MEASURED;

    let surfaces: Vec<OwnedIoSurface> = (0..4)
        .map(|i| create_nv12_iosurface(W, H, i + 1))
        .collect();

    let summarize = |mut samples_us: Vec<f64>| -> (f64, f64, f64) {
        samples_us.sort_by(|a, b| a.total_cmp(b));
        let p50 = samples_us[samples_us.len() / 2];
        let p95 = samples_us[((samples_us.len() - 1) * 95) / 100];
        let mean = samples_us.iter().sum::<f64>() / samples_us.len() as f64;
        (p50, p95, mean)
    };

    for format in [CodecFormat::H265, CodecFormat::H264] {
        let mut encoder = MacVtEncoder::new(
            EncoderCfg::MacVt(MacVtEncoderConfig {
                format,
                width: W,
                height: H,
                quality: scrap::codec::BR_BALANCED,
                keyframe_interval: Some(120),
            }),
            false,
        )
        .expect("create benchmark encoder");

        let mut encoded_stream = Vec::with_capacity(TOTAL);
        for i in 0..TOTAL {
            let vf = encoder
                .encode_to_message(
                    EncodeInput::Texture((surfaces[i % surfaces.len()].0, 0)),
                    (i as i64) * 16,
                )
                .expect("encode benchmark frame");
            encoded_stream.push(vf);
        }

        let measure = |pixfmt: MacVtDecodePixelFormat| -> (f64, f64, f64) {
            let mut dec = MacVtDecoder::new_with_format(format, pixfmt)
                .expect("create benchmark decoder");
            let mut tex = ImageTexture::default();
            let mut samples_us = Vec::with_capacity(MEASURED);
            for (idx, vf) in encoded_stream.iter().enumerate() {
                let frames = extract_encoded_frames(vf);
                let t0 = Instant::now();
                let st = dec.decode(frames, &mut tex);
                let dt_us = t0.elapsed().as_secs_f64() * 1_000_000.0;
                assert_eq!(st, MacVtDecodeStatus::Frame);
                if idx == WARMUP {
                    match pixfmt {
                        MacVtDecodePixelFormat::Bgra32 => {
                            assert_valid_metal_bgra_pixelbuffer(tex.texture, W, H)
                        }
                        MacVtDecodePixelFormat::Nv12_420v => {
                            assert_valid_metal_nv12_pixelbuffer(tex.texture, W, H)
                        }
                    }
                }
                if idx >= WARMUP {
                    samples_us.push(dt_us);
                }
            }
            summarize(samples_us)
        };

        let (bgra_p50, bgra_p95, bgra_mean) = measure(MacVtDecodePixelFormat::Bgra32);
        let (nv12_p50, nv12_p95, nv12_mean) = measure(MacVtDecodePixelFormat::Nv12_420v);
        println!(
            "[E2a-1 {:?} {}x{} {}f] 32BGRA: p50={:.1}us ({:.3}ms) p95={:.1}us mean={:.1}us ({:.3}ms) | \
             420v: p50={:.1}us ({:.3}ms) p95={:.1}us mean={:.1}us ({:.3}ms) | \
             delta_p50={:+.1}us ({:+.3}ms)",
            format,
            W,
            H,
            MEASURED,
            bgra_p50,
            bgra_p50 / 1000.0,
            bgra_p95,
            bgra_mean,
            bgra_mean / 1000.0,
            nv12_p50,
            nv12_p50 / 1000.0,
            nv12_p95,
            nv12_mean,
            nv12_mean / 1000.0,
            nv12_p50 - bgra_p50,
            (nv12_p50 - bgra_p50) / 1000.0,
        );
    }
}

#[test]
fn promotion_120fps_resolution_and_codec_gate_matrix() {
    use scrap::macos_vt::mac_vt_supports_120fps;

    // Supported: HEVC <= 2560x1600
    assert!(mac_vt_supports_120fps(CodecFormat::H265, 2560, 1600));
    assert!(mac_vt_supports_120fps(CodecFormat::H265, 2560, 1440));
    assert!(mac_vt_supports_120fps(CodecFormat::H265, 1920, 1080));
    assert!(mac_vt_supports_120fps(CodecFormat::H265, 1440, 900));

    // Rejected: > 2560x1600 (Retina 3024x1964, 4K, 5K), H.264, VP9, zero dims
    assert!(!mac_vt_supports_120fps(CodecFormat::H265, 3024, 1964));
    assert!(!mac_vt_supports_120fps(CodecFormat::H265, 3840, 2160));
    assert!(!mac_vt_supports_120fps(CodecFormat::H265, 5120, 2880));
    assert!(!mac_vt_supports_120fps(CodecFormat::H265, 2562, 1600));
    assert!(!mac_vt_supports_120fps(CodecFormat::H265, 2560, 1602));
    assert!(!mac_vt_supports_120fps(CodecFormat::H264, 2560, 1600));
    assert!(!mac_vt_supports_120fps(CodecFormat::H264, 1920, 1080));
    assert!(!mac_vt_supports_120fps(CodecFormat::VP9, 1920, 1080));
    assert!(!mac_vt_supports_120fps(CodecFormat::H265, 0, 1600));
    assert!(!mac_vt_supports_120fps(CodecFormat::H265, 2560, 0));
}

#[test]
fn async_pipelined_120fps_hevc_2560x1600_inflight1_backpressure_flush_and_sync_switch() {
    reset_mac_vt_encode_disabled_for_test();
    const W: usize = 2560;
    const H: usize = 1600;
    const NUM_FRAMES: usize = 30;

    let surfaces: Vec<OwnedIoSurface> = (0..4)
        .map(|i| create_nv12_iosurface(W, H, i + 77))
        .collect();

    let mut encoder = MacVtEncoder::new(
        EncoderCfg::MacVt(MacVtEncoderConfig {
            format: CodecFormat::H265,
            width: W,
            height: H,
            quality: scrap::codec::BR_BEST,
            keyframe_interval: Some(120),
        }),
        false,
    )
    .expect("create 2560x1600 HEVC encoder");
    assert!(encoder.supports_120fps());
    assert!(!encoder.is_async_pipelined());

    encoder.set_max_bitrate(Some(30_000)).expect("set max bitrate");
    encoder.set_fps(120).expect("set 120 fps");
    assert_eq!(encoder.fps(), 120);
    assert!(
        encoder.is_async_pipelined(),
        "HEVC 2560x1600 at 120 fps must enable async_pipelined"
    );

    let mut decoder =
        MacVtDecoder::new_with_format(CodecFormat::H265, MacVtDecodePixelFormat::Nv12_420v)
            .expect("create 420v HEVC decoder");
    let mut tex = ImageTexture::default();

    let mut emitted_frames = Vec::with_capacity(NUM_FRAMES);
    let mut per_frame_ms = Vec::with_capacity(NUM_FRAMES);
    let batch_start = Instant::now();

    for i in 0..NUM_FRAMES {
        let t0 = Instant::now();
        let vf = encoder
            .encode_to_message(
                EncodeInput::Texture((surfaces[i % surfaces.len()].0, 0)),
                (i as i64) * 8,
            )
            .expect("async encode frame");
        per_frame_ms.push(t0.elapsed().as_secs_f64() * 1000.0);
        if i == 0 {
            assert!(
                vf.union.is_none(),
                "first async submission must buffer 1 in-flight frame and emit 0 packets"
            );
        } else {
            let frames = extract_encoded_frames(&vf);
            assert_eq!(
                frames.frames.len(),
                1,
                "in-flight=1 backpressure must emit exactly 1 previous frame per step (frame {i})"
            );
            emitted_frames.push(vf);
        }
    }

    // Drain the 1 remaining tail frame on idle (`WouldBlock` -> `flush_pending`).
    let tail = encoder.flush_pending().expect("flush tail frame");
    assert!(tail.union.is_some(), "flush_pending must emit the final in-flight frame");
    emitted_frames.push(tail);
    let batch_elapsed_secs = batch_start.elapsed().as_secs_f64();

    // Second flush is a clean no-op.
    let empty_flush = encoder.flush_pending().expect("second flush");
    assert!(empty_flush.union.is_none());

    assert_eq!(emitted_frames.len(), NUM_FRAMES);
    assert!(
        extract_encoded_frames(&emitted_frames[0]).frames[0].key,
        "first emitted frame must be IDR"
    );

    // Every emitted frame must decode cleanly on Apple VideoToolbox hardware.
    for (idx, vf) in emitted_frames.iter().enumerate() {
        let status = decoder.decode(extract_encoded_frames(vf), &mut tex);
        assert_eq!(
            status,
            MacVtDecodeStatus::Frame,
            "failed to decode async frame {idx}"
        );
        if idx == 0 || idx == NUM_FRAMES - 1 {
            assert_valid_metal_nv12_pixelbuffer(tex.texture, W, H);
        }
    }

    per_frame_ms.sort_by(|a, b| a.total_cmp(b));
    let p50 = per_frame_ms[per_frame_ms.len() / 2];
    let p95 = per_frame_ms[((per_frame_ms.len() - 1) * 95) / 100];
    let mean = per_frame_ms.iter().sum::<f64>() / per_frame_ms.len() as f64;
    let throughput_fps = (NUM_FRAMES as f64) / batch_elapsed_secs.max(1e-6);
    println!(
        "[E3 HEVC {}x{} async in-flight=1 ({}f)] throughput={:.1} fps | encode_call p50={:.2}ms p95={:.2}ms mean={:.2}ms",
        W, H, NUM_FRAMES, throughput_fps, p50, p95, mean
    );

    // Switch back to 60 fps synchronous mode: zero crash, immediate sync output.
    encoder.set_fps(60).expect("set 60 fps");
    assert_eq!(encoder.fps(), 60);
    assert!(!encoder.is_async_pipelined());
    for i in 0..4usize {
        let vf = encoder
            .encode_to_message(
                EncodeInput::Texture((surfaces[i % surfaces.len()].0, 0)),
                ((NUM_FRAMES + i) as i64) * 16,
            )
            .expect("sync encode after returning to 60 fps");
        let frames = extract_encoded_frames(&vf);
        assert_eq!(frames.frames.len(), 1);
        assert_eq!(decoder.decode(frames, &mut tex), MacVtDecodeStatus::Frame);
    }

    // Also verify the C ABI safety net: dropping 120 -> 60 fps while an async frame is still
    // in-flight (without calling flush_pending first) forces a clean IDR on the next sync frame
    // so the decoder never loses its GOP reference chain.
    encoder.set_fps(120).expect("re-enable 120 fps");
    assert!(encoder.is_async_pipelined());
    let first_async = encoder
        .encode_to_message(
            EncodeInput::Texture((surfaces[0].0, 0)),
            ((NUM_FRAMES + 10) as i64) * 16,
        )
        .expect("submit in-flight async frame");
    assert!(first_async.union.is_none());
    encoder
        .set_fps(60)
        .expect("drop to 60 fps while frame in-flight");
    assert!(!encoder.is_async_pipelined());
    let recovery_vf = encoder
        .encode_to_message(
            EncodeInput::Texture((surfaces[1].0, 0)),
            ((NUM_FRAMES + 11) as i64) * 16,
        )
        .expect("sync encode after mid-flight downgrade");
    let recovery_frames = extract_encoded_frames(&recovery_vf);
    assert_eq!(recovery_frames.frames.len(), 1);
    assert!(
        recovery_frames.frames[0].key,
        "downgrading mid-flight without flush must force a clean IDR keyframe"
    );
    assert_eq!(
        decoder.decode(recovery_frames, &mut tex),
        MacVtDecodeStatus::Frame
    );
}

#[test]
fn async_pipelined_c_abi_rejects_4k_and_h264() {
    extern "C" {
        fn MacVtEncoderCreate(
            codec_id: i32,
            width: i32,
            height: i32,
            bitrate_kbps: i32,
            fps: i32,
            gop: i32,
        ) -> *mut c_void;
        fn MacVtEncoderSetAsyncPipelined(handle: *mut c_void, enabled: bool) -> i32;
        fn MacVtEncoderDestroy(handle: *mut c_void);
    }

    reset_mac_vt_encode_disabled_for_test();

    // C ABI direct checks: 4K HEVC (codec_id=2) and 2560x1600 H.264 (codec_id=1) rejected (-1).
    unsafe {
        assert_eq!(MacVtEncoderSetAsyncPipelined(ptr::null_mut(), true), -1);

        let h_4k_hevc = MacVtEncoderCreate(2, 3840, 2160, 20_000, 60, 300);
        assert!(!h_4k_hevc.is_null(), "4K HEVC encoder create failed");
        assert_eq!(MacVtEncoderSetAsyncPipelined(h_4k_hevc, true), -1);
        MacVtEncoderDestroy(h_4k_hevc);

        let h_h264 = MacVtEncoderCreate(1, 2560, 1600, 20_000, 60, 300);
        assert!(!h_h264.is_null(), "2560x1600 H.264 encoder create failed");
        assert_eq!(MacVtEncoderSetAsyncPipelined(h_h264, true), -1);
        MacVtEncoderDestroy(h_h264);
    }

    // Rust MacVtEncoder wrapper also keeps async_pipelined=false for 4K HEVC and H.264 at 120fps.
    for (format, w, h) in [
        (CodecFormat::H265, 3840usize, 2160usize),
        (CodecFormat::H264, 2560usize, 1600usize),
    ] {
        let mut enc = MacVtEncoder::new(
            EncoderCfg::MacVt(MacVtEncoderConfig {
                format,
                width: w,
                height: h,
                quality: scrap::codec::BR_BALANCED,
                keyframe_interval: Some(120),
            }),
            false,
        )
        .expect("create encoder");
        assert!(!enc.supports_120fps());
        enc.set_fps(120).expect("set_fps(120)");
        assert!(
            !enc.is_async_pipelined(),
            "{:?} {}x{} must NOT enter async_pipelined",
            format,
            w,
            h
        );
    }
}

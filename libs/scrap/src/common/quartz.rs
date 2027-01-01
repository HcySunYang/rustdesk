use crate::{convert::NV12ToABGR, quartz, Frame, Pixfmt};
use hbb_common::{bail, log, ResultType};
use std::{
    ffi::c_void,
    io, ptr,
    sync::{Arc, Condvar, Mutex},
    time::{Duration, Instant},
};

const FP_P1: u64 = 0x9E37_79B1_85EB_CA87;
const FP_P2: u64 = 0xC2B2_AE3D_27D4_EB4F;
const FP_P3: u64 = 0x1656_67B1_9E37_79F9;
const FP_P4: u64 = 0x85EB_CA77_C2B2_AE63;
const FP_P5: u64 = 0x27D4_EB2F_1656_67C5;

#[inline]
fn fp_mix64(mut x: u64) -> u64 {
    x ^= x >> 33;
    x = x.wrapping_mul(0xFF51_AFD7_ED55_8CCD);
    x ^= x >> 33;
    x = x.wrapping_mul(0xC4CE_B9FE_1A85_EC53);
    x ^= x >> 33;
    x
}

#[inline]
fn fp_round(acc: u64, input: u64, prime: u64) -> u64 {
    acc.wrapping_add(input.wrapping_mul(prime))
        .rotate_left(31)
        .wrapping_mul(FP_P1)
}

/// 4-lane unrolled 128-bit content fingerprint over visible BGRA pixels (`width * 4` bytes/row),
/// skipping any per-row stride padding. Zero heap allocation, zero writes.
pub(crate) fn bgra_frame_fingerprint(
    data: &[u8],
    width: usize,
    height: usize,
    stride: usize,
) -> (u64, u64, usize, usize) {
    let row_bytes = width.saturating_mul(4);
    if row_bytes == 0 || height == 0 || stride < row_bytes {
        return (0, 0, width, height);
    }

    let mut v1 = (width as u64).wrapping_mul(FP_P1).wrapping_add(FP_P2);
    let mut v2 = (height as u64).wrapping_mul(FP_P2).wrapping_add(FP_P3);
    let mut v3 = (row_bytes as u64).wrapping_mul(FP_P3).wrapping_add(FP_P4);
    let mut v4 = ((width as u64) ^ (height as u64).rotate_left(32))
        .wrapping_mul(FP_P4)
        .wrapping_add(FP_P5);

    let full_rows = height.min(data.len() / stride);
    for y in 0..full_rows {
        let row_start = y * stride;
        let row = &data[row_start..row_start + row_bytes];
        let mut chunks32 = row.chunks_exact(32);
        for c in &mut chunks32 {
            let w0 = u64::from_le_bytes([c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7]]);
            let w1 = u64::from_le_bytes([c[8], c[9], c[10], c[11], c[12], c[13], c[14], c[15]]);
            let w2 = u64::from_le_bytes([c[16], c[17], c[18], c[19], c[20], c[21], c[22], c[23]]);
            let w3 = u64::from_le_bytes([c[24], c[25], c[26], c[27], c[28], c[29], c[30], c[31]]);
            v1 = fp_round(v1, w0, FP_P2);
            v2 = fp_round(v2, w1, FP_P3);
            v3 = fp_round(v3, w2, FP_P4);
            v4 = fp_round(v4, w3, FP_P5);
        }

        let rem = chunks32.remainder();
        let mut chunks8 = rem.chunks_exact(8);
        for (i, c) in (&mut chunks8).enumerate() {
            let w = u64::from_le_bytes([c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7]]);
            match i {
                0 => v1 = fp_round(v1, w, FP_P2),
                1 => v2 = fp_round(v2, w, FP_P3),
                _ => v3 = fp_round(v3, w, FP_P4),
            }
        }

        let tail = chunks8.remainder();
        if !tail.is_empty() {
            let mut buf = [0u8; 8];
            buf[..tail.len()].copy_from_slice(tail);
            let w = u64::from_le_bytes(buf);
            v4 = fp_round(v4, w ^ ((tail.len() as u64) << 56), FP_P5);
        }

        let row_tag = (y as u64).wrapping_add(1).wrapping_mul(FP_P1);
        v1 ^= row_tag;
        v3 ^= row_tag.rotate_left(17);
    }

    if full_rows < height {
        let row_start = full_rows * stride;
        if row_start < data.len() {
            let end = (row_start + row_bytes).min(data.len());
            let row = &data[row_start..end];
            let mut chunks8 = row.chunks_exact(8);
            for (i, c) in (&mut chunks8).enumerate() {
                let w = u64::from_le_bytes([c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7]]);
                match i & 3 {
                    0 => v1 = fp_round(v1, w, FP_P2),
                    1 => v2 = fp_round(v2, w, FP_P3),
                    2 => v3 = fp_round(v3, w, FP_P4),
                    _ => v4 = fp_round(v4, w, FP_P5),
                }
            }
            let tail = chunks8.remainder();
            if !tail.is_empty() {
                let mut buf = [0u8; 8];
                buf[..tail.len()].copy_from_slice(tail);
                let w = u64::from_le_bytes(buf);
                v4 = fp_round(v4, w ^ ((tail.len() as u64) << 56), FP_P5);
            }
        }
    }

    let h1 = fp_mix64(
        v1.rotate_left(1)
            .wrapping_add(v2.rotate_left(7))
            .wrapping_add(v3.rotate_left(12))
            .wrapping_add(v4.rotate_left(18)),
    );
    let h2 = fp_mix64(
        v1.wrapping_mul(FP_P5)
            ^ v2.rotate_left(23).wrapping_mul(FP_P4)
            ^ v3.rotate_left(37).wrapping_mul(FP_P3)
            ^ v4.rotate_left(51).wrapping_mul(FP_P2),
    );
    (h1, h2, width, height)
}

#[inline]
fn fp_feed_plane(
    data: &[u8],
    stride: usize,
    row_bytes: usize,
    rows: usize,
    plane_tag: u64,
    v1: &mut u64,
    v2: &mut u64,
    v3: &mut u64,
    v4: &mut u64,
) {
    if row_bytes == 0 || rows == 0 || stride < row_bytes {
        return;
    }
    let full_rows = rows.min(data.len() / stride);
    for y in 0..full_rows {
        let row_start = y * stride;
        let row = &data[row_start..row_start + row_bytes];
        let mut chunks32 = row.chunks_exact(32);
        for c in &mut chunks32 {
            let w0 = u64::from_le_bytes([c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7]]);
            let w1 = u64::from_le_bytes([c[8], c[9], c[10], c[11], c[12], c[13], c[14], c[15]]);
            let w2 = u64::from_le_bytes([c[16], c[17], c[18], c[19], c[20], c[21], c[22], c[23]]);
            let w3 = u64::from_le_bytes([c[24], c[25], c[26], c[27], c[28], c[29], c[30], c[31]]);
            *v1 = fp_round(*v1, w0, FP_P2);
            *v2 = fp_round(*v2, w1, FP_P3);
            *v3 = fp_round(*v3, w2, FP_P4);
            *v4 = fp_round(*v4, w3, FP_P5);
        }

        let rem = chunks32.remainder();
        let mut chunks8 = rem.chunks_exact(8);
        for (i, c) in (&mut chunks8).enumerate() {
            let w = u64::from_le_bytes([c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7]]);
            match i {
                0 => *v1 = fp_round(*v1, w, FP_P2),
                1 => *v2 = fp_round(*v2, w, FP_P3),
                _ => *v3 = fp_round(*v3, w, FP_P4),
            }
        }

        let tail = chunks8.remainder();
        if !tail.is_empty() {
            let mut buf = [0u8; 8];
            buf[..tail.len()].copy_from_slice(tail);
            let w = u64::from_le_bytes(buf);
            *v4 = fp_round(*v4, w ^ ((tail.len() as u64) << 56), FP_P5);
        }

        let row_tag = (y as u64)
            .wrapping_add(1)
            .wrapping_mul(FP_P1)
            ^ plane_tag;
        *v1 ^= row_tag;
        *v3 ^= row_tag.rotate_left(17);
    }

    if full_rows < rows {
        let row_start = full_rows * stride;
        if row_start < data.len() {
            let end = (row_start + row_bytes).min(data.len());
            let row = &data[row_start..end];
            let mut chunks8 = row.chunks_exact(8);
            for (i, c) in (&mut chunks8).enumerate() {
                let w = u64::from_le_bytes([c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7]]);
                match i & 3 {
                    0 => *v1 = fp_round(*v1, w, FP_P2),
                    1 => *v2 = fp_round(*v2, w, FP_P3),
                    2 => *v3 = fp_round(*v3, w, FP_P4),
                    _ => *v4 = fp_round(*v4, w, FP_P5),
                }
            }
            let tail = chunks8.remainder();
            if !tail.is_empty() {
                let mut buf = [0u8; 8];
                buf[..tail.len()].copy_from_slice(tail);
                let w = u64::from_le_bytes(buf);
                *v4 = fp_round(*v4, w ^ ((tail.len() as u64) << 56), FP_P5);
            }
        }
    }
}

/// 4-lane unrolled 128-bit content fingerprint over visible NV12 Y + UV bytes,
/// skipping stride padding on both planes. Zero heap allocation, zero writes.
pub(crate) fn nv12_frame_fingerprint(
    y_data: &[u8],
    y_stride: usize,
    uv_data: &[u8],
    uv_stride: usize,
    width: usize,
    height: usize,
) -> (u64, u64, usize, usize) {
    let uv_row_bytes = (width + 1) & !1;
    let uv_rows = (height + 1) / 2;
    if width == 0 || height == 0 || y_stride < width || uv_stride < uv_row_bytes {
        return (0, 0, width, height);
    }

    let mut v1 = (width as u64).wrapping_mul(FP_P1).wrapping_add(FP_P2);
    let mut v2 = (height as u64).wrapping_mul(FP_P2).wrapping_add(FP_P3);
    let mut v3 = (uv_row_bytes as u64).wrapping_mul(FP_P3).wrapping_add(FP_P4);
    let mut v4 = ((width as u64) ^ (height as u64).rotate_left(32))
        .wrapping_mul(FP_P4)
        .wrapping_add(FP_P5);

    fp_feed_plane(
        y_data,
        y_stride,
        width,
        height,
        FP_P2,
        &mut v1,
        &mut v2,
        &mut v3,
        &mut v4,
    );
    fp_feed_plane(
        uv_data,
        uv_stride,
        uv_row_bytes,
        uv_rows,
        FP_P4,
        &mut v1,
        &mut v2,
        &mut v3,
        &mut v4,
    );

    let h1 = fp_mix64(
        v1.rotate_left(1)
            .wrapping_add(v2.rotate_left(7))
            .wrapping_add(v3.rotate_left(12))
            .wrapping_add(v4.rotate_left(18)),
    );
    let h2 = fp_mix64(
        v1.wrapping_mul(FP_P5)
            ^ v2.rotate_left(23).wrapping_mul(FP_P4)
            ^ v3.rotate_left(37).wrapping_mul(FP_P3)
            ^ v4.rotate_left(51).wrapping_mul(FP_P2),
    );
    (h1, h2, width, height)
}

/// Converts a 2-plane NV12 `IOSurface` into tightly-packed RGBA (`[R, G, B, A]`) bytes
/// for host-side screenshots during zero-copy capture without restarting the stream.
pub fn nv12_iosurface_to_rgba(
    surface: *mut c_void,
    width: usize,
    height: usize,
) -> ResultType<Vec<u8>> {
    use quartz::ffi::*;

    if surface.is_null() || width == 0 || height == 0 {
        bail!("invalid NV12 IOSurface screenshot parameters");
    }

    struct SurfaceReadLock(IOSurfaceRef);
    impl Drop for SurfaceReadLock {
        fn drop(&mut self) {
            unsafe {
                IOSurfaceUnlock(self.0, SURFACE_LOCK_READ_ONLY, ptr::null_mut());
            }
        }
    }

    unsafe {
        if IOSurfaceLock(surface, SURFACE_LOCK_READ_ONLY, ptr::null_mut()) != 0 {
            bail!("IOSurfaceLock failed for NV12 screenshot");
        }
        let _lock_guard = SurfaceReadLock(surface);

        if IOSurfaceGetPlaneCount(surface) < 2 {
            bail!("IOSurface does not have 2 NV12 planes");
        }
        let y_ptr = IOSurfaceGetBaseAddressOfPlane(surface, 0) as *const u8;
        let y_stride = IOSurfaceGetBytesPerRowOfPlane(surface, 0);
        let y_h = IOSurfaceGetHeightOfPlane(surface, 0);

        let uv_ptr = IOSurfaceGetBaseAddressOfPlane(surface, 1) as *const u8;
        let uv_stride = IOSurfaceGetBytesPerRowOfPlane(surface, 1);
        let uv_h = IOSurfaceGetHeightOfPlane(surface, 1);

        let uv_min_stride = (width + 1) & !1;
        let uv_min_h = (height + 1) / 2;
        if y_ptr.is_null()
            || uv_ptr.is_null()
            || y_stride < width
            || y_h < height
            || uv_stride < uv_min_stride
            || uv_h < uv_min_h
        {
            bail!(
                "invalid NV12 IOSurface geometry (w={}, h={}, y={}x{}, uv={}x{})",
                width,
                height,
                y_stride,
                y_h,
                uv_stride,
                uv_h
            );
        }

        let Some(rgba_stride) = width.checked_mul(4) else {
            bail!("rgba stride overflow");
        };
        let Some(rgba_len) = rgba_stride.checked_mul(height) else {
            bail!("rgba buffer size overflow");
        };
        let mut rgba = vec![0u8; rgba_len];
        let rc = NV12ToABGR(
            y_ptr,
            y_stride as i32,
            uv_ptr,
            uv_stride as i32,
            rgba.as_mut_ptr(),
            rgba_stride as i32,
            width as i32,
            height as i32,
        );
        if rc != 0 {
            bail!("NV12ToABGR failed with code {}", rc);
        }
        Ok(rgba)
    }
}

struct FrameSlot<T> {
    frame: Mutex<Option<T>>,
    ready: Condvar,
}

impl<T> FrameSlot<T> {
    fn new() -> Self {
        Self {
            frame: Mutex::new(None),
            ready: Condvar::new(),
        }
    }

    fn push(&self, item: T) {
        let old = match self.frame.lock() {
            Ok(mut guard) => guard.replace(item),
            Err(_) => return,
        };
        self.ready.notify_one();
        drop(old);
    }

    fn clear(&self) {
        let old = match self.frame.lock() {
            Ok(mut guard) => guard.take(),
            Err(_) => None,
        };
        drop(old);
    }

    fn take_wait(&self, timeout: Duration) -> io::Result<Option<T>> {
        let mut guard = self
            .frame
            .lock()
            .map_err(|_| io::Error::from(io::ErrorKind::Other))?;
        if let Some(item) = guard.take() {
            return Ok(Some(item));
        }
        if timeout.is_zero() {
            return Ok(None);
        }
        let deadline = Instant::now() + timeout;
        loop {
            let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
                return Ok(None);
            };
            if remaining.is_zero() {
                return Ok(None);
            }
            let (next_guard, wait_res) = self
                .ready
                .wait_timeout(guard, remaining)
                .map_err(|_| io::Error::from(io::ErrorKind::Other))?;
            guard = next_guard;
            if let Some(item) = guard.take() {
                return Ok(Some(item));
            }
            if wait_res.timed_out() {
                return Ok(None);
            }
        }
    }
}

pub struct Capturer {
    display: quartz::Display,
    width: usize,
    height: usize,
    output_texture: bool,
    max_fps: u32,
    inner: Option<quartz::Capturer>,
    slot: Arc<FrameSlot<quartz::Frame>>,
    active_texture_frame: Option<quartz::Frame>,
    last_frame_fingerprint: Option<(u64, u64, usize, usize)>,
}

impl Capturer {
    pub fn new(display: Display) -> io::Result<Capturer> {
        Self::new_with_output_texture(display, false)
    }

    pub fn new_with_output_texture(display: Display, output_texture: bool) -> io::Result<Capturer> {
        let slot = Arc::new(FrameSlot::new());
        let width = display.width();
        let height = display.height();
        let want_nv12 = output_texture && width % 2 == 0 && height % 2 == 0;

        let (inner, actual_output_texture) = if want_nv12 {
            let s = slot.clone();
            match quartz::Capturer::new(
                display.0,
                width,
                height,
                quartz::PixelFormat::YCbCr420Video,
                Default::default(),
                move |inner| s.push(inner),
            ) {
                Ok(cap) => (cap, true),
                Err(err) => {
                    log::warn!(
                        "Failed to start NV12 capturer for display {} ({}x{}, {:?}), falling back to BGRA",
                        display.0.id(),
                        width,
                        height,
                        err
                    );
                    let s_bgra = slot.clone();
                    let cap = quartz::Capturer::new(
                        display.0,
                        width,
                        height,
                        quartz::PixelFormat::Argb8888,
                        Default::default(),
                        move |inner| s_bgra.push(inner),
                    )
                    .map_err(|_| io::Error::from(io::ErrorKind::Other))?;
                    (cap, false)
                }
            }
        } else {
            let s = slot.clone();
            let cap = quartz::Capturer::new(
                display.0,
                width,
                height,
                quartz::PixelFormat::Argb8888,
                Default::default(),
                move |inner| s.push(inner),
            )
            .map_err(|_| io::Error::from(io::ErrorKind::Other))?;
            (cap, false)
        };

        Ok(Capturer {
            display: display.0,
            width,
            height,
            output_texture: actual_output_texture,
            max_fps: 60,
            inner: Some(inner),
            slot,
            active_texture_frame: None,
            last_frame_fingerprint: None,
        })
    }

    pub fn width(&self) -> usize {
        self.width
    }

    pub fn height(&self) -> usize {
        self.height
    }

    fn recreate_inner(&mut self, format: quartz::PixelFormat) -> Result<(), quartz::CGError> {
        self.active_texture_frame = None;
        self.inner = None;
        self.slot.clear();
        let s = self.slot.clone();
        let mut cap = quartz::Capturer::new(
            self.display,
            self.width,
            self.height,
            format,
            Default::default(),
            move |inner| s.push(inner),
        )?;
        if self.max_fps != 60 {
            let _ = cap.set_max_fps(self.max_fps);
        }
        self.inner = Some(cap);
        self.last_frame_fingerprint = None;
        Ok(())
    }
}

impl crate::TraitCapturer for Capturer {
    fn set_max_fps(&mut self, fps: u32) {
        let clamped = fps.clamp(1, 120);
        if self.max_fps == clamped {
            return;
        }
        if let Some(inner) = self.inner.as_mut() {
            if inner.set_max_fps(clamped) {
                self.max_fps = clamped;
            }
        }
    }

    fn set_output_texture(&mut self, texture: bool) {
        let want_nv12 = texture && self.width % 2 == 0 && self.height % 2 == 0;
        if self.output_texture == want_nv12 && self.inner.is_some() {
            return;
        }
        let target_format = if want_nv12 {
            quartz::PixelFormat::YCbCr420Video
        } else {
            quartz::PixelFormat::Argb8888
        };
        if let Err(err) = self.recreate_inner(target_format) {
            log::warn!(
                "Failed to switch macOS capturer to {:?} ({:?}), restoring BGRA",
                target_format,
                err
            );
            if target_format != quartz::PixelFormat::Argb8888 {
                if let Err(bgra_err) = self.recreate_inner(quartz::PixelFormat::Argb8888) {
                    log::error!(
                        "Failed to restore BGRA capturer after NV12 error: {:?}",
                        bgra_err
                    );
                }
            }
            self.output_texture = false;
        } else {
            self.output_texture = want_nv12;
        }
    }

    fn frame<'a>(&'a mut self, timeout_ms: Duration) -> io::Result<Frame<'a>> {
        let Some(inner) = self.inner.as_ref() else {
            return Err(io::ErrorKind::Other.into());
        };
        if inner.is_stopped() {
            log::warn!("macOS capture stream stopped or mismatched; recreating capturer");
            return Err(io::Error::new(
                io::ErrorKind::BrokenPipe,
                "macOS capture stream stopped",
            ));
        }
        let using_sck = inner.is_sck();
        let Some(mut frame) = self.slot.take_wait(timeout_ms)? else {
            if inner.is_stopped() {
                log::warn!("macOS capture stream stopped or mismatched; recreating capturer");
                return Err(io::Error::new(
                    io::ErrorKind::BrokenPipe,
                    "macOS capture stream stopped",
                ));
            }
            return Err(io::ErrorKind::WouldBlock.into());
        };

        let width = self.width();
        let height = self.height();
        if self.output_texture {
            if !using_sck {
                // CGDisplayStream fallback lacks SCStreamFrameInfoDirtyRects metadata; keep
                // fingerprint dedup on the fallback path and unlock before hardware encoding.
                if let Some((y_data, y_stride, uv_data, uv_stride)) = frame.nv12_planes() {
                    let fp =
                        nv12_frame_fingerprint(y_data, y_stride, uv_data, uv_stride, width, height);
                    if self.last_frame_fingerprint == Some(fp) {
                        return Err(io::ErrorKind::WouldBlock.into());
                    }
                    self.last_frame_fingerprint = Some(fp);
                }
                frame.unlock_for_hardware();
            }
            let surface = frame.iosurface();
            self.active_texture_frame = Some(frame);
            return Ok(Frame::Texture((surface, 0)));
        }

        frame.surface_to_bgra(height);
        let fp = bgra_frame_fingerprint(&frame, width, height, frame.stride());
        if self.last_frame_fingerprint == Some(fp) {
            return Err(io::ErrorKind::WouldBlock.into());
        }
        self.last_frame_fingerprint = Some(fp);
        Ok(Frame::PixelBuffer(PixelBuffer {
            source: PixelSource::Screen(frame),
            width,
            height,
        }))
    }
}

enum PixelSource<'a> {
    Screen(quartz::Frame),
    Bytes {
        data: &'a [u8],
        pixfmt: Pixfmt,
        stride: usize,
    },
}

pub struct PixelBuffer<'a> {
    source: PixelSource<'a>,
    width: usize,
    height: usize,
}

impl<'a> PixelBuffer<'a> {
    /// Wraps tightly packed data (e.g. RGBA from a camera).
    pub fn new(data: &'a [u8], pixfmt: Pixfmt, width: usize, height: usize) -> Self {
        let stride = width * pixfmt.bytes_per_pixel();
        PixelBuffer {
            source: PixelSource::Bytes {
                data,
                pixfmt,
                stride,
            },
            width,
            height,
        }
    }
}

impl<'a> crate::TraitPixelBuffer for PixelBuffer<'a> {
    fn data(&self) -> &[u8] {
        match &self.source {
            PixelSource::Screen(frame) => &**frame,
            PixelSource::Bytes { data, .. } => data,
        }
    }

    fn width(&self) -> usize {
        self.width
    }

    fn height(&self) -> usize {
        self.height
    }

    fn stride(&self) -> Vec<usize> {
        match &self.source {
            PixelSource::Screen(frame) => vec![frame.stride()],
            PixelSource::Bytes { stride, .. } => vec![*stride],
        }
    }

    fn pixfmt(&self) -> Pixfmt {
        match &self.source {
            PixelSource::Screen(_) => Pixfmt::BGRA,
            PixelSource::Bytes { pixfmt, .. } => *pixfmt,
        }
    }
}

pub struct Display(quartz::Display);

impl Display {
    pub fn primary() -> io::Result<Display> {
        Ok(Display(quartz::Display::primary()))
    }

    pub fn all() -> io::Result<Vec<Display>> {
        Ok(quartz::Display::online()
            .map_err(|_| io::Error::from(io::ErrorKind::Other))?
            .into_iter()
            .map(Display)
            .collect())
    }

    pub fn width(&self) -> usize {
        self.0.width()
    }

    pub fn height(&self) -> usize {
        self.0.height()
    }

    pub fn scale(&self) -> f64 {
        self.0.scale()
    }

    pub fn backing_scale(&self) -> f64 {
        self.0.backing_scale()
    }

    pub fn name(&self) -> String {
        self.0.id().to_string()
    }

    pub fn is_online(&self) -> bool {
        self.0.is_online()
    }

    pub fn origin(&self) -> (i32, i32) {
        let o = self.0.bounds().origin;
        (o.x as _, o.y as _)
    }

    pub fn is_primary(&self) -> bool {
        self.0.is_primary()
    }
}

#[cfg(test)]
mod tests {
    use super::{bgra_frame_fingerprint, nv12_frame_fingerprint};

    fn make_frame(width: usize, height: usize, stride: usize, seed: u8) -> Vec<u8> {
        let mut buf = vec![0u8; stride * height];
        for y in 0..height {
            for x in 0..(width * 4) {
                buf[y * stride + x] =
                    seed.wrapping_add((y as u8).wrapping_mul(31)) ^ (x as u8).wrapping_mul(17);
            }
        }
        buf
    }

    #[test]
    fn identical_frames_produce_identical_fingerprint_even_with_different_stride_padding() {
        // Width=13 (52 bytes/row -> exercises 32B + 16B + 4B tail), stride=64 (12B padding/row).
        let width = 13;
        let height = 9;
        let stride = 64;
        let a = make_frame(width, height, stride, 0x2A);
        let mut b = a.clone();

        // Fill stride padding with changing garbage bytes on every row.
        for y in 0..height {
            for pad in (width * 4)..stride {
                b[y * stride + pad] = (y * 13 + pad * 7 + 0xA5) as u8;
            }
        }

        let fp_a = bgra_frame_fingerprint(&a, width, height, stride);
        let fp_b = bgra_frame_fingerprint(&b, width, height, stride);
        assert_eq!(fp_a, fp_b);
    }

    #[test]
    fn single_bit_change_in_any_visible_pixel_changes_fingerprint() {
        // Width=11 (44 bytes/row -> 32B + 8B + 4B tail) to cover all loop branches.
        let width = 11;
        let height = 5;
        let stride = 64;
        let base = make_frame(width, height, stride, 0x55);
        let base_fp = bgra_frame_fingerprint(&base, width, height, stride);

        for y in 0..height {
            for x in 0..(width * 4) {
                let idx = y * stride + x;
                for bit in [0u8, 3, 7] {
                    let mut mutated = base.clone();
                    mutated[idx] ^= 1u8 << bit;
                    let fp = bgra_frame_fingerprint(&mutated, width, height, stride);
                    assert_ne!(
                        fp, base_fp,
                        "1-bit flip at row={y}, byte={x}, bit={bit} was not detected"
                    );
                }
            }
        }
    }

    #[test]
    fn resolution_and_row_order_changes_are_detected() {
        let zeros = vec![0u8; 64 * 8];
        let fp_4x2 = bgra_frame_fingerprint(&zeros, 4, 2, 16);
        let fp_2x4 = bgra_frame_fingerprint(&zeros, 2, 4, 8);
        assert_ne!(fp_4x2, fp_2x4);

        // Swapping two distinct rows changes the fingerprint.
        let width = 8;
        let height = 2;
        let stride = 32;
        let mut a = make_frame(width, height, stride, 0x11);
        let fp_a = bgra_frame_fingerprint(&a, width, height, stride);
        let (r0, r1) = a.split_at_mut(stride);
        r0.swap_with_slice(r1);
        let fp_swapped = bgra_frame_fingerprint(&a, width, height, stride);
        assert_ne!(fp_a, fp_swapped);
    }

    fn make_nv12(
        width: usize,
        height: usize,
        y_stride: usize,
        uv_stride: usize,
        seed: u8,
    ) -> (Vec<u8>, Vec<u8>) {
        let mut y_buf = vec![0u8; y_stride * height];
        for y in 0..height {
            for x in 0..width {
                y_buf[y * y_stride + x] =
                    seed.wrapping_add((y as u8).wrapping_mul(29)) ^ (x as u8).wrapping_mul(13);
            }
        }
        let uv_rows = (height + 1) / 2;
        let uv_row_bytes = (width + 1) & !1;
        let mut uv_buf = vec![0u8; uv_stride * uv_rows];
        for y in 0..uv_rows {
            for x in 0..uv_row_bytes {
                uv_buf[y * uv_stride + x] = seed
                    .wrapping_add(0x41)
                    .wrapping_add((y as u8).wrapping_mul(19))
                    ^ (x as u8).wrapping_mul(7);
            }
        }
        (y_buf, uv_buf)
    }

    #[test]
    fn nv12_fingerprint_ignores_stride_padding_on_both_planes() {
        // Width=44 exercises 32B + 8B + 4B tail on both Y and UV rows.
        let width = 44;
        let height = 10;
        let y_stride = 64;
        let uv_stride = 64;
        let (y_a, uv_a) = make_nv12(width, height, y_stride, uv_stride, 0x33);
        let mut y_b = y_a.clone();
        let mut uv_b = uv_a.clone();

        for y in 0..height {
            for pad in width..y_stride {
                y_b[y * y_stride + pad] = (y * 17 + pad * 11 + 0x5A) as u8;
            }
        }
        for y in 0..(height / 2) {
            for pad in width..uv_stride {
                uv_b[y * uv_stride + pad] = (y * 23 + pad * 5 + 0xC3) as u8;
            }
        }

        let fp_a = nv12_frame_fingerprint(&y_a, y_stride, &uv_a, uv_stride, width, height);
        let fp_b = nv12_frame_fingerprint(&y_b, y_stride, &uv_b, uv_stride, width, height);
        assert_eq!(fp_a, fp_b);
    }

    #[test]
    fn nv12_fingerprint_detects_single_bit_flips_on_y_and_uv_planes() {
        let width = 44;
        let height = 6;
        let y_stride = 64;
        let uv_stride = 64;
        let (y_base, uv_base) = make_nv12(width, height, y_stride, uv_stride, 0x71);
        let base_fp =
            nv12_frame_fingerprint(&y_base, y_stride, &uv_base, uv_stride, width, height);

        for y in 0..height {
            for x in 0..width {
                let idx = y * y_stride + x;
                for bit in [0u8, 4, 7] {
                    let mut y_mut = y_base.clone();
                    y_mut[idx] ^= 1u8 << bit;
                    let fp =
                        nv12_frame_fingerprint(&y_mut, y_stride, &uv_base, uv_stride, width, height);
                    assert_ne!(fp, base_fp, "missed Y flip at ({x},{y}) bit {bit}");
                }
            }
        }

        for y in 0..(height / 2) {
            for x in 0..width {
                let idx = y * uv_stride + x;
                for bit in [0u8, 3, 7] {
                    let mut uv_mut = uv_base.clone();
                    uv_mut[idx] ^= 1u8 << bit;
                    let fp =
                        nv12_frame_fingerprint(&y_base, y_stride, &uv_mut, uv_stride, width, height);
                    assert_ne!(fp, base_fp, "missed UV flip at ({x},{y}) bit {bit}");
                }
            }
        }
    }

    #[test]
    fn nv12_fingerprint_detects_dimension_changes() {
        let zeros = vec![0u8; 64 * 16];
        let fp_16x8 = nv12_frame_fingerprint(&zeros, 16, &zeros, 16, 16, 8);
        let fp_8x16 = nv12_frame_fingerprint(&zeros, 8, &zeros, 8, 8, 16);
        assert_ne!(fp_16x8, fp_8x16);
    }

    #[test]
    fn frame_slot_wakes_promptly_on_push_without_full_frame_blind_sleep() {
        use super::FrameSlot;
        use std::{
            sync::Arc,
            thread,
            time::{Duration, Instant},
        };

        let slot = Arc::new(FrameSlot::<u32>::new());
        let producer_slot = slot.clone();
        let producer = thread::spawn(move || {
            thread::sleep(Duration::from_millis(10));
            producer_slot.push(42);
        });

        let started = Instant::now();
        let got = slot
            .take_wait(Duration::from_millis(250))
            .expect("take_wait ok");
        let elapsed = started.elapsed();
        producer.join().unwrap();

        assert_eq!(got, Some(42));
        assert!(
            elapsed < Duration::from_millis(120),
            "expected Condvar wakeup well before 250ms timeout, took {:?}",
            elapsed
        );
    }

    #[test]
    fn frame_slot_returns_none_on_timeout_and_keeps_latest_frame() {
        use super::FrameSlot;
        use std::time::Duration;

        let slot = FrameSlot::<u32>::new();
        assert_eq!(slot.take_wait(Duration::ZERO).unwrap(), None);
        assert_eq!(slot.take_wait(Duration::from_millis(5)).unwrap(), None);

        slot.push(1);
        slot.push(2);
        assert_eq!(slot.take_wait(Duration::from_millis(50)).unwrap(), Some(2));
        assert_eq!(slot.take_wait(Duration::ZERO).unwrap(), None);
    }
}

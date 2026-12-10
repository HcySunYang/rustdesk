use crate::{quartz, Frame, Pixfmt};
use std::sync::{Arc, Mutex, TryLockError};
use std::{io, mem};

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

pub struct Capturer {
    inner: quartz::Capturer,
    frame: Arc<Mutex<Option<quartz::Frame>>>,
    last_frame_fingerprint: Option<(u64, u64, usize, usize)>,
}

impl Capturer {
    pub fn new(display: Display) -> io::Result<Capturer> {
        let frame = Arc::new(Mutex::new(None));

        let f = frame.clone();
        let inner = quartz::Capturer::new(
            display.0,
            display.width(),
            display.height(),
            quartz::PixelFormat::Argb8888,
            Default::default(),
            move |inner| {
                if let Ok(mut f) = f.lock() {
                    *f = Some(inner);
                }
            },
        )
        .map_err(|_| io::Error::from(io::ErrorKind::Other))?;

        Ok(Capturer {
            inner,
            frame,
            last_frame_fingerprint: None,
        })
    }

    pub fn width(&self) -> usize {
        self.inner.width()
    }

    pub fn height(&self) -> usize {
        self.inner.height()
    }
}

impl crate::TraitCapturer for Capturer {
    fn frame<'a>(&'a mut self, _timeout_ms: std::time::Duration) -> io::Result<Frame<'a>> {
        match self.frame.try_lock() {
            Ok(mut handle) => {
                let mut frame = None;
                mem::swap(&mut frame, &mut handle);

                match frame {
                    Some(mut frame) => {
                        let width = self.width();
                        let height = self.height();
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

                    None => Err(io::ErrorKind::WouldBlock.into()),
                }
            }

            Err(TryLockError::WouldBlock) => Err(io::ErrorKind::WouldBlock.into()),

            Err(TryLockError::Poisoned(..)) => Err(io::ErrorKind::Other.into()),
        }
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
    use super::bgra_frame_fingerprint;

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
}

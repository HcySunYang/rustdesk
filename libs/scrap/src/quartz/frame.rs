use std::{ops, ptr, slice};

use super::ffi::*;

enum BgraStorage {
    Empty,
    Borrowed { offset: usize, len: usize },
    Owned(Vec<u8>),
}

pub struct Frame {
    surface: IOSurfaceRef,
    inner: &'static [u8],
    bgra: BgraStorage,
    bgra_stride: usize,
    locked: bool,
}

fn resolve_borrowed_plane_range(
    base_addr: usize,
    alloc_size: usize,
    plane0_addr: usize,
    stride: usize,
    h: usize,
) -> Option<(usize, usize)> {
    let len = stride.checked_mul(h)?;
    if len == 0 {
        return Some((0, 0));
    }
    if base_addr == 0 || plane0_addr == 0 || plane0_addr < base_addr {
        return None;
    }
    let offset = plane0_addr - base_addr;
    let available = alloc_size.checked_sub(offset)?;
    if available >= len {
        Some((offset, len))
    } else {
        None
    }
}

impl Frame {
    /// Retains the `IOSurface` without acquiring a CPU `IOSurfaceLock`.
    /// Callers that need CPU pixel access lazily lock via `lock_read_only`,
    /// `surface_to_bgra`, or `nv12_planes`; hardware zero-copy paths stay unlocked.
    pub unsafe fn new(surface: IOSurfaceRef) -> Frame {
        CFRetain(surface);
        IOSurfaceIncrementUseCount(surface);

        Frame {
            surface,
            inner: &[],
            bgra: BgraStorage::Empty,
            bgra_stride: 0,
            locked: false,
        }
    }

    #[inline]
    pub fn is_locked(&self) -> bool {
        self.locked
    }

    #[inline]
    pub fn inner(&self) -> &[u8] {
        self.inner
    }

    #[inline]
    pub fn iosurface(&self) -> IOSurfaceRef {
        self.surface
    }

    /// Lazily acquires a read-only CPU lock on the backing `IOSurface`.
    /// Returns `true` if the surface is locked and ready for CPU reads.
    pub fn lock_read_only(&mut self) -> bool {
        if self.locked {
            return true;
        }
        if self.surface.is_null() {
            return false;
        }
        unsafe {
            if IOSurfaceLock(self.surface, SURFACE_LOCK_READ_ONLY, ptr::null_mut()) != 0 {
                return false;
            }
            let base = IOSurfaceGetBaseAddress(self.surface) as *const u8;
            let alloc_size = IOSurfaceGetAllocSize(self.surface);
            self.inner = if base.is_null() || alloc_size == 0 {
                &[]
            } else {
                slice::from_raw_parts(base, alloc_size)
            };
            self.locked = true;
            true
        }
    }

    /// Releases the CPU read lock so VideoToolbox / GPU hardware can consume the
    /// `IOSurface` directly without CPU/GPU contention, while keeping `CFRetain`
    /// and `IOSurfaceIncrementUseCount` active until `Drop`.
    pub fn unlock_for_hardware(&mut self) {
        if self.locked {
            unsafe {
                IOSurfaceUnlock(self.surface, SURFACE_LOCK_READ_ONLY, ptr::null_mut());
            }
            self.locked = false;
            self.inner = &[];
            self.bgra = BgraStorage::Empty;
        }
    }

    /// Returns bounds-checked `(y_plane, y_stride, uv_plane, uv_stride)` views,
    /// lazily locking the `IOSurface` for CPU read access if needed.
    pub fn nv12_planes(&mut self) -> Option<(&[u8], usize, &[u8], usize)> {
        if !self.lock_read_only() || self.inner.is_empty() {
            return None;
        }
        unsafe {
            if IOSurfaceGetPlaneCount(self.surface) < 2 {
                return None;
            }
            let base_addr = self.inner.as_ptr() as usize;
            let alloc_size = self.inner.len();

            let y_ptr = IOSurfaceGetBaseAddressOfPlane(self.surface, 0) as usize;
            let y_stride = IOSurfaceGetBytesPerRowOfPlane(self.surface, 0);
            let y_h = IOSurfaceGetHeightOfPlane(self.surface, 0);

            let uv_ptr = IOSurfaceGetBaseAddressOfPlane(self.surface, 1) as usize;
            let uv_stride = IOSurfaceGetBytesPerRowOfPlane(self.surface, 1);
            let uv_h = IOSurfaceGetHeightOfPlane(self.surface, 1);

            let (y_off, y_len) =
                resolve_borrowed_plane_range(base_addr, alloc_size, y_ptr, y_stride, y_h)?;
            let (uv_off, uv_len) =
                resolve_borrowed_plane_range(base_addr, alloc_size, uv_ptr, uv_stride, uv_h)?;
            if y_len == 0 || uv_len == 0 {
                return None;
            }

            Some((
                &self.inner[y_off..y_off + y_len],
                y_stride,
                &self.inner[uv_off..uv_off + uv_len],
                uv_stride,
            ))
        }
    }

    pub fn stride(&self) -> usize {
        self.bgra_stride
    }

    pub fn surface_to_bgra(&mut self, h: usize) {
        if !self.lock_read_only() {
            self.bgra_stride = 0;
            self.bgra = BgraStorage::Empty;
            return;
        }
        unsafe {
            let (plane0, stride) = if IOSurfaceGetPlaneCount(self.surface) == 0 {
                (
                    IOSurfaceGetBaseAddress(self.surface),
                    IOSurfaceGetBytesPerRow(self.surface),
                )
            } else {
                (
                    IOSurfaceGetBaseAddressOfPlane(self.surface, 0),
                    IOSurfaceGetBytesPerRowOfPlane(self.surface, 0),
                )
            };
            self.bgra_stride = stride;
            let base_addr = if self.inner.is_empty() {
                0
            } else {
                self.inner.as_ptr() as usize
            };
            let plane0_addr = plane0 as usize;
            if let Some((offset, len)) = resolve_borrowed_plane_range(
                base_addr,
                self.inner.len(),
                plane0_addr,
                stride,
                h,
            ) {
                self.bgra = BgraStorage::Borrowed { offset, len };
                return;
            }
            let Some(len) = stride.checked_mul(h) else {
                self.bgra = BgraStorage::Empty;
                return;
            };
            let mut buf = vec![0u8; len];
            if !plane0.is_null() && len > 0 {
                if base_addr != 0 && plane0_addr >= base_addr {
                    let offset = plane0_addr - base_addr;
                    if let Some(available) = self.inner.len().checked_sub(offset) {
                        let copy_len = len.min(available);
                        if copy_len > 0 {
                            buf[..copy_len]
                                .copy_from_slice(&self.inner[offset..offset + copy_len]);
                        }
                    }
                } else {
                    let copy_len = len.min(self.inner.len());
                    if copy_len > 0 {
                        std::ptr::copy_nonoverlapping(plane0 as _, buf.as_mut_ptr(), copy_len);
                    }
                }
            }
            self.bgra = BgraStorage::Owned(buf);
        }
    }
}

impl ops::Deref for Frame {
    type Target = [u8];
    fn deref(&self) -> &[u8] {
        match &self.bgra {
            BgraStorage::Empty => &[],
            BgraStorage::Borrowed { offset, len } => &self.inner[*offset..*offset + *len],
            BgraStorage::Owned(buf) => buf.as_slice(),
        }
    }
}

impl Drop for Frame {
    fn drop(&mut self) {
        unsafe {
            if self.locked {
                IOSurfaceUnlock(self.surface, SURFACE_LOCK_READ_ONLY, ptr::null_mut());
            }

            IOSurfaceDecrementUseCount(self.surface);
            CFRelease(self.surface);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::resolve_borrowed_plane_range;

    #[test]
    fn resolve_borrowed_plane_range_handles_zero_copy_offset_and_fallback() {
        let base = 0x1000_0000usize;
        // Exact fit at base -> zero-copy borrow.
        assert_eq!(
            resolve_borrowed_plane_range(base, 4096, base, 1024, 4),
            Some((0, 4096))
        );
        // Plane0 offset inside allocation with sufficient remaining bytes -> zero-copy borrow.
        assert_eq!(
            resolve_borrowed_plane_range(base, 8192, base + 512, 1024, 4),
            Some((512, 4096))
        );
        // Zero height or stride -> empty borrow.
        assert_eq!(
            resolve_borrowed_plane_range(base, 4096, base, 1024, 0),
            Some((0, 0))
        );
        // Insufficient remaining bytes -> fallback to owned padded buffer.
        assert_eq!(
            resolve_borrowed_plane_range(base, 4000, base, 1024, 4),
            None
        );
        assert_eq!(
            resolve_borrowed_plane_range(base, 4096, base + 64, 1024, 4),
            None
        );
        // Null / out-of-range plane0 or overflow -> fallback.
        assert_eq!(resolve_borrowed_plane_range(base, 4096, 0, 1024, 4), None);
        assert_eq!(
            resolve_borrowed_plane_range(base, 4096, base - 64, 1024, 4),
            None
        );
        assert_eq!(
            resolve_borrowed_plane_range(base, 4096, base, usize::MAX, 2),
            None
        );
    }
}

use std::{ops, ptr, slice};

use super::ffi::*;

pub struct Frame {
    surface: IOSurfaceRef,
    inner: &'static [u8],
    bgra: Vec<u8>,
    bgra_stride: usize,
}

impl Frame {
    pub unsafe fn new(surface: IOSurfaceRef) -> Frame {
        CFRetain(surface);
        IOSurfaceIncrementUseCount(surface);

        IOSurfaceLock(surface, SURFACE_LOCK_READ_ONLY, ptr::null_mut());

        let base = IOSurfaceGetBaseAddress(surface) as *const u8;
        let alloc_size = IOSurfaceGetAllocSize(surface);
        let inner = if base.is_null() || alloc_size == 0 {
            &[]
        } else {
            slice::from_raw_parts(base, alloc_size)
        };

        Frame {
            surface,
            inner,
            bgra: Vec::new(),
            bgra_stride: 0,
        }
    }

    #[inline]
    pub fn inner(&self) -> &[u8] {
        self.inner
    }

    pub fn stride(&self) -> usize {
        self.bgra_stride
    }

    pub fn surface_to_bgra<'a>(&'a mut self, h: usize) {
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
            let len = stride.saturating_mul(h);
            self.bgra.resize(len, 0);
            let copy_len = len.min(self.inner.len());
            if !plane0.is_null() && copy_len > 0 {
                std::ptr::copy_nonoverlapping(plane0 as _, self.bgra.as_mut_ptr(), copy_len);
            }
        }
    }
}

impl ops::Deref for Frame {
    type Target = [u8];
    fn deref<'a>(&'a self) -> &'a [u8] {
        &self.bgra
    }
}

impl Drop for Frame {
    fn drop(&mut self) {
        unsafe {
            IOSurfaceUnlock(self.surface, SURFACE_LOCK_READ_ONLY, ptr::null_mut());

            IOSurfaceDecrementUseCount(self.surface);
            CFRelease(self.surface);
        }
    }
}

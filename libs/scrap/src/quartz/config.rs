use std::ptr;

use hbb_common::libc::c_void;

use super::ffi::*;

pub struct Config {
    /// Whether the cursor is visible.
    pub cursor: bool,
    /// Whether it should letterbox or stretch.
    pub letterbox: bool,
    /// Minimum seconds per frame.
    pub throttle: f64,
    /// How many frames are allocated.
    /// 3 is the recommended value.
    /// 8 is the maximum value.
    pub queue_length: i8,
    /// Whether to tag YCbCr output with ITU-R BT.709 matrix.
    pub ycbcr_bt709: bool,
}

impl Config {
    /// Don't forget to CFRelease this!
    pub fn build(self) -> CFDictionaryRef {
        unsafe {
            let throttle = CFNumberCreate(
                ptr::null_mut(),
                CFNumberType::Float64,
                &self.throttle as *const _ as *const c_void,
            );
            let queue_length = CFNumberCreate(
                ptr::null_mut(),
                CFNumberType::SInt8,
                &self.queue_length as *const _ as *const c_void,
            );

            let mut keys: [CFStringRef; 5] = [
                kCGDisplayStreamShowCursor,
                kCGDisplayStreamPreserveAspectRatio,
                kCGDisplayStreamMinimumFrameTime,
                kCGDisplayStreamQueueDepth,
                kCGDisplayStreamYCbCrMatrix,
            ];
            let mut values: [*mut c_void; 5] = [
                cfbool(self.cursor),
                cfbool(self.letterbox),
                throttle,
                queue_length,
                kCGDisplayStreamYCbCrMatrix_ITU_R_709_2,
            ];
            let count = if self.ycbcr_bt709 { 5 } else { 4 };

            let res = CFDictionaryCreate(
                ptr::null_mut(),
                keys.as_mut_ptr() as *const *mut c_void,
                values.as_mut_ptr() as *const *mut c_void,
                count,
                &kCFTypeDictionaryKeyCallBacks,
                &kCFTypeDictionaryValueCallBacks,
            );

            CFRelease(throttle);
            CFRelease(queue_length);

            res
        }
    }
}

impl Default for Config {
    fn default() -> Config {
        Config {
            cursor: false,
            letterbox: true,
            throttle: 0.0,
            queue_length: 3,
            ycbcr_bt709: false,
        }
    }
}

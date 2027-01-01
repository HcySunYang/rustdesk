use std::{
    ptr,
    sync::{Arc, Mutex},
};

use block::{Block, ConcreteBlock};
use hbb_common::{libc::c_void, log};

use super::config::Config;
use super::display::Display;
use super::ffi::*;
use super::frame::Frame;

type SckCallback = Box<dyn Fn(Frame) + 'static>;

extern "C" fn sck_frame_trampoline(ctx: *mut c_void, surface: IOSurfaceRef) {
    if ctx.is_null() || surface.is_null() {
        return;
    }
    let callback = unsafe { &*(ctx as *const SckCallback) };
    callback(unsafe { Frame::new(surface) });
}

enum Backend {
    ScreenCaptureKit {
        handle: *mut c_void,
        ctx: *mut SckCallback,
    },
    DisplayStream {
        stream: CGDisplayStreamRef,
        queue: DispatchQueue,
        stopped: Arc<Mutex<bool>>,
    },
}

pub struct Capturer {
    backend: Backend,

    width: usize,
    height: usize,
    format: PixelFormat,
    display: Display,
}

impl Capturer {
    pub fn new<F: Fn(Frame) + 'static>(
        display: Display,
        width: usize,
        height: usize,
        format: PixelFormat,
        config: Config,
        handler: F,
    ) -> Result<Capturer, CGError> {
        let handler: SckCallback = Box::new(handler);

        let handler = if matches!(format, PixelFormat::Argb8888 | PixelFormat::YCbCr420Video) {
            let ctx_ptr = Box::into_raw(Box::new(handler));
            let queue_depth = if format == PixelFormat::YCbCr420Video {
                (config.queue_length as i32).max(4)
            } else {
                config.queue_length as i32
            };
            let handle = unsafe {
                MacSckCapturerCreateWithFormat(
                    display.id(),
                    width,
                    height,
                    format as i32 as u32,
                    config.cursor,
                    config.throttle,
                    queue_depth,
                    sck_frame_trampoline,
                    ctx_ptr as *mut c_void,
                )
            };
            if !handle.is_null() {
                log::info!(
                    "macOS ScreenCaptureKit capturer started for display {} ({}x{}, format={:?}, queue_depth={})",
                    display.id(),
                    width,
                    height,
                    format,
                    queue_depth
                );
                return Ok(Capturer {
                    backend: Backend::ScreenCaptureKit {
                        handle,
                        ctx: ctx_ptr,
                    },
                    width,
                    height,
                    format,
                    display,
                });
            }
            log::warn!(
                "macOS ScreenCaptureKit capturer unavailable for display {} ({}x{}, format={:?}), falling back to CGDisplayStream",
                display.id(),
                width,
                height,
                format
            );
            *unsafe { Box::from_raw(ctx_ptr) }
        } else {
            handler
        };

        let stopped = Arc::new(Mutex::new(false));
        let cloned_stopped = stopped.clone();
        let handler: FrameAvailableHandler = ConcreteBlock::new(move |status, _, surface, _| {
            use self::CGDisplayStreamFrameStatus::*;
            if status == Stopped {
                let mut lock = cloned_stopped.lock().unwrap();
                *lock = true;
                return;
            }
            if status == FrameComplete {
                handler(unsafe { Frame::new(surface) });
            }
        })
        .copy();

        let queue = unsafe {
            dispatch_queue_create(
                b"quadrupleslap.scrap\0".as_ptr() as *const i8,
                ptr::null_mut(),
            )
        };

        let mut config = config;
        if format == PixelFormat::YCbCr420Video {
            config.ycbcr_bt709 = true;
        }
        let stream = unsafe {
            let config = config.build();
            let stream = CGDisplayStreamCreateWithDispatchQueue(
                display.id(),
                width,
                height,
                format,
                config,
                queue,
                &*handler as *const Block<_, _> as *const c_void,
            );
            CFRelease(config);
            stream
        };

        if stream.is_null() {
            unsafe {
                dispatch_release(queue);
            }
            return Err(CGError::Failure);
        }

        match unsafe { CGDisplayStreamStart(stream) } {
            CGError::Success => Ok(Capturer {
                backend: Backend::DisplayStream {
                    stream,
                    queue,
                    stopped,
                },
                width,
                height,
                format,
                display,
            }),
            x => {
                unsafe {
                    CFRelease(stream);
                    dispatch_release(queue);
                }
                Err(x)
            }
        }
    }

    pub fn width(&self) -> usize {
        self.width
    }
    pub fn height(&self) -> usize {
        self.height
    }
    pub fn format(&self) -> PixelFormat {
        self.format
    }
    pub fn display(&self) -> Display {
        self.display
    }

    #[inline]
    pub fn is_sck(&self) -> bool {
        matches!(self.backend, Backend::ScreenCaptureKit { .. })
    }

    #[inline]
    pub fn is_stopped(&self) -> bool {
        match &self.backend {
            Backend::ScreenCaptureKit { handle, .. } => unsafe {
                MacSckCapturerIsStopped(*handle)
            },
            Backend::DisplayStream { stopped, .. } => {
                *stopped.lock().unwrap_or_else(|e| e.into_inner())
            }
        }
    }

    pub fn set_max_fps(&mut self, max_fps: u32) -> bool {
        match &self.backend {
            Backend::ScreenCaptureKit { handle, .. } if !handle.is_null() => {
                let clamped = max_fps.clamp(1, 120) as i32;
                unsafe { MacSckCapturerSetMaxFps(*handle, clamped) }
            }
            _ => false,
        }
    }
}

impl Drop for Capturer {
    fn drop(&mut self) {
        match &mut self.backend {
            Backend::ScreenCaptureKit { handle, ctx } => unsafe {
                // Always destroy the native SCStream (including its serial queue barrier)
                // before reclaiming and dropping the boxed Rust callback context.
                if !handle.is_null() {
                    MacSckCapturerDestroy(*handle);
                    *handle = ptr::null_mut();
                }
                if !ctx.is_null() {
                    drop(Box::from_raw(*ctx));
                    *ctx = ptr::null_mut();
                }
            },
            Backend::DisplayStream {
                stream,
                queue,
                stopped,
            } => unsafe {
                let _ = CGDisplayStreamStop(*stream);
                loop {
                    if *stopped.lock().unwrap() {
                        break;
                    }
                    std::thread::sleep(std::time::Duration::from_millis(30));
                }
                CFRelease(*stream);
                dispatch_release(*queue);
            },
        }
    }
}

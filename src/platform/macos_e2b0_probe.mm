#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

#include <simd/simd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <thread>
#include <vector>

extern char **environ;

namespace {

using SteadyClock = std::chrono::steady_clock;

inline double elapsed_ms(SteadyClock::time_point t0, SteadyClock::time_point t1) {
    return std::chrono::duration<double, std::milli>(t1 - t0).count();
}

void copy_cfstring_to_buf(CFTypeRef obj, char *dst, size_t cap) {
    if (dst == nullptr || cap == 0) {
        return;
    }
    if (obj == nullptr || CFGetTypeID(obj) != CFStringGetTypeID()) {
        std::snprintf(dst, cap, "(none)");
        return;
    }
    NSString *ns = (__bridge NSString *)((CFStringRef)obj);
    const char *utf8 = [ns UTF8String];
    if (utf8 == nullptr) {
        std::snprintf(dst, cap, "(empty)");
        return;
    }
    std::snprintf(dst, cap, "%s", utf8);
}

bool extract_cgimage_bgra(
    CGImageRef image,
    uint32_t expected_w,
    uint32_t expected_h,
    uint8_t *out_bgra,
    char *out_colorspace,
    size_t out_colorspace_cap,
    char *out_layout,
    size_t out_layout_cap
) {
    if (image == nullptr || out_bgra == nullptr) {
        return false;
    }
    const size_t w = CGImageGetWidth(image);
    const size_t h = CGImageGetHeight(image);
    if (w != expected_w || h != expected_h) {
        return false;
    }

    CGColorSpaceRef cs = CGImageGetColorSpace(image);
    if (out_colorspace != nullptr && out_colorspace_cap > 0) {
        CFStringRef name = (cs != nullptr) ? CGColorSpaceGetName(cs) : nullptr;
        copy_cfstring_to_buf(name, out_colorspace, out_colorspace_cap);
    }

    const size_t bpc = CGImageGetBitsPerComponent(image);
    const size_t bpp = CGImageGetBitsPerPixel(image);
    const size_t bpr = CGImageGetBytesPerRow(image);
    const CGBitmapInfo info = CGImageGetBitmapInfo(image);
    const uint32_t byte_order = info & kCGBitmapByteOrderMask;
    const uint32_t alpha_info = info & kCGBitmapAlphaInfoMask;

    const bool is_bgra8_direct =
        (bpc == 8 && bpp == 32 && byte_order == kCGBitmapByteOrder32Little &&
         (alpha_info == kCGImageAlphaPremultipliedFirst ||
          alpha_info == kCGImageAlphaFirst ||
          alpha_info == kCGImageAlphaNoneSkipFirst));

    if (out_layout != nullptr && out_layout_cap > 0) {
        std::snprintf(
            out_layout,
            out_layout_cap,
            "bpc=%zu bpp=%zu ord=0x%x alpha=%u %s",
            bpc,
            bpp,
            byte_order,
            alpha_info,
            is_bgra8_direct ? "direct" : "ctx-fallback"
        );
    }

    const size_t row_bytes = static_cast<size_t>(expected_w) * 4;
    if (is_bgra8_direct) {
        CGDataProviderRef provider = CGImageGetDataProvider(image);
        if (provider != nullptr) {
            CFDataRef data = CGDataProviderCopyData(provider);
            if (data != nullptr) {
                const uint8_t *src = CFDataGetBytePtr(data);
                const size_t data_len = static_cast<size_t>(CFDataGetLength(data));
                if (src != nullptr && bpr >= row_bytes &&
                    data_len >= (h - 1) * bpr + row_bytes) {
                    if (bpr == row_bytes) {
                        std::memcpy(out_bgra, src, row_bytes * h);
                    } else {
                        for (size_t y = 0; y < h; ++y) {
                            std::memcpy(out_bgra + y * row_bytes, src + y * bpr, row_bytes);
                        }
                    }
                    // Normalize alpha channel to 0xFF for opaque desktop screenshots.
                    if (alpha_info == kCGImageAlphaNoneSkipFirst) {
                        for (size_t i = 3; i < row_bytes * h; i += 4) {
                            out_bgra[i] = 0xFF;
                        }
                    }
                    CFRelease(data);
                    return true;
                }
                CFRelease(data);
            }
        }
    }

    // Fallback: draw into a 32BGRA CGBitmapContext using the image's own color space
    // so CoreGraphics performs zero color-space conversion on lossless PNG roundtrips.
    CGColorSpaceRef dst_cs = (cs != nullptr) ? CGColorSpaceRetain(cs)
                                             : CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    if (dst_cs == nullptr) {
        return false;
    }
    CGContextRef ctx = CGBitmapContextCreate(
        out_bgra,
        expected_w,
        expected_h,
        8,
        row_bytes,
        dst_cs,
        kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst
    );
    CGColorSpaceRelease(dst_cs);
    if (ctx == nullptr) {
        return false;
    }
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, expected_w, expected_h), image);
    CGContextRelease(ctx);
    for (size_t i = 3; i < row_bytes * h; i += 4) {
        out_bgra[i] = 0xFF;
    }
    return true;
}

bool copy_cvpixelbuffer_bgra(
    CVPixelBufferRef pb,
    uint32_t expected_w,
    uint32_t expected_h,
    uint8_t *out_bgra
) {
    if (pb == nullptr || out_bgra == nullptr) {
        return false;
    }
    if (CVPixelBufferGetPixelFormatType(pb) != kCVPixelFormatType_32BGRA) {
        return false;
    }
    const size_t w = CVPixelBufferGetWidth(pb);
    const size_t h = CVPixelBufferGetHeight(pb);
    if (w != expected_w || h != expected_h) {
        return false;
    }
    if (CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return false;
    }
    const uint8_t *src = static_cast<const uint8_t *>(CVPixelBufferGetBaseAddress(pb));
    const size_t bpr = CVPixelBufferGetBytesPerRow(pb);
    const size_t row_bytes = static_cast<size_t>(expected_w) * 4;
    bool ok = false;
    if (src != nullptr && bpr >= row_bytes) {
        if (bpr == row_bytes) {
            std::memcpy(out_bgra, src, row_bytes * h);
        } else {
            for (size_t y = 0; y < h; ++y) {
                std::memcpy(out_bgra + y * row_bytes, src + y * bpr, row_bytes);
            }
        }
        for (size_t i = 3; i < row_bytes * h; i += 4) {
            out_bgra[i] = 0xFF;
        }
        ok = true;
    }
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    return ok;
}

bool copy_cvpixelbuffer_nv12(
    CVPixelBufferRef pb,
    uint32_t expected_w,
    uint32_t expected_h,
    uint8_t *out_y,
    uint8_t *out_uv
) {
    if (pb == nullptr || out_y == nullptr || out_uv == nullptr) {
        return false;
    }
    const OSType fmt = CVPixelBufferGetPixelFormatType(pb);
    if (fmt != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange &&
        fmt != kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
        return false;
    }
    const size_t y_w = CVPixelBufferGetWidthOfPlane(pb, 0);
    const size_t y_h = CVPixelBufferGetHeightOfPlane(pb, 0);
    const size_t uv_h = CVPixelBufferGetHeightOfPlane(pb, 1);
    if (y_w != expected_w || y_h != expected_h || uv_h != expected_h / 2) {
        return false;
    }
    if (CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return false;
    }
    const uint8_t *y_src = static_cast<const uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(pb, 0));
    const size_t y_bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
    const uint8_t *uv_src = static_cast<const uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(pb, 1));
    const size_t uv_bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
    bool ok = false;
    if (y_src != nullptr && uv_src != nullptr && y_bpr >= expected_w && uv_bpr >= expected_w) {
        for (size_t row = 0; row < expected_h; ++row) {
            std::memcpy(out_y + row * expected_w, y_src + row * y_bpr, expected_w);
        }
        for (size_t row = 0; row < expected_h / 2; ++row) {
            std::memcpy(out_uv + row * expected_w, uv_src + row * uv_bpr, expected_w);
        }
        ok = true;
    }
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    return ok;
}

void inspect_cvbuffer_attachments(
    CVPixelBufferRef pb,
    char *primaries,
    size_t primaries_cap,
    char *transfer,
    size_t transfer_cap,
    char *matrix,
    size_t matrix_cap
) {
    if (pb == nullptr) {
        if (primaries && primaries_cap) std::snprintf(primaries, primaries_cap, "(null)");
        if (transfer && transfer_cap) std::snprintf(transfer, transfer_cap, "(null)");
        if (matrix && matrix_cap) std::snprintf(matrix, matrix_cap, "(null)");
        return;
    }
    if (primaries && primaries_cap) {
        CFTypeRef v = CVBufferCopyAttachment(pb, kCVImageBufferColorPrimariesKey, nullptr);
        copy_cfstring_to_buf(v, primaries, primaries_cap);
        if (v) CFRelease(v);
    }
    if (transfer && transfer_cap) {
        CFTypeRef v = CVBufferCopyAttachment(pb, kCVImageBufferTransferFunctionKey, nullptr);
        copy_cfstring_to_buf(v, transfer, transfer_cap);
        if (v) CFRelease(v);
    }
    if (matrix && matrix_cap) {
        CFTypeRef v = CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, nullptr);
        copy_cfstring_to_buf(v, matrix, matrix_cap);
        if (v) CFRelease(v);
    }
}

struct VibeMetalCanvasUniforms {
    simd_float2 viewportSize;
    simd_float2 contentOffset;
    simd_float2 contentSize;
    simd_float2 invContentPx;
    simd_float2 lumaTexSize;
    float       casStrength;
    uint32_t    flags;
    uint32_t    ycbcrMatrix;
    uint32_t    gamutMode;
};

static_assert(sizeof(VibeMetalCanvasUniforms) == 56, "VibeMetalCanvasUniforms ABI mismatch");

constexpr uint32_t kFlagOneToOne  = 1u << 0;
constexpr uint32_t kFlagFullRange = 1u << 2;

struct E2b0MetalContext {
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> commandQueue = nil;
    id<MTLRenderPipelineState> pipelineNV12 = nil;
    id<MTLRenderPipelineState> pipelineBGRA = nil;
    CVMetalTextureCacheRef textureCache = nullptr;

    ~E2b0MetalContext() {
        if (textureCache != nullptr) {
            CVMetalTextureCacheFlush(textureCache, 0);
            CFRelease(textureCache);
            textureCache = nullptr;
        }
        pipelineNV12 = nil;
        pipelineBGRA = nil;
        commandQueue = nil;
        device = nil;
    }
};

enum RecordingBucket : int32_t {
    kBucketIdle = 0,
    kBucketBaseline = 1,
    kBucketInterfImg = 2,
    kBucketInterfSb = 3,
};

struct StreamRecorderState {
    std::atomic<int32_t> bucket{kBucketIdle};
    std::atomic<bool> stopped{false};
    std::mutex mu;
    std::vector<SteadyClock::time_point> baseline_ts;
    std::vector<SteadyClock::time_point> interf_img_ts;
    std::vector<SteadyClock::time_point> interf_sb_ts;
};

struct SingleFrameCaptureState {
    std::atomic<bool> captured{false};
    std::atomic<bool> ok{false};
    uint32_t expected_w = 0;
    uint32_t expected_h = 0;
    uint8_t *out_y = nullptr;
    uint8_t *out_uv = nullptr;
    char primaries[64]{};
    char transfer[64]{};
    char matrix[64]{};
    dispatch_semaphore_t sem = nullptr;
};

void compute_intervals_from_ts(
    const std::vector<SteadyClock::time_point> &ts,
    double *out_intervals,
    uint32_t max_intervals,
    uint32_t *out_frame_count,
    double *out_duration_ms,
    uint32_t *out_interval_count
) {
    *out_frame_count = static_cast<uint32_t>(ts.size());
    if (ts.size() < 2) {
        *out_duration_ms = 0.0;
        *out_interval_count = 0;
        return;
    }
    *out_duration_ms = elapsed_ms(ts.front(), ts.back());
    const uint32_t n = std::min<uint32_t>(static_cast<uint32_t>(ts.size() - 1), max_intervals);
    for (uint32_t i = 0; i < n; ++i) {
        out_intervals[i] = elapsed_ms(ts[i], ts[i + 1]);
    }
    *out_interval_count = n;
}

} // namespace

// ============================================================================
// Objective-C helpers for Experiment 1 (SCK stream + tiny non-intrusive animator)
// ============================================================================

API_AVAILABLE(macos(12.3))
@interface E2b0SckDelegate : NSObject <SCStreamOutput, SCStreamDelegate> {
@public
    StreamRecorderState *_state;
    SingleFrameCaptureState *_single;
}
- (instancetype)initWithRecorder:(StreamRecorderState *)state;
- (instancetype)initWithSingleFrame:(SingleFrameCaptureState *)single;
@end

@implementation E2b0SckDelegate

- (instancetype)initWithRecorder:(StreamRecorderState *)state {
    self = [super init];
    if (self) {
        _state = state;
        _single = nullptr;
    }
    return self;
}

- (instancetype)initWithSingleFrame:(SingleFrameCaptureState *)single {
    self = [super init];
    if (self) {
        _state = nullptr;
        _single = single;
    }
    return self;
}

- (void)stream:(SCStream *)stream
didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
        ofType:(SCStreamOutputType)type {
    (void)stream;
    if (type != SCStreamOutputTypeScreen || sampleBuffer == nullptr ||
        !CMSampleBufferIsValid(sampleBuffer)) {
        return;
    }

    CFArrayRef attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, false);
    if (attachmentsArray == nullptr || CFArrayGetCount(attachmentsArray) == 0) {
        return;
    }
    NSDictionary *dict = (__bridge NSDictionary *)CFArrayGetValueAtIndex(attachmentsArray, 0);
    NSNumber *status = dict[SCStreamFrameInfoStatus];
    if (status == nil || status.integerValue != SCFrameStatusComplete) {
        return;
    }

    if (_single != nullptr) {
        bool expected = false;
        if (_single->captured.compare_exchange_strong(expected, true)) {
            CVImageBufferRef img = CMSampleBufferGetImageBuffer(sampleBuffer);
            if (img != nullptr) {
                inspect_cvbuffer_attachments(
                    img,
                    _single->primaries,
                    sizeof(_single->primaries),
                    _single->transfer,
                    sizeof(_single->transfer),
                    _single->matrix,
                    sizeof(_single->matrix)
                );
                bool ok = copy_cvpixelbuffer_nv12(
                    img,
                    _single->expected_w,
                    _single->expected_h,
                    _single->out_y,
                    _single->out_uv
                );
                _single->ok.store(ok, std::memory_order_release);
            }
            if (_single->sem != nullptr) {
                dispatch_semaphore_signal(_single->sem);
            }
        }
        return;
    }

    if (_state == nullptr || _state->stopped.load(std::memory_order_acquire)) {
        return;
    }
    const int32_t b = _state->bucket.load(std::memory_order_acquire);
    if (b == kBucketIdle) {
        return;
    }
    const auto now = SteadyClock::now();
    std::lock_guard<std::mutex> lock(_state->mu);
    if (b == kBucketBaseline) {
        _state->baseline_ts.push_back(now);
    } else if (b == kBucketInterfImg) {
        _state->interf_img_ts.push_back(now);
    } else if (b == kBucketInterfSb) {
        _state->interf_sb_ts.push_back(now);
    }
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    (void)stream;
    (void)error;
    if (_state != nullptr) {
        _state->stopped.store(true, std::memory_order_release);
    }
}

@end

@interface E2b0MicroAnimView : NSView
@property (nonatomic, assign) uint32_t tick;
@end

@implementation E2b0MicroAnimView

- (BOOL)isOpaque {
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    // Alternate pixel values inside 16x16 box so WindowServer always marks real damage.
    const CGFloat v = (self.tick & 1u) ? 0.12 : 0.88;
    const CGFloat g = ((self.tick >> 1) & 1u) ? 0.25 : 0.75;
    [[NSColor colorWithRed:v green:g blue:0.45 alpha:1.0] setFill];
    NSRectFill(self.bounds);
    const CGFloat x = static_cast<CGFloat>(self.tick % 12);
    [[NSColor whiteColor] setFill];
    NSRectFill(NSMakeRect(x, 4.0, 4.0, 8.0));
}

@end

struct MicroAnimatorGuard {
    NSWindow *window = nil;
    E2b0MicroAnimView *view = nil;
    pid_t helper_pid = -1;
    bool active = false;
    uint32_t tick = 0;

    bool start() {
        if ([NSThread isMainThread]) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

            // Tiny 16x16 non-interactive borderless window at bottom-left screen corner (4, 4).
            NSRect rect = NSMakeRect(4.0, 4.0, 16.0, 16.0);
            window = [[NSWindow alloc] initWithContentRect:rect
                                                 styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
            if (window == nil) {
                return false;
            }
            [window setOpaque:YES];
            [window setHasShadow:NO];
            [window setIgnoresMouseEvents:YES];
            [window setLevel:NSFloatingWindowLevel];
            [window setCollectionBehavior:NSWindowCollectionBehaviorCanJoinAllSpaces |
                                          NSWindowCollectionBehaviorTransient |
                                          NSWindowCollectionBehaviorIgnoresCycle];
            [window setReleasedWhenClosed:NO];

            view = [[E2b0MicroAnimView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 16.0, 16.0)];
            [view setWantsLayer:YES];
            [window setContentView:view];
            [window orderFrontRegardless];
            [window displayIfNeeded];
            active = true;
            return true;
        }

        // Rust libtest runs tests on a worker thread even with --test-threads=1.
        // Spawn a tiny self-terminating JXA AppKit helper on its own main thread so
        // WindowServer composites real 60fps damage without stealing focus or touching mouse.
        static const char *kJxaScript =
            "ObjC.import('Cocoa');"
            "$.NSApplication.sharedApplication;"
            "$.NSApp.setActivationPolicy($.NSApplicationActivationPolicyProhibited);"
            "var w = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer("
            "  $.NSMakeRect(4, 4, 16, 16), 0, $.NSBackingStoreBuffered, false);"
            "w.setOpaque(true); w.setHasShadow(false); w.setIgnoresMouseEvents(true);"
            "w.setLevel($.NSFloatingWindowLevel);"
            "w.setCollectionBehavior(1 | 8 | 64);"
            "w.orderFrontRegardless;"
            "var tick = 0;"
            "$.NSTimer.scheduledTimerWithTimeIntervalRepeatsBlock(0.008, true, function(t) {"
            "  tick++;"
            "  var r = (tick & 1) ? 0.15 : 0.85;"
            "  var g = ((tick >> 1) & 1) ? 0.25 : 0.75;"
            "  w.setBackgroundColor($.NSColor.colorWithRedGreenBlueAlpha(r, g, 0.45, 1.0));"
            "  w.displayIfNeeded;"
            "});"
            "$.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(25.0));";

        char *argv[] = {
            const_cast<char *>("/usr/bin/osascript"),
            const_cast<char *>("-l"),
            const_cast<char *>("JavaScript"),
            const_cast<char *>("-e"),
            const_cast<char *>(kJxaScript),
            nullptr,
        };
        pid_t pid = -1;
        if (posix_spawn(&pid, "/usr/bin/osascript", nullptr, nullptr, argv, environ) == 0 &&
            pid > 0) {
            helper_pid = pid;
            active = true;
            return true;
        }
        return false;
    }

    void step_and_pump(double duration_ms) {
        if (window != nil) {
            const auto end_time =
                SteadyClock::now() +
                std::chrono::microseconds(static_cast<int64_t>(duration_ms * 1000.0));
            auto next_tick = SteadyClock::now();
            while (SteadyClock::now() < end_time) {
                const auto now = SteadyClock::now();
                if (active && now >= next_tick) {
                    ++tick;
                    view.tick = tick;
                    [view setNeedsDisplay:YES];
                    [window displayIfNeeded];
                    next_tick = now + std::chrono::milliseconds(8);
                }
                NSDate *slice = [NSDate dateWithTimeIntervalSinceNow:0.002];
                [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:slice];
            }
        } else {
            std::this_thread::sleep_for(
                std::chrono::microseconds(static_cast<int64_t>(duration_ms * 1000.0)));
        }
    }

    void pump_until_done(const std::atomic<bool> &done_flag) {
        if (window != nil) {
            auto next_tick = SteadyClock::now();
            while (!done_flag.load(std::memory_order_acquire)) {
                const auto now = SteadyClock::now();
                if (active && now >= next_tick) {
                    ++tick;
                    view.tick = tick;
                    [view setNeedsDisplay:YES];
                    [window displayIfNeeded];
                    next_tick = now + std::chrono::milliseconds(8);
                }
                NSDate *slice = [NSDate dateWithTimeIntervalSinceNow:0.002];
                [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:slice];
            }
        } else {
            while (!done_flag.load(std::memory_order_acquire)) {
                std::this_thread::sleep_for(std::chrono::milliseconds(2));
            }
        }
    }

    void stop() {
        if (helper_pid > 0) {
            kill(helper_pid, SIGTERM);
            int status = 0;
            (void)waitpid(helper_pid, &status, 0);
            helper_pid = -1;
        }
        if (window != nil) {
            [window orderOut:nil];
            [window close];
            window = nil;
        }
        view = nil;
        active = false;
        if ([NSThread isMainThread]) {
            NSDate *slice = [NSDate dateWithTimeIntervalSinceNow:0.05];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:slice];
        }
    }

    ~MicroAnimatorGuard() {
        stop();
    }
};

// ============================================================================
// Extern "C" ABI exported to Rust #[cfg(test)] module
// ============================================================================

extern "C" {

struct E2b0ShotSample {
    double api_ms;
    double readback_ms;
    double total_ms;
    int32_t ok;
};

struct E2b0Exp1Result {
    int32_t ok;
    int32_t error_code;
    uint32_t display_width;
    uint32_t display_height;
    int32_t animator_active;
    char capture_image_colorspace[64];
    char capture_image_layout[64];
    char sample_buffer_primaries[64];
    char sample_buffer_transfer[64];
    char scstream_primaries[64];
    char scstream_transfer[64];
    char scstream_matrix[64];

    double cold_img_total_ms;
    double cold_sb_total_ms;

    uint32_t baseline_frame_count;
    double baseline_duration_ms;
    uint32_t baseline_intervals_count;

    uint32_t interf_img_frame_count;
    double interf_img_duration_ms;
    uint32_t interf_img_intervals_count;

    uint32_t interf_sb_frame_count;
    double interf_sb_duration_ms;
    uint32_t interf_sb_intervals_count;

    uint32_t img_shot_count;
    uint32_t sb_shot_count;
    int32_t has_real_frames;
};

bool E2b0RunExperiment1(
    uint32_t width,
    uint32_t height,
    uint32_t shot_count,
    uint32_t interval_ms,
    double baseline_secs,
    double *out_baseline_intervals,
    uint32_t max_intervals,
    double *out_interf_img_intervals,
    double *out_interf_sb_intervals,
    E2b0ShotSample *out_img_shots,
    E2b0ShotSample *out_sb_shots,
    uint8_t *out_real_bgra_image,
    uint8_t *out_real_bgra_samplebuf,
    uint8_t *out_real_nv12_y,
    uint8_t *out_real_nv12_uv,
    E2b0Exp1Result *out_result
) {
    if (out_result == nullptr || width == 0 || height == 0 || shot_count == 0) {
        return false;
    }
    std::memset(out_result, 0, sizeof(*out_result));

    if ([[NSProcessInfo processInfo] operatingSystemVersion].majorVersion >= 14 &&
        NSClassFromString(@"SCScreenshotManager") != nil) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability-new"
        @autoreleasepool {
            dispatch_semaphore_t contentSem = dispatch_semaphore_create(0);
            __block SCShareableContent *shareable = nil;
            __block NSError *contentErr = nil;

            [SCShareableContent
                getShareableContentExcludingDesktopWindows:NO
                                       onScreenWindowsOnly:YES
                                         completionHandler:^(SCShareableContent *_Nullable content,
                                                             NSError *_Nullable error) {
                                             shareable = content;
                                             contentErr = error;
                                             dispatch_semaphore_signal(contentSem);
                                         }];

            if (dispatch_semaphore_wait(
                    contentSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC))) != 0 ||
                contentErr != nil || shareable == nil) {
                out_result->error_code = 1;
                return false;
            }

            const CGDirectDisplayID main_id = CGMainDisplayID();
            SCDisplay *targetDisplay = nil;
            for (SCDisplay *d in shareable.displays) {
                if (d.displayID == main_id) {
                    targetDisplay = d;
                    break;
                }
            }
            if (targetDisplay == nil && shareable.displays.count > 0) {
                targetDisplay = shareable.displays.firstObject;
            }
            if (targetDisplay == nil) {
                out_result->error_code = 2;
                return false;
            }

            out_result->display_width = static_cast<uint32_t>(targetDisplay.width);
            out_result->display_height = static_cast<uint32_t>(targetDisplay.height);

            SCContentFilter *filter =
                [[SCContentFilter alloc] initWithDisplay:targetDisplay excludingWindows:@[]];

            // Configure background 60fps 420v Display P3 + ITU_R_709_2 SCStream.
            SCStreamConfiguration *streamCfg = [[SCStreamConfiguration alloc] init];
            streamCfg.width = width;
            streamCfg.height = height;
            streamCfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
            streamCfg.colorSpaceName = kCGColorSpaceDisplayP3;
            streamCfg.colorMatrix = kCGDisplayStreamYCbCrMatrix_ITU_R_709_2;
            streamCfg.showsCursor = NO;
            streamCfg.scalesToFit = YES;
            streamCfg.queueDepth = 3;
            streamCfg.minimumFrameInterval = CMTimeMake(1, 60);

            // Configure 32BGRA Display P3 screenshot config (aligned with streamCfg; default Automatic resolution).
            SCStreamConfiguration *shotCfg = [[SCStreamConfiguration alloc] init];
            shotCfg.width = width;
            shotCfg.height = height;
            shotCfg.pixelFormat = kCVPixelFormatType_32BGRA;
            shotCfg.colorSpaceName = kCGColorSpaceDisplayP3;
            shotCfg.showsCursor = NO;
            shotCfg.scalesToFit = YES;

            StreamRecorderState recorder;
            recorder.baseline_ts.reserve(512);
            recorder.interf_img_ts.reserve(1024);
            recorder.interf_sb_ts.reserve(1024);

            dispatch_queue_attr_t qAttr = dispatch_queue_attr_make_with_qos_class(
                DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
            dispatch_queue_t sampleQueue =
                dispatch_queue_create("com.viberemote.e2b0.sck", qAttr);

            E2b0SckDelegate *delegate = [[E2b0SckDelegate alloc] initWithRecorder:&recorder];
            SCStream *stream = [[SCStream alloc] initWithFilter:filter
                                                  configuration:streamCfg
                                                       delegate:delegate];

            NSError *addErr = nil;
            if (![stream addStreamOutput:delegate
                                    type:SCStreamOutputTypeScreen
                      sampleHandlerQueue:sampleQueue
                                   error:&addErr]) {
                out_result->error_code = 3;
                return false;
            }

            dispatch_semaphore_t startSem = dispatch_semaphore_create(0);
            __block NSError *startErr = nil;
            [stream startCaptureWithCompletionHandler:^(NSError *_Nullable error) {
                startErr = error;
                dispatch_semaphore_signal(startSem);
            }];
            if (dispatch_semaphore_wait(
                    startSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC))) != 0 ||
                startErr != nil) {
                out_result->error_code = 4;
                return false;
            }

            // Start tiny 16x16 non-intrusive animator to drive 60fps WindowServer damage.
            MicroAnimatorGuard animator;
            out_result->animator_active = animator.start() ? 1 : 0;

            // Warmup SCStream + animator (700ms gives JXA helper time to map window and hit steady 60fps).
            animator.step_and_pump(700.0);

            // Phase 1: Baseline 60fps SCStream (no screenshots).
            recorder.bucket.store(kBucketBaseline, std::memory_order_release);
            animator.step_and_pump(baseline_secs * 1000.0);
            recorder.bucket.store(kBucketIdle, std::memory_order_release);

            // Helper lambda to run a single captureImage or captureSampleBuffer shot.
            std::vector<uint8_t> scratch_bgra(static_cast<size_t>(width) * height * 4);
            auto do_capture_image = [&](E2b0ShotSample &sample,
                                        uint8_t *dst_buf,
                                        bool fill_meta) {
                sample = {0.0, 0.0, 0.0, 0};
                dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                __block CGImageRef capturedImg = nullptr;
                __block NSError *capErr = nil;
                const auto t0 = SteadyClock::now();
                [SCScreenshotManager
                    captureImageWithFilter:filter
                             configuration:shotCfg
                         completionHandler:^(CGImageRef _Nullable image, NSError *_Nullable error) {
                             if (image != nullptr) {
                                 CGImageRetain(image);
                                 capturedImg = image;
                             }
                             capErr = error;
                             dispatch_semaphore_signal(sem);
                         }];
                const bool waited =
                    dispatch_semaphore_wait(
                        sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC))) == 0;
                const auto t1 = SteadyClock::now();
                sample.api_ms = elapsed_ms(t0, t1);
                if (waited && capErr == nil && capturedImg != nullptr) {
                    const bool ok = extract_cgimage_bgra(
                        capturedImg,
                        width,
                        height,
                        dst_buf,
                        fill_meta ? out_result->capture_image_colorspace : nullptr,
                        fill_meta ? sizeof(out_result->capture_image_colorspace) : 0,
                        fill_meta ? out_result->capture_image_layout : nullptr,
                        fill_meta ? sizeof(out_result->capture_image_layout) : 0
                    );
                    const auto t2 = SteadyClock::now();
                    sample.readback_ms = elapsed_ms(t1, t2);
                    sample.total_ms = elapsed_ms(t0, t2);
                    sample.ok = ok ? 1 : 0;
                    CGImageRelease(capturedImg);
                }
            };

            auto do_capture_sample_buffer = [&](E2b0ShotSample &sample,
                                                uint8_t *dst_buf,
                                                bool fill_meta) {
                sample = {0.0, 0.0, 0.0, 0};
                dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                __block CMSampleBufferRef capturedSb = nullptr;
                __block NSError *capErr = nil;
                const auto t0 = SteadyClock::now();
                [SCScreenshotManager
                    captureSampleBufferWithFilter:filter
                                    configuration:shotCfg
                                completionHandler:^(CMSampleBufferRef _Nullable sb,
                                                    NSError *_Nullable error) {
                                    if (sb != nullptr) {
                                        CFRetain(sb);
                                        capturedSb = sb;
                                    }
                                    capErr = error;
                                    dispatch_semaphore_signal(sem);
                                }];
                const bool waited =
                    dispatch_semaphore_wait(
                        sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC))) == 0;
                const auto t1 = SteadyClock::now();
                sample.api_ms = elapsed_ms(t0, t1);
                if (waited && capErr == nil && capturedSb != nullptr) {
                    CVImageBufferRef imgBuf = CMSampleBufferGetImageBuffer(capturedSb);
                    if (imgBuf != nullptr) {
                        if (fill_meta) {
                            inspect_cvbuffer_attachments(
                                imgBuf,
                                out_result->sample_buffer_primaries,
                                sizeof(out_result->sample_buffer_primaries),
                                out_result->sample_buffer_transfer,
                                sizeof(out_result->sample_buffer_transfer),
                                nullptr,
                                0
                            );
                        }
                        const bool ok = copy_cvpixelbuffer_bgra(imgBuf, width, height, dst_buf);
                        const auto t2 = SteadyClock::now();
                        sample.readback_ms = elapsed_ms(t1, t2);
                        sample.total_ms = elapsed_ms(t0, t2);
                        sample.ok = ok ? 1 : 0;
                    }
                    CFRelease(capturedSb);
                }
            };

            // Warmup 1 cold capture of each API before timed steady interference phases.
            {
                std::atomic<bool> warm_done{false};
                E2b0ShotSample cold_img{};
                E2b0ShotSample cold_sb{};
                std::thread warm_thread([&]() {
                    do_capture_image(cold_img, scratch_bgra.data(), true);
                    do_capture_sample_buffer(cold_sb, scratch_bgra.data(), true);
                    warm_done.store(true, std::memory_order_release);
                });
                animator.pump_until_done(warm_done);
                warm_thread.join();
                out_result->cold_img_total_ms = cold_img.total_ms;
                out_result->cold_sb_total_ms = cold_sb.total_ms;
            }
            animator.step_and_pump(300.0);

            // Phase 2: Interference A — 20x captureImage every ~interval_ms while 60fps SCStream runs.
            {
                std::atomic<bool> phase_done{false};
                recorder.bucket.store(kBucketInterfImg, std::memory_order_release);
                std::thread worker([&]() {
                    for (uint32_t i = 0; i < shot_count; ++i) {
                        const auto next_at =
                            SteadyClock::now() + std::chrono::milliseconds(interval_ms);
                        do_capture_image(out_img_shots[i], scratch_bgra.data(), false);
                        if (i + 1 < shot_count) {
                            const auto now = SteadyClock::now();
                            if (now < next_at) {
                                std::this_thread::sleep_until(next_at);
                            }
                        }
                    }
                    phase_done.store(true, std::memory_order_release);
                });
                animator.pump_until_done(phase_done);
                worker.join();
                recorder.bucket.store(kBucketIdle, std::memory_order_release);
                out_result->img_shot_count = shot_count;
            }

            animator.step_and_pump(300.0);

            // Phase 3: Interference B — 20x captureSampleBuffer every ~interval_ms while 60fps SCStream runs.
            {
                std::atomic<bool> phase_done{false};
                recorder.bucket.store(kBucketInterfSb, std::memory_order_release);
                std::thread worker([&]() {
                    for (uint32_t i = 0; i < shot_count; ++i) {
                        const auto next_at =
                            SteadyClock::now() + std::chrono::milliseconds(interval_ms);
                        do_capture_sample_buffer(out_sb_shots[i], scratch_bgra.data(), false);
                        if (i + 1 < shot_count) {
                            const auto now = SteadyClock::now();
                            if (now < next_at) {
                                std::this_thread::sleep_until(next_at);
                            }
                        }
                    }
                    phase_done.store(true, std::memory_order_release);
                });
                animator.pump_until_done(phase_done);
                worker.join();
                recorder.bucket.store(kBucketIdle, std::memory_order_release);
                out_result->sb_shot_count = shot_count;
            }

            // Stop 60fps SCStream and destroy micro-animator BEFORE taking clean static paired frames.
            recorder.stopped.store(true, std::memory_order_release);
            {
                dispatch_semaphore_t stopSem = dispatch_semaphore_create(0);
                [stream stopCaptureWithCompletionHandler:^(NSError *_Nullable _err) {
                    (void)_err;
                    dispatch_semaphore_signal(stopSem);
                }];
                (void)dispatch_semaphore_wait(
                    stopSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)));
                dispatch_sync(sampleQueue, ^{});
                NSError *rmErr = nil;
                [stream removeStreamOutput:delegate type:SCStreamOutputTypeScreen error:&rmErr];
                (void)rmErr;
            }

            animator.stop();
            std::this_thread::sleep_for(std::chrono::milliseconds(150));

            // Phase 4: Paired static desktop capture (SCStream 420v + captureImage + captureSampleBuffer)
            // for Experiment 2 (real desktop frame) and Experiment 3 (real cross-path color alignment).
            bool got_real_nv12 = false;
            bool got_real_img = false;
            bool got_real_sb = false;
            if (out_real_bgra_image != nullptr && out_real_bgra_samplebuf != nullptr &&
                out_real_nv12_y != nullptr && out_real_nv12_uv != nullptr) {
                SingleFrameCaptureState single;
                single.expected_w = width;
                single.expected_h = height;
                single.out_y = out_real_nv12_y;
                single.out_uv = out_real_nv12_uv;
                single.sem = dispatch_semaphore_create(0);

                E2b0SckDelegate *singleDel = [[E2b0SckDelegate alloc] initWithSingleFrame:&single];
                SCStream *singleStream = [[SCStream alloc] initWithFilter:filter
                                                            configuration:streamCfg
                                                                 delegate:singleDel];
                NSError *sAddErr = nil;
                if ([singleStream addStreamOutput:singleDel
                                             type:SCStreamOutputTypeScreen
                               sampleHandlerQueue:sampleQueue
                                            error:&sAddErr]) {
                    dispatch_semaphore_t sStartSem = dispatch_semaphore_create(0);
                    __block NSError *sStartErr = nil;
                    [singleStream startCaptureWithCompletionHandler:^(NSError *_Nullable err) {
                        sStartErr = err;
                        dispatch_semaphore_signal(sStartSem);
                    }];
                    if (dispatch_semaphore_wait(
                            sStartSem,
                            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC))) == 0 &&
                        sStartErr == nil) {
                        if (dispatch_semaphore_wait(
                                single.sem,
                                dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC))) == 0) {
                            got_real_nv12 = single.ok.load(std::memory_order_acquire);
                            std::snprintf(
                                out_result->scstream_primaries,
                                sizeof(out_result->scstream_primaries),
                                "%s",
                                single.primaries
                            );
                            std::snprintf(
                                out_result->scstream_transfer,
                                sizeof(out_result->scstream_transfer),
                                "%s",
                                single.transfer
                            );
                            std::snprintf(
                                out_result->scstream_matrix,
                                sizeof(out_result->scstream_matrix),
                                "%s",
                                single.matrix
                            );
                        }
                        dispatch_semaphore_t sStopSem = dispatch_semaphore_create(0);
                        [singleStream stopCaptureWithCompletionHandler:^(NSError *_Nullable _e) {
                            (void)_e;
                            dispatch_semaphore_signal(sStopSem);
                        }];
                        (void)dispatch_semaphore_wait(
                            sStopSem,
                            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)));
                        dispatch_sync(sampleQueue, ^{});
                    }
                    NSError *sRmErr = nil;
                    [singleStream removeStreamOutput:singleDel
                                                type:SCStreamOutputTypeScreen
                                               error:&sRmErr];
                    (void)sRmErr;
                }

                E2b0ShotSample static_img{};
                do_capture_image(static_img, out_real_bgra_image, false);
                got_real_img = (static_img.ok != 0);

                E2b0ShotSample static_sb{};
                do_capture_sample_buffer(static_sb, out_real_bgra_samplebuf, false);
                got_real_sb = (static_sb.ok != 0);
            }
            out_result->has_real_frames = (got_real_nv12 && got_real_img && got_real_sb) ? 1 : 0;

            compute_intervals_from_ts(
                recorder.baseline_ts,
                out_baseline_intervals,
                max_intervals,
                &out_result->baseline_frame_count,
                &out_result->baseline_duration_ms,
                &out_result->baseline_intervals_count
            );
            compute_intervals_from_ts(
                recorder.interf_img_ts,
                out_interf_img_intervals,
                max_intervals,
                &out_result->interf_img_frame_count,
                &out_result->interf_img_duration_ms,
                &out_result->interf_img_intervals_count
            );
            compute_intervals_from_ts(
                recorder.interf_sb_ts,
                out_interf_sb_intervals,
                max_intervals,
                &out_result->interf_sb_frame_count,
                &out_result->interf_sb_duration_ms,
                &out_result->interf_sb_intervals_count
            );

            out_result->ok = 1;
            return true;
        }
#pragma clang diagnostic pop
    }

    out_result->error_code = 99;
    return false;
}

// ============================================================================
// ImageIO PNG Encode & Decode (Display P3, 32BGRA)
// ============================================================================

bool E2b0ImageIoPngEncode(
    const uint8_t *bgra,
    uint32_t width,
    uint32_t height,
    uint32_t stride,
    uint8_t **out_data,
    size_t *out_len
) {
    if (bgra == nullptr || out_data == nullptr || out_len == nullptr || width == 0 || height == 0) {
        return false;
    }
    *out_data = nullptr;
    *out_len = 0;

    @autoreleasepool {
        const size_t total_bytes = static_cast<size_t>(stride) * height;
        CGDataProviderRef provider =
            CGDataProviderCreateWithData(nullptr, bgra, total_bytes, nullptr);
        if (provider == nullptr) {
            return false;
        }
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
        if (cs == nullptr) {
            CGDataProviderRelease(provider);
            return false;
        }
        CGImageRef img = CGImageCreate(
            width,
            height,
            8,
            32,
            stride,
            cs,
            kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst,
            provider,
            nullptr,
            false,
            kCGRenderingIntentDefault
        );
        CGColorSpaceRelease(cs);
        CGDataProviderRelease(provider);
        if (img == nullptr) {
            return false;
        }

        CFMutableDataRef mutData = CFDataCreateMutable(kCFAllocatorDefault, 0);
        if (mutData == nullptr) {
            CGImageRelease(img);
            return false;
        }
        CGImageDestinationRef dest =
            CGImageDestinationCreateWithData(mutData, CFSTR("public.png"), 1, nullptr);
        if (dest == nullptr) {
            CFRelease(mutData);
            CGImageRelease(img);
            return false;
        }
        CGImageDestinationAddImage(dest, img, nullptr);
        const bool finalized = CGImageDestinationFinalize(dest);
        CFRelease(dest);
        CGImageRelease(img);
        if (!finalized) {
            CFRelease(mutData);
            return false;
        }

        const size_t len = static_cast<size_t>(CFDataGetLength(mutData));
        uint8_t *buf = static_cast<uint8_t *>(std::malloc(len));
        if (buf == nullptr) {
            CFRelease(mutData);
            return false;
        }
        std::memcpy(buf, CFDataGetBytePtr(mutData), len);
        CFRelease(mutData);
        *out_data = buf;
        *out_len = len;
        return true;
    }
}

void E2b0FreeBytes(uint8_t *ptr) {
    if (ptr != nullptr) {
        std::free(ptr);
    }
}

bool E2b0ImageIoPngDecode(
    const uint8_t *png_data,
    size_t png_len,
    uint32_t expected_width,
    uint32_t expected_height,
    uint8_t *out_bgra
) {
    if (png_data == nullptr || png_len == 0 || out_bgra == nullptr) {
        return false;
    }
    @autoreleasepool {
        CFDataRef data = CFDataCreateWithBytesNoCopy(
            kCFAllocatorDefault, png_data, static_cast<CFIndex>(png_len), kCFAllocatorNull);
        if (data == nullptr) {
            return false;
        }
        CGImageSourceRef src = CGImageSourceCreateWithData(data, nullptr);
        CFRelease(data);
        if (src == nullptr) {
            return false;
        }
        CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, nullptr);
        CFRelease(src);
        if (img == nullptr) {
            return false;
        }
        const bool ok = extract_cgimage_bgra(
            img, expected_width, expected_height, out_bgra, nullptr, 0, nullptr, 0);
        CGImageRelease(img);
        return ok;
    }
}

// ============================================================================
// Metal Context + Upload/Render Benchmark + Real Production Shader Offscreen Render
// ============================================================================

void *E2b0MetalContextCreate(const char *shader_source, size_t shader_len) {
    if (shader_source == nullptr || shader_len == 0) {
        return nullptr;
    }
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (device == nil) {
            return nullptr;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (queue == nil) {
            return nullptr;
        }

        NSString *src = [[NSString alloc] initWithBytes:shader_source
                                                 length:shader_len
                                               encoding:NSUTF8StringEncoding];
        if (src == nil) {
            return nullptr;
        }
        NSError *libErr = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:src options:nil error:&libErr];
        if (lib == nil) {
            NSLog(@"[E2b0] Metal shader compile failed: %@", libErr);
            return nullptr;
        }

        id<MTLFunction> vertFn = [lib newFunctionWithName:@"vibeMetalCanvasVertex"];
        id<MTLFunction> fragNV12 = [lib newFunctionWithName:@"vibeMetalCanvasFragmentNV12"];
        id<MTLFunction> fragBGRA = [lib newFunctionWithName:@"vibeMetalCanvasFragmentBGRA"];
        if (vertFn == nil || fragNV12 == nil || fragBGRA == nil) {
            NSLog(@"[E2b0] Missing VibeMetalCanvas shader functions");
            return nullptr;
        }

        MTLRenderPipelineDescriptor *nv12Desc = [[MTLRenderPipelineDescriptor alloc] init];
        nv12Desc.label = @"E2b0.NV12";
        nv12Desc.vertexFunction = vertFn;
        nv12Desc.fragmentFunction = fragNV12;
        nv12Desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;

        MTLRenderPipelineDescriptor *bgraDesc = [[MTLRenderPipelineDescriptor alloc] init];
        bgraDesc.label = @"E2b0.BGRA";
        bgraDesc.vertexFunction = vertFn;
        bgraDesc.fragmentFunction = fragBGRA;
        bgraDesc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;

        NSError *pipeErr = nil;
        id<MTLRenderPipelineState> pNV12 =
            [device newRenderPipelineStateWithDescriptor:nv12Desc error:&pipeErr];
        if (pNV12 == nil) {
            NSLog(@"[E2b0] Failed to build NV12 pipeline: %@", pipeErr);
            return nullptr;
        }
        id<MTLRenderPipelineState> pBGRA =
            [device newRenderPipelineStateWithDescriptor:bgraDesc error:&pipeErr];
        if (pBGRA == nil) {
            NSLog(@"[E2b0] Failed to build BGRA pipeline: %@", pipeErr);
            return nullptr;
        }

        CVMetalTextureCacheRef cache = nullptr;
        if (CVMetalTextureCacheCreate(kCFAllocatorDefault, nullptr, device, nullptr, &cache) !=
                kCVReturnSuccess ||
            cache == nullptr) {
            return nullptr;
        }

        auto *ctx = new E2b0MetalContext();
        ctx->device = device;
        ctx->commandQueue = queue;
        ctx->pipelineNV12 = pNV12;
        ctx->pipelineBGRA = pBGRA;
        ctx->textureCache = cache;
        return ctx;
    }
}

void E2b0MetalContextDestroy(void *raw_ctx) {
    if (raw_ctx != nullptr) {
        delete static_cast<E2b0MetalContext *>(raw_ctx);
    }
}

static id<MTLTexture> create_offscreen_target(id<MTLDevice> device, uint32_t w, uint32_t h) {
    MTLTextureDescriptor *desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                           width:w
                                                          height:h
                                                       mipmapped:NO];
    desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    desc.storageMode =
        [device hasUnifiedMemory] ? MTLStorageModeShared : MTLStorageModeManaged;
    return [device newTextureWithDescriptor:desc];
}

static bool encode_render_pass_bgra(
    E2b0MetalContext *ctx,
    id<MTLCommandBuffer> cmd,
    id<MTLTexture> srcTex,
    id<MTLTexture> dstTex,
    uint32_t w,
    uint32_t h,
    uint32_t gamut_mode
) {
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = dstTex;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;

    id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:pass];
    if (enc == nil) {
        return false;
    }
    VibeMetalCanvasUniforms u{};
    u.viewportSize = simd_make_float2(static_cast<float>(w), static_cast<float>(h));
    u.contentOffset = simd_make_float2(0.0f, 0.0f);
    u.contentSize = simd_make_float2(static_cast<float>(w), static_cast<float>(h));
    u.invContentPx = simd_make_float2(1.0f / static_cast<float>(w), 1.0f / static_cast<float>(h));
    u.lumaTexSize = simd_make_float2(static_cast<float>(w), static_cast<float>(h));
    u.casStrength = 0.0f;
    u.flags = kFlagOneToOne;
    u.ycbcrMatrix = 0;
    u.gamutMode = gamut_mode;

    MTLViewport vp{0.0, 0.0, static_cast<double>(w), static_cast<double>(h), 0.0, 1.0};
    [enc setViewport:vp];
    [enc setRenderPipelineState:ctx->pipelineBGRA];
    [enc setFragmentTexture:srcTex atIndex:0];
    [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    return true;
}

bool E2b0MetalBenchBgraUploadRender(
    void *raw_ctx,
    const uint8_t *bgra,
    uint32_t tex_width,
    uint32_t tex_height,
    uint32_t region_x,
    uint32_t region_y,
    uint32_t region_w,
    uint32_t region_h,
    int32_t upload_mode,
    uint32_t warmup_iters,
    uint32_t timed_iters,
    double *out_upload_only_ms,
    double *out_total_ms
) {
    if (raw_ctx == nullptr || bgra == nullptr || out_upload_only_ms == nullptr ||
        out_total_ms == nullptr || region_w == 0 || region_h == 0 ||
        region_x + region_w > tex_width || region_y + region_h > tex_height) {
        return false;
    }
    auto *ctx = static_cast<E2b0MetalContext *>(raw_ctx);

    @autoreleasepool {
        id<MTLTexture> dstTex = create_offscreen_target(ctx->device, tex_width, tex_height);
        if (dstTex == nil) {
            return false;
        }
        const size_t region_bpr = static_cast<size_t>(region_w) * 4;
        const size_t region_bytes = region_bpr * region_h;

        // Mode 0: MTLTexture.replaceRegion (storageModeShared on Apple Silicon)
        // Mode 1: IOSurface zero-copy binding (lock/memcpy/unlock + newTextureWithDescriptor:iosurface)
        // Mode 2: MTLBuffer(shared) + MTLBlitCommandEncoder -> MTLTexture(private)
        id<MTLTexture> sharedTex = nil;
        id<MTLTexture> privateTex = nil;
        id<MTLBuffer> stagingBuf = nil;
        IOSurfaceRef ioSurface = nullptr;
        id<MTLTexture> ioTex = nil;

        if (upload_mode == 0) {
            MTLTextureDescriptor *desc =
                [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                   width:tex_width
                                                                  height:tex_height
                                                               mipmapped:NO];
            desc.usage = MTLTextureUsageShaderRead;
            desc.storageMode = [ctx->device hasUnifiedMemory] ? MTLStorageModeShared
                                                              : MTLStorageModeManaged;
            sharedTex = [ctx->device newTextureWithDescriptor:desc];
            if (sharedTex == nil) return false;
        } else if (upload_mode == 1) {
            const size_t bpr = ((static_cast<size_t>(tex_width) * 4) + 63) & ~static_cast<size_t>(63);
            NSDictionary *props = @{
                (__bridge NSString *)kIOSurfaceWidth : @(tex_width),
                (__bridge NSString *)kIOSurfaceHeight : @(tex_height),
                (__bridge NSString *)kIOSurfaceBytesPerElement : @4,
                (__bridge NSString *)kIOSurfaceBytesPerRow : @(bpr),
                (__bridge NSString *)kIOSurfaceAllocSize : @(bpr * tex_height),
                (__bridge NSString *)kIOSurfacePixelFormat : @(kCVPixelFormatType_32BGRA),
            };
            ioSurface = IOSurfaceCreate((__bridge CFDictionaryRef)props);
            if (ioSurface == nullptr) return false;
            MTLTextureDescriptor *desc =
                [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                   width:tex_width
                                                                  height:tex_height
                                                               mipmapped:NO];
            desc.usage = MTLTextureUsageShaderRead;
            desc.storageMode = MTLStorageModeShared;
            ioTex = [ctx->device newTextureWithDescriptor:desc iosurface:ioSurface plane:0];
            if (ioTex == nil) {
                CFRelease(ioSurface);
                return false;
            }
        } else if (upload_mode == 2) {
            MTLTextureDescriptor *desc =
                [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                   width:tex_width
                                                                  height:tex_height
                                                               mipmapped:NO];
            desc.usage = MTLTextureUsageShaderRead;
            desc.storageMode = MTLStorageModePrivate;
            privateTex = [ctx->device newTextureWithDescriptor:desc];
            stagingBuf = [ctx->device newBufferWithLength:region_bytes
                                                  options:MTLResourceStorageModeShared];
            if (privateTex == nil || stagingBuf == nil) return false;
        } else {
            return false;
        }

        bool all_ok = true;
        const uint32_t total_iters = warmup_iters + timed_iters;
        for (uint32_t iter = 0; iter < total_iters; ++iter) {
            const auto t0 = SteadyClock::now();
            double upload_ms = 0.0;
            id<MTLCommandBuffer> cmd = [ctx->commandQueue commandBuffer];
            if (cmd == nil) {
                all_ok = false;
                break;
            }

            if (upload_mode == 0) {
                MTLRegion region = MTLRegionMake2D(region_x, region_y, region_w, region_h);
                [sharedTex replaceRegion:region
                             mipmapLevel:0
                               withBytes:bgra
                             bytesPerRow:region_bpr];
                upload_ms = elapsed_ms(t0, SteadyClock::now());
                if (!encode_render_pass_bgra(
                        ctx, cmd, sharedTex, dstTex, tex_width, tex_height, 0)) {
                    all_ok = false;
                    break;
                }
            } else if (upload_mode == 1) {
                if (IOSurfaceLock(ioSurface, 0, nullptr) != kIOReturnSuccess) {
                    all_ok = false;
                    break;
                }
                uint8_t *dst_base = static_cast<uint8_t *>(IOSurfaceGetBaseAddress(ioSurface));
                const size_t dst_bpr = IOSurfaceGetBytesPerRow(ioSurface);
                if (region_x == 0 && region_y == 0 && region_w == tex_width &&
                    region_h == tex_height && dst_bpr == region_bpr) {
                    std::memcpy(dst_base, bgra, region_bytes);
                } else {
                    for (uint32_t y = 0; y < region_h; ++y) {
                        std::memcpy(
                            dst_base + (region_y + y) * dst_bpr + region_x * 4,
                            bgra + y * region_bpr,
                            region_bpr
                        );
                    }
                }
                IOSurfaceUnlock(ioSurface, 0, nullptr);
                upload_ms = elapsed_ms(t0, SteadyClock::now());
                if (!encode_render_pass_bgra(
                        ctx, cmd, ioTex, dstTex, tex_width, tex_height, 0)) {
                    all_ok = false;
                    break;
                }
            } else {
                std::memcpy([stagingBuf contents], bgra, region_bytes);
                upload_ms = elapsed_ms(t0, SteadyClock::now());
                id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
                if (blit == nil) {
                    all_ok = false;
                    break;
                }
                [blit copyFromBuffer:stagingBuf
                        sourceOffset:0
                   sourceBytesPerRow:region_bpr
                 sourceBytesPerImage:region_bytes
                          sourceSize:MTLSizeMake(region_w, region_h, 1)
                           toTexture:privateTex
                    destinationSlice:0
                    destinationLevel:0
                   destinationOrigin:MTLOriginMake(region_x, region_y, 0)];
                [blit endEncoding];
                if (!encode_render_pass_bgra(
                        ctx, cmd, privateTex, dstTex, tex_width, tex_height, 0)) {
                    all_ok = false;
                    break;
                }
            }

            [cmd commit];
            [cmd waitUntilCompleted];
            const auto t_end = SteadyClock::now();
            if (cmd.status != MTLCommandBufferStatusCompleted || cmd.error != nil) {
                all_ok = false;
                break;
            }
            if (iter >= warmup_iters) {
                const uint32_t idx = iter - warmup_iters;
                out_upload_only_ms[idx] = upload_ms;
                out_total_ms[idx] = elapsed_ms(t0, t_end);
            }
        }

        if (ioSurface != nullptr) {
            ioTex = nil;
            CFRelease(ioSurface);
        }
        return all_ok;
    }
}

bool E2b0MetalRenderNv12PixelBuffer(
    void *raw_ctx,
    void *raw_pb,
    uint32_t width,
    uint32_t height,
    uint32_t ycbcr_matrix,
    uint32_t gamut_mode,
    uint8_t *out_bgra,
    double *out_gpu_ms
) {
    if (raw_ctx == nullptr || raw_pb == nullptr || out_bgra == nullptr || width == 0 ||
        height == 0) {
        return false;
    }
    auto *ctx = static_cast<E2b0MetalContext *>(raw_ctx);
    CVPixelBufferRef pb = static_cast<CVPixelBufferRef>(raw_pb);

    @autoreleasepool {
        const OSType fmt = CVPixelBufferGetPixelFormatType(pb);
        const bool is_full = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange);
        const bool is_video = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
        if (!is_full && !is_video) {
            return false;
        }
        const size_t yW = CVPixelBufferGetWidthOfPlane(pb, 0);
        const size_t yH = CVPixelBufferGetHeightOfPlane(pb, 0);
        const size_t uvW = CVPixelBufferGetWidthOfPlane(pb, 1);
        const size_t uvH = CVPixelBufferGetHeightOfPlane(pb, 1);
        if (yW != width || yH != height || uvW == 0 || uvH == 0) {
            return false;
        }

        CVMetalTextureRef cvY = nullptr;
        CVMetalTextureRef cvUV = nullptr;
        if (CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, ctx->textureCache, pb, nullptr, MTLPixelFormatR8Unorm, yW, yH,
                0, &cvY) != kCVReturnSuccess ||
            cvY == nullptr) {
            return false;
        }
        if (CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, ctx->textureCache, pb, nullptr, MTLPixelFormatRG8Unorm, uvW,
                uvH, 1, &cvUV) != kCVReturnSuccess ||
            cvUV == nullptr) {
            CFRelease(cvY);
            return false;
        }

        id<MTLTexture> yTex = CVMetalTextureGetTexture(cvY);
        id<MTLTexture> uvTex = CVMetalTextureGetTexture(cvUV);
        id<MTLTexture> dstTex = create_offscreen_target(ctx->device, width, height);
        if (yTex == nil || uvTex == nil || dstTex == nil) {
            CFRelease(cvUV);
            CFRelease(cvY);
            return false;
        }

        const auto t0 = SteadyClock::now();
        id<MTLCommandBuffer> cmd = [ctx->commandQueue commandBuffer];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = dstTex;
        pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;

        id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:pass];
        if (enc == nil) {
            CFRelease(cvUV);
            CFRelease(cvY);
            return false;
        }

        VibeMetalCanvasUniforms u{};
        u.viewportSize = simd_make_float2(static_cast<float>(width), static_cast<float>(height));
        u.contentOffset = simd_make_float2(0.0f, 0.0f);
        u.contentSize = simd_make_float2(static_cast<float>(width), static_cast<float>(height));
        u.invContentPx =
            simd_make_float2(1.0f / static_cast<float>(width), 1.0f / static_cast<float>(height));
        u.lumaTexSize = simd_make_float2(static_cast<float>(yW), static_cast<float>(yH));
        u.casStrength = 0.0f;
        u.flags = kFlagOneToOne | (is_full ? kFlagFullRange : 0u);
        u.ycbcrMatrix = ycbcr_matrix;
        u.gamutMode = gamut_mode;

        MTLViewport vp{0.0, 0.0, static_cast<double>(width), static_cast<double>(height), 0.0, 1.0};
        [enc setViewport:vp];
        [enc setRenderPipelineState:ctx->pipelineNV12];
        [enc setFragmentTexture:yTex atIndex:0];
        [enc setFragmentTexture:uvTex atIndex:1];
        [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];

        if (![ctx->device hasUnifiedMemory]) {
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            [blit synchronizeResource:dstTex];
            [blit endEncoding];
        }

        [cmd commit];
        [cmd waitUntilCompleted];
        const auto t1 = SteadyClock::now();
        if (out_gpu_ms != nullptr) {
            *out_gpu_ms = elapsed_ms(t0, t1);
        }

        const bool ok = (cmd.status == MTLCommandBufferStatusCompleted && cmd.error == nil);
        if (ok) {
            [dstTex getBytes:out_bgra
                 bytesPerRow:static_cast<NSUInteger>(width) * 4
                  fromRegion:MTLRegionMake2D(0, 0, width, height)
                 mipmapLevel:0];
        }

        CFRelease(cvUV);
        CFRelease(cvY);
        CVMetalTextureCacheFlush(ctx->textureCache, 0);
        return ok;
    }
}

bool E2b0MetalRenderNv12Planes(
    void *raw_ctx,
    const uint8_t *y_plane,
    uint32_t y_stride,
    const uint8_t *uv_plane,
    uint32_t uv_stride,
    uint32_t width,
    uint32_t height,
    uint32_t ycbcr_matrix,
    uint32_t gamut_mode,
    uint8_t *out_bgra,
    double *out_gpu_ms
) {
    if (raw_ctx == nullptr || y_plane == nullptr || uv_plane == nullptr || out_bgra == nullptr ||
        width == 0 || height == 0 || (width & 1u) != 0 || (height & 1u) != 0) {
        return false;
    }
    @autoreleasepool {
        NSDictionary *attrs = @{
            (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey : @YES,
            (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{},
        };
        CVPixelBufferRef pb = nullptr;
        if (CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                (__bridge CFDictionaryRef)attrs,
                &pb) != kCVReturnSuccess ||
            pb == nullptr) {
            return false;
        }
        if (CVPixelBufferLockBaseAddress(pb, 0) != kCVReturnSuccess) {
            CFRelease(pb);
            return false;
        }
        uint8_t *dst_y = static_cast<uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(pb, 0));
        const size_t dst_y_bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
        uint8_t *dst_uv = static_cast<uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(pb, 1));
        const size_t dst_uv_bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 1);
        for (uint32_t row = 0; row < height; ++row) {
            std::memcpy(dst_y + row * dst_y_bpr, y_plane + row * y_stride, width);
        }
        for (uint32_t row = 0; row < height / 2; ++row) {
            std::memcpy(dst_uv + row * dst_uv_bpr, uv_plane + row * uv_stride, width);
        }
        CVPixelBufferUnlockBaseAddress(pb, 0);

        const bool ok = E2b0MetalRenderNv12PixelBuffer(
            raw_ctx, pb, width, height, ycbcr_matrix, gamut_mode, out_bgra, out_gpu_ms);
        CFRelease(pb);
        return ok;
    }
}

bool E2b0MetalRenderBgraBuffer(
    void *raw_ctx,
    const uint8_t *bgra,
    uint32_t width,
    uint32_t height,
    uint32_t gamut_mode,
    uint8_t *out_bgra,
    double *out_gpu_ms
) {
    if (raw_ctx == nullptr || bgra == nullptr || out_bgra == nullptr || width == 0 ||
        height == 0) {
        return false;
    }
    auto *ctx = static_cast<E2b0MetalContext *>(raw_ctx);

    @autoreleasepool {
        MTLTextureDescriptor *srcDesc =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                               width:width
                                                              height:height
                                                           mipmapped:NO];
        srcDesc.usage = MTLTextureUsageShaderRead;
        srcDesc.storageMode =
            [ctx->device hasUnifiedMemory] ? MTLStorageModeShared : MTLStorageModeManaged;
        id<MTLTexture> srcTex = [ctx->device newTextureWithDescriptor:srcDesc];
        id<MTLTexture> dstTex = create_offscreen_target(ctx->device, width, height);
        if (srcTex == nil || dstTex == nil) {
            return false;
        }

        [srcTex replaceRegion:MTLRegionMake2D(0, 0, width, height)
                  mipmapLevel:0
                    withBytes:bgra
                  bytesPerRow:static_cast<NSUInteger>(width) * 4];

        const auto t0 = SteadyClock::now();
        id<MTLCommandBuffer> cmd = [ctx->commandQueue commandBuffer];
        if (!encode_render_pass_bgra(ctx, cmd, srcTex, dstTex, width, height, gamut_mode)) {
            return false;
        }
        if (![ctx->device hasUnifiedMemory]) {
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            [blit synchronizeResource:dstTex];
            [blit endEncoding];
        }
        [cmd commit];
        [cmd waitUntilCompleted];
        const auto t1 = SteadyClock::now();
        if (out_gpu_ms != nullptr) {
            *out_gpu_ms = elapsed_ms(t0, t1);
        }

        const bool ok = (cmd.status == MTLCommandBufferStatusCompleted && cmd.error == nil);
        if (ok) {
            [dstTex getBytes:out_bgra
                 bytesPerRow:static_cast<NSUInteger>(width) * 4
                  fromRegion:MTLRegionMake2D(0, 0, width, height)
                 mipmapLevel:0];
        }
        return ok;
    }
}

void E2b0InspectPixelBufferColor(
    void *raw_pb,
    uint32_t *out_ycbcr_matrix,
    uint32_t *out_gamut_mode,
    char *out_desc,
    size_t out_desc_cap
) {
    if (out_ycbcr_matrix) *out_ycbcr_matrix = 0;
    if (out_gamut_mode) *out_gamut_mode = 1;
    if (raw_pb == nullptr) {
        if (out_desc && out_desc_cap) std::snprintf(out_desc, out_desc_cap, "(null)");
        return;
    }
    CVPixelBufferRef pb = static_cast<CVPixelBufferRef>(raw_pb);
    char prim[64]{}, trans[64]{}, mat[64]{};
    inspect_cvbuffer_attachments(pb, prim, sizeof(prim), trans, sizeof(trans), mat, sizeof(mat));

    if (out_ycbcr_matrix) {
        CFTypeRef v = CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, nullptr);
        uint32_t m = 0;
        if (v != nullptr && CFGetTypeID(v) == CFStringGetTypeID()) {
            if (CFEqual(v, kCVImageBufferYCbCrMatrix_ITU_R_601_4)) {
                m = 1;
            } else if (CFEqual(v, kCVImageBufferYCbCrMatrix_ITU_R_2020)) {
                m = 2;
            }
        }
        if (v) CFRelease(v);
        *out_ycbcr_matrix = m;
    }
    if (out_gamut_mode) {
        CFTypeRef v = CVBufferCopyAttachment(pb, kCVImageBufferColorPrimariesKey, nullptr);
        uint32_t g = 1;
        if (v != nullptr && CFGetTypeID(v) == CFStringGetTypeID()) {
            if (CFEqual(v, kCVImageBufferColorPrimaries_P3_D65)) {
                g = 0;
            } else if (CFEqual(v, kCVImageBufferColorPrimaries_ITU_R_2020)) {
                g = 2;
            }
        }
        if (v) CFRelease(v);
        *out_gamut_mode = g;
    }
    if (out_desc && out_desc_cap) {
        std::snprintf(out_desc, out_desc_cap, "prim=%s xfer=%s mat=%s", prim, trans, mat);
    }
}

} // extern "C"

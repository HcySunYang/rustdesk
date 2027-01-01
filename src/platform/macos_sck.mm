#import <CoreGraphics/CoreGraphics.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstdint>

extern "C" {

typedef void (*MacSckFrameCallback)(void *ctx, IOSurfaceRef surface);

void *MacSckCapturerCreateWithFormat(
    uint32_t display_id,
    size_t width,
    size_t height,
    uint32_t pixel_format,
    bool show_cursor,
    double min_frame_interval_secs,
    int32_t queue_depth,
    MacSckFrameCallback callback,
    void *ctx
);

void *MacSckCapturerCreate(
    uint32_t display_id,
    size_t width,
    size_t height,
    bool show_cursor,
    double min_frame_interval_secs,
    int32_t queue_depth,
    MacSckFrameCallback callback,
    void *ctx
);

void MacSckCapturerDestroy(void *handle);

bool MacSckCapturerSetMaxFps(void *handle, int32_t max_fps);

bool MacSckCapturerIsStopped(void *handle);

// Test helper for verifying Objective-C dirty-rect filtering across nil, NSValue, and CFDictionary.
// mode: 0 = nil attachment, 1 = NSValue(CGRect) array, 2 = CGRectCreateDictionaryRepresentation array.
bool MacSckDirtyRectsHasAreaForTest(const double *rects_xywh, size_t count, int32_t mode);

} // extern "C"

static bool sck_dirty_rects_has_area(id dirtyRectsObj) {
    if (dirtyRectsObj == nil || ![dirtyRectsObj isKindOfClass:[NSArray class]]) {
        return true;
    }
    NSArray *rects = (NSArray *)dirtyRectsObj;
    if (rects.count == 0) {
        return false;
    }
    for (id elem in rects) {
        CGRect rect = CGRectZero;
        if ([elem isKindOfClass:[NSValue class]]) {
            NSValue *val = (NSValue *)elem;
            const char *objcType = [val objCType];
            if (objcType == NULL) {
                return true;
            }
            NSUInteger size = 0;
            NSGetSizeAndAlignment(objcType, &size, NULL);
            if (size != sizeof(CGRect)) {
                return true;
            }
            [val getValue:&rect size:sizeof(rect)];
        } else if ([elem isKindOfClass:[NSDictionary class]]) {
            if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)elem, &rect)) {
                return true;
            }
        } else {
            return true;
        }
        if (!CGRectIsNull(rect) && !CGRectIsEmpty(rect) &&
            rect.size.width > 0.0 && rect.size.height > 0.0) {
            return true;
        }
    }
    return false;
}

static constexpr uint32_t kMaxConsecutiveDimMismatch = 5;

API_AVAILABLE(macos(12.3))
@interface VibeSckStreamDelegate : NSObject <SCStreamOutput, SCStreamDelegate> {
@public
    std::atomic<bool> _stopped;
    std::atomic<bool> _streamStopped;
    std::atomic<uint32_t> _consecutiveDimMismatch;
    MacSckFrameCallback _callback;
    void *_ctx;
    size_t _expectedWidth;
    size_t _expectedHeight;
    bool _deliveredFirstFrame;
}

- (instancetype)initWithCallback:(MacSckFrameCallback)callback
                             ctx:(void *)ctx
                   expectedWidth:(size_t)expectedWidth
                  expectedHeight:(size_t)expectedHeight;
- (void)markStopped;
- (bool)isStreamStopped;

@end

@implementation VibeSckStreamDelegate

- (instancetype)initWithCallback:(MacSckFrameCallback)callback
                             ctx:(void *)ctx
                   expectedWidth:(size_t)expectedWidth
                  expectedHeight:(size_t)expectedHeight {
    self = [super init];
    if (self != nil) {
        _stopped.store(false, std::memory_order_relaxed);
        _streamStopped.store(false, std::memory_order_relaxed);
        _consecutiveDimMismatch.store(0, std::memory_order_relaxed);
        _callback = callback;
        _ctx = ctx;
        _expectedWidth = expectedWidth;
        _expectedHeight = expectedHeight;
        _deliveredFirstFrame = false;
    }
    return self;
}

- (void)markStopped {
    _stopped.store(true, std::memory_order_release);
    _streamStopped.store(true, std::memory_order_release);
}

- (bool)isStreamStopped {
    return _streamStopped.load(std::memory_order_acquire);
}

- (void)stream:(SCStream *)stream
didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
        ofType:(SCStreamOutputType)type {
    (void)stream;
    if (type != SCStreamOutputTypeScreen) {
        return;
    }
    if (_stopped.load(std::memory_order_acquire)) {
        return;
    }
    if (sampleBuffer == NULL || !CMSampleBufferIsValid(sampleBuffer)) {
        return;
    }

    CFArrayRef attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, false);
    if (attachmentsArray == NULL || CFArrayGetCount(attachmentsArray) == 0) {
        return;
    }
    CFDictionaryRef attachments = (CFDictionaryRef)CFArrayGetValueAtIndex(attachmentsArray, 0);
    if (attachments == NULL) {
        return;
    }
    NSDictionary *attachmentDict = (__bridge NSDictionary *)attachments;
    NSNumber *statusValue = attachmentDict[SCStreamFrameInfoStatus];
    if (statusValue == nil) {
        return;
    }
    NSInteger frameStatus = statusValue.integerValue;
    if (frameStatus == SCFrameStatusStopped) {
        bool wasStreamStopped = _streamStopped.exchange(true, std::memory_order_acq_rel);
        if (!wasStreamStopped) {
            NSLog(@"[VibeRemote SCK] Stream reported SCFrameStatusStopped");
        }
        return;
    }
    if (frameStatus != SCFrameStatusComplete) {
        return;
    }

    // Always deliver the first complete frame so static desktops immediately produce an IDR.
    // On subsequent frames, empty / zero-area dirty rects mean zero pixels changed.
    if (_deliveredFirstFrame &&
        !sck_dirty_rects_has_area(attachmentDict[SCStreamFrameInfoDirtyRects])) {
        return;
    }

    CVImageBufferRef imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (imageBuffer == NULL) {
        return;
    }
    IOSurfaceRef surface = CVPixelBufferGetIOSurface(imageBuffer);
    if (surface == NULL) {
        return;
    }
    size_t surfaceWidth = IOSurfaceGetWidth(surface);
    size_t surfaceHeight = IOSurfaceGetHeight(surface);
    if (surfaceWidth != _expectedWidth || surfaceHeight != _expectedHeight) {
        uint32_t mismatches =
            _consecutiveDimMismatch.fetch_add(1, std::memory_order_acq_rel) + 1;
        if (mismatches >= kMaxConsecutiveDimMismatch) {
            bool wasStreamStopped = _streamStopped.exchange(true, std::memory_order_acq_rel);
            if (!wasStreamStopped) {
                NSLog(@"[VibeRemote SCK] Stream dimension mismatch %zux%zu != expected %zux%zu for %u consecutive frames; marking stopped",
                      surfaceWidth, surfaceHeight, _expectedWidth, _expectedHeight, mismatches);
            }
        }
        return;
    }
    _consecutiveDimMismatch.store(0, std::memory_order_relaxed);

    _deliveredFirstFrame = true;
    _callback(_ctx, surface);
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    (void)stream;
    _streamStopped.store(true, std::memory_order_release);
    bool wasStopped = _stopped.exchange(true, std::memory_order_acq_rel);
    if (!wasStopped) {
        NSLog(@"[VibeRemote SCK] Stream stopped with error: %@", error);
    }
}

@end

API_AVAILABLE(macos(12.3))
@interface VibeSckCapturerHolder : NSObject
@property (nonatomic, strong) SCStream *stream;
@property (nonatomic, strong) SCStreamConfiguration *config;
@property (nonatomic, strong) VibeSckStreamDelegate *delegate;
@property (nonatomic, strong) dispatch_queue_t sampleQueue;
@end

@implementation VibeSckCapturerHolder
@end

API_AVAILABLE(macos(12.3))
static SCStreamConfiguration *clone_sck_configuration(SCStreamConfiguration *src) {
    if (src == nil) {
        return nil;
    }
    SCStreamConfiguration *dst = [[SCStreamConfiguration alloc] init];
    dst.width = src.width;
    dst.height = src.height;
    dst.pixelFormat = src.pixelFormat;
    if (src.colorSpaceName != NULL) {
        dst.colorSpaceName = src.colorSpaceName;
    }
    if (src.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange &&
        src.colorMatrix != NULL) {
        dst.colorMatrix = src.colorMatrix;
    }
    dst.showsCursor = src.showsCursor;
    dst.scalesToFit = src.scalesToFit;
    dst.queueDepth = src.queueDepth;
    dst.minimumFrameInterval = src.minimumFrameInterval;
    return dst;
}

void *MacSckCapturerCreateWithFormat(
    uint32_t display_id,
    size_t width,
    size_t height,
    uint32_t pixel_format,
    bool show_cursor,
    double min_frame_interval_secs,
    int32_t queue_depth,
    MacSckFrameCallback callback,
    void *ctx
) {
    if (callback == nullptr || width == 0 || height == 0) {
        return nullptr;
    }

    if (@available(macOS 12.3, *)) {
        @autoreleasepool {
            dispatch_semaphore_t contentSem = dispatch_semaphore_create(0);
            __block SCShareableContent *shareableContent = nil;
            __block NSError *contentError = nil;

            [SCShareableContent
                getShareableContentExcludingDesktopWindows:NO
                                       onScreenWindowsOnly:YES
                                         completionHandler:^(SCShareableContent *_Nullable content,
                                                             NSError *_Nullable error) {
                                             shareableContent = content;
                                             contentError = error;
                                             dispatch_semaphore_signal(contentSem);
                                         }];

            dispatch_time_t contentTimeout =
                dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC));
            if (dispatch_semaphore_wait(contentSem, contentTimeout) != 0) {
                NSLog(@"[VibeRemote SCK] Timed out waiting for SCShareableContent (display %u)",
                      display_id);
                return nullptr;
            }
            if (contentError != nil || shareableContent == nil) {
                NSLog(@"[VibeRemote SCK] getShareableContent failed (display %u): %@",
                      display_id, contentError);
                return nullptr;
            }

            SCDisplay *targetDisplay = nil;
            for (SCDisplay *d in shareableContent.displays) {
                if (d.displayID == display_id) {
                    targetDisplay = d;
                    break;
                }
            }
            if (targetDisplay == nil) {
                NSLog(@"[VibeRemote SCK] Display %u not found in SCShareableContent (%lu displays)",
                      display_id, (unsigned long)shareableContent.displays.count);
                return nullptr;
            }

            SCContentFilter *filter =
                [[SCContentFilter alloc] initWithDisplay:targetDisplay excludingWindows:@[]];

            SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
            config.width = width;
            config.height = height;
            if (pixel_format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) {
                config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
                // Paired with macos_vt_zerocopy.mm's P3_D65 + sRGB + ITU_R_709_2 VUI.
                config.colorSpaceName = kCGColorSpaceDisplayP3;
                config.colorMatrix = kCGDisplayStreamYCbCrMatrix_ITU_R_709_2;
            } else {
                config.pixelFormat = kCVPixelFormatType_32BGRA;
                // VP9 / software codecs and texture_rgba_renderer carry no P3 metadata (untagged sRGB).
                config.colorSpaceName = kCGColorSpaceSRGB;
            }
            config.showsCursor = show_cursor ? YES : NO;
            config.scalesToFit = YES;
            config.queueDepth = (queue_depth >= 1 && queue_depth <= 8) ? queue_depth : 3;
            if (min_frame_interval_secs > 0.0 && std::isfinite(min_frame_interval_secs)) {
                config.minimumFrameInterval =
                    CMTimeMakeWithSeconds(min_frame_interval_secs, 60000);
            } else {
                config.minimumFrameInterval = CMTimeMake(1, 60);
            }

            dispatch_queue_attr_t queueAttr = dispatch_queue_attr_make_with_qos_class(
                DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
            dispatch_queue_t sampleQueue =
                dispatch_queue_create("com.viberemote.sck.sample", queueAttr);

            VibeSckStreamDelegate *delegate =
                [[VibeSckStreamDelegate alloc] initWithCallback:callback
                                                            ctx:ctx
                                                  expectedWidth:width
                                                 expectedHeight:height];

            SCStream *stream = [[SCStream alloc] initWithFilter:filter
                                                  configuration:config
                                                       delegate:delegate];

            NSError *addOutputError = nil;
            BOOL added = [stream addStreamOutput:delegate
                                            type:SCStreamOutputTypeScreen
                              sampleHandlerQueue:sampleQueue
                                           error:&addOutputError];
            if (!added) {
                NSLog(@"[VibeRemote SCK] addStreamOutput failed (display %u): %@",
                      display_id, addOutputError);
                return nullptr;
            }

            dispatch_semaphore_t startSem = dispatch_semaphore_create(0);
            __block NSError *startError = nil;
            [stream startCaptureWithCompletionHandler:^(NSError *_Nullable error) {
                startError = error;
                dispatch_semaphore_signal(startSem);
            }];

            dispatch_time_t startTimeout =
                dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC));
            if (dispatch_semaphore_wait(startSem, startTimeout) != 0) {
                NSLog(@"[VibeRemote SCK] Timed out starting SCStream (display %u)", display_id);
                [delegate markStopped];
                [stream stopCaptureWithCompletionHandler:^(NSError *_Nullable _err) {
                    (void)_err;
                }];
                dispatch_sync(sampleQueue, ^{});
                NSError *removeErr = nil;
                [stream removeStreamOutput:delegate
                                      type:SCStreamOutputTypeScreen
                                     error:&removeErr];
                (void)removeErr;
                return nullptr;
            }
            if (startError != nil) {
                NSLog(@"[VibeRemote SCK] startCapture failed (display %u): %@",
                      display_id, startError);
                [delegate markStopped];
                dispatch_sync(sampleQueue, ^{});
                NSError *removeErr = nil;
                [stream removeStreamOutput:delegate
                                      type:SCStreamOutputTypeScreen
                                     error:&removeErr];
                (void)removeErr;
                return nullptr;
            }

            VibeSckCapturerHolder *holder = [[VibeSckCapturerHolder alloc] init];
            holder.stream = stream;
            holder.config = config;
            holder.delegate = delegate;
            holder.sampleQueue = sampleQueue;

            return (void *)CFBridgingRetain(holder);
        }
    }

    return nullptr;
}

void *MacSckCapturerCreate(
    uint32_t display_id,
    size_t width,
    size_t height,
    bool show_cursor,
    double min_frame_interval_secs,
    int32_t queue_depth,
    MacSckFrameCallback callback,
    void *ctx
) {
    return MacSckCapturerCreateWithFormat(
        display_id,
        width,
        height,
        kCVPixelFormatType_32BGRA,
        show_cursor,
        min_frame_interval_secs,
        queue_depth,
        callback,
        ctx
    );
}

void MacSckCapturerDestroy(void *handle) {
    if (handle == nullptr) {
        return;
    }

    if (@available(macOS 12.3, *)) {
        @autoreleasepool {
            VibeSckCapturerHolder *holder = CFBridgingRelease(handle);
            [holder.delegate markStopped];

            dispatch_semaphore_t stopSem = dispatch_semaphore_create(0);
            [holder.stream stopCaptureWithCompletionHandler:^(NSError *_Nullable _error) {
                (void)_error;
                dispatch_semaphore_signal(stopSem);
            }];
            dispatch_time_t stopTimeout =
                dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC));
            (void)dispatch_semaphore_wait(stopSem, stopTimeout);

            if (holder.sampleQueue != nil) {
                dispatch_sync(holder.sampleQueue, ^{
                    // Barrier: ensures any in-flight didOutputSampleBuffer callback has
                    // completely returned before Rust drops ctx.
                });
            }

            NSError *removeErr = nil;
            [holder.stream removeStreamOutput:holder.delegate
                                         type:SCStreamOutputTypeScreen
                                        error:&removeErr];
            (void)removeErr;
            holder.stream = nil;
            holder.config = nil;
            holder.delegate = nil;
            holder.sampleQueue = nil;
        }
    }
}

bool MacSckCapturerSetMaxFps(void *handle, int32_t max_fps) {
    if (handle == nullptr) {
        return false;
    }

    if (@available(macOS 12.3, *)) {
        @autoreleasepool {
            VibeSckCapturerHolder *holder = (__bridge VibeSckCapturerHolder *)handle;
            if (holder == nil || holder.stream == nil || holder.config == nil) {
                return false;
            }
            int32_t clamped = max_fps < 1 ? 1 : (max_fps > 120 ? 120 : max_fps);
            SCStreamConfiguration *updatedConfig = clone_sck_configuration(holder.config);
            if (updatedConfig == nil) {
                return false;
            }
            updatedConfig.minimumFrameInterval = CMTimeMake(1, clamped);

            dispatch_semaphore_t updateSem = dispatch_semaphore_create(0);
            __block NSError *updateError = nil;
            [holder.stream updateConfiguration:updatedConfig
                             completionHandler:^(NSError *_Nullable error) {
                                 updateError = error;
                                 dispatch_semaphore_signal(updateSem);
                             }];

            dispatch_time_t timeout =
                dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC));
            if (dispatch_semaphore_wait(updateSem, timeout) != 0) {
                NSLog(@"[VibeRemote SCK] Timed out updating max fps to %d", clamped);
                return false;
            }
            if (updateError != nil) {
                NSLog(@"[VibeRemote SCK] updateConfiguration(max_fps=%d) failed: %@",
                      clamped, updateError);
                return false;
            }
            holder.config = updatedConfig;
            return true;
        }
    }

    return false;
}

bool MacSckCapturerIsStopped(void *handle) {
    if (handle == nullptr) {
        return true;
    }

    if (@available(macOS 12.3, *)) {
        @autoreleasepool {
            VibeSckCapturerHolder *holder = (__bridge VibeSckCapturerHolder *)handle;
            if (holder == nil || holder.delegate == nil) {
                return true;
            }
            return [holder.delegate isStreamStopped];
        }
    }

    return true;
}

bool MacSckDirtyRectsHasAreaForTest(const double *rects_xywh, size_t count, int32_t mode) {
    @autoreleasepool {
        if (mode == 0) {
            return sck_dirty_rects_has_area(nil);
        }
        NSMutableArray *arr = [NSMutableArray arrayWithCapacity:count];
        if (rects_xywh != nullptr) {
            for (size_t i = 0; i < count; ++i) {
                CGRect r = CGRectMake(
                    rects_xywh[i * 4 + 0],
                    rects_xywh[i * 4 + 1],
                    rects_xywh[i * 4 + 2],
                    rects_xywh[i * 4 + 3]
                );
                if (mode == 2) {
                    CFDictionaryRef dict = CGRectCreateDictionaryRepresentation(r);
                    if (dict != NULL) {
                        [arr addObject:(__bridge id)dict];
                        CFRelease(dict);
                    }
                } else {
                    [arr addObject:[NSValue valueWithBytes:&r objCType:@encode(CGRect)]];
                }
            }
        }
        return sck_dirty_rects_has_area(arr);
    }
}

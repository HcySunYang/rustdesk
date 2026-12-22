#import <CoreFoundation/CoreFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <VideoToolbox/VideoToolbox.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>
#include <vector>

namespace {

constexpr int32_t kCodecH264 = 1;
constexpr int32_t kCodecH265 = 2;

constexpr int32_t kPromotion120FpsMaxWidth = 2560;
constexpr int32_t kPromotion120FpsMaxHeight = 1600;
constexpr int64_t kPromotion120FpsMaxPixels =
    static_cast<int64_t>(kPromotion120FpsMaxWidth) * kPromotion120FpsMaxHeight;
constexpr auto kAsyncEncodeWaitTimeout = std::chrono::milliseconds(500);

constexpr int32_t kMacVtPixelFormatBgra32 = 0;
constexpr int32_t kMacVtPixelFormatNv12_420v = 1;

constexpr int32_t kDecodeNoOutput = 0;
constexpr int32_t kDecodeGotFrame = 1;
constexpr int32_t kDecodeNeedKeyframe = 2;

bool is_valid_pixel_format(int32_t pixel_format) {
    return pixel_format == kMacVtPixelFormatBgra32 ||
           pixel_format == kMacVtPixelFormatNv12_420v;
}

void copy_color_attachment_if_missing(
    CVPixelBufferRef buffer,
    CMFormatDescriptionRef fmt,
    CFStringRef cv_key,
    CFStringRef cm_ext_key
) {
    if (buffer == nullptr || fmt == nullptr) {
        return;
    }
    if (CVBufferHasAttachment(buffer, cv_key)) {
        return;
    }
    CFPropertyListRef ext = CMFormatDescriptionGetExtension(fmt, cm_ext_key);
    if (ext != nullptr) {
        CVBufferSetAttachment(buffer, cv_key, ext, kCVAttachmentMode_ShouldPropagate);
    }
}

void ensure_color_attachments(CVPixelBufferRef buffer, CMFormatDescriptionRef fmt) {
    if (buffer == nullptr || fmt == nullptr) {
        return;
    }
    copy_color_attachment_if_missing(
        buffer,
        fmt,
        kCVImageBufferColorPrimariesKey,
        kCMFormatDescriptionExtension_ColorPrimaries
    );
    copy_color_attachment_if_missing(
        buffer,
        fmt,
        kCVImageBufferTransferFunctionKey,
        kCMFormatDescriptionExtension_TransferFunction
    );
    copy_color_attachment_if_missing(
        buffer,
        fmt,
        kCVImageBufferYCbCrMatrixKey,
        kCMFormatDescriptionExtension_YCbCrMatrix
    );
}

template <typename T>
struct CFRef {
    T ref = nullptr;

    CFRef() = default;
    explicit CFRef(T r) : ref(r) {}
    ~CFRef() { reset(); }

    CFRef(const CFRef &) = delete;
    CFRef &operator=(const CFRef &) = delete;

    CFRef(CFRef &&other) noexcept : ref(other.ref) { other.ref = nullptr; }
    CFRef &operator=(CFRef &&other) noexcept {
        if (this != &other) {
            reset();
            ref = other.ref;
            other.ref = nullptr;
        }
        return *this;
    }

    void reset(T r = nullptr) {
        if (ref != nullptr) {
            CFRelease(ref);
        }
        ref = r;
    }

    T get() const { return ref; }

    T release() {
        T tmp = ref;
        ref = nullptr;
        return tmp;
    }

    T *put() {
        reset();
        return &ref;
    }

    explicit operator bool() const { return ref != nullptr; }
};

struct SurfacePin {
    IOSurfaceRef surface = nullptr;

    SurfacePin() = default;
    ~SurfacePin() { reset(); }

    SurfacePin(const SurfacePin &) = delete;
    SurfacePin &operator=(const SurfacePin &) = delete;

    void reset(IOSurfaceRef new_surface = nullptr) {
        if (surface == new_surface) {
            return;
        }
        if (new_surface != nullptr) {
            CFRetain(new_surface);
            IOSurfaceIncrementUseCount(new_surface);
        }
        if (surface != nullptr) {
            IOSurfaceDecrementUseCount(surface);
            CFRelease(surface);
        }
        surface = new_surface;
    }

    IOSurfaceRef get() const { return surface; }
};

struct NaluSlice {
    const uint8_t *data;
    size_t len;
};

// Bounds-checked Annex-B NALU parser supporting both 3-byte (00 00 01) and 4-byte (00 00 00 01)
// start codes. Empty or malformed ranges are safely skipped.
void parse_annexb_nalus(const uint8_t *data, size_t len, std::vector<NaluSlice> &out) {
    out.clear();
    if (data == nullptr || len < 3) {
        return;
    }

    auto find_start_code = [&](size_t from, size_t &sc_pos, size_t &sc_len) -> bool {
        if (from + 3 > len) {
            return false;
        }
        for (size_t i = from; i + 2 < len; ++i) {
            if (data[i] == 0 && data[i + 1] == 0) {
                if (data[i + 2] == 1) {
                    sc_pos = i;
                    sc_len = 3;
                    return true;
                }
                if (i + 3 < len && data[i + 2] == 0 && data[i + 3] == 1) {
                    sc_pos = i;
                    sc_len = 4;
                    return true;
                }
            }
        }
        return false;
    };

    size_t sc_pos = 0;
    size_t sc_len = 0;
    if (!find_start_code(0, sc_pos, sc_len)) {
        return;
    }

    while (sc_pos + sc_len <= len) {
        size_t nalu_start = sc_pos + sc_len;
        size_t next_pos = 0;
        size_t next_len = 0;
        bool has_next = find_start_code(nalu_start, next_pos, next_len);
        size_t nalu_end = has_next ? next_pos : len;

        // Trim any extra leading_zero_8bits immediately preceding the next start code.
        if (has_next) {
            while (nalu_end > nalu_start && data[nalu_end - 1] == 0) {
                --nalu_end;
            }
        }

        if (nalu_end > nalu_start) {
            out.push_back(NaluSlice{data + nalu_start, nalu_end - nalu_start});
        }

        if (!has_next) {
            break;
        }
        sc_pos = next_pos;
        sc_len = next_len;
    }
}

struct DecodeFrameOutput {
    CVPixelBufferRef buffer = nullptr;
    OSStatus status = noErr;

    ~DecodeFrameOutput() {
        if (buffer != nullptr) {
            CVPixelBufferRelease(buffer);
            buffer = nullptr;
        }
    }
};

void vt_decode_output_callback(
    void *decompression_output_refcon,
    void *source_frame_refcon,
    OSStatus status,
    VTDecodeInfoFlags info_flags,
    CVImageBufferRef image_buffer,
    CMTime presentation_time_stamp,
    CMTime presentation_duration
) {
    (void)decompression_output_refcon;
    (void)info_flags;
    (void)presentation_time_stamp;
    (void)presentation_duration;

    auto *out = reinterpret_cast<DecodeFrameOutput *>(source_frame_refcon);
    if (out == nullptr) {
        return;
    }
    out->status = status;
    if (status == noErr && image_buffer != nullptr) {
        if (out->buffer != nullptr) {
            CVPixelBufferRelease(out->buffer);
        }
        CVPixelBufferRetain(image_buffer);
        out->buffer = image_buffer;
    }
}

struct MacVtDecoderState {
    int32_t codec_id = 0;
    int32_t pixel_format = kMacVtPixelFormatBgra32;
    CFRef<CMVideoFormatDescriptionRef> format_desc;
    CFRef<VTDecompressionSessionRef> session;
    bool awaiting_keyframe = true;
    std::vector<uint8_t> vps;
    std::vector<uint8_t> sps;
    std::vector<uint8_t> pps;
    std::vector<NaluSlice> nalus_scratch;
    std::vector<NaluSlice> vcl_scratch;
    std::vector<uint8_t> avcc_scratch;

    void invalidate_session() {
        if (session) {
            VTDecompressionSessionInvalidate(session.get());
            session.reset();
        }
        awaiting_keyframe = true;
    }

    ~MacVtDecoderState() { invalidate_session(); }

    OSStatus create_session() {
        if (!format_desc) {
            return paramErr;
        }
        invalidate_session();

        @autoreleasepool {
            NSDictionary *decoder_spec = @{
                (__bridge NSString *)
                kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder : @YES,
                (__bridge NSString *)
                kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder : @YES,
            };
            NSDictionary *dest_attrs = nil;
            if (pixel_format == kMacVtPixelFormatNv12_420v) {
                dest_attrs = @{
                    (__bridge NSString *)
                    kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                    (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey : @YES,
                    (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{},
                };
            } else {
                dest_attrs = @{
                    (__bridge NSString *)
                    kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
                    (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey : @YES,
                    (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{},
                    (__bridge NSString *)kCVPixelBufferBytesPerRowAlignmentKey : @(64),
                };
            }

            VTDecompressionOutputCallbackRecord cb_record{};
            cb_record.decompressionOutputCallback = vt_decode_output_callback;
            cb_record.decompressionOutputRefCon = nullptr;

            OSStatus status = VTDecompressionSessionCreate(
                kCFAllocatorDefault,
                format_desc.get(),
                (__bridge CFDictionaryRef)decoder_spec,
                (__bridge CFDictionaryRef)dest_attrs,
                &cb_record,
                session.put()
            );
            if (status != noErr) {
                session.reset();
                return status;
            }

            (void)VTSessionSetProperty(
                session.get(),
                kVTDecompressionPropertyKey_RealTime,
                kCFBooleanTrue
            );
            return noErr;
        }
    }

    OSStatus rebuild_format_description() {
        CFRef<CMVideoFormatDescriptionRef> new_desc;
        OSStatus status = paramErr;
        if (codec_id == kCodecH264) {
            if (sps.empty() || pps.empty()) {
                return paramErr;
            }
            const uint8_t *ptrs[2] = {sps.data(), pps.data()};
            const size_t sizes[2] = {sps.size(), pps.size()};
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                kCFAllocatorDefault,
                2,
                ptrs,
                sizes,
                4,
                new_desc.put()
            );
        } else if (codec_id == kCodecH265) {
            if (vps.empty() || sps.empty() || pps.empty()) {
                return paramErr;
            }
            const uint8_t *ptrs[3] = {vps.data(), sps.data(), pps.data()};
            const size_t sizes[3] = {vps.size(), sps.size(), pps.size()};
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                kCFAllocatorDefault,
                3,
                ptrs,
                sizes,
                4,
                nullptr,
                new_desc.put()
            );
        }

        if (status != noErr || !new_desc) {
            return status != noErr ? status : -1;
        }

        format_desc = std::move(new_desc);
        if (!session || !VTDecompressionSessionCanAcceptFormatDescription(
                            session.get(), format_desc.get())) {
            return create_session();
        }
        return noErr;
    }
};

typedef void (*MacVtEncodedPacketCallback)(
    void *ctx,
    const uint8_t *data,
    size_t len,
    int64_t pts_ms,
    bool is_keyframe
);

struct EncodedPacket {
    std::vector<uint8_t> data;
    int64_t pts_ms = 0;
    bool is_keyframe = false;
};

struct AsyncEncodeMailbox {
    std::mutex mu;
    std::condition_variable cv;
    bool done = false;
    OSStatus status = noErr;
    std::vector<EncodedPacket> packets;
};

struct EncodeFrameContext {
    int32_t codec_id = 0;
    int64_t pts_ms = 0;
    MacVtEncodedPacketCallback cb = nullptr;
    void *cb_ctx = nullptr;
    OSStatus status = noErr;
    int32_t emitted_count = 0;
    std::vector<uint8_t> *annexb_scratch = nullptr;
    std::vector<uint8_t> *contiguous_scratch = nullptr;
    // Non-null only for heap-allocated async pipelined (in-flight = 1) submissions.
    // Ownership transfers to `vt_encode_output_callback`, guaranteeing zero UAF even
    // if the encoder session times out or is destroyed before VT invokes the callback.
    std::shared_ptr<AsyncEncodeMailbox> async_mailbox;
};

void vt_encode_output_callback(
    void *output_callback_refcon,
    void *source_frame_refcon,
    OSStatus status,
    VTEncodeInfoFlags info_flags,
    CMSampleBufferRef sample_buffer
) {
    (void)output_callback_refcon;
    (void)info_flags;

    auto *ctx = reinterpret_cast<EncodeFrameContext *>(source_frame_refcon);
    if (ctx == nullptr) {
        return;
    }

    std::unique_ptr<EncodeFrameContext> owned_async_ctx;
    std::shared_ptr<AsyncEncodeMailbox> mailbox;
    if (ctx->async_mailbox) {
        owned_async_ctx.reset(ctx);
        mailbox = ctx->async_mailbox;
    }

    struct AsyncMailboxSignalGuard {
        std::shared_ptr<AsyncEncodeMailbox> mailbox;
        OSStatus status = noErr;
        std::vector<EncodedPacket> packets;

        ~AsyncMailboxSignalGuard() {
            if (mailbox) {
                {
                    std::lock_guard<std::mutex> lock(mailbox->mu);
                    mailbox->status = status;
                    mailbox->packets = std::move(packets);
                    mailbox->done = true;
                }
                mailbox->cv.notify_all();
            }
        }
    } async_guard{mailbox, noErr, {}};

    if (status != noErr) {
        if (mailbox) {
            async_guard.status = status;
        } else {
            ctx->status = status;
        }
        return;
    }
    if (sample_buffer == nullptr || !CMSampleBufferDataIsReady(sample_buffer)) {
        return;
    }

    bool is_keyframe = true;
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample_buffer, false);
    if (attachments != nullptr && CFArrayGetCount(attachments) > 0) {
        auto dict = reinterpret_cast<CFDictionaryRef>(CFArrayGetValueAtIndex(attachments, 0));
        if (dict != nullptr) {
            auto not_sync = reinterpret_cast<CFBooleanRef>(
                CFDictionaryGetValue(dict, kCMSampleAttachmentKey_NotSync));
            if (not_sync == kCFBooleanTrue) {
                is_keyframe = false;
            }
        }
    }

    std::vector<uint8_t> local_annexb;
    std::vector<uint8_t> &annexb =
        (!mailbox && ctx->annexb_scratch != nullptr) ? *ctx->annexb_scratch : local_annexb;
    annexb.clear();

    static constexpr uint8_t kStartCode[4] = {0, 0, 0, 1};
    int nal_len_size = 4;

    CMFormatDescriptionRef fmt = CMSampleBufferGetFormatDescription(sample_buffer);
    if (fmt != nullptr) {
        size_t param_count = 0;
        if (ctx->codec_id == kCodecH264) {
            (void)CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                fmt, 0, nullptr, nullptr, &param_count, &nal_len_size);
            if (is_keyframe) {
                for (size_t idx = 0; idx < param_count; ++idx) {
                    const uint8_t *ps = nullptr;
                    size_t ps_size = 0;
                    if (CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                            fmt, idx, &ps, &ps_size, nullptr, nullptr) == noErr &&
                        ps != nullptr && ps_size > 0) {
                        annexb.insert(annexb.end(), kStartCode, kStartCode + 4);
                        annexb.insert(annexb.end(), ps, ps + ps_size);
                    }
                }
            }
        } else if (ctx->codec_id == kCodecH265) {
            (void)CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                fmt, 0, nullptr, nullptr, &param_count, &nal_len_size);
            if (is_keyframe) {
                for (size_t idx = 0; idx < param_count; ++idx) {
                    const uint8_t *ps = nullptr;
                    size_t ps_size = 0;
                    if (CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                            fmt, idx, &ps, &ps_size, nullptr, nullptr) == noErr &&
                        ps != nullptr && ps_size > 0) {
                        annexb.insert(annexb.end(), kStartCode, kStartCode + 4);
                        annexb.insert(annexb.end(), ps, ps + ps_size);
                    }
                }
            }
        }
    }

    if (nal_len_size != 1 && nal_len_size != 2 && nal_len_size != 4) {
        nal_len_size = 4;
    }

    CMBlockBufferRef data_buf = CMSampleBufferGetDataBuffer(sample_buffer);
    if (data_buf == nullptr) {
        return;
    }

    size_t total_len = CMBlockBufferGetDataLength(data_buf);
    if (total_len == 0) {
        return;
    }

    const uint8_t *src_bytes = nullptr;
    std::vector<uint8_t> local_contig;
    std::vector<uint8_t> &contig =
        (!mailbox && ctx->contiguous_scratch != nullptr) ? *ctx->contiguous_scratch : local_contig;

    if (CMBlockBufferIsRangeContiguous(data_buf, 0, total_len)) {
        char *ptr = nullptr;
        size_t len_at_offset = 0;
        if (CMBlockBufferGetDataPointer(data_buf, 0, &len_at_offset, nullptr, &ptr) == noErr &&
            ptr != nullptr && len_at_offset >= total_len) {
            src_bytes = reinterpret_cast<const uint8_t *>(ptr);
        }
    }

    if (src_bytes == nullptr) {
        contig.resize(total_len);
        if (CMBlockBufferCopyDataBytes(data_buf, 0, total_len, contig.data()) != noErr) {
            if (mailbox) {
                async_guard.status = -1;
            } else {
                ctx->status = -1;
            }
            return;
        }
        src_bytes = contig.data();
    }

    size_t offset = 0;
    const size_t header_len = static_cast<size_t>(nal_len_size);
    while (offset + header_len <= total_len) {
        size_t nalu_len = 0;
        for (size_t b = 0; b < header_len; ++b) {
            nalu_len = (nalu_len << 8) | src_bytes[offset + b];
        }
        offset += header_len;
        if (nalu_len == 0 || nalu_len > total_len - offset) {
            break;
        }
        annexb.insert(annexb.end(), kStartCode, kStartCode + 4);
        annexb.insert(annexb.end(), src_bytes + offset, src_bytes + offset + nalu_len);
        offset += nalu_len;
    }

    if (!annexb.empty()) {
        if (mailbox) {
            EncodedPacket pkt;
            pkt.data = std::move(local_annexb);
            pkt.pts_ms = ctx->pts_ms;
            pkt.is_keyframe = is_keyframe;
            async_guard.packets.push_back(std::move(pkt));
        } else if (ctx->cb != nullptr) {
            ctx->cb(ctx->cb_ctx, annexb.data(), annexb.size(), ctx->pts_ms, is_keyframe);
            ctx->emitted_count += 1;
        }
    }
}

OSStatus apply_encoder_bitrate(VTCompressionSessionRef session, int32_t bitrate_kbps) {
    if (session == nullptr) {
        return paramErr;
    }
    @autoreleasepool {
        int32_t safe_kbps = std::clamp(bitrate_kbps, 100, 100000);
        int64_t avg_bps = static_cast<int64_t>(safe_kbps) * 1000LL;
        int64_t bytes_per_sec_limit = std::max<int64_t>(64 * 1024, (avg_bps * 3) / 16);

        OSStatus s1 = VTSessionSetProperty(
            session,
            kVTCompressionPropertyKey_AverageBitRate,
            (__bridge CFNumberRef)@(avg_bps)
        );
        NSArray *limits = @[ @(bytes_per_sec_limit), @(1.0) ];
        OSStatus s2 = VTSessionSetProperty(
            session,
            kVTCompressionPropertyKey_DataRateLimits,
            (__bridge CFArrayRef)limits
        );
        if (s1 != noErr) {
            return s1;
        }
        // Low-latency rate control may report kVTPropertyNotSupportedErr for DataRateLimits
        // while honoring AverageBitRate; treat that as non-fatal.
        return (s2 == kVTPropertyNotSupportedErr) ? noErr : s2;
    }
}

OSStatus apply_encoder_fps(VTCompressionSessionRef session, int32_t fps) {
    if (session == nullptr) {
        return paramErr;
    }
    @autoreleasepool {
        int32_t safe_fps = std::clamp(fps, 1, 240);
        return VTSessionSetProperty(
            session,
            kVTCompressionPropertyKey_ExpectedFrameRate,
            (__bridge CFNumberRef)@(safe_fps)
        );
    }
}

struct MacVtEncoderState {
    int32_t codec_id = 0;
    int32_t width = 0;
    int32_t height = 0;
    int32_t bitrate_kbps = 0;
    int32_t fps = 30;
    int32_t gop = 3000;
    bool low_latency_rc = false;
    bool async_pipelined = false;
    bool has_in_flight = false;
    std::shared_ptr<AsyncEncodeMailbox> pending_mailbox;
    CFRef<VTCompressionSessionRef> session;
    SurfacePin last_surface;
    bool force_next_keyframe = true;
    int64_t last_vt_pts = -1;
    std::vector<uint8_t> annexb_scratch;
    std::vector<uint8_t> contiguous_scratch;

    void invalidate_session() {
        if (session) {
            if (has_in_flight) {
                (void)VTCompressionSessionCompleteFrames(session.get(), kCMTimeInvalid);
            }
            VTCompressionSessionInvalidate(session.get());
            session.reset();
        }
        pending_mailbox.reset();
        has_in_flight = false;
        low_latency_rc = false;
    }

    bool recreate_session() {
        invalidate_session();
        CMVideoCodecType codec_type =
            (codec_id == kCodecH264) ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC;

        @autoreleasepool {
            NSDictionary *source_attrs = @{
                (__bridge NSString *)
                kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{},
            };

            NSDictionary *encoder_spec = @{
                (__bridge NSString *)
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder : @YES,
                (__bridge NSString *)
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder : @YES,
            };
            OSStatus status = VTCompressionSessionCreate(
                kCFAllocatorDefault,
                width,
                height,
                codec_type,
                (__bridge CFDictionaryRef)encoder_spec,
                (__bridge CFDictionaryRef)source_attrs,
                nullptr,
                vt_encode_output_callback,
                nullptr,
                session.put()
            );
            if (status != noErr || !session) {
                session.reset();
                return false;
            }

            int32_t safe_fps = (fps > 0 && fps <= 240) ? fps : 30;
            int32_t safe_gop = (gop > 0) ? gop : 3000;

            (void)VTSessionSetProperty(
                session.get(),
                kVTCompressionPropertyKey_RealTime,
                kCFBooleanTrue
            );
            (void)VTSessionSetProperty(
                session.get(),
                kVTCompressionPropertyKey_AllowFrameReordering,
                kCFBooleanFalse
            );
            (void)VTSessionSetProperty(
                session.get(),
                kVTCompressionPropertyKey_MaxFrameDelayCount,
                (__bridge CFNumberRef)@(1)
            );
            (void)apply_encoder_fps(session.get(), safe_fps);
            (void)VTSessionSetProperty(
                session.get(),
                kVTCompressionPropertyKey_MaxKeyFrameInterval,
                (__bridge CFNumberRef)@(safe_gop)
            );

            CFStringRef profile = (codec_id == kCodecH264)
                ? kVTProfileLevel_H264_High_AutoLevel
                : kVTProfileLevel_HEVC_Main_AutoLevel;
            (void)VTSessionSetProperty(
                session.get(),
                kVTCompressionPropertyKey_ProfileLevel,
                profile
            );

            (void)VTSessionSetProperty(
                session.get(),
                kVTCompressionPropertyKey_ColorPrimaries,
                kCVImageBufferColorPrimaries_P3_D65
            );
            (void)VTSessionSetProperty(
                session.get(),
                kVTCompressionPropertyKey_TransferFunction,
                kCVImageBufferTransferFunction_sRGB
            );
            (void)VTSessionSetProperty(
                session.get(),
                kVTCompressionPropertyKey_YCbCrMatrix,
                kCVImageBufferYCbCrMatrix_ITU_R_709_2
            );

            (void)apply_encoder_bitrate(session.get(), bitrate_kbps);

            status = VTCompressionSessionPrepareToEncodeFrames(session.get());
            if (status != noErr) {
                invalidate_session();
                return false;
            }
            force_next_keyframe = true;
            return true;
        }
    }

    ~MacVtEncoderState() {
        invalidate_session();
        last_surface.reset();
    }
};

bool is_recoverable_encoder_session_error(OSStatus status) {
    return status == kVTInvalidSessionErr || status == kVTVideoEncoderMalfunctionErr;
}

int32_t encode_surface_impl(
    MacVtEncoderState *enc,
    IOSurfaceRef surface,
    int64_t pts_ms,
    bool force_keyframe,
    MacVtEncodedPacketCallback cb,
    void *cb_ctx,
    bool allow_recreate = true
) {
    if (enc == nullptr || surface == nullptr || cb == nullptr) {
        return -1;
    }
    if (!enc->session) {
        if (!allow_recreate || !enc->recreate_session()) {
            return -1;
        }
        allow_recreate = false;
        force_keyframe = true;
    }

    @autoreleasepool {
        CFRef<CVPixelBufferRef> pb;
        CVReturn cv_ret = CVPixelBufferCreateWithIOSurface(
            kCFAllocatorDefault,
            surface,
            nullptr,
            pb.put()
        );
        if (cv_ret != kCVReturnSuccess || !pb) {
            return (cv_ret < 0) ? static_cast<int32_t>(cv_ret) : -1;
        }

        // Keep internal VT presentation timestamps strictly monotonic so StaticRefresh or
        // duplicate ms ticks never get dropped by VideoToolbox.
        int64_t vt_pts = (pts_ms > enc->last_vt_pts) ? pts_ms : (enc->last_vt_pts + 1);
        enc->last_vt_pts = vt_pts;
        CMTime cm_pts = CMTimeMake(vt_pts, 1000);

        NSDictionary *frame_props = force_keyframe
            ? @{(__bridge NSString *)kVTEncodeFrameOptionKey_ForceKeyFrame : @YES}
            : nil;

        EncodeFrameContext frame_ctx{};
        frame_ctx.codec_id = enc->codec_id;
        frame_ctx.pts_ms = pts_ms;
        frame_ctx.cb = cb;
        frame_ctx.cb_ctx = cb_ctx;
        frame_ctx.annexb_scratch = &enc->annexb_scratch;
        frame_ctx.contiguous_scratch = &enc->contiguous_scratch;

        VTEncodeInfoFlags info_flags = 0;
        OSStatus status = VTCompressionSessionEncodeFrame(
            enc->session.get(),
            pb.get(),
            cm_pts,
            kCMTimeInvalid,
            (__bridge CFDictionaryRef)frame_props,
            &frame_ctx,
            &info_flags
        );
        OSStatus complete_status = noErr;
        if (status == noErr) {
            // Flush synchronously so compressed output fires with 0-frame pipeline buffering.
            complete_status = VTCompressionSessionCompleteFrames(enc->session.get(), cm_pts);
        }

        OSStatus err = (status != noErr)
            ? status
            : ((complete_status != noErr) ? complete_status : frame_ctx.status);
        if (err != noErr) {
            // Recover once from macOS sleep/wake session invalidation without permanently
            // disabling zero-copy encoding for the lifetime of the host process.
            if (is_recoverable_encoder_session_error(err)) {
                enc->invalidate_session();
                if (allow_recreate && enc->recreate_session()) {
                    return encode_surface_impl(enc, surface, pts_ms, true, cb, cb_ctx, false);
                }
            }
            return (err < 0) ? static_cast<int32_t>(err) : -1;
        }
        return frame_ctx.emitted_count;
    }
}

int32_t drain_pending_async(
    MacVtEncoderState *enc,
    MacVtEncodedPacketCallback cb,
    void *cb_ctx,
    bool *out_recovered = nullptr
) {
    if (out_recovered != nullptr) {
        *out_recovered = false;
    }
    if (enc == nullptr || !enc->has_in_flight) {
        return 0;
    }
    std::shared_ptr<AsyncEncodeMailbox> mailbox = std::move(enc->pending_mailbox);
    enc->has_in_flight = false;
    if (!mailbox) {
        return 0;
    }

    bool completed = false;
    OSStatus cb_status = noErr;
    std::vector<EncodedPacket> packets;
    {
        std::unique_lock<std::mutex> lock(mailbox->mu);
        completed = mailbox->cv.wait_for(
            lock,
            kAsyncEncodeWaitTimeout,
            [&]() { return mailbox->done; }
        );
        if (completed) {
            cb_status = mailbox->status;
            packets = std::move(mailbox->packets);
        }
    }

    if (!completed) {
        enc->invalidate_session();
        if (enc->recreate_session() && out_recovered != nullptr) {
            *out_recovered = true;
        }
        return -1;
    }

    if (cb_status != noErr) {
        if (is_recoverable_encoder_session_error(cb_status)) {
            enc->invalidate_session();
            if (enc->recreate_session() && out_recovered != nullptr) {
                *out_recovered = true;
            }
        }
        return (cb_status < 0) ? static_cast<int32_t>(cb_status) : -1;
    }

    int32_t emitted = 0;
    if (cb != nullptr) {
        for (const auto &pkt : packets) {
            if (!pkt.data.empty()) {
                cb(cb_ctx, pkt.data.data(), pkt.data.size(), pkt.pts_ms, pkt.is_keyframe);
                emitted += 1;
            }
        }
    }
    return emitted;
}

int32_t encode_surface_async_impl(
    MacVtEncoderState *enc,
    IOSurfaceRef surface,
    int64_t pts_ms,
    bool force_keyframe,
    MacVtEncodedPacketCallback cb,
    void *cb_ctx,
    bool allow_recreate = true
) {
    if (enc == nullptr || surface == nullptr || cb == nullptr) {
        return -1;
    }

    int32_t prev_emitted = 0;
    if (enc->has_in_flight) {
        bool recovered = false;
        int32_t drain_rc = drain_pending_async(enc, cb, cb_ctx, &recovered);
        if (drain_rc < 0) {
            if (!recovered) {
                return drain_rc;
            }
            force_keyframe = true;
            allow_recreate = false;
        } else {
            prev_emitted = drain_rc;
        }
    }

    if (!enc->session) {
        if (!allow_recreate || !enc->recreate_session()) {
            return -1;
        }
        allow_recreate = false;
        force_keyframe = true;
    }

    @autoreleasepool {
        CFRef<CVPixelBufferRef> pb;
        CVReturn cv_ret = CVPixelBufferCreateWithIOSurface(
            kCFAllocatorDefault,
            surface,
            nullptr,
            pb.put()
        );
        if (cv_ret != kCVReturnSuccess || !pb) {
            return (cv_ret < 0) ? static_cast<int32_t>(cv_ret) : -1;
        }

        int64_t vt_pts = (pts_ms > enc->last_vt_pts) ? pts_ms : (enc->last_vt_pts + 1);
        enc->last_vt_pts = vt_pts;
        CMTime cm_pts = CMTimeMake(vt_pts, 1000);

        bool effective_key = force_keyframe || enc->force_next_keyframe;
        NSDictionary *frame_props = effective_key
            ? @{(__bridge NSString *)kVTEncodeFrameOptionKey_ForceKeyFrame : @YES}
            : nil;

        auto mailbox = std::make_shared<AsyncEncodeMailbox>();
        auto *async_ctx = new (std::nothrow) EncodeFrameContext();
        if (async_ctx == nullptr) {
            return -1;
        }
        async_ctx->codec_id = enc->codec_id;
        async_ctx->pts_ms = pts_ms;
        async_ctx->async_mailbox = mailbox;

        VTEncodeInfoFlags info_flags = 0;
        OSStatus status = VTCompressionSessionEncodeFrame(
            enc->session.get(),
            pb.get(),
            cm_pts,
            kCMTimeInvalid,
            (__bridge CFDictionaryRef)frame_props,
            async_ctx,
            &info_flags
        );
        if (status != noErr) {
            // VT does not invoke the output callback when EncodeFrame returns an error.
            delete async_ctx;
            if (is_recoverable_encoder_session_error(status)) {
                enc->invalidate_session();
                if (allow_recreate && enc->recreate_session()) {
                    int32_t retry_rc =
                        encode_surface_async_impl(enc, surface, pts_ms, true, cb, cb_ctx, false);
                    if (retry_rc < 0) {
                        return retry_rc;
                    }
                    return prev_emitted + retry_rc;
                }
            }
            return (status < 0) ? static_cast<int32_t>(status) : -1;
        }

        enc->pending_mailbox = std::move(mailbox);
        enc->has_in_flight = true;
        enc->force_next_keyframe = false;
        return prev_emitted;
    }
}

bool probe_hw_encoder(int32_t codec_id) {
    CMVideoCodecType codec_type = 0;
    if (codec_id == kCodecH264) {
        codec_type = kCMVideoCodecType_H264;
    } else if (codec_id == kCodecH265) {
        codec_type = kCMVideoCodecType_HEVC;
    } else {
        return false;
    }

    @autoreleasepool {
        NSDictionary *encoder_spec = @{
            (__bridge NSString *)
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder : @YES,
            (__bridge NSString *)
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder : @YES,
        };
        NSDictionary *source_attrs = @{
            (__bridge NSString *)
            kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{},
        };

        CFRef<VTCompressionSessionRef> session;
        OSStatus status = VTCompressionSessionCreate(
            kCFAllocatorDefault,
            256,
            256,
            codec_type,
            (__bridge CFDictionaryRef)encoder_spec,
            (__bridge CFDictionaryRef)source_attrs,
            nullptr,
            nullptr,
            nullptr,
            session.put()
        );
        if (status == noErr && session) {
            VTCompressionSessionInvalidate(session.get());
            return true;
        }
        return false;
    }
}

typedef bool (*VibeMacZeroCopySetFrameFn)(uint64_t handle_id, void *cv_pixel_buffer);

std::atomic<VibeMacZeroCopySetFrameFn> g_zerocopy_texture_cb{nullptr};

} // namespace

extern "C" {

// A. Flutter Metal Texture Callback Bridge (forwarded from #[no_mangle] Rust exports so the
//    public `vibe_macos_*` symbols are always preserved in libviberemote_core.dylib).
void MacVtZeroCopyRegisterTextureCb(VibeMacZeroCopySetFrameFn cb) {
    g_zerocopy_texture_cb.store(cb, std::memory_order_release);
}

bool MacVtZeroCopyHasTextureCb(void) {
    return g_zerocopy_texture_cb.load(std::memory_order_acquire) != nullptr;
}

bool MacVtZeroCopySetTextureFrame(uint64_t handle_id, void *cv_pixel_buffer) {
    if (handle_id == 0 || cv_pixel_buffer == nullptr) {
        return false;
    }
    VibeMacZeroCopySetFrameFn cb = g_zerocopy_texture_cb.load(std::memory_order_acquire);
    if (cb == nullptr) {
        return false;
    }
    return cb(handle_id, cv_pixel_buffer);
}

// B. PixelBuffer Refcount Helpers
void MacVtPixelBufferRetain(void *pixel_buffer) {
    if (pixel_buffer != nullptr) {
        CVPixelBufferRetain(reinterpret_cast<CVPixelBufferRef>(pixel_buffer));
    }
}

void MacVtPixelBufferRelease(void *pixel_buffer) {
    if (pixel_buffer != nullptr) {
        CVPixelBufferRelease(reinterpret_cast<CVPixelBufferRef>(pixel_buffer));
    }
}

uint32_t MacCvPixelBufferGetPixelFormat(const void *pixel_buffer) {
    if (pixel_buffer == nullptr) {
        return 0;
    }
    return static_cast<uint32_t>(
        CVPixelBufferGetPixelFormatType(
            reinterpret_cast<CVPixelBufferRef>(const_cast<void *>(pixel_buffer))
        )
    );
}

// C. Zero-Copy VideoToolbox Decoder
void *MacVtDecoderCreateWithFormat(int32_t codec_id, int32_t pixel_format) {
    if ((codec_id != kCodecH264 && codec_id != kCodecH265) ||
        !is_valid_pixel_format(pixel_format)) {
        return nullptr;
    }
    auto *state = new (std::nothrow) MacVtDecoderState();
    if (state == nullptr) {
        return nullptr;
    }
    state->codec_id = codec_id;
    state->pixel_format = pixel_format;
    return state;
}

void *MacVtDecoderCreate(int32_t codec_id) {
    return MacVtDecoderCreateWithFormat(codec_id, kMacVtPixelFormatBgra32);
}

bool MacVtDecoderSetOutputFormat(void *handle, int32_t pixel_format) {
    if (handle == nullptr || !is_valid_pixel_format(pixel_format)) {
        return false;
    }
    auto *state = reinterpret_cast<MacVtDecoderState *>(handle);
    if (state->pixel_format == pixel_format) {
        return true;
    }
    state->pixel_format = pixel_format;
    state->invalidate_session();
    return true;
}

int32_t MacVtDecoderDecode(
    void *handle,
    const uint8_t *annexb_data,
    size_t len,
    void **out_pixel_buffer,
    uint32_t *out_width,
    uint32_t *out_height
) {
    if (out_pixel_buffer != nullptr) {
        *out_pixel_buffer = nullptr;
    }
    if (out_width != nullptr) {
        *out_width = 0;
    }
    if (out_height != nullptr) {
        *out_height = 0;
    }
    if (handle == nullptr) {
        return -1;
    }
    if (annexb_data == nullptr || len == 0) {
        return kDecodeNoOutput;
    }

    auto *state = reinterpret_cast<MacVtDecoderState *>(handle);
    parse_annexb_nalus(annexb_data, len, state->nalus_scratch);
    if (state->nalus_scratch.empty()) {
        return kDecodeNoOutput;
    }

    state->vcl_scratch.clear();
    bool params_changed = false;

    auto update_param = [&](std::vector<uint8_t> &dst, const NaluSlice &src) {
        if (dst.size() != src.len ||
            (src.len > 0 && std::memcmp(dst.data(), src.data, src.len) != 0)) {
            dst.assign(src.data, src.data + src.len);
            params_changed = true;
        }
    };

    for (const auto &nalu : state->nalus_scratch) {
        if (state->codec_id == kCodecH264) {
            if (nalu.len < 1) {
                continue;
            }
            uint8_t nal_type = nalu.data[0] & 0x1F;
            if (nal_type == 7) {
                update_param(state->sps, nalu);
            } else if (nal_type == 8) {
                update_param(state->pps, nalu);
            } else if (nal_type >= 1 && nal_type <= 5) {
                state->vcl_scratch.push_back(nalu);
            }
        } else if (state->codec_id == kCodecH265) {
            if (nalu.len < 2) {
                continue;
            }
            uint8_t nal_type = (nalu.data[0] >> 1) & 0x3F;
            if (nal_type == 32) {
                update_param(state->vps, nalu);
            } else if (nal_type == 33) {
                update_param(state->sps, nalu);
            } else if (nal_type == 34) {
                update_param(state->pps, nalu);
            } else if (nal_type <= 31) {
                state->vcl_scratch.push_back(nalu);
            }
        }
    }

    bool has_all_params = (state->codec_id == kCodecH264)
        ? (!state->sps.empty() && !state->pps.empty())
        : (!state->vps.empty() && !state->sps.empty() && !state->pps.empty());

    if (has_all_params && (params_changed || !state->format_desc)) {
        OSStatus status = state->rebuild_format_description();
        if (status != noErr) {
            return (status < 0) ? static_cast<int32_t>(status) : -1;
        }
    }

    if (state->vcl_scratch.empty()) {
        return kDecodeNoOutput;
    }

    if (!state->format_desc) {
        return kDecodeNeedKeyframe;
    }

    auto has_keyframe_vcl = [state]() -> bool {
        for (const auto &nalu : state->vcl_scratch) {
            if (nalu.len == 0) {
                continue;
            }
            if (state->codec_id == kCodecH264) {
                uint8_t nal_type = nalu.data[0] & 0x1F;
                if (nal_type == 5) {
                    return true;
                }
            } else {
                uint8_t nal_type = (nalu.data[0] >> 1) & 0x3F;
                if (nal_type >= 16 && nal_type <= 21) {
                    return true;
                }
            }
        }
        return false;
    };

    const bool is_keyframe_au = has_keyframe_vcl();
    if (state->awaiting_keyframe && !is_keyframe_au) {
        return kDecodeNeedKeyframe;
    }

    if (!state->session) {
        OSStatus status = state->create_session();
        if (status != noErr) {
            return (status < 0) ? static_cast<int32_t>(status) : -1;
        }
    }

    // Pack VCL NALUs into 4-byte big-endian length-prefixed AVCC/HVCC format.
    size_t total_avcc_len = 0;
    for (const auto &nalu : state->vcl_scratch) {
        if (nalu.len > std::numeric_limits<uint32_t>::max() ||
            nalu.len > std::numeric_limits<size_t>::max() - 4 - total_avcc_len) {
            return -1;
        }
        total_avcc_len += 4 + nalu.len;
    }

    state->avcc_scratch.resize(total_avcc_len);
    size_t write_offset = 0;
    for (const auto &nalu : state->vcl_scratch) {
        uint32_t nlen = static_cast<uint32_t>(nalu.len);
        state->avcc_scratch[write_offset] = static_cast<uint8_t>((nlen >> 24) & 0xFF);
        state->avcc_scratch[write_offset + 1] = static_cast<uint8_t>((nlen >> 16) & 0xFF);
        state->avcc_scratch[write_offset + 2] = static_cast<uint8_t>((nlen >> 8) & 0xFF);
        state->avcc_scratch[write_offset + 3] = static_cast<uint8_t>(nlen & 0xFF);
        write_offset += 4;
        std::memcpy(state->avcc_scratch.data() + write_offset, nalu.data, nalu.len);
        write_offset += nalu.len;
    }

    CFRef<CMBlockBufferRef> block_buf;
    OSStatus status = CMBlockBufferCreateWithMemoryBlock(
        kCFAllocatorDefault,
        nullptr,
        total_avcc_len,
        kCFAllocatorDefault,
        nullptr,
        0,
        total_avcc_len,
        kCMBlockBufferAssureMemoryNowFlag,
        block_buf.put()
    );
    if (status != noErr || !block_buf) {
        return (status < 0) ? static_cast<int32_t>(status) : -1;
    }

    status = CMBlockBufferReplaceDataBytes(
        state->avcc_scratch.data(),
        block_buf.get(),
        0,
        total_avcc_len
    );
    if (status != noErr) {
        return (status < 0) ? static_cast<int32_t>(status) : -1;
    }

    CFRef<CMSampleBufferRef> sample_buf;
    size_t sample_size = total_avcc_len;
    status = CMSampleBufferCreateReady(
        kCFAllocatorDefault,
        block_buf.get(),
        state->format_desc.get(),
        1,
        0,
        nullptr,
        1,
        &sample_size,
        sample_buf.put()
    );
    if (status != noErr || !sample_buf) {
        return (status < 0) ? static_cast<int32_t>(status) : -1;
    }

    auto run_decode_once = [&](DecodeFrameOutput &out) -> OSStatus {
        VTDecodeInfoFlags info_flags = 0;
        OSStatus st = VTDecompressionSessionDecodeFrame(
            state->session.get(),
            sample_buf.get(),
            0,
            &out,
            &info_flags
        );
        if (st == noErr && (info_flags & kVTDecodeInfo_Asynchronous)) {
            OSStatus wait_status =
                VTDecompressionSessionWaitForAsynchronousFrames(state->session.get());
            if (wait_status != noErr) {
                st = wait_status;
            }
        }
        return (st != noErr) ? st : out.status;
    };

    DecodeFrameOutput frame_out{};
    OSStatus err = run_decode_once(frame_out);
    if (err == kVTInvalidSessionErr) {
        // macOS sleep/wake or GPU switch invalidates VT sessions; recover cleanly by
        // either retrying a keyframe once in-place or requesting a keyframe for P-frames.
        state->invalidate_session();
        if (!is_keyframe_au) {
            return kDecodeNeedKeyframe;
        }
        OSStatus recreate_status = state->create_session();
        if (recreate_status != noErr) {
            return (recreate_status < 0) ? static_cast<int32_t>(recreate_status) : -1;
        }
        if (frame_out.buffer != nullptr) {
            CVPixelBufferRelease(frame_out.buffer);
            frame_out.buffer = nullptr;
        }
        frame_out.status = noErr;
        err = run_decode_once(frame_out);
    }

    if (err != noErr) {
        if (err == kVTInvalidSessionErr || err == kVTVideoDecoderMalfunctionErr) {
            state->invalidate_session();
        }
        return (err < 0) ? static_cast<int32_t>(err) : -1;
    }

    if (frame_out.buffer == nullptr) {
        return kDecodeNoOutput;
    }

    if (state->pixel_format == kMacVtPixelFormatNv12_420v) {
        ensure_color_attachments(frame_out.buffer, state->format_desc.get());
    }

    state->awaiting_keyframe = false;

    if (out_width != nullptr) {
        *out_width = static_cast<uint32_t>(CVPixelBufferGetWidth(frame_out.buffer));
    }
    if (out_height != nullptr) {
        *out_height = static_cast<uint32_t>(CVPixelBufferGetHeight(frame_out.buffer));
    }
    if (out_pixel_buffer != nullptr) {
        *out_pixel_buffer = frame_out.buffer;
        frame_out.buffer = nullptr; // Transfer +1 retained ownership to caller.
    }
    return kDecodeGotFrame;
}

void MacVtDecoderInvalidateSession(void *handle) {
    if (handle == nullptr) {
        return;
    }
    auto *state = reinterpret_cast<MacVtDecoderState *>(handle);
    state->invalidate_session();
}

void MacVtDecoderDestroy(void *handle) {
    if (handle == nullptr) {
        return;
    }
    auto *state = reinterpret_cast<MacVtDecoderState *>(handle);
    delete state;
}

// D. Zero-Copy VideoToolbox Encoder
bool MacVtEncoderIsHardwareAvailable(int32_t codec_id) {
    static std::once_flag h264_once;
    static std::once_flag h265_once;
    static bool h264_available = false;
    static bool h265_available = false;

    if (codec_id == kCodecH264) {
        std::call_once(h264_once, []() { h264_available = probe_hw_encoder(kCodecH264); });
        return h264_available;
    }
    if (codec_id == kCodecH265) {
        std::call_once(h265_once, []() { h265_available = probe_hw_encoder(kCodecH265); });
        return h265_available;
    }
    return false;
}

void *MacVtEncoderCreate(
    int32_t codec_id,
    int32_t width,
    int32_t height,
    int32_t bitrate_kbps,
    int32_t fps,
    int32_t gop
) {
    if ((codec_id != kCodecH264 && codec_id != kCodecH265) ||
        width < 16 || height < 16 || (width % 2) != 0 || (height % 2) != 0) {
        return nullptr;
    }

    auto *enc = new (std::nothrow) MacVtEncoderState();
    if (enc == nullptr) {
        return nullptr;
    }
    enc->codec_id = codec_id;
    enc->width = width;
    enc->height = height;
    enc->bitrate_kbps = bitrate_kbps;
    enc->fps = fps;
    enc->gop = gop;

    if (!enc->recreate_session()) {
        delete enc;
        return nullptr;
    }
    return enc;
}

int32_t MacVtEncoderSetBitrate(void *handle, int32_t bitrate_kbps) {
    if (handle == nullptr) {
        return -1;
    }
    auto *enc = reinterpret_cast<MacVtEncoderState *>(handle);
    enc->bitrate_kbps = bitrate_kbps;
    if (!enc->session) {
        return 0;
    }
    OSStatus status = apply_encoder_bitrate(enc->session.get(), bitrate_kbps);
    return (status == noErr) ? 0 : ((status < 0) ? static_cast<int32_t>(status) : -1);
}

int32_t MacVtEncoderSetFps(void *handle, int32_t fps) {
    if (handle == nullptr) {
        return -1;
    }
    auto *enc = reinterpret_cast<MacVtEncoderState *>(handle);
    int32_t safe_fps = std::clamp(fps, 1, 240);
    enc->fps = safe_fps;
    if (!enc->session) {
        return 0;
    }
    OSStatus status = apply_encoder_fps(enc->session.get(), safe_fps);
    return (status == noErr) ? 0 : ((status < 0) ? static_cast<int32_t>(status) : -1);
}

int32_t MacVtEncoderSetAsyncPipelined(void *handle, bool enabled) {
    if (handle == nullptr) {
        return -1;
    }
    auto *enc = reinterpret_cast<MacVtEncoderState *>(handle);
    if (enabled) {
        if (enc->codec_id != kCodecH265 ||
            enc->width <= 0 || enc->height <= 0 ||
            enc->width > kPromotion120FpsMaxWidth ||
            enc->height > kPromotion120FpsMaxHeight ||
            static_cast<int64_t>(enc->width) * static_cast<int64_t>(enc->height) >
                kPromotion120FpsMaxPixels) {
            return -1;
        }
        enc->async_pipelined = true;
        return 0;
    }
    if (enc->has_in_flight) {
        (void)drain_pending_async(enc, nullptr, nullptr);
        // Discarding an already-encoded in-flight frame without emitting it would break
        // the decoder's DPB reference chain on subsequent P-frames; force a clean IDR next.
        enc->force_next_keyframe = true;
    }
    enc->async_pipelined = false;
    return 0;
}

int32_t MacVtEncoderFlushPending(
    void *handle,
    MacVtEncodedPacketCallback cb,
    void *cb_ctx
) {
    if (handle == nullptr || cb == nullptr) {
        return -1;
    }
    auto *enc = reinterpret_cast<MacVtEncoderState *>(handle);
    if (!enc->has_in_flight) {
        return 0;
    }
    return drain_pending_async(enc, cb, cb_ctx);
}

int32_t MacVtEncoderEncodeSurface(
    void *handle,
    void *iosurface_ref,
    int64_t pts_ms,
    bool force_keyframe,
    MacVtEncodedPacketCallback cb,
    void *cb_ctx
) {
    if (handle == nullptr || iosurface_ref == nullptr || cb == nullptr) {
        return -1;
    }
    auto *enc = reinterpret_cast<MacVtEncoderState *>(handle);
    auto surface = reinterpret_cast<IOSurfaceRef>(iosurface_ref);
    enc->last_surface.reset(surface);

    bool need_key = force_keyframe || enc->force_next_keyframe;
    if (enc->async_pipelined) {
        return encode_surface_async_impl(enc, surface, pts_ms, need_key, cb, cb_ctx);
    }
    int32_t rc = encode_surface_impl(enc, surface, pts_ms, need_key, cb, cb_ctx);
    if (rc > 0) {
        enc->force_next_keyframe = false;
    }
    return rc;
}

void MacVtEncoderForceKeyframe(void *handle) {
    if (handle == nullptr) {
        return;
    }
    auto *enc = reinterpret_cast<MacVtEncoderState *>(handle);
    enc->force_next_keyframe = true;
}

int32_t MacVtEncoderRepeatLast(
    void *handle,
    int64_t pts_ms,
    MacVtEncodedPacketCallback cb,
    void *cb_ctx
) {
    if (handle == nullptr || cb == nullptr) {
        return -1;
    }
    auto *enc = reinterpret_cast<MacVtEncoderState *>(handle);
    int32_t drained = 0;
    if (enc->has_in_flight) {
        bool recovered = false;
        int32_t drain_rc = drain_pending_async(enc, cb, cb_ctx, &recovered);
        if (drain_rc < 0 && !recovered) {
            return drain_rc;
        }
        if (drain_rc > 0) {
            drained = drain_rc;
        }
    }
    IOSurfaceRef surface = enc->last_surface.get();
    if (surface == nullptr) {
        return drained;
    }
    bool need_key = enc->force_next_keyframe;
    int32_t rc = encode_surface_impl(enc, surface, pts_ms, need_key, cb, cb_ctx);
    if (rc < 0) {
        return rc;
    }
    if (rc > 0) {
        enc->force_next_keyframe = false;
    }
    return drained + rc;
}

void MacVtEncoderDestroy(void *handle) {
    if (handle == nullptr) {
        return;
    }
    auto *enc = reinterpret_cast<MacVtEncoderState *>(handle);
    delete enc;
}

} // extern "C"

#import <TargetConditionals.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <limits>
#include <new>
#include <utility>
#include <vector>

namespace {

constexpr int32_t kCodecH264 = 1;
constexpr int32_t kCodecH265 = 2;

constexpr int32_t kMacVtPixelFormatBgra32 = 0;
constexpr int32_t kMacVtPixelFormatNv12_420v = 1;

constexpr int32_t kDecodeNoOutput = 0;
constexpr int32_t kDecodeGotFrame = 1;
constexpr int32_t kDecodeNeedKeyframe = 2;

// Equivalent to macOS Carbon `paramErr` (-50), which is absent from iOS SDK headers.
constexpr OSStatus kParamErr = -50;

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
            return kParamErr;
        }
        invalidate_session();

        @autoreleasepool {
            CFDictionaryRef decoder_spec_ref = nullptr;
#if TARGET_OS_OSX
            NSDictionary *decoder_spec = @{
                (__bridge NSString *)
                kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder : @YES,
                (__bridge NSString *)
                kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder : @YES,
            };
            decoder_spec_ref = (__bridge CFDictionaryRef)decoder_spec;
#endif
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
                decoder_spec_ref,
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
        OSStatus status = kParamErr;
        if (codec_id == kCodecH264) {
            if (sps.empty() || pps.empty()) {
                return kParamErr;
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
                return kParamErr;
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

typedef bool (*VibeAppleZeroCopySetFrameFn)(uint64_t handle_id, void *cv_pixel_buffer);

std::atomic<VibeAppleZeroCopySetFrameFn> g_zerocopy_texture_cb{nullptr};

} // namespace

extern "C" {

// A. Apple Metal Texture Callback Bridge (forwarded from #[no_mangle] Rust exports so the
//    public `vibe_macos_*` / `vibe_ios_*` symbols are always preserved).
void MacVtZeroCopyRegisterTextureCb(VibeAppleZeroCopySetFrameFn cb) {
    g_zerocopy_texture_cb.store(cb, std::memory_order_release);
}

bool MacVtZeroCopyHasTextureCb(void) {
    return g_zerocopy_texture_cb.load(std::memory_order_acquire) != nullptr;
}

bool MacVtZeroCopySetTextureFrame(uint64_t handle_id, void *cv_pixel_buffer) {
    if (handle_id == 0 || cv_pixel_buffer == nullptr) {
        return false;
    }
    VibeAppleZeroCopySetFrameFn cb = g_zerocopy_texture_cb.load(std::memory_order_acquire);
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
        // Sleep/wake or background transition invalidates VT sessions; recover cleanly by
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

} // extern "C"

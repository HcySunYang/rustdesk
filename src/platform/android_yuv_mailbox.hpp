#pragma once

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <limits>
#include <mutex>
#include <utility>
#include <vector>

namespace viberemote {

// Hard safety cap (~8K UHD 7680x4320 = 33.1M pixels) preventing malformed dims
// from triggering excessive staging allocation.
constexpr uint32_t kAndroidYuvMaxDimension = 8192;
constexpr uint64_t kAndroidYuvMaxPixels = 64ull * 1024ull * 1024ull;

// Tightly packed planar Y/U/V staging frame (row padding stripped by producer).
struct VibeAndroidYuvSlot {
    std::vector<uint8_t> y;
    std::vector<uint8_t> u;
    std::vector<uint8_t> v;
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t chroma_width = 0;
    uint32_t chroma_height = 0;
    uint32_t ycbcr_matrix = 1; // 0: BT.709, 1: BT.601, 2: BT.2020
    uint32_t gamut_mode = 1;   // 0: Display P3 passthrough, 1: sRGB/709 -> P3, 2: BT.2020 -> P3
    bool full_range = false;
    bool is_i444 = false;
    uint64_t frame_seq = 0;
};

// Triple-buffered wait-minimal mailbox staging for VP9 I444 / I420 planar frames.
//
// Ownership invariant (zero UAF, zero data race):
//   - Producer (Rust decode thread) exclusively mutates `slots_[writer_idx_]` while
//     `vpx_image_t` is alive, copying tightly (removing stride padding) OUTSIDE any lock.
//   - Producer then holds `swap_mutex_` ONLY to swap `writer_idx_ <-> ready_idx_`.
//   - Consumer (GLES 3.0 render thread) holds `swap_mutex_` ONLY to swap
//     `reader_idx_ <-> ready_idx_`, then reads `slots_[reader_idx_]` lock-free
//     during dual-PBO DMA upload.
//   - Always keeps the newest frame (zero queue buildup latency).
class VibeAndroidYuvMailbox {
public:
    VibeAndroidYuvMailbox() = default;
    VibeAndroidYuvMailbox(const VibeAndroidYuvMailbox&) = delete;
    VibeAndroidYuvMailbox& operator=(const VibeAndroidYuvMailbox&) = delete;

    // Copies planar Y/U/V tightly into `writer_slot` while caller's source planes
    // remain valid, then atomically publishes it to `ready_slot`.
    bool publish(
        const uint8_t* y_ptr,
        uint32_t y_stride,
        const uint8_t* u_ptr,
        uint32_t u_stride,
        const uint8_t* v_ptr,
        uint32_t v_stride,
        uint32_t width,
        uint32_t height,
        uint32_t chroma_width,
        uint32_t chroma_height,
        uint32_t ycbcr_matrix,
        uint32_t gamut_mode,
        bool full_range,
        bool is_i444
    ) {
        if (!y_ptr || !u_ptr || !v_ptr) {
            return false;
        }
        if (width == 0 || height == 0 || chroma_width == 0 || chroma_height == 0) {
            return false;
        }
        if (width > kAndroidYuvMaxDimension || height > kAndroidYuvMaxDimension ||
            chroma_width > width || chroma_height > height) {
            return false;
        }
        if (y_stride < width || u_stride < chroma_width || v_stride < chroma_width) {
            return false;
        }
        const uint64_t luma_bytes = static_cast<uint64_t>(width) * static_cast<uint64_t>(height);
        const uint64_t chroma_bytes =
            static_cast<uint64_t>(chroma_width) * static_cast<uint64_t>(chroma_height);
        if (luma_bytes > kAndroidYuvMaxPixels || chroma_bytes > kAndroidYuvMaxPixels) {
            return false;
        }

        // Single producer thread owns `writer_idx_` without holding `swap_mutex_`.
        // Protect producer re-entrancy with `writer_mutex_` in case decoder resets
        // overlap transiently across threads.
        std::lock_guard<std::mutex> writer_guard(writer_mutex_);

        int idx = 0;
        {
            std::lock_guard<std::mutex> lock(swap_mutex_);
            idx = writer_idx_;
        }

        VibeAndroidYuvSlot& slot = slots_[idx];
        copyPlaneTight(slot.y, y_ptr, width, height, y_stride);
        copyPlaneTight(slot.u, u_ptr, chroma_width, chroma_height, u_stride);
        copyPlaneTight(slot.v, v_ptr, chroma_width, chroma_height, v_stride);

        slot.width = width;
        slot.height = height;
        slot.chroma_width = chroma_width;
        slot.chroma_height = chroma_height;
        slot.ycbcr_matrix = ycbcr_matrix;
        slot.gamut_mode = gamut_mode;
        slot.full_range = full_range;
        slot.is_i444 = is_i444;

        {
            std::lock_guard<std::mutex> lock(swap_mutex_);
            slot.frame_seq = next_seq_++;
            std::swap(writer_idx_, ready_idx_);
            has_ready_ = true;
        }
        return true;
    }

    // Swaps `reader_idx_ <-> ready_idx_` if a new frame is available and returns
    // a pointer to the consumer-owned slot. Returns nullptr if no new frame arrived.
    // Must be called strictly from the single GL consumer thread.
    const VibeAndroidYuvSlot* acquireLatest() {
        std::lock_guard<std::mutex> lock(swap_mutex_);
        if (!has_ready_) {
            return nullptr;
        }
        std::swap(reader_idx_, ready_idx_);
        has_ready_ = false;
        has_reader_frame_ = true;
        return &slots_[reader_idx_];
    }

    // Returns the consumer's current slot for redrawing on layout/shader updates.
    // Must be called strictly from the single GL consumer thread.
    const VibeAndroidYuvSlot* currentReaderSlot() const {
        return has_reader_frame_ ? &slots_[reader_idx_] : nullptr;
    }

    bool hasPendingFrame() const {
        std::lock_guard<std::mutex> lock(swap_mutex_);
        return has_ready_;
    }

    void reset() {
        std::lock_guard<std::mutex> writer_guard(writer_mutex_);
        std::lock_guard<std::mutex> lock(swap_mutex_);
        has_ready_ = false;
        has_reader_frame_ = false;
    }

private:
    static void copyPlaneTight(
        std::vector<uint8_t>& dst,
        const uint8_t* src,
        uint32_t row_bytes,
        uint32_t rows,
        uint32_t src_stride
    ) {
        const size_t total = static_cast<size_t>(row_bytes) * static_cast<size_t>(rows);
        if (dst.size() != total) {
            dst.resize(total);
        }
        if (src_stride == row_bytes) {
            std::memcpy(dst.data(), src, total);
        } else {
            uint8_t* out = dst.data();
            for (uint32_t r = 0; r < rows; ++r) {
                std::memcpy(out, src + static_cast<size_t>(r) * src_stride, row_bytes);
                out += row_bytes;
            }
        }
    }

    VibeAndroidYuvSlot slots_[3];
    std::mutex writer_mutex_;
    mutable std::mutex swap_mutex_;
    int writer_idx_ = 0;
    int ready_idx_ = 1;
    int reader_idx_ = 2;
    bool has_ready_ = false;
    bool has_reader_frame_ = false;
    uint64_t next_seq_ = 1;
};

} // namespace viberemote

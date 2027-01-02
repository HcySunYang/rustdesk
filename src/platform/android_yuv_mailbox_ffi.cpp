#include "android_yuv_mailbox.hpp"

#include <cstdint>

struct VibeMailboxSlotView {
    const uint8_t* y_ptr;
    uint32_t y_len;
    const uint8_t* u_ptr;
    uint32_t u_len;
    const uint8_t* v_ptr;
    uint32_t v_len;
    uint32_t width;
    uint32_t height;
    uint32_t chroma_width;
    uint32_t chroma_height;
    uint32_t ycbcr_matrix;
    uint32_t gamut_mode;
    bool full_range;
    bool is_i444;
    uint64_t frame_seq;
};

namespace {

bool fillView(const viberemote::VibeAndroidYuvSlot* slot, VibeMailboxSlotView* out) {
    if (!slot || !out) {
        return false;
    }
    out->y_ptr = slot->y.data();
    out->y_len = static_cast<uint32_t>(slot->y.size());
    out->u_ptr = slot->u.data();
    out->u_len = static_cast<uint32_t>(slot->u.size());
    out->v_ptr = slot->v.data();
    out->v_len = static_cast<uint32_t>(slot->v.size());
    out->width = slot->width;
    out->height = slot->height;
    out->chroma_width = slot->chroma_width;
    out->chroma_height = slot->chroma_height;
    out->ycbcr_matrix = slot->ycbcr_matrix;
    out->gamut_mode = slot->gamut_mode;
    out->full_range = slot->full_range;
    out->is_i444 = slot->is_i444;
    out->frame_seq = slot->frame_seq;
    return true;
}

} // namespace

extern "C" {

void* vibe_test_mailbox_new() {
    return new viberemote::VibeAndroidYuvMailbox();
}

void vibe_test_mailbox_free(void* handle) {
    delete static_cast<viberemote::VibeAndroidYuvMailbox*>(handle);
}

bool vibe_test_mailbox_publish(
    void* handle,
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
    auto* mb = static_cast<viberemote::VibeAndroidYuvMailbox*>(handle);
    if (!mb) return false;
    return mb->publish(
        y_ptr, y_stride,
        u_ptr, u_stride,
        v_ptr, v_stride,
        width, height,
        chroma_width, chroma_height,
        ycbcr_matrix, gamut_mode,
        full_range, is_i444
    );
}

bool vibe_test_mailbox_acquire_latest(void* handle, VibeMailboxSlotView* out) {
    auto* mb = static_cast<viberemote::VibeAndroidYuvMailbox*>(handle);
    if (!mb) return false;
    return fillView(mb->acquireLatest(), out);
}

bool vibe_test_mailbox_current_reader(void* handle, VibeMailboxSlotView* out) {
    auto* mb = static_cast<viberemote::VibeAndroidYuvMailbox*>(handle);
    if (!mb) return false;
    return fillView(mb->currentReaderSlot(), out);
}

bool vibe_test_mailbox_has_pending(void* handle) {
    auto* mb = static_cast<viberemote::VibeAndroidYuvMailbox*>(handle);
    return mb ? mb->hasPendingFrame() : false;
}

void vibe_test_mailbox_reset(void* handle) {
    auto* mb = static_cast<viberemote::VibeAndroidYuvMailbox*>(handle);
    if (mb) mb->reset();
}

} // extern "C"

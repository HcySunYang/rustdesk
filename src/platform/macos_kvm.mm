// Native macOS CGEventTap engine for VibeRemote Input Share (Software KVM).
// Uses public CoreGraphics / ApplicationServices APIs plus runtime-resolved
// SetsCursorInBackground so macOS honors background cursor hide/disassociation.
// Hot-path callback and MacKvmEmergencyRestoreSilent are strictly lock-free,
// non-blocking, zero-allocation, zero-ObjC, and zero-logging.

#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <pthread.h>
#import <time.h>

#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <memory>
#include <mutex>
#include <thread>

// Matches libs/enigo/src/macos/macos_impl.rs and src/platform/macos.mm.
static constexpr int64_t kEnigoInputExtraValue = 100;
static constexpr uint16_t kMacVkEscape = 53;
static constexpr uint64_t kTripleEscWindowNs = 600ULL * 1000ULL * 1000ULL;
static constexpr uint64_t kTapDisableWindowNs = 2000ULL * 1000ULL * 1000ULL;
static constexpr uint64_t kDriftRehideIntervalNs = 100ULL * 1000ULL * 1000ULL;
static constexpr int kTapDisableThreshold = 3;
static constexpr double kParkDriftTolerancePx = 1.5;
static constexpr int32_t kLargeWarpDeltaThresholdPx = 64;
static constexpr int32_t kWarpCompBudget = 5;

static constexpr uint64_t kHardEscapeRequiredFlags =
    kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand;
static constexpr uint64_t kRelevantModifierFlags =
    kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand |
    kCGEventFlagMaskShift;

// CoreGraphics scroll phase fields (public enum values since macOS 10.7).
static constexpr CGEventField kScrollPhaseField = static_cast<CGEventField>(99);
static constexpr CGEventField kMomentumPhaseField = static_cast<CGEventField>(123);

enum MacKvmEventKind : uint32_t {
    MAC_KVM_EVENT_MOUSE_MOVE = 1,
    MAC_KVM_EVENT_MOUSE_DOWN = 2,
    MAC_KVM_EVENT_MOUSE_UP = 3,
    MAC_KVM_EVENT_SCROLL_WHEEL = 4,
    MAC_KVM_EVENT_KEY_DOWN = 5,
    MAC_KVM_EVENT_KEY_UP = 6,
    MAC_KVM_EVENT_FLAGS_CHANGED = 7,
    MAC_KVM_EVENT_HARD_ESCAPE = 8,
    MAC_KVM_EVENT_TOGGLE_HOTKEY = 9,
    MAC_KVM_EVENT_TAP_DISABLED_FALLBACK = 10,
    MAC_KVM_EVENT_DISPLAYS_RECONFIGURED = 11,
    MAC_KVM_EVENT_LOCAL_LEFT_DOWN = 12,
    MAC_KVM_EVENT_LOCAL_LEFT_UP = 13,
    MAC_KVM_EVENT_LOCAL_LEFT_DRAG = 14,
};

struct MacKvmEvent {
    uint32_t kind;
    int32_t x;
    int32_t y;
    int32_t dx;
    int32_t dy;
    int32_t button_number;
    int32_t scroll_delta_x;
    int32_t scroll_delta_y;
    uint32_t scroll_is_continuous;
    uint32_t scroll_phase;
    uint32_t momentum_phase;
    uint16_t keycode;
    uint8_t is_autorepeat;
    uint8_t _pad;
    uint64_t flags;
};

typedef void (*MacKvmEventCallback)(const MacKvmEvent *event, void *user_ctx);
typedef void (*MacKvmDisplayCallback)(void *user_ctx);

namespace {

// Mode: 0 = ActiveLocal (pass-through), 1 = ActiveRemote (intercept & consume).
std::atomic<int32_t> g_mode{0};
// Strictly balances CGDisplayHideCursor / CGDisplayShowCursor.
std::atomic<bool> g_cursor_hidden{false};
std::atomic<CFMachPortRef> g_event_tap{nullptr};
std::atomic<CFRunLoopRef> g_run_loop{nullptr};

// Lock-free park anchor and warp-delta compensation state for ActiveRemote.
std::atomic<bool> g_has_park{false};
std::atomic<double> g_park_x{0.0};
std::atomic<double> g_park_y{0.0};
std::atomic<int32_t> g_pending_warp_dx{0};
std::atomic<int32_t> g_pending_warp_dy{0};
std::atomic<int32_t> g_pending_warp_budget{0};

std::atomic<bool> g_toggle_enabled{false};
std::atomic<uint16_t> g_toggle_keycode{0};
std::atomic<uint64_t> g_toggle_flags_mask{0};
std::atomic<bool> g_drag_drop_enabled{true};

std::atomic<MacKvmEventCallback> g_event_cb{nullptr};
std::atomic<MacKvmDisplayCallback> g_display_cb{nullptr};
std::atomic<void *> g_user_ctx{nullptr};

constexpr uint16_t kNoSuppressedKeycode = 0xFFFFu;

// Single-threaded state owned exclusively by the dedicated CFRunLoop thread.
uint64_t g_esc_timestamps_ns[2] = {0, 0};
int g_esc_count = 0;

uint64_t g_tap_disable_timestamps_ns[kTapDisableThreshold] = {0, 0, 0};
int g_tap_disable_count = 0;
uint64_t g_last_rehide_ns = 0;

// Lock-free modifier & toggle-key suppression state (mutated on CFRunLoop thread and
// reset atomically on RestoreCursorToLocalInline / start / stop).
std::atomic<uint16_t> g_suppressed_toggle_keycode{kNoSuppressedKeycode};
std::atomic<uint64_t> g_local_down_mods{0};

// Lifecycle synchronization (ONLY used by MacKvmTapStart / MacKvmTapStop,
// NEVER touched inside the CGEventTap callback or MacKvmEmergencyRestoreSilent).
std::mutex g_lifecycle_mutex;
std::thread g_tap_thread;
bool g_display_cb_registered = false;

inline uint64_t MonotonicNowNs() {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

// Allows macOS WindowServer to honor CGDisplayHideCursor and
// CGAssociateMouseAndMouseCursorPosition(false) while VibeRemote is in the background
// (the normal state when sliding out of an IDE or browser). Resolved via dlsym to avoid
// any link-time dependency; NEVER called inside KvmEventTapCallback or atexit.
void EnableBackgroundCursorControl() {
    using CgsDefaultConnFn = uint32_t (*)();
    using CgsSetConnPropFn = CGError (*)(uint32_t, uint32_t, CFStringRef, CFTypeRef);
    static CgsDefaultConnFn fn_conn = nullptr;
    static CgsSetConnPropFn fn_set_prop = nullptr;
    static std::once_flag once;
    std::call_once(once, []() {
        fn_conn = reinterpret_cast<CgsDefaultConnFn>(
            dlsym(RTLD_DEFAULT, "_CGSDefaultConnection"));
        if (fn_conn == nullptr) {
            fn_conn = reinterpret_cast<CgsDefaultConnFn>(
                dlsym(RTLD_DEFAULT, "CGSMainConnectionID"));
        }
        fn_set_prop = reinterpret_cast<CgsSetConnPropFn>(
            dlsym(RTLD_DEFAULT, "CGSSetConnectionProperty"));
    });
    if (fn_conn != nullptr && fn_set_prop != nullptr) {
        const uint32_t cid = fn_conn();
        fn_set_prop(cid, cid, CFSTR("SetsCursorInBackground"), kCFBooleanTrue);
    }
}

inline void EmitEvent(const MacKvmEvent &ev) {
    MacKvmEventCallback cb = g_event_cb.load(std::memory_order_acquire);
    if (cb != nullptr) {
        cb(&ev, g_user_ctx.load(std::memory_order_acquire));
    }
}

inline void RestoreCursorToLocalInline() {
    g_mode.store(0, std::memory_order_seq_cst);
    g_has_park.store(false, std::memory_order_release);
    g_pending_warp_budget.store(0, std::memory_order_release);
    g_local_down_mods.store(0, std::memory_order_relaxed);
    g_suppressed_toggle_keycode.store(kNoSuppressedKeycode, std::memory_order_relaxed);
    CGAssociateMouseAndMouseCursorPosition(true);
    if (g_cursor_hidden.exchange(false, std::memory_order_seq_cst)) {
        CGDisplayShowCursor(CGMainDisplayID());
    }
}

inline bool IsForbiddenToggleHotkey(uint16_t keycode, uint64_t flags_mask) {
    if (keycode != kMacVkEscape) {
        return false;
    }
    const uint64_t relevant = flags_mask & kRelevantModifierFlags;
    if (relevant == 0) {
        // Bare Esc is reserved for triple-Esc hard escape.
        return true;
    }
    if ((relevant & kHardEscapeRequiredFlags) == kHardEscapeRequiredFlags) {
        // Ctrl+Opt+Cmd+Esc is reserved for hard escape.
        return true;
    }
    return false;
}

inline bool RecordTapDisableAndCheckFallback(bool reenabled_ok) {
    if (!reenabled_ok) {
        g_tap_disable_count = 0;
        return true;
    }
    const uint64_t now = MonotonicNowNs();
    // Prune timestamps outside the 2s rolling window.
    int kept = 0;
    for (int i = 0; i < g_tap_disable_count; ++i) {
        if (now >= g_tap_disable_timestamps_ns[i] &&
            (now - g_tap_disable_timestamps_ns[i]) <= kTapDisableWindowNs) {
            g_tap_disable_timestamps_ns[kept++] = g_tap_disable_timestamps_ns[i];
        }
    }
    if (kept < kTapDisableThreshold) {
        g_tap_disable_timestamps_ns[kept++] = now;
    }
    g_tap_disable_count = kept;
    if (g_tap_disable_count >= kTapDisableThreshold) {
        g_tap_disable_count = 0;
        return true;
    }
    return false;
}

inline bool CheckTripleEsc(uint64_t now_ns) {
    if (g_esc_count == 2) {
        if (now_ns >= g_esc_timestamps_ns[0] &&
            (now_ns - g_esc_timestamps_ns[0]) <= kTripleEscWindowNs) {
            g_esc_count = 0;
            return true;
        }
        g_esc_timestamps_ns[0] = g_esc_timestamps_ns[1];
        g_esc_timestamps_ns[1] = now_ns;
        return false;
    }
    g_esc_timestamps_ns[g_esc_count++] = now_ns;
    return false;
}

inline int32_t ClampFloorCoord(double v) {
    if (!std::isfinite(v)) {
        return 0;
    }
    const double f = std::floor(v);
    if (f > static_cast<double>(INT32_MAX)) {
        return INT32_MAX;
    }
    if (f < static_cast<double>(INT32_MIN)) {
        return INT32_MIN;
    }
    return static_cast<int32_t>(f);
}

inline int32_t ClampI64ToI32(int64_t v) {
    if (v > INT32_MAX) {
        return INT32_MAX;
    }
    if (v < INT32_MIN) {
        return INT32_MIN;
    }
    return static_cast<int32_t>(v);
}

void KvmDisplayReconfigCallback(
    CGDirectDisplayID /*display*/,
    CGDisplayChangeSummaryFlags flags,
    void * /*userInfo*/) {
    // Skip begin-configuration notifications; only react once reconfiguration completes.
    if ((flags & kCGDisplayBeginConfigurationFlag) != 0) {
        return;
    }
    MacKvmDisplayCallback disp_cb = g_display_cb.load(std::memory_order_acquire);
    if (disp_cb != nullptr) {
        disp_cb(g_user_ctx.load(std::memory_order_acquire));
        return;
    }
    MacKvmEvent ev{};
    ev.kind = MAC_KVM_EVENT_DISPLAYS_RECONFIGURED;
    EmitEvent(ev);
}

CGEventRef KvmEventTapCallback(
    CGEventTapProxy /*proxy*/,
    CGEventType type,
    CGEventRef event,
    void * /*refcon*/) {
    // P0 Layer 3: Handle tap disabled by macOS timeout or user input.
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        CFMachPortRef tap = g_event_tap.load(std::memory_order_acquire);
        bool reenabled = false;
        if (tap != nullptr) {
            CGEventTapEnable(tap, true);
            reenabled = CGEventTapIsEnabled(tap);
        }
        if (RecordTapDisableAndCheckFallback(reenabled)) {
            if (g_mode.load(std::memory_order_acquire) != 0 ||
                g_cursor_hidden.load(std::memory_order_acquire)) {
                RestoreCursorToLocalInline();
            }
            MacKvmEvent ev{};
            ev.kind = MAC_KVM_EVENT_TAP_DISABLED_FALLBACK;
            EmitEvent(ev);
        }
        return event;
    }

    if (event == nullptr) {
        return event;
    }

    // Ignore events synthesized by VibeRemote / enigo to prevent feedback loops.
    if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == kEnigoInputExtraValue) {
        return event;
    }

    // P0 Layer 1: Hard local escape at VERY TOP of callback (O(1), lock-free).
    // Triggers on Ctrl+Opt+Cmd+Esc OR 3x bare Esc within 600ms (non-autorepeat).
    if (type == kCGEventKeyDown) {
        const uint16_t keycode =
            static_cast<uint16_t>(CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode));
        const bool is_autorepeat =
            CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0;
        const uint64_t flags = static_cast<uint64_t>(CGEventGetFlags(event));

        if (!is_autorepeat) {
            if (keycode == kMacVkEscape) {
                const bool combo_escape =
                    (flags & kHardEscapeRequiredFlags) == kHardEscapeRequiredFlags;
                const bool bare_esc = (flags & kRelevantModifierFlags) == 0;
                const bool triple_escape = bare_esc && CheckTripleEsc(MonotonicNowNs());
                if (combo_escape) {
                    g_esc_count = 0;
                }
                if (combo_escape || triple_escape) {
                    if (g_mode.load(std::memory_order_acquire) == 1) {
                        // Immediately recover local cursor BEFORE notifying Rust so even a
                        // stalled consumer or wedged peer can never lock out the local Mac.
                        RestoreCursorToLocalInline();
                        MacKvmEvent ev{};
                        ev.kind = MAC_KVM_EVENT_HARD_ESCAPE;
                        ev.keycode = keycode;
                        ev.flags = flags;
                        EmitEvent(ev);
                    }
                    return event;
                }
            } else {
                // Any non-Esc keypress breaks a triple-Esc sequence.
                g_esc_count = 0;
            }
        }

        // Custom toggle hotkey check (active in both ActiveLocal and ActiveRemote).
        // Evaluated outside `!is_autorepeat` so holding the toggle hotkey past OS repeat delay
        // suppresses repeats instead of leaking keydowns into the remote or local app.
        if (g_toggle_enabled.load(std::memory_order_acquire)) {
            const uint16_t tk = g_toggle_keycode.load(std::memory_order_relaxed);
            const uint64_t tm = g_toggle_flags_mask.load(std::memory_order_relaxed);
            const uint64_t relevant = flags & kRelevantModifierFlags;
            if (keycode == tk && relevant == tm) {
                if (!is_autorepeat) {
                    g_suppressed_toggle_keycode.store(keycode, std::memory_order_relaxed);
                    MacKvmEvent ev{};
                    ev.kind = MAC_KVM_EVENT_TOGGLE_HOTKEY;
                    ev.keycode = keycode;
                    ev.flags = flags;
                    EmitEvent(ev);
                }
                return nullptr;
            }
        }

        // If user released the toggle hotkey's modifiers before releasing the main key and
        // OS key-repeat fires for that suppressed key, keep swallowing repeats until KeyUp.
        if (is_autorepeat &&
            keycode == g_suppressed_toggle_keycode.load(std::memory_order_relaxed)) {
            return nullptr;
        }
    } else if (type == kCGEventKeyUp) {
        const uint16_t keycode =
            static_cast<uint16_t>(CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode));
        if (keycode == g_suppressed_toggle_keycode.load(std::memory_order_relaxed)) {
            g_suppressed_toggle_keycode.store(kNoSuppressedKeycode, std::memory_order_relaxed);
            return nullptr;
        }
    }

    const int32_t mode = g_mode.load(std::memory_order_acquire);

    if (mode == 0) {
        // ActiveLocal: zero interference with local input; always pass events through untouched.
        if (type == kCGEventMouseMoved) {
            const CGPoint loc = CGEventGetLocation(event);
            MacKvmEvent ev{};
            ev.kind = MAC_KVM_EVENT_MOUSE_MOVE;
            ev.x = ClampFloorCoord(loc.x);
            ev.y = ClampFloorCoord(loc.y);
            ev.dx = ClampI64ToI32(CGEventGetIntegerValueField(event, kCGMouseEventDeltaX));
            ev.dy = ClampI64ToI32(CGEventGetIntegerValueField(event, kCGMouseEventDeltaY));
            EmitEvent(ev);
        } else if (type == kCGEventLeftMouseDown) {
            MacKvmEvent ev{};
            ev.kind = MAC_KVM_EVENT_LOCAL_LEFT_DOWN;
            EmitEvent(ev);
        } else if (type == kCGEventLeftMouseUp) {
            MacKvmEvent ev{};
            ev.kind = MAC_KVM_EVENT_LOCAL_LEFT_UP;
            EmitEvent(ev);
        } else if (type == kCGEventLeftMouseDragged &&
                   g_drag_drop_enabled.load(std::memory_order_acquire)) {
            const CGPoint loc = CGEventGetLocation(event);
            MacKvmEvent ev{};
            ev.kind = MAC_KVM_EVENT_LOCAL_LEFT_DRAG;
            ev.x = ClampFloorCoord(loc.x);
            ev.y = ClampFloorCoord(loc.y);
            ev.dx = ClampI64ToI32(CGEventGetIntegerValueField(event, kCGMouseEventDeltaX));
            ev.dy = ClampI64ToI32(CGEventGetIntegerValueField(event, kCGMouseEventDeltaY));
            EmitEvent(ev);
        } else if (type == kCGEventFlagsChanged) {
            const uint64_t cur_mods =
                static_cast<uint64_t>(CGEventGetFlags(event)) & kRelevantModifierFlags;
            g_local_down_mods.store(cur_mods, std::memory_order_relaxed);
        }
        return event;
    }

    // ActiveRemote: if a modifier that was pressed locally (e.g. while pressing a modified
    // toggle hotkey or crossing the edge with a modifier held) is now being released, pass
    // the FlagsChanged release through to macOS so local apps never get stuck modifiers,
    // and do not forward an orphan modifier-up to the remote Mac.
    if (type == kCGEventFlagsChanged) {
        const uint64_t local_mods = g_local_down_mods.load(std::memory_order_relaxed);
        if (local_mods != 0) {
            const uint64_t cur_mods =
                static_cast<uint64_t>(CGEventGetFlags(event)) & kRelevantModifierFlags;
            if ((cur_mods & local_mods) != local_mods) {
                g_local_down_mods.store(local_mods & cur_mods, std::memory_order_relaxed);
                return event;
            }
        }
    }

    // ActiveRemote: translate and suppress local delivery.
    MacKvmEvent ev{};
    bool should_emit = true;

    switch (type) {
        case kCGEventMouseMoved:
        case kCGEventLeftMouseDragged:
        case kCGEventRightMouseDragged:
        case kCGEventOtherMouseDragged: {
            const CGPoint loc = CGEventGetLocation(event);
            ev.kind = MAC_KVM_EVENT_MOUSE_MOVE;
            ev.x = ClampFloorCoord(loc.x);
            ev.y = ClampFloorCoord(loc.y);
            int32_t raw_dx =
                ClampI64ToI32(CGEventGetIntegerValueField(event, kCGMouseEventDeltaX));
            int32_t raw_dy =
                ClampI64ToI32(CGEventGetIntegerValueField(event, kCGMouseEventDeltaY));

            const int32_t warp_budget = g_pending_warp_budget.load(std::memory_order_acquire);
            if (warp_budget > 0) {
                const int32_t wdx = g_pending_warp_dx.load(std::memory_order_relaxed);
                const int32_t wdy = g_pending_warp_dy.load(std::memory_order_relaxed);
                const int64_t warp_mag =
                    std::llabs(static_cast<int64_t>(wdx)) +
                    std::llabs(static_cast<int64_t>(wdy));
                const int64_t adj_dx = static_cast<int64_t>(raw_dx) - static_cast<int64_t>(wdx);
                const int64_t adj_dy = static_cast<int64_t>(raw_dy) - static_cast<int64_t>(wdy);
                const int64_t adj_mag = std::llabs(adj_dx) + std::llabs(adj_dy);
                const int64_t raw_mag =
                    std::llabs(static_cast<int64_t>(raw_dx)) +
                    std::llabs(static_cast<int64_t>(raw_dy));
                if (warp_mag >= kLargeWarpDeltaThresholdPx &&
                    raw_mag >= (warp_mag / 2) &&
                    adj_mag < (warp_mag / 2)) {
                    raw_dx = ClampI64ToI32(adj_dx);
                    raw_dy = ClampI64ToI32(adj_dy);
                    g_pending_warp_budget.store(0, std::memory_order_release);
                } else {
                    g_pending_warp_budget.store(warp_budget - 1, std::memory_order_release);
                }
            }

            // Self-healing cursor pin: if WindowServer, Dock, Menu Bar, or another
            // foreground app broke mouse-cursor disassociation while in ActiveRemote,
            // re-pin the local cursor back to the park anchor and re-disassociate.
            if (g_has_park.load(std::memory_order_acquire) &&
                g_mode.load(std::memory_order_seq_cst) == 1) {
                const double px = g_park_x.load(std::memory_order_relaxed);
                const double py = g_park_y.load(std::memory_order_relaxed);
                if (std::fabs(loc.x - px) > kParkDriftTolerancePx ||
                    std::fabs(loc.y - py) > kParkDriftTolerancePx) {
                    const int32_t pin_dx = ClampI64ToI32(
                        static_cast<int64_t>(std::llround(px - loc.x)));
                    const int32_t pin_dy = ClampI64ToI32(
                        static_cast<int64_t>(std::llround(py - loc.y)));
                    CGWarpMouseCursorPosition(CGPointMake(px, py));
                    CGAssociateMouseAndMouseCursorPosition(false);
                    if (g_mode.load(std::memory_order_seq_cst) != 1) {
                        CGAssociateMouseAndMouseCursorPosition(true);
                    } else {
                        const int64_t pin_mag =
                            std::llabs(static_cast<int64_t>(pin_dx)) +
                            std::llabs(static_cast<int64_t>(pin_dy));
                        if (pin_mag >= kLargeWarpDeltaThresholdPx) {
                            g_pending_warp_dx.store(pin_dx, std::memory_order_relaxed);
                            g_pending_warp_dy.store(pin_dy, std::memory_order_relaxed);
                            g_pending_warp_budget.store(kWarpCompBudget, std::memory_order_release);
                        }
                        const uint64_t now_ns = MonotonicNowNs();
                        if ((now_ns - g_last_rehide_ns) >= kDriftRehideIntervalNs &&
                            g_cursor_hidden.exchange(false, std::memory_order_seq_cst)) {
                            g_last_rehide_ns = now_ns;
                            const CGDirectDisplayID main_id = CGMainDisplayID();
                            CGDisplayShowCursor(main_id);
                            if (g_mode.load(std::memory_order_seq_cst) == 1) {
                                CGDisplayHideCursor(main_id);
                                g_cursor_hidden.store(true, std::memory_order_seq_cst);
                                if (g_mode.load(std::memory_order_seq_cst) != 1 &&
                                    g_cursor_hidden.exchange(false, std::memory_order_seq_cst)) {
                                    CGDisplayShowCursor(main_id);
                                }
                            }
                        }
                    }
                }
            }

            ev.dx = raw_dx;
            ev.dy = raw_dy;
            should_emit = (ev.dx != 0 || ev.dy != 0);
            break;
        }
        case kCGEventLeftMouseDown:
            ev.kind = MAC_KVM_EVENT_MOUSE_DOWN;
            ev.button_number = 0;
            ev.flags = static_cast<uint64_t>(CGEventGetFlags(event));
            break;
        case kCGEventLeftMouseUp:
            ev.kind = MAC_KVM_EVENT_MOUSE_UP;
            ev.button_number = 0;
            ev.flags = static_cast<uint64_t>(CGEventGetFlags(event));
            break;
        case kCGEventRightMouseDown:
            ev.kind = MAC_KVM_EVENT_MOUSE_DOWN;
            ev.button_number = 1;
            ev.flags = static_cast<uint64_t>(CGEventGetFlags(event));
            break;
        case kCGEventRightMouseUp:
            ev.kind = MAC_KVM_EVENT_MOUSE_UP;
            ev.button_number = 1;
            ev.flags = static_cast<uint64_t>(CGEventGetFlags(event));
            break;
        case kCGEventOtherMouseDown:
            ev.kind = MAC_KVM_EVENT_MOUSE_DOWN;
            ev.button_number =
                ClampI64ToI32(CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber));
            ev.flags = static_cast<uint64_t>(CGEventGetFlags(event));
            break;
        case kCGEventOtherMouseUp:
            ev.kind = MAC_KVM_EVENT_MOUSE_UP;
            ev.button_number =
                ClampI64ToI32(CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber));
            ev.flags = static_cast<uint64_t>(CGEventGetFlags(event));
            break;
        case kCGEventScrollWheel: {
            const bool is_continuous =
                CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous) != 0;
            ev.kind = MAC_KVM_EVENT_SCROLL_WHEEL;
            ev.scroll_is_continuous = is_continuous ? 1u : 0u;
            if (is_continuous) {
                ev.scroll_delta_y = ClampI64ToI32(
                    CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1));
                ev.scroll_delta_x = ClampI64ToI32(
                    CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2));
            } else {
                ev.scroll_delta_y = ClampI64ToI32(
                    CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1));
                ev.scroll_delta_x = ClampI64ToI32(
                    CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2));
            }
            ev.scroll_phase =
                static_cast<uint32_t>(CGEventGetIntegerValueField(event, kScrollPhaseField));
            ev.momentum_phase =
                static_cast<uint32_t>(CGEventGetIntegerValueField(event, kMomentumPhaseField));
            break;
        }
        case kCGEventKeyDown:
            ev.kind = MAC_KVM_EVENT_KEY_DOWN;
            ev.keycode =
                static_cast<uint16_t>(CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode));
            ev.is_autorepeat =
                CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0 ? 1u : 0u;
            ev.flags = static_cast<uint64_t>(CGEventGetFlags(event));
            break;
        case kCGEventKeyUp:
            ev.kind = MAC_KVM_EVENT_KEY_UP;
            ev.keycode =
                static_cast<uint16_t>(CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode));
            ev.flags = static_cast<uint64_t>(CGEventGetFlags(event));
            break;
        case kCGEventFlagsChanged:
            ev.kind = MAC_KVM_EVENT_FLAGS_CHANGED;
            ev.keycode =
                static_cast<uint16_t>(CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode));
            ev.flags = static_cast<uint64_t>(CGEventGetFlags(event));
            break;
        default:
            should_emit = false;
            break;
    }

    if (should_emit) {
        EmitEvent(ev);
    }
    return nullptr;
}

struct TapStartupState {
    std::mutex mu;
    std::condition_variable cv;
    bool done = false;
    bool ok = false;
};

void StopTapLocked() {
    RestoreCursorToLocalInline();

    if (g_display_cb_registered) {
        CGDisplayRemoveReconfigurationCallback(KvmDisplayReconfigCallback, nullptr);
        g_display_cb_registered = false;
    }

    g_event_cb.store(nullptr, std::memory_order_release);
    g_display_cb.store(nullptr, std::memory_order_release);
    g_user_ctx.store(nullptr, std::memory_order_release);

    CFMachPortRef tap = g_event_tap.load(std::memory_order_acquire);
    if (tap != nullptr) {
        CGEventTapEnable(tap, false);
    }
    CFRunLoopRef rl = g_run_loop.load(std::memory_order_acquire);
    if (rl != nullptr) {
        CFRunLoopStop(rl);
    }

    if (g_tap_thread.joinable()) {
        g_tap_thread.join();
    }
}

}  // namespace

extern "C" bool MacKvmHasAccessibilityPermission() {
    return AXIsProcessTrusted();
}

extern "C" bool MacKvmTapStart(
    MacKvmEventCallback event_cb,
    MacKvmDisplayCallback display_cb,
    void *user_ctx) {
    std::lock_guard<std::mutex> lock(g_lifecycle_mutex);
    StopTapLocked();

    g_mode.store(0, std::memory_order_seq_cst);
    g_has_park.store(false, std::memory_order_release);
    g_pending_warp_budget.store(0, std::memory_order_release);
    EnableBackgroundCursorControl();
    g_event_cb.store(event_cb, std::memory_order_release);
    g_display_cb.store(display_cb, std::memory_order_release);
    g_user_ctx.store(user_ctx, std::memory_order_release);

    auto startup = std::make_shared<TapStartupState>();

    g_tap_thread = std::thread([startup]() {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);

        g_esc_count = 0;
        g_tap_disable_count = 0;
        g_last_rehide_ns = 0;
        g_local_down_mods.store(0, std::memory_order_relaxed);
        g_suppressed_toggle_keycode.store(kNoSuppressedKeycode, std::memory_order_relaxed);

        auto signal_startup = [&startup](bool ok) {
            std::lock_guard<std::mutex> lk(startup->mu);
            startup->ok = ok;
            startup->done = true;
            startup->cv.notify_one();
        };

        const CGEventMask mask =
            CGEventMaskBit(kCGEventMouseMoved) |
            CGEventMaskBit(kCGEventLeftMouseDown) |
            CGEventMaskBit(kCGEventLeftMouseUp) |
            CGEventMaskBit(kCGEventLeftMouseDragged) |
            CGEventMaskBit(kCGEventRightMouseDown) |
            CGEventMaskBit(kCGEventRightMouseUp) |
            CGEventMaskBit(kCGEventRightMouseDragged) |
            CGEventMaskBit(kCGEventOtherMouseDown) |
            CGEventMaskBit(kCGEventOtherMouseUp) |
            CGEventMaskBit(kCGEventOtherMouseDragged) |
            CGEventMaskBit(kCGEventScrollWheel) |
            CGEventMaskBit(kCGEventKeyDown) |
            CGEventMaskBit(kCGEventKeyUp) |
            CGEventMaskBit(kCGEventFlagsChanged);

        CFMachPortRef tap = CGEventTapCreate(
            kCGHIDEventTap,
            kCGHeadInsertEventTap,
            kCGEventTapOptionDefault,
            mask,
            KvmEventTapCallback,
            nullptr);

        if (tap == nullptr) {
            signal_startup(false);
            return;
        }

        CFRunLoopSourceRef source =
            CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
        if (source == nullptr) {
            CFMachPortInvalidate(tap);
            CFRelease(tap);
            signal_startup(false);
            return;
        }

        CFRunLoopRef rl = CFRunLoopGetCurrent();
        CFRunLoopAddSource(rl, source, kCFRunLoopCommonModes);
        CGEventTapEnable(tap, true);

        g_event_tap.store(tap, std::memory_order_release);
        g_run_loop.store(rl, std::memory_order_release);

        // Signal readiness only after CFRunLoopRun() has entered its active mode so an
        // immediate CFRunLoopStop(rl) from StopTapLocked() can never miss the run loop.
        std::shared_ptr<TapStartupState> block_startup = startup;
        CFRunLoopPerformBlock(rl, kCFRunLoopCommonModes, ^{
            std::lock_guard<std::mutex> lk(block_startup->mu);
            block_startup->ok = true;
            block_startup->done = true;
            block_startup->cv.notify_one();
        });
        CFRunLoopWakeUp(rl);

        CFRunLoopRun();

        {
            std::lock_guard<std::mutex> lk(startup->mu);
            if (!startup->done) {
                startup->ok = false;
                startup->done = true;
                startup->cv.notify_one();
            }
        }

        g_run_loop.store(nullptr, std::memory_order_release);
        g_event_tap.store(nullptr, std::memory_order_release);

        CGEventTapEnable(tap, false);
        CFRunLoopRemoveSource(rl, source, kCFRunLoopCommonModes);
        CFMachPortInvalidate(tap);
        CFRelease(source);
        CFRelease(tap);
    });

    bool ready_ok = false;
    {
        std::unique_lock<std::mutex> lk(startup->mu);
        startup->cv.wait(lk, [&startup]() { return startup->done; });
        ready_ok = startup->ok;
    }

    if (!ready_ok) {
        if (g_tap_thread.joinable()) {
            g_tap_thread.join();
        }
        g_event_cb.store(nullptr, std::memory_order_release);
        g_display_cb.store(nullptr, std::memory_order_release);
        g_user_ctx.store(nullptr, std::memory_order_release);
        return false;
    }

    if (CGDisplayRegisterReconfigurationCallback(KvmDisplayReconfigCallback, nullptr) ==
        kCGErrorSuccess) {
        g_display_cb_registered = true;
    }
    return true;
}

extern "C" void MacKvmTapStop() {
    std::lock_guard<std::mutex> lock(g_lifecycle_mutex);
    StopTapLocked();
}

extern "C" bool MacKvmTapSetModeRemote(double park_x, double park_y) {
    CFMachPortRef tap = g_event_tap.load(std::memory_order_acquire);
    if (tap == nullptr || !CGEventTapIsEnabled(tap)) {
        return false;
    }

    EnableBackgroundCursorControl();

    const bool has_park = std::isfinite(park_x) && std::isfinite(park_y);
    int32_t init_warp_dx = 0;
    int32_t init_warp_dy = 0;
    if (has_park) {
        CGEventRef cur_ev = CGEventCreate(nullptr);
        if (cur_ev != nullptr) {
            const CGPoint cur = CGEventGetLocation(cur_ev);
            CFRelease(cur_ev);
            init_warp_dx = ClampI64ToI32(static_cast<int64_t>(std::llround(park_x - cur.x)));
            init_warp_dy = ClampI64ToI32(static_cast<int64_t>(std::llround(park_y - cur.y)));
        }
        g_park_x.store(park_x, std::memory_order_relaxed);
        g_park_y.store(park_y, std::memory_order_relaxed);
        g_has_park.store(true, std::memory_order_release);
        CGWarpMouseCursorPosition(CGPointMake(park_x, park_y));
        // Notify Dock / Menu Bar that the pointer moved off the edge without re-entering
        // our HID tap (tagged with kEnigoInputExtraValue and posted below kCGHIDEventTap).
        CGEventRef park_move = CGEventCreateMouseEvent(
            nullptr, kCGEventMouseMoved, CGPointMake(park_x, park_y), kCGMouseButtonLeft);
        if (park_move != nullptr) {
            CGEventSetIntegerValueField(
                park_move, kCGEventSourceUserData, kEnigoInputExtraValue);
            CGEventPost(kCGSessionEventTap, park_move);
            CFRelease(park_move);
        }
    } else {
        g_has_park.store(false, std::memory_order_release);
    }

    const int64_t init_warp_mag =
        std::llabs(static_cast<int64_t>(init_warp_dx)) +
        std::llabs(static_cast<int64_t>(init_warp_dy));
    if (init_warp_mag >= kLargeWarpDeltaThresholdPx) {
        g_pending_warp_dx.store(init_warp_dx, std::memory_order_relaxed);
        g_pending_warp_dy.store(init_warp_dy, std::memory_order_relaxed);
        g_pending_warp_budget.store(kWarpCompBudget, std::memory_order_release);
    } else {
        g_pending_warp_budget.store(0, std::memory_order_release);
    }

    if (!g_cursor_hidden.exchange(true, std::memory_order_seq_cst)) {
        CGDisplayHideCursor(CGMainDisplayID());
    }
    // Disassociate AFTER warping and hiding so WindowServer freezes the cursor at park.
    CGAssociateMouseAndMouseCursorPosition(false);

    // Publish ActiveRemote LAST so any concurrent Layer-1 hard escape always sees
    // the disassociated + hidden cursor state and restores it symmetrically.
    g_mode.store(1, std::memory_order_seq_cst);
    return true;
}

extern "C" void MacKvmTapSetModeLocal(double warp_x, double warp_y, bool do_warp) {
    g_mode.store(0, std::memory_order_seq_cst);
    g_has_park.store(false, std::memory_order_release);
    g_pending_warp_budget.store(0, std::memory_order_release);
    EnableBackgroundCursorControl();
    // Warp BEFORE re-associating and showing cursor for zero-flicker return.
    if (do_warp && std::isfinite(warp_x) && std::isfinite(warp_y)) {
        CGWarpMouseCursorPosition(CGPointMake(warp_x, warp_y));
    }
    CGAssociateMouseAndMouseCursorPosition(true);
    if (g_cursor_hidden.exchange(false, std::memory_order_seq_cst)) {
        CGDisplayShowCursor(CGMainDisplayID());
    }
}

extern "C" void MacKvmTapSetToggleHotkey(bool enabled, uint16_t keycode, uint64_t flags_mask) {
    if (!enabled || IsForbiddenToggleHotkey(keycode, flags_mask)) {
        g_toggle_enabled.store(false, std::memory_order_release);
        return;
    }
    g_toggle_keycode.store(keycode, std::memory_order_relaxed);
    g_toggle_flags_mask.store(flags_mask & kRelevantModifierFlags, std::memory_order_relaxed);
    g_toggle_enabled.store(true, std::memory_order_release);
}

extern "C" void MacKvmTapSetDragDropEnabled(bool enabled) {
    g_drag_drop_enabled.store(enabled, std::memory_order_release);
}

// P0 Layer 4: Strictly lock-free, atexit-safe emergency local cursor restoration.
// NO locks, NO ObjC messaging, NO logging, NO dispatch_sync.
extern "C" void MacKvmEmergencyRestoreSilent() {
    g_mode.store(0, std::memory_order_seq_cst);
    g_has_park.store(false, std::memory_order_release);
    g_pending_warp_budget.store(0, std::memory_order_release);
    CFMachPortRef tap = g_event_tap.load(std::memory_order_acquire);
    if (tap != nullptr) {
        CGEventTapEnable(tap, false);
    }
    CGAssociateMouseAndMouseCursorPosition(true);
    if (g_cursor_hidden.exchange(false, std::memory_order_seq_cst)) {
        CGDisplayShowCursor(CGMainDisplayID());
    }
}

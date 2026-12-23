// Native macOS CGEventTap engine for VibeRemote Input Share (Software KVM).
// Uses public CoreGraphics / ApplicationServices APIs plus runtime-resolved
// SetsCursorInBackground so macOS honors background cursor hide/disassociation.
// Hot-path callback and MacKvmEmergencyRestoreSilent are strictly lock-free,
// non-blocking, zero-allocation, zero-ObjC, and zero-logging.

#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <pthread.h>
#import <sys/sysctl.h>
#import <time.h>

#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>

// Matches libs/enigo/src/macos/macos_impl.rs and src/platform/macos.mm.
static constexpr int64_t kEnigoInputExtraValue = 100;
static constexpr uint16_t kMacVkQ = 12;
static constexpr uint16_t kMacVkEscape = 53;
static constexpr uint32_t kDeskSyncHotkeySlotCount = 2;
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

// CoreGraphics scroll phase & direction fields (public enum values since macOS 10.7).
static constexpr CGEventField kScrollPhaseField = static_cast<CGEventField>(99);
static constexpr CGEventField kMomentumPhaseField = static_cast<CGEventField>(123);
static constexpr CGEventField kScrollDirectionInvertedField = static_cast<CGEventField>(137);

// Private WindowServer / DockSwipe CGEvent types & fields (consistent across macOS 10.11–27).
static constexpr uint32_t kCgsEventGesture = 29;
static constexpr uint32_t kCgsEventDockControl = 30;
static constexpr CGEventField kCgsEventTypeField = static_cast<CGEventField>(55);
static constexpr CGEventField kCgEventGestureMagicField = static_cast<CGEventField>(41);
static constexpr CGEventField kCgEventGestureHidTypeField = static_cast<CGEventField>(110);
static constexpr CGEventField kCgEventGestureScrollYField = static_cast<CGEventField>(119);
static constexpr CGEventField kCgEventGestureSwipeMotionField = static_cast<CGEventField>(123);
static constexpr CGEventField kCgEventGestureSwipeProgressField = static_cast<CGEventField>(124);
static constexpr CGEventField kCgEventGestureSwipeVelXField = static_cast<CGEventField>(129);
static constexpr CGEventField kCgEventGestureSwipeVelYField = static_cast<CGEventField>(130);
static constexpr CGEventField kCgEventGesturePhaseField = static_cast<CGEventField>(132);
static constexpr CGEventField kCgEventGesturePhaseAliasField = static_cast<CGEventField>(134);
static constexpr CGEventField kCgEventGestureProgressBitsField = static_cast<CGEventField>(135);
static constexpr CGEventField kCgEventGestureInvertedField = static_cast<CGEventField>(136);
static constexpr CGEventField kCgEventGestureZoomDeltaXField = static_cast<CGEventField>(139);
static constexpr CGEventField kCgEventGestureMotionAliasField = static_cast<CGEventField>(165);
static constexpr uint16_t kCgEventRawIoHidPayloadTag = 4205;

// IOHIDEvent types, fields, and phases (Apple open-source IOHIDEventTypes.h).
static constexpr uint32_t kIoHidEventTypeVelocity = 9;
static constexpr uint32_t kIoHidEventTypeDockSwipe = 23;
static constexpr uint32_t kIoHidFieldDockSwipeMotion = (kIoHidEventTypeDockSwipe << 16) + 1;
static constexpr uint32_t kIoHidFieldDockSwipeProgress = (kIoHidEventTypeDockSwipe << 16) + 2;
static constexpr uint32_t kIoHidFieldDockSwipeFlavor = (kIoHidEventTypeDockSwipe << 16) + 5;
static constexpr uint32_t kIoHidFieldVelocityX = (kIoHidEventTypeVelocity << 16) + 0;
static constexpr uint32_t kIoHidFieldVelocityY = (kIoHidEventTypeVelocity << 16) + 1;
static constexpr uint32_t kIoHidFieldVelocityZ = (kIoHidEventTypeVelocity << 16) + 2;
static constexpr uint16_t kIoHidGestureFlavorDockPrimary = 3;
static constexpr uint32_t kIoHidGestureMotionHorizontal = 1;
static constexpr uint32_t kIoHidGestureMotionVertical = 2;
static constexpr uint32_t kIoHidPhaseBegan = 1;
static constexpr uint32_t kIoHidPhaseChanged = 2;
static constexpr uint32_t kIoHidPhaseEnded = 4;
static constexpr uint32_t kIoHidPhaseCancelled = 8;
static constexpr uint32_t kIoHidPhaseMayBegin = 128;
static constexpr uint8_t kDockSwipeInvertedUnknown = 0xFFu;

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
    MAC_KVM_EVENT_DOCK_SWIPE = 15,
    MAC_KVM_EVENT_DESK_SYNC_HOTKEY = 16,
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
    uint8_t scroll_direction_inverted;
    uint64_t flags;
    uint32_t gesture_motion;
    uint32_t gesture_phase;
    float gesture_progress;
    float gesture_velocity_x;
    float gesture_velocity_y;
    uint8_t gesture_inverted;
    uint8_t _pad2[3];
};
static_assert(sizeof(MacKvmEvent) == 80, "MacKvmEvent layout must match Rust FFI struct");

typedef void (*MacKvmEventCallback)(const MacKvmEvent *event, void *user_ctx);
typedef void (*MacKvmDisplayCallback)(void *user_ctx);

namespace {

// Mode: 0 = ActiveLocal (pass-through), 1 = ActiveRemote (intercept & consume).
std::atomic<int32_t> g_mode{0};
// Strictly balances CGDisplayHideCursor / CGDisplayShowCursor.
std::atomic<bool> g_cursor_hidden{false};
std::atomic<CFMachPortRef> g_event_tap{nullptr};
std::atomic<CFMachPortRef> g_gesture_tap{nullptr};
std::atomic<CFRunLoopRef> g_run_loop{nullptr};
std::atomic<int32_t> g_synthetic_gesture_passthrough{0};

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
std::atomic<bool> g_desk_sync_hk_enabled[kDeskSyncHotkeySlotCount] = {false, false};
std::atomic<uint16_t> g_desk_sync_hk_keycode[kDeskSyncHotkeySlotCount] = {0, 0};
std::atomic<uint64_t> g_desk_sync_hk_flags[kDeskSyncHotkeySlotCount] = {0, 0};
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
bool g_suppressing_dock_swipe = false;
bool g_local_dock_swipe_active = false;

// Dynamically resolved CoreGraphics / SkyLight / IOKit HIDEvent symbols.
// Resolved once outside the tap callback via EnsureGestureSymbolsResolved().
using CgEventCopyIoHidEventFn = CFTypeRef (*)(CGEventRef);
using SlEventSetIoHidEventFn = void (*)(CGEventRef, CFTypeRef);
using IoHidEventCreateFn = CFTypeRef (*)(CFAllocatorRef, uint32_t, uint64_t, uint32_t);
using IoHidEventGetTypeFn = uint32_t (*)(CFTypeRef);
using IoHidEventGetPhaseFn = uint32_t (*)(CFTypeRef);
using IoHidEventGetIntFn = int64_t (*)(CFTypeRef, uint32_t);
using IoHidEventSetIntFn = void (*)(CFTypeRef, uint32_t, int64_t);
using IoHidEventGetDoubleFn = double (*)(CFTypeRef, uint32_t);
using IoHidEventSetDoubleFn = void (*)(CFTypeRef, uint32_t, double);
using IoHidEventGetEventFn = CFTypeRef (*)(CFTypeRef, uint32_t);
using IoHidEventAppendEventFn = void (*)(CFTypeRef, CFTypeRef, uint32_t);

struct GestureSymbols {
    CgEventCopyIoHidEventFn cg_copy_iohid = nullptr;
    SlEventSetIoHidEventFn sl_set_iohid = nullptr;
    IoHidEventCreateFn iohid_create = nullptr;
    IoHidEventGetTypeFn iohid_get_type = nullptr;
    IoHidEventGetPhaseFn iohid_get_phase = nullptr;
    IoHidEventGetIntFn iohid_get_int = nullptr;
    IoHidEventSetIntFn iohid_set_int = nullptr;
    IoHidEventGetDoubleFn iohid_get_double = nullptr;
    IoHidEventSetDoubleFn iohid_set_double = nullptr;
    IoHidEventGetEventFn iohid_get_event = nullptr;
    IoHidEventAppendEventFn iohid_append_event = nullptr;
};

GestureSymbols g_gesture_syms{};

void EnsureGestureSymbolsResolved() {
    static std::once_flag once;
    std::call_once(once, []() {
        g_gesture_syms.cg_copy_iohid = reinterpret_cast<CgEventCopyIoHidEventFn>(
            dlsym(RTLD_DEFAULT, "CGEventCopyIOHIDEvent"));
        g_gesture_syms.iohid_create = reinterpret_cast<IoHidEventCreateFn>(
            dlsym(RTLD_DEFAULT, "IOHIDEventCreate"));
        g_gesture_syms.iohid_get_type = reinterpret_cast<IoHidEventGetTypeFn>(
            dlsym(RTLD_DEFAULT, "IOHIDEventGetType"));
        g_gesture_syms.iohid_get_phase = reinterpret_cast<IoHidEventGetPhaseFn>(
            dlsym(RTLD_DEFAULT, "IOHIDEventGetPhase"));
        g_gesture_syms.iohid_get_int = reinterpret_cast<IoHidEventGetIntFn>(
            dlsym(RTLD_DEFAULT, "IOHIDEventGetIntegerValue"));
        g_gesture_syms.iohid_set_int = reinterpret_cast<IoHidEventSetIntFn>(
            dlsym(RTLD_DEFAULT, "IOHIDEventSetIntegerValue"));
        g_gesture_syms.iohid_get_double = reinterpret_cast<IoHidEventGetDoubleFn>(
            dlsym(RTLD_DEFAULT, "IOHIDEventGetDoubleValue"));
        g_gesture_syms.iohid_set_double = reinterpret_cast<IoHidEventSetDoubleFn>(
            dlsym(RTLD_DEFAULT, "IOHIDEventSetDoubleValue"));
        g_gesture_syms.iohid_get_event = reinterpret_cast<IoHidEventGetEventFn>(
            dlsym(RTLD_DEFAULT, "IOHIDEventGetEvent"));
        g_gesture_syms.iohid_append_event = reinterpret_cast<IoHidEventAppendEventFn>(
            dlsym(RTLD_DEFAULT, "IOHIDEventAppendEvent"));

        void *skylight = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        if (skylight != nullptr) {
            g_gesture_syms.sl_set_iohid = reinterpret_cast<SlEventSetIoHidEventFn>(
                dlsym(skylight, "SLEventSetIOHIDEvent"));
        }
    });
}

uint32_t QueryOsMajorVersion() {
    static std::atomic<uint32_t> cached{0};
    uint32_t val = cached.load(std::memory_order_acquire);
    if (val != 0) {
        return val;
    }
    char ver[32] = {0};
    size_t sz = sizeof(ver);
    int major = 0;
    if (sysctlbyname("kern.osproductversion", ver, &sz, nullptr, 0) == 0 &&
        std::sscanf(ver, "%d", &major) == 1 && major > 0) {
        val = static_cast<uint32_t>(major);
        cached.store(val, std::memory_order_release);
        return val;
    }
    return 15;
}

// Controlled-side synthetic DockSwipe injection state (NEVER touched by tap callbacks or atexit).
// Heap-allocated immortal mutex avoids __cxa_atexit destruction races during exit().
std::mutex &InjectDockSwipeMutex() {
    static auto *mu = new std::mutex();
    return *mu;
}
bool g_inject_active = false;
uint32_t g_inject_motion = kIoHidGestureMotionHorizontal;
bool g_inject_has_changed = false;
double g_inject_last_progress = 0.0;
double g_inject_last_delta = 0.0;
uint32_t g_inject_os_major = 15;

// Lock-free modifier & toggle-key suppression state (mutated on CFRunLoop thread and
// reset atomically on RestoreCursorToLocalInline / start / stop).
std::atomic<uint16_t> g_suppressed_toggle_keycode{kNoSuppressedKeycode};
std::atomic<uint16_t> g_suppressed_desk_sync_keycode{kNoSuppressedKeycode};
std::atomic<uint64_t> g_local_down_mods{0};

// Lifecycle synchronization (ONLY used by MacKvmTapStart / MacKvmTapStop,
// NEVER touched inside the CGEventTap callback or MacKvmEmergencyRestoreSilent).
// Uses an immortal mutex and a raw pthread_t instead of file-scope std::thread so
// exit()/__cxa_finalize_ranges can never invoke ~std::thread() -> std::terminate().
std::mutex &LifecycleMutex() {
    static auto *mu = new std::mutex();
    return *mu;
}
pthread_t g_tap_thread{};
bool g_tap_thread_active = false;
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
    g_suppressed_desk_sync_keycode.store(kNoSuppressedKeycode, std::memory_order_relaxed);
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

inline bool IsForbiddenDeskSyncHotkey(uint16_t keycode, uint64_t flags_mask) {
    if (IsForbiddenToggleHotkey(keycode, flags_mask)) {
        return true;
    }
    const uint64_t relevant = flags_mask & kRelevantModifierFlags;
    // Require at least one of Control / Option / Command so plain typing never triggers Desk Sync.
    if ((relevant & kHardEscapeRequiredFlags) == 0) {
        return true;
    }
    // Hard-reject Ctrl+Cmd+Q (macOS native Lock Screen shortcut).
    if (keycode == kMacVkQ &&
        relevant == (kCGEventFlagMaskControl | kCGEventFlagMaskCommand)) {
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

        // Desk Sync global hotkeys (lock_desk / meeting_mode): lock-free match in active tap
        // so pressing Ctrl+Opt+L or Ctrl+Opt+M while controlling a peer never leaks into the
        // remote Mac IDE and triggers local Desk Sync directly.
        {
            const uint64_t relevant = flags & kRelevantModifierFlags;
            for (uint32_t slot = 0; slot < kDeskSyncHotkeySlotCount; ++slot) {
                if (g_desk_sync_hk_enabled[slot].load(std::memory_order_acquire)) {
                    const uint16_t dk = g_desk_sync_hk_keycode[slot].load(std::memory_order_relaxed);
                    const uint64_t dm = g_desk_sync_hk_flags[slot].load(std::memory_order_relaxed);
                    if (keycode == dk && relevant == dm) {
                        if (!is_autorepeat) {
                            g_suppressed_desk_sync_keycode.store(keycode, std::memory_order_relaxed);
                            MacKvmEvent ev{};
                            ev.kind = MAC_KVM_EVENT_DESK_SYNC_HOTKEY;
                            ev.button_number = static_cast<int32_t>(slot);
                            ev.keycode = keycode;
                            ev.flags = flags;
                            EmitEvent(ev);
                        }
                        return nullptr;
                    }
                }
            }
        }

        // If user released the toggle or Desk Sync hotkey's modifiers before releasing the main
        // key and OS key-repeat fires for that suppressed key, keep swallowing repeats until KeyUp.
        if (is_autorepeat &&
            (keycode == g_suppressed_toggle_keycode.load(std::memory_order_relaxed) ||
             keycode == g_suppressed_desk_sync_keycode.load(std::memory_order_relaxed))) {
            return nullptr;
        }
    } else if (type == kCGEventKeyUp) {
        const uint16_t keycode =
            static_cast<uint16_t>(CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode));
        if (keycode == g_suppressed_toggle_keycode.load(std::memory_order_relaxed)) {
            g_suppressed_toggle_keycode.store(kNoSuppressedKeycode, std::memory_order_relaxed);
            return nullptr;
        }
        if (keycode == g_suppressed_desk_sync_keycode.load(std::memory_order_relaxed)) {
            g_suppressed_desk_sync_keycode.store(kNoSuppressedKeycode, std::memory_order_relaxed);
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
            ev.scroll_direction_inverted =
                CGEventGetIntegerValueField(event, kScrollDirectionInvertedField) != 0 ? 1u : 0u;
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

inline bool ConsumeSyntheticGesturePassthrough() {
    int32_t cur = g_synthetic_gesture_passthrough.load(std::memory_order_acquire);
    while (cur > 0) {
        if (g_synthetic_gesture_passthrough.compare_exchange_weak(
                cur, cur - 1, std::memory_order_acq_rel, std::memory_order_acquire)) {
            return true;
        }
    }
    return false;
}

inline void EmitDockSwipeEvent(
    uint32_t motion,
    uint32_t phase,
    double progress,
    double vel_x,
    double vel_y,
    uint8_t inverted) {
    MacKvmEvent ev{};
    ev.kind = MAC_KVM_EVENT_DOCK_SWIPE;
    ev.gesture_motion = motion;
    ev.gesture_phase = phase;
    ev.gesture_progress = static_cast<float>(std::isfinite(progress) ? progress : 0.0);
    ev.gesture_velocity_x = static_cast<float>(std::isfinite(vel_x) ? vel_x : 0.0);
    ev.gesture_velocity_y = static_cast<float>(std::isfinite(vel_y) ? vel_y : 0.0);
    ev.gesture_inverted = inverted;
    EmitEvent(ev);
}

// Dedicated session-level gesture tap for DockControl (30) + companion Gesture (29).
// Strictly lock-free, zero-ObjC, zero-logging. Passes everything untouched in ActiveLocal.
CGEventRef KvmGestureTapCallback(
    CGEventTapProxy /*proxy*/,
    CGEventType type,
    CGEventRef event,
    void * /*refcon*/) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        g_suppressing_dock_swipe = false;
        g_local_dock_swipe_active = false;
        CFMachPortRef gtap = g_gesture_tap.load(std::memory_order_acquire);
        if (gtap != nullptr) {
            CGEventTapEnable(gtap, true);
        }
        return event;
    }

    if (event == nullptr) {
        return event;
    }

    int64_t et_field = CGEventGetIntegerValueField(event, kCgsEventTypeField);
    const uint32_t et = (et_field > 0)
        ? static_cast<uint32_t>(et_field)
        : static_cast<uint32_t>(type);

    if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == kEnigoInputExtraValue) {
        if (et == kCgsEventGesture || et == kCgsEventDockControl) {
            ConsumeSyntheticGesturePassthrough();
        }
        return event;
    }

    if ((et == kCgsEventGesture || et == kCgsEventDockControl) &&
        ConsumeSyntheticGesturePassthrough()) {
        return event;
    }

    int64_t hid_type = CGEventGetIntegerValueField(event, kCgEventGestureHidTypeField);
    int64_t motion = CGEventGetIntegerValueField(event, kCgEventGestureSwipeMotionField);
    int64_t phase = CGEventGetIntegerValueField(event, kCgEventGesturePhaseField);
    double progress = CGEventGetDoubleValueField(event, kCgEventGestureSwipeProgressField);
    double vel_x = CGEventGetDoubleValueField(event, kCgEventGestureSwipeVelXField);
    double vel_y = CGEventGetDoubleValueField(event, kCgEventGestureSwipeVelYField);
    uint8_t inverted = kDockSwipeInvertedUnknown;

    const bool has_cg_fields = (hid_type == kIoHidEventTypeDockSwipe);
    if (has_cg_fields) {
        const int64_t inv_raw = CGEventGetIntegerValueField(event, kCgEventGestureInvertedField);
        if (inv_raw == 0 || inv_raw == 1) {
            inverted = static_cast<uint8_t>(inv_raw);
        }
    }

    // Fallback to attached IOHIDEvent when CGEvent fields are absent (macOS 27+) or
    // when terminal velocity lives only on the child kIOHIDEventTypeVelocity event.
    const bool need_iohid_full = (!has_cg_fields && (et == kCgsEventDockControl || et == kCgsEventGesture));
    const bool need_iohid_vel = (has_cg_fields &&
        (phase == kIoHidPhaseEnded || phase == kIoHidPhaseCancelled) &&
        vel_x == 0.0 && vel_y == 0.0);
    if ((need_iohid_full || need_iohid_vel) &&
        g_gesture_syms.cg_copy_iohid != nullptr &&
        g_gesture_syms.iohid_get_type != nullptr) {
        CFTypeRef hid = g_gesture_syms.cg_copy_iohid(event);
        if (hid != nullptr) {
            if (g_gesture_syms.iohid_get_type(hid) == kIoHidEventTypeDockSwipe) {
                if (need_iohid_full) {
                    hid_type = kIoHidEventTypeDockSwipe;
                    if (g_gesture_syms.iohid_get_phase != nullptr) {
                        phase = static_cast<int64_t>(g_gesture_syms.iohid_get_phase(hid));
                    }
                    if (g_gesture_syms.iohid_get_int != nullptr) {
                        motion = g_gesture_syms.iohid_get_int(hid, kIoHidFieldDockSwipeMotion);
                    }
                    if (g_gesture_syms.iohid_get_double != nullptr) {
                        progress = g_gesture_syms.iohid_get_double(hid, kIoHidFieldDockSwipeProgress);
                    }
                }
                if (vel_x == 0.0 && vel_y == 0.0 &&
                    g_gesture_syms.iohid_get_event != nullptr &&
                    g_gesture_syms.iohid_get_double != nullptr) {
                    CFTypeRef vel_child = g_gesture_syms.iohid_get_event(hid, kIoHidEventTypeVelocity);
                    if (vel_child != nullptr) {
                        vel_x = g_gesture_syms.iohid_get_double(vel_child, kIoHidFieldVelocityX);
                        vel_y = g_gesture_syms.iohid_get_double(vel_child, kIoHidFieldVelocityY);
                        // On macOS <= 26, CGEvent field 124 (progress) is already converted to
                        // logical Space direction when field 136 (inverted) == 1, whereas raw
                        // IOHIDEvent VelocityX stays in physical finger direction.
                        if (!need_iohid_full &&
                            QueryOsMajorVersion() < 27 &&
                            motion == kIoHidGestureMotionHorizontal &&
                            inverted == 1) {
                            vel_x = -vel_x;
                        }
                    }
                }
            }
            CFRelease(hid);
        }
    }

    const bool is_dock_swipe =
        (et == kCgsEventDockControl || et == kCgsEventGesture) &&
        (hid_type == kIoHidEventTypeDockSwipe) &&
        (motion == kIoHidGestureMotionHorizontal || motion == kIoHidGestureMotionVertical);

    if (!is_dock_swipe) {
        // Suppress companion type-29 marker ONLY while actively suppressing a DockSwipe.
        if (et == kCgsEventGesture && g_suppressing_dock_swipe) {
            return nullptr;
        }
        return event;
    }

    const int32_t mode = g_mode.load(std::memory_order_acquire);
    const uint32_t u_motion = static_cast<uint32_t>(motion);
    const uint32_t u_phase = static_cast<uint32_t>(phase);

    if (mode == 0) {
        // ActiveLocal: self-heal any stale remote suppression on a brand-new local swipe,
        // and only suppress orphan tail frames from an interrupted remote swipe.
        if (g_suppressing_dock_swipe) {
            if (u_phase == kIoHidPhaseMayBegin || u_phase == kIoHidPhaseBegan) {
                g_suppressing_dock_swipe = false;
            } else {
                if (u_phase == kIoHidPhaseEnded || u_phase == kIoHidPhaseCancelled) {
                    g_suppressing_dock_swipe = false;
                }
                return nullptr;
            }
        }
        if (u_phase == kIoHidPhaseBegan || u_phase == kIoHidPhaseChanged) {
            g_local_dock_swipe_active = true;
        } else if (u_phase == kIoHidPhaseEnded || u_phase == kIoHidPhaseCancelled) {
            g_local_dock_swipe_active = false;
        }
        return event;
    }

    // ActiveRemote: if a local Dock swipe began before focus switched to remote, let its
    // remaining Changed/Ended/Cancelled frames finish locally so local Dock never stalls.
    if (g_local_dock_swipe_active) {
        if (u_phase == kIoHidPhaseChanged) {
            return event;
        }
        if (u_phase == kIoHidPhaseEnded || u_phase == kIoHidPhaseCancelled) {
            g_local_dock_swipe_active = false;
            return event;
        }
        if (u_phase == kIoHidPhaseMayBegin || u_phase == kIoHidPhaseBegan) {
            g_local_dock_swipe_active = false;
        }
    }

    // ActiveRemote: suppress local Dock transition and forward to controlled Mac.
    if (u_phase == kIoHidPhaseMayBegin) {
        return nullptr;
    }
    if (u_phase == kIoHidPhaseBegan) {
        g_suppressing_dock_swipe = true;
        EmitDockSwipeEvent(u_motion, kIoHidPhaseBegan, progress, vel_x, vel_y, inverted);
        return nullptr;
    }
    if (u_phase == kIoHidPhaseChanged) {
        if (!g_suppressing_dock_swipe) {
            g_suppressing_dock_swipe = true;
            EmitDockSwipeEvent(u_motion, kIoHidPhaseBegan, 0.0, 0.0, 0.0, inverted);
        }
        EmitDockSwipeEvent(u_motion, kIoHidPhaseChanged, progress, vel_x, vel_y, inverted);
        return nullptr;
    }
    if (u_phase == kIoHidPhaseEnded || u_phase == kIoHidPhaseCancelled) {
        if (!g_suppressing_dock_swipe) {
            if (u_phase == kIoHidPhaseEnded &&
                (progress != 0.0 || vel_x != 0.0 || vel_y != 0.0)) {
                EmitDockSwipeEvent(u_motion, kIoHidPhaseBegan, 0.0, 0.0, 0.0, inverted);
                EmitDockSwipeEvent(u_motion, kIoHidPhaseEnded, progress, vel_x, vel_y, inverted);
            }
            return nullptr;
        }
        g_suppressing_dock_swipe = false;
        EmitDockSwipeEvent(u_motion, u_phase, progress, vel_x, vel_y, inverted);
        return nullptr;
    }

    return g_suppressing_dock_swipe ? nullptr : event;
}

#pragma pack(push, 1)
struct RawIoHidEventBase {
    uint32_t size;
    uint32_t type;
    uint32_t options;
    uint8_t depth;
    uint8_t reserved[3];
};

struct RawIoHidFluidGestureData {
    RawIoHidEventBase base;
    int32_t position_x;
    int32_t position_y;
    int32_t position_z;
    uint32_t swipe_mask;
    uint16_t gesture_motion;
    uint16_t gesture_flavor;
    int32_t swipe_progress;
};

struct RawIoHidVelocityData {
    RawIoHidEventBase base;
    int32_t velocity_x;
    int32_t velocity_y;
    int32_t velocity_z;
};

struct RawIoHidQueueHeader {
    uint64_t timestamp;
    uint64_t sender_id;
    uint32_t options;
    uint32_t attribute_length;
    uint32_t event_count;
};
#pragma pack(pop)

static_assert(sizeof(RawIoHidEventBase) == 16, "unexpected IOHID event base layout");
static_assert(sizeof(RawIoHidFluidGestureData) == 40, "unexpected IOHID fluid gesture layout");
static_assert(sizeof(RawIoHidVelocityData) == 28, "unexpected IOHID velocity layout");
static_assert(sizeof(RawIoHidQueueHeader) == 28, "unexpected IOHID queue header layout");

inline int32_t DoubleToFixed1616(double v) {
    if (!std::isfinite(v)) {
        return 0;
    }
    const double scaled = v * 65536.0;
    if (scaled >= static_cast<double>(INT32_MAX)) {
        return INT32_MAX;
    }
    if (scaled <= static_cast<double>(INT32_MIN)) {
        return INT32_MIN;
    }
    int32_t fixed = static_cast<int32_t>(scaled);
    if (fixed == 0 && v != 0.0) {
        return v > 0.0 ? 1 : -1;
    }
    return fixed;
}

inline double AxisDenormalFloat(uint32_t motion) {
    if (motion == kIoHidGestureMotionHorizontal) {
        return 1.401298464324817e-45;  // IEEE-754 float bits 0x1
    }
    if (motion == kIoHidGestureMotionVertical) {
        return 2.802596928649634e-45;  // IEEE-754 float bits 0x2
    }
    return 4.203895392974451e-45;      // IEEE-754 float bits 0x3
}

// Fallback serializer for macOS 27+ if SLEventSetIOHIDEvent is unavailable.
CGEventRef AugmentDockSwipeWithRawField4205(
    CGEventRef base_event,
    uint32_t motion,
    uint32_t phase,
    double progress,
    double vel_x,
    double vel_y) {
    if (base_event == nullptr) {
        return nullptr;
    }
    CFDataRef data = CGEventCreateData(kCFAllocatorDefault, base_event);
    if (data == nullptr) {
        return nullptr;
    }
    const uint8_t *bytes = CFDataGetBytePtr(data);
    const CFIndex len = CFDataGetLength(data);
    if (len < 4 || bytes[0] != 0 || bytes[1] != 0 || bytes[2] != 0 || bytes[3] != 2) {
        CFRelease(data);
        return nullptr;
    }

    const bool include_vel =
        (phase == kIoHidPhaseEnded || phase == kIoHidPhaseCancelled || vel_x != 0.0 || vel_y != 0.0);
    const size_t payload_len = sizeof(RawIoHidQueueHeader) + sizeof(RawIoHidFluidGestureData) +
        (include_vel ? sizeof(RawIoHidVelocityData) : 0);
    const size_t total_len = static_cast<size_t>(len) + 4 + payload_len;
    uint8_t *buf = static_cast<uint8_t *>(std::calloc(1, total_len));
    if (buf == nullptr) {
        CFRelease(data);
        return nullptr;
    }

    std::memcpy(buf, bytes, static_cast<size_t>(len));
    buf[len] = static_cast<uint8_t>((payload_len >> 8) & 0xFFu);
    buf[len + 1] = static_cast<uint8_t>(payload_len & 0xFFu);
    buf[len + 2] = static_cast<uint8_t>((kCgEventRawIoHidPayloadTag >> 8) & 0xFFu);
    buf[len + 3] = static_cast<uint8_t>(kCgEventRawIoHidPayloadTag & 0xFFu);

    uint8_t *p = buf + len + 4;
    auto *hdr = reinterpret_cast<RawIoHidQueueHeader *>(p);
    hdr->timestamp = mach_absolute_time();
    hdr->options = (phase & 0xFFu) << 24;
    hdr->event_count = include_vel ? 2u : 1u;

    auto *fluid = reinterpret_cast<RawIoHidFluidGestureData *>(p + sizeof(RawIoHidQueueHeader));
    fluid->base.size = sizeof(RawIoHidFluidGestureData);
    fluid->base.type = kIoHidEventTypeDockSwipe;
    fluid->base.options = (phase & 0xFFu) << 24;
    fluid->gesture_motion = static_cast<uint16_t>(motion);
    fluid->gesture_flavor = kIoHidGestureFlavorDockPrimary;
    fluid->swipe_progress = DoubleToFixed1616(progress);

    if (include_vel) {
        auto *vel = reinterpret_cast<RawIoHidVelocityData *>(
            p + sizeof(RawIoHidQueueHeader) + sizeof(RawIoHidFluidGestureData));
        vel->base.size = sizeof(RawIoHidVelocityData);
        vel->base.type = kIoHidEventTypeVelocity;
        vel->base.depth = 1;
        vel->velocity_x = DoubleToFixed1616(vel_x);
        vel->velocity_y = DoubleToFixed1616(vel_y);
    }

    CFRelease(data);
    CFDataRef augmented_data =
        CFDataCreate(kCFAllocatorDefault, buf, static_cast<CFIndex>(total_len));
    std::free(buf);
    if (augmented_data == nullptr) {
        return nullptr;
    }
    CGEventRef result = CGEventCreateFromData(kCFAllocatorDefault, augmented_data);
    CFRelease(augmented_data);
    return result;
}

void PostSingleDockSwipeStep(
    uint32_t motion,
    uint32_t phase,
    double progress,
    double vel_x,
    double vel_y,
    uint32_t os_major) {
    EnsureGestureSymbolsResolved();

    CGEventRef e30 = CGEventCreate(nullptr);
    if (e30 == nullptr) {
        return;
    }
    CGEventRef e29 = CGEventCreate(nullptr);
    if (e29 == nullptr) {
        CFRelease(e30);
        return;
    }

    static constexpr int64_t kLegacyMagicField41 = 33231;

    CGEventSetIntegerValueField(e29, kCgsEventTypeField, kCgsEventGesture);
    CGEventSetIntegerValueField(e29, kCgEventGestureMagicField, kLegacyMagicField41);
    CGEventSetIntegerValueField(e29, kCGEventSourceUserData, kEnigoInputExtraValue);

    CGEventSetIntegerValueField(e30, kCgsEventTypeField, kCgsEventDockControl);
    CGEventSetIntegerValueField(e30, kCgEventGestureHidTypeField, kIoHidEventTypeDockSwipe);
    CGEventSetIntegerValueField(e30, kCgEventGesturePhaseField, phase);
    CGEventSetIntegerValueField(e30, kCgEventGesturePhaseAliasField, phase);
    CGEventSetDoubleValueField(e30, kCgEventGestureSwipeProgressField, progress);
    CGEventSetIntegerValueField(e30, kCgEventGestureSwipeMotionField, motion);
    CGEventSetIntegerValueField(e30, kCgEventGestureMotionAliasField, motion);
    CGEventSetIntegerValueField(e30, kCgEventGestureInvertedField, 0);
    CGEventSetIntegerValueField(e30, kCgEventGestureMagicField, kLegacyMagicField41);

    const float progress_f32 = static_cast<float>(progress);
    uint32_t progress_u32 = 0;
    std::memcpy(&progress_u32, &progress_f32, sizeof(progress_f32));
    CGEventSetIntegerValueField(
        e30, kCgEventGestureProgressBitsField, static_cast<int64_t>(progress_u32));

    const double wf = AxisDenormalFloat(motion);
    CGEventSetDoubleValueField(e30, kCgEventGestureScrollYField, wf);
    CGEventSetDoubleValueField(e30, kCgEventGestureZoomDeltaXField, wf);

    if (phase == kIoHidPhaseEnded || phase == kIoHidPhaseCancelled) {
        CGEventSetDoubleValueField(e30, kCgEventGestureSwipeVelXField, vel_x);
        CGEventSetDoubleValueField(e30, kCgEventGestureSwipeVelYField, vel_y);
    }

    if (os_major >= 27) {
        bool attached_iohid = false;
        if (g_gesture_syms.sl_set_iohid != nullptr &&
            g_gesture_syms.iohid_create != nullptr &&
            g_gesture_syms.iohid_set_int != nullptr &&
            g_gesture_syms.iohid_set_double != nullptr) {
            const uint64_t ts = mach_absolute_time();
            const uint32_t opts = (phase & 0xFFu) << 24;
            CFTypeRef hid = g_gesture_syms.iohid_create(
                kCFAllocatorDefault, kIoHidEventTypeDockSwipe, ts, opts);
            if (hid != nullptr) {
                g_gesture_syms.iohid_set_int(hid, kIoHidFieldDockSwipeMotion, motion);
                g_gesture_syms.iohid_set_int(
                    hid, kIoHidFieldDockSwipeFlavor, kIoHidGestureFlavorDockPrimary);
                g_gesture_syms.iohid_set_double(hid, kIoHidFieldDockSwipeProgress, progress);

                if ((phase == kIoHidPhaseEnded || phase == kIoHidPhaseCancelled ||
                     vel_x != 0.0 || vel_y != 0.0) &&
                    g_gesture_syms.iohid_append_event != nullptr) {
                    CFTypeRef vel = g_gesture_syms.iohid_create(
                        kCFAllocatorDefault, kIoHidEventTypeVelocity, ts, 0);
                    if (vel != nullptr) {
                        g_gesture_syms.iohid_set_double(vel, kIoHidFieldVelocityX, vel_x);
                        g_gesture_syms.iohid_set_double(vel, kIoHidFieldVelocityY, vel_y);
                        g_gesture_syms.iohid_set_double(vel, kIoHidFieldVelocityZ, 0.0);
                        g_gesture_syms.iohid_append_event(hid, vel, 0);
                        CFRelease(vel);
                    }
                }
                g_gesture_syms.sl_set_iohid(e30, hid);
                CFRelease(hid);
                attached_iohid = true;
            }
        }
        if (!attached_iohid) {
            CGEventRef augmented = AugmentDockSwipeWithRawField4205(
                e30, motion, phase, progress, vel_x, vel_y);
            if (augmented != nullptr) {
                CFRelease(e30);
                e30 = augmented;
            }
        }
    }

    CGEventSetIntegerValueField(e30, kCGEventSourceUserData, kEnigoInputExtraValue);

    if (g_gesture_tap.load(std::memory_order_acquire) != nullptr) {
        g_synthetic_gesture_passthrough.fetch_add(2, std::memory_order_acq_rel);
    }
    CGEventPost(kCGSessionEventTap, e30);
    CGEventPost(kCGSessionEventTap, e29);

    CFRelease(e30);
    CFRelease(e29);
}

struct TapStartupState {
    std::mutex mu;
    std::condition_variable cv;
    bool done = false;
    bool ok = false;
};

void *KvmTapThreadEntry(void *arg) {
    auto *startup_ptr = static_cast<std::shared_ptr<TapStartupState> *>(arg);
    std::shared_ptr<TapStartupState> startup = std::move(*startup_ptr);
    delete startup_ptr;

    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);

    g_esc_count = 0;
    g_tap_disable_count = 0;
    g_last_rehide_ns = 0;
    g_suppressing_dock_swipe = false;
    g_local_dock_swipe_active = false;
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
        return nullptr;
    }

    CFRunLoopSourceRef source =
        CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    if (source == nullptr) {
        CFMachPortInvalidate(tap);
        CFRelease(tap);
        signal_startup(false);
        return nullptr;
    }

    CFRunLoopRef rl = CFRunLoopGetCurrent();
    CFRunLoopAddSource(rl, source, kCFRunLoopCommonModes);
    CGEventTapEnable(tap, true);

    // Attach a lightweight session-level gesture tap for DockControl (30) + Gesture (29)
    // so Magic Mouse two-finger swipes (Spaces / full-screen switching) are intercepted in
    // ActiveRemote without interfering with the HID tap or ActiveLocal gestures.
    const CGEventMask gesture_mask =
        (1ULL << kCgsEventGesture) | (1ULL << kCgsEventDockControl);
    CFMachPortRef gesture_tap = CGEventTapCreate(
        kCGSessionEventTap,
        kCGHeadInsertEventTap,
        kCGEventTapOptionDefault,
        gesture_mask,
        KvmGestureTapCallback,
        nullptr);
    CFRunLoopSourceRef gesture_source = nullptr;
    if (gesture_tap != nullptr) {
        gesture_source =
            CFMachPortCreateRunLoopSource(kCFAllocatorDefault, gesture_tap, 0);
        if (gesture_source != nullptr) {
            CFRunLoopAddSource(rl, gesture_source, kCFRunLoopCommonModes);
            CGEventTapEnable(gesture_tap, true);
            g_gesture_tap.store(gesture_tap, std::memory_order_release);
        } else {
            CFMachPortInvalidate(gesture_tap);
            CFRelease(gesture_tap);
            gesture_tap = nullptr;
        }
    }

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
    g_gesture_tap.store(nullptr, std::memory_order_release);
    g_event_tap.store(nullptr, std::memory_order_release);

    if (gesture_tap != nullptr) {
        CGEventTapEnable(gesture_tap, false);
        CFRunLoopRemoveSource(rl, gesture_source, kCFRunLoopCommonModes);
        CFMachPortInvalidate(gesture_tap);
        CFRelease(gesture_source);
        CFRelease(gesture_tap);
    }

    CGEventTapEnable(tap, false);
    CFRunLoopRemoveSource(rl, source, kCFRunLoopCommonModes);
    CFMachPortInvalidate(tap);
    CFRelease(source);
    CFRelease(tap);
    return nullptr;
}

void JoinTapThreadLocked() {
    if (!g_tap_thread_active) {
        return;
    }
    if (pthread_equal(pthread_self(), g_tap_thread)) {
        pthread_detach(g_tap_thread);
    } else {
        pthread_join(g_tap_thread, nullptr);
    }
    g_tap_thread_active = false;
    g_tap_thread = {};
}

void StopTapLocked() {
    RestoreCursorToLocalInline();

    if (g_display_cb_registered) {
        CGDisplayRemoveReconfigurationCallback(KvmDisplayReconfigCallback, nullptr);
        g_display_cb_registered = false;
    }

    g_event_cb.store(nullptr, std::memory_order_release);
    g_display_cb.store(nullptr, std::memory_order_release);
    g_user_ctx.store(nullptr, std::memory_order_release);

    CFMachPortRef gtap = g_gesture_tap.load(std::memory_order_acquire);
    if (gtap != nullptr) {
        CGEventTapEnable(gtap, false);
    }
    CFMachPortRef tap = g_event_tap.load(std::memory_order_acquire);
    if (tap != nullptr) {
        CGEventTapEnable(tap, false);
    }
    CFRunLoopRef rl = g_run_loop.load(std::memory_order_acquire);
    if (rl != nullptr) {
        CFRunLoopStop(rl);
    }

    JoinTapThreadLocked();
    g_synthetic_gesture_passthrough.store(0, std::memory_order_release);
}

}  // namespace

extern "C" bool MacKvmHasAccessibilityPermission() {
    return AXIsProcessTrusted();
}

extern "C" bool MacKvmTapStart(
    MacKvmEventCallback event_cb,
    MacKvmDisplayCallback display_cb,
    void *user_ctx) {
    std::lock_guard<std::mutex> lock(LifecycleMutex());
    StopTapLocked();

    g_mode.store(0, std::memory_order_seq_cst);
    g_has_park.store(false, std::memory_order_release);
    g_pending_warp_budget.store(0, std::memory_order_release);
    g_synthetic_gesture_passthrough.store(0, std::memory_order_release);
    EnableBackgroundCursorControl();
    EnsureGestureSymbolsResolved();
    QueryOsMajorVersion();
    g_event_cb.store(event_cb, std::memory_order_release);
    g_display_cb.store(display_cb, std::memory_order_release);
    g_user_ctx.store(user_ctx, std::memory_order_release);

    auto startup = std::make_shared<TapStartupState>();
    auto *startup_arg = new std::shared_ptr<TapStartupState>(startup);

    if (pthread_create(&g_tap_thread, nullptr, KvmTapThreadEntry, startup_arg) != 0) {
        delete startup_arg;
        g_event_cb.store(nullptr, std::memory_order_release);
        g_display_cb.store(nullptr, std::memory_order_release);
        g_user_ctx.store(nullptr, std::memory_order_release);
        return false;
    }
    g_tap_thread_active = true;

    bool ready_ok = false;
    {
        std::unique_lock<std::mutex> lk(startup->mu);
        startup->cv.wait(lk, [&startup]() { return startup->done; });
        ready_ok = startup->ok;
    }

    if (!ready_ok) {
        JoinTapThreadLocked();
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
    std::lock_guard<std::mutex> lock(LifecycleMutex());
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

    // Clear any stale synthetic gesture passthrough balance from prior local-mode injections
    // so hardware Magic Mouse / Trackpad DockSwipes in ActiveRemote are never leaked locally.
    g_synthetic_gesture_passthrough.store(0, std::memory_order_release);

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

extern "C" void MacKvmTapSetDeskSyncHotkey(
    uint32_t slot,
    bool enabled,
    uint16_t keycode,
    uint64_t flags_mask) {
    if (slot >= kDeskSyncHotkeySlotCount) {
        return;
    }
    if (!enabled || IsForbiddenDeskSyncHotkey(keycode, flags_mask)) {
        g_desk_sync_hk_enabled[slot].store(false, std::memory_order_release);
        return;
    }
    g_desk_sync_hk_keycode[slot].store(keycode, std::memory_order_relaxed);
    g_desk_sync_hk_flags[slot].store(flags_mask & kRelevantModifierFlags, std::memory_order_relaxed);
    g_desk_sync_hk_enabled[slot].store(true, std::memory_order_release);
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
    CFMachPortRef gtap = g_gesture_tap.load(std::memory_order_acquire);
    if (gtap != nullptr) {
        CGEventTapEnable(gtap, false);
    }
    CFMachPortRef tap = g_event_tap.load(std::memory_order_acquire);
    if (tap != nullptr) {
        CGEventTapEnable(tap, false);
    }
    CGAssociateMouseAndMouseCursorPosition(true);
    if (g_cursor_hidden.exchange(false, std::memory_order_seq_cst)) {
        CGDisplayShowCursor(CGMainDisplayID());
    }
}

extern "C" uint32_t MacKvmGetOsMajorVersion() {
    return QueryOsMajorVersion();
}

extern "C" bool MacKvmIsNaturalScrollingEnabled() {
    Boolean key_exists = false;
    const Boolean val = CFPreferencesGetAppBooleanValue(
        CFSTR("com.apple.swipescrolldirection"),
        kCFPreferencesAnyApplication,
        &key_exists);
    return key_exists ? (val != false) : true;
}

extern "C" void MacKvmInjectDockSwipe(
    uint32_t motion,
    uint32_t phase,
    float progress_f,
    float vel_x_f,
    float vel_y_f) {
    if (motion != kIoHidGestureMotionHorizontal && motion != kIoHidGestureMotionVertical) {
        return;
    }
    double progress = std::isfinite(progress_f) ? static_cast<double>(progress_f) : 0.0;
    double vel_x = std::isfinite(vel_x_f) ? static_cast<double>(vel_x_f) : 0.0;
    double vel_y = std::isfinite(vel_y_f) ? static_cast<double>(vel_y_f) : 0.0;
    const uint32_t os_major = QueryOsMajorVersion();

    std::lock_guard<std::mutex> lock(InjectDockSwipeMutex());

    if (phase == kIoHidPhaseBegan) {
        if (g_inject_active) {
            PostSingleDockSwipeStep(
                g_inject_motion, kIoHidPhaseCancelled, 0.0, 0.0, 0.0, g_inject_os_major);
        }
        g_inject_active = true;
        g_inject_motion = motion;
        g_inject_has_changed = false;
        g_inject_last_progress = progress;
        g_inject_last_delta = progress;
        g_inject_os_major = os_major;
        PostSingleDockSwipeStep(motion, kIoHidPhaseBegan, progress, 0.0, 0.0, os_major);
        return;
    }

    if (phase == kIoHidPhaseChanged) {
        if (!g_inject_active) {
            g_inject_active = true;
            g_inject_motion = motion;
            g_inject_has_changed = false;
            g_inject_last_progress = 0.0;
            g_inject_last_delta = 0.0;
            g_inject_os_major = os_major;
            PostSingleDockSwipeStep(motion, kIoHidPhaseBegan, 0.0, 0.0, 0.0, os_major);
        }
        g_inject_last_delta = progress - g_inject_last_progress;
        g_inject_last_progress = progress;
        g_inject_has_changed = true;
        PostSingleDockSwipeStep(motion, kIoHidPhaseChanged, progress, 0.0, 0.0, os_major);
        return;
    }

    if (phase == kIoHidPhaseEnded) {
        const double primary_vel = (motion == kIoHidGestureMotionHorizontal) ? vel_x : vel_y;
        if (!g_inject_active) {
            if (progress == 0.0 && primary_vel == 0.0) {
                return;
            }
            g_inject_active = true;
            g_inject_motion = motion;
            g_inject_has_changed = false;
            g_inject_last_progress = 0.0;
            g_inject_last_delta = 0.0;
            g_inject_os_major = os_major;
            PostSingleDockSwipeStep(motion, kIoHidPhaseBegan, 0.0, 0.0, 0.0, os_major);
        }

        // Magic Mouse fast flicks can arrive as Began -> Ended with zero Changed frames.
        // Inject one Changed frame so Dock always sees a complete Began -> Changed -> Ended transition.
        if (!g_inject_has_changed) {
            double synth_progress = 0.0;
            if (std::fabs(progress) >= 0.05) {
                synth_progress = progress;
            } else if (primary_vel != 0.0) {
                synth_progress = std::copysign(1.0, primary_vel);
            } else if (progress != 0.0) {
                synth_progress = std::copysign(1.0, progress);
            }
            if (synth_progress != 0.0) {
                PostSingleDockSwipeStep(
                    motion, kIoHidPhaseChanged, synth_progress, 0.0, 0.0, os_major);
                progress = synth_progress;
                g_inject_last_delta = synth_progress;
                g_inject_last_progress = synth_progress;
            }
        }

        if (primary_vel == 0.0 && progress != 0.0) {
            const double fallback_vel = (g_inject_last_delta != 0.0)
                ? (g_inject_last_delta * 100.0)
                : std::copysign(400.0, progress);
            if (motion == kIoHidGestureMotionHorizontal) {
                vel_x = fallback_vel;
            } else {
                vel_y = fallback_vel;
            }
        }

        PostSingleDockSwipeStep(motion, kIoHidPhaseEnded, progress, vel_x, vel_y, os_major);
        g_inject_active = false;
        g_inject_has_changed = false;
        return;
    }

    if (phase == kIoHidPhaseCancelled) {
        if (g_inject_active) {
            PostSingleDockSwipeStep(
                g_inject_motion, kIoHidPhaseCancelled, 0.0, 0.0, 0.0, g_inject_os_major);
            g_inject_active = false;
            g_inject_has_changed = false;
        }
    }
}

extern "C" void MacKvmCancelActiveDockSwipe() {
    std::lock_guard<std::mutex> lock(InjectDockSwipeMutex());
    if (g_inject_active) {
        PostSingleDockSwipeStep(
            g_inject_motion, kIoHidPhaseCancelled, 0.0, 0.0, 0.0, g_inject_os_major);
        g_inject_active = false;
        g_inject_has_changed = false;
    }
}

#import <Carbon/Carbon.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <SystemConfiguration/SystemConfiguration.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <dlfcn.h>
#include <mutex>
#include <time.h>

static_assert(sizeof(IOPMAssertionID) == sizeof(uint32_t), "IOPMAssertionID must be 32-bit");
static_assert(kIOPMNullAssertionID == 0, "kIOPMNullAssertionID must be 0");

namespace {

constexpr uint32_t kDeskSyncEventScreenLocked = 1;
constexpr uint32_t kDeskSyncEventScreenUnlocked = 2;
constexpr uint32_t kDeskSyncEventDndEnabled = 3;
constexpr uint32_t kDeskSyncEventDndDisabled = 4;

using SacLockScreenImmediateFn = void (*)();

std::once_flag g_sacLockOnce;
SacLockScreenImmediateFn g_sacLockFn = nullptr;

void ResolveSacLockScreenOnce() {
    std::call_once(g_sacLockOnce, []() {
        void *handle = dlopen(
            "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login",
            RTLD_LAZY
        );
        if (handle == nullptr) {
            return;
        }
        void *sym = dlsym(handle, "SACLockScreenImmediate");
        if (sym != nullptr) {
            g_sacLockFn = reinterpret_cast<SacLockScreenImmediateFn>(sym);
        } else {
            dlclose(handle);
        }
    });
}

bool FallbackLockScreenViaHotkey() {
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    if (source == nullptr) {
        return false;
    }

    static constexpr CGKeyCode kModifierKeys[] = {
        kVK_Command,
        kVK_RightCommand,
        kVK_Control,
        kVK_RightControl,
        kVK_Option,
        kVK_RightOption,
        kVK_Shift,
        kVK_RightShift,
    };
    for (CGKeyCode key : kModifierKeys) {
        CGEventRef up = CGEventCreateKeyboardEvent(source, key, false);
        if (up != nullptr) {
            CGEventSetFlags(up, 0);
            CGEventPost(kCGHIDEventTap, up);
            CFRelease(up);
        }
    }

    const CGEventFlags lockFlags =
        static_cast<CGEventFlags>(kCGEventFlagMaskControl | kCGEventFlagMaskCommand);
    CGEventRef qDown = CGEventCreateKeyboardEvent(source, kVK_ANSI_Q, true);
    CGEventRef qUp = CGEventCreateKeyboardEvent(source, kVK_ANSI_Q, false);
    bool posted = false;
    if (qDown != nullptr && qUp != nullptr) {
        CGEventSetFlags(qDown, lockFlags);
        CGEventSetFlags(qUp, lockFlags);
        CGEventPost(kCGHIDEventTap, qDown);
        CGEventPost(kCGHIDEventTap, qUp);
        posted = true;
    }
    if (qDown != nullptr) {
        CFRelease(qDown);
    }
    if (qUp != nullptr) {
        CFRelease(qUp);
    }
    CFRelease(source);
    return posted;
}

std::mutex g_observerMutex;
void (*g_observerCallback)(uint32_t) = nullptr;
uint64_t g_observerGeneration = 0;

} // namespace

@interface VibeDeskSyncNotificationTarget : NSObject {
    uint64_t _generation;
    dispatch_queue_t _queue;
}
- (instancetype)initWithGeneration:(uint64_t)generation queue:(dispatch_queue_t)queue;
- (void)handleNotification:(NSNotification *)note;
@end

@implementation VibeDeskSyncNotificationTarget

- (instancetype)initWithGeneration:(uint64_t)generation queue:(dispatch_queue_t)queue {
    self = [super init];
    if (self != nil) {
        _generation = generation;
        _queue = queue;
    }
    return self;
}

- (void)handleNotification:(NSNotification *)note {
    @autoreleasepool {
        NSString *name = [note name];
        uint32_t eventCode = 0;
        if ([name isEqualToString:@"com.apple.screenIsLocked"]) {
            eventCode = kDeskSyncEventScreenLocked;
        } else if ([name isEqualToString:@"com.apple.screenIsUnlocked"]) {
            eventCode = kDeskSyncEventScreenUnlocked;
        } else if ([name isEqualToString:@"_NSDoNotDisturbEnabledNotification"]) {
            eventCode = kDeskSyncEventDndEnabled;
        } else if ([name isEqualToString:@"_NSDoNotDisturbDisabledNotification"]) {
            eventCode = kDeskSyncEventDndDisabled;
        }
        if (eventCode == 0 || _queue == nil) {
            return;
        }
        const uint64_t generation = _generation;
        dispatch_async(_queue, ^{
            @autoreleasepool {
                void (*cb)(uint32_t) = nullptr;
                {
                    std::lock_guard<std::mutex> cbLock(g_observerMutex);
                    if (g_observerGeneration == generation) {
                        cb = g_observerCallback;
                    }
                }
                if (cb != nullptr) {
                    cb(eventCode);
                }
            }
        });
    }
}

@end

namespace {

VibeDeskSyncNotificationTarget *g_observerTarget = nil;

void UnregisterObserverTarget(VibeDeskSyncNotificationTarget *target) {
    if (target == nil) {
        return;
    }
    @autoreleasepool {
        @try {
            [[NSDistributedNotificationCenter defaultCenter] removeObserver:target];
        } @catch (NSException *) {
        }
    }
}

bool ExtractBatteryPercentFromDesc(CFDictionaryRef desc, int32_t *out_percent) {
    if (desc == nullptr || out_percent == nullptr) {
        return false;
    }
    CFTypeRef presentVal = CFDictionaryGetValue(desc, CFSTR(kIOPSIsPresentKey));
    if (presentVal != nullptr &&
        CFGetTypeID(presentVal) == CFBooleanGetTypeID() &&
        !CFBooleanGetValue(static_cast<CFBooleanRef>(presentVal))) {
        return false;
    }

    CFTypeRef curVal = CFDictionaryGetValue(desc, CFSTR(kIOPSCurrentCapacityKey));
    CFTypeRef maxVal = CFDictionaryGetValue(desc, CFSTR(kIOPSMaxCapacityKey));
    if (curVal == nullptr || maxVal == nullptr ||
        CFGetTypeID(curVal) != CFNumberGetTypeID() ||
        CFGetTypeID(maxVal) != CFNumberGetTypeID()) {
        return false;
    }

    int64_t cur = 0;
    int64_t max = 0;
    if (!CFNumberGetValue(static_cast<CFNumberRef>(curVal), kCFNumberSInt64Type, &cur) ||
        !CFNumberGetValue(static_cast<CFNumberRef>(maxVal), kCFNumberSInt64Type, &max)) {
        return false;
    }
    if (max <= 0 || cur < 0) {
        return false;
    }
    const int64_t pct = std::clamp<int64_t>((cur * 100) / max, 0, 100);
    *out_percent = static_cast<int32_t>(pct);
    return true;
}

constexpr size_t kKeepAwakeSlotCount = 16;
std::atomic<uint32_t> g_keepAwakeSlots[kKeepAwakeSlotCount] = {};

std::mutex g_wakeDisplayMutex;
std::atomic<uint32_t> g_wakeDisplayAssertionId{kIOPMNullAssertionID};
std::atomic<uint64_t> g_lastAsleepWakeNs{0};
std::atomic<uint64_t> g_lastAwakeActivityNs{0};
constexpr uint64_t kAsleepWakeThrottleNs = 1000000000ULL;     // 1s
constexpr uint64_t kAwakeActivityThrottleNs = 30000000000ULL; // 30s

bool TryAcquireThrottleSlot(
    std::atomic<uint64_t> &lastNsSlot,
    uint64_t nowNs,
    uint64_t intervalNs
) {
    uint64_t prevNs = lastNsSlot.load(std::memory_order_acquire);
    while (true) {
        if (prevNs != 0 && nowNs >= prevNs && (nowNs - prevNs) < intervalNs) {
            return false;
        }
        if (lastNsSlot.compare_exchange_weak(
                prevNs,
                nowNs,
                std::memory_order_acq_rel,
                std::memory_order_acquire
            )) {
            return true;
        }
    }
}

} // namespace

extern "C" bool MacDeskSyncLockScreenImmediate() {
    ResolveSacLockScreenOnce();
    if (g_sacLockFn != nullptr) {
        @autoreleasepool {
            @try {
                g_sacLockFn();
                return true;
            } @catch (NSException *) {
            }
        }
    }
    return FallbackLockScreenViaHotkey();
}

extern "C" bool MacDeskSyncWakeDisplay() {
    std::lock_guard<std::mutex> lock(g_wakeDisplayMutex);
    const IOPMAssertionID cachedId =
        static_cast<IOPMAssertionID>(g_wakeDisplayAssertionId.load(std::memory_order_acquire));
    IOPMAssertionID assertionId = cachedId;
    IOReturn ret = IOPMAssertionDeclareUserActivity(
        CFSTR("VibeRemote Desk Sync Wake"),
        kIOPMUserActiveLocal,
        &assertionId
    );
    if ((ret != kIOReturnSuccess || assertionId == kIOPMNullAssertionID) &&
        cachedId != kIOPMNullAssertionID) {
        assertionId = kIOPMNullAssertionID;
        ret = IOPMAssertionDeclareUserActivity(
            CFSTR("VibeRemote Desk Sync Wake"),
            kIOPMUserActiveLocal,
            &assertionId
        );
    }
    if (ret != kIOReturnSuccess || assertionId == kIOPMNullAssertionID) {
        g_wakeDisplayAssertionId.store(kIOPMNullAssertionID, std::memory_order_release);
        return false;
    }

    // Preserve powerd's native `gDisplaySleepTimer * 60` timeout and
    // `kIOPMAssertionTimeoutActionRelease` set by `IOPMAssertionDeclareUserActivity`:
    // shortening it to a fixed few seconds causes Apple Silicon `powerd` to invoke `dimDisplay()`
    // right after unlock when no physical HID `UserIsActive` assertion exists yet, whereas a
    // locked screen still turns off via loginwindow's short lock-screen idle timer.
    g_wakeDisplayAssertionId.store(static_cast<uint32_t>(assertionId), std::memory_order_release);
    const uint64_t nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    g_lastAwakeActivityNs.store(nowNs, std::memory_order_release);
    return true;
}

extern "C" bool MacDeskSyncReportRemoteInputActivity() {
    const CGDirectDisplayID mainId = CGMainDisplayID();
    const bool asleep = (mainId == kCGNullDirectDisplay) || CGDisplayIsAsleep(mainId);
    const uint64_t nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (asleep) {
        if (!TryAcquireThrottleSlot(g_lastAsleepWakeNs, nowNs, kAsleepWakeThrottleNs)) {
            return false;
        }
    } else {
        if (!TryAcquireThrottleSlot(g_lastAwakeActivityNs, nowNs, kAwakeActivityThrottleNs)) {
            return false;
        }
    }
    return MacDeskSyncWakeDisplay();
}

extern "C" bool MacDeskSyncIsMainDisplayAsleep() {
    const CGDirectDisplayID mainId = CGMainDisplayID();
    return mainId != kCGNullDirectDisplay && CGDisplayIsAsleep(mainId);
}

extern "C" double MacDeskSyncHidIdleSeconds() {
    const CFTimeInterval secs = CGEventSourceSecondsSinceLastEventType(
        kCGEventSourceStateHIDSystemState,
        kCGAnyInputEventType
    );
    if (!std::isfinite(secs) || secs < 0.0) {
        return -1.0;
    }
    return static_cast<double>(secs);
}

extern "C" bool MacDeskSyncIsScreenLocked() {
    CFDictionaryRef dict = CGSessionCopyCurrentDictionary();
    if (dict == nullptr) {
        return false;
    }
    bool locked = false;
    CFTypeRef val = CFDictionaryGetValue(dict, CFSTR("CGSSessionScreenIsLocked"));
    if (val != nullptr && CFGetTypeID(val) == CFBooleanGetTypeID()) {
        locked = CFBooleanGetValue(static_cast<CFBooleanRef>(val));
    }
    CFRelease(dict);
    return locked;
}

extern "C" bool MacDeskSyncStartObserver(void (*callback)(uint32_t event_code)) {
    if (callback == nullptr) {
        return false;
    }

    VibeDeskSyncNotificationTarget *oldTarget = nil;
    VibeDeskSyncNotificationTarget *failedTarget = nil;
    bool registered = false;

    @autoreleasepool {
        @try {
            dispatch_queue_t newQueue =
                dispatch_queue_create("com.viberemote.desk_sync.observer", DISPATCH_QUEUE_SERIAL);
            if (newQueue == nullptr) {
                return false;
            }

            NSDistributedNotificationCenter *center =
                [NSDistributedNotificationCenter defaultCenter];
            NSString *const names[] = {
                @"com.apple.screenIsLocked",
                @"com.apple.screenIsUnlocked",
                @"_NSDoNotDisturbEnabledNotification",
                @"_NSDoNotDisturbDisabledNotification",
            };

            std::lock_guard<std::mutex> lock(g_observerMutex);
            const uint64_t generation = g_observerGeneration + 1;
            VibeDeskSyncNotificationTarget *newTarget =
                [[VibeDeskSyncNotificationTarget alloc] initWithGeneration:generation
                                                                     queue:newQueue];
            if (newTarget == nil) {
                return false;
            }

            @try {
                for (NSString *name : names) {
                    [center addObserver:newTarget
                               selector:@selector(handleNotification:)
                                   name:name
                                 object:nil
                     suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
                }
            } @catch (NSException *) {
                failedTarget = newTarget;
                registered = false;
            }

            if (failedTarget == nil) {
                oldTarget = g_observerTarget;
                g_observerGeneration = generation;
                g_observerCallback = callback;
                g_observerTarget = newTarget;
                registered = true;
            }
        } @catch (NSException *) {
            registered = false;
        }
    }

    UnregisterObserverTarget(failedTarget);
    UnregisterObserverTarget(oldTarget);
    return registered;
}

extern "C" void MacDeskSyncStopObserver() {
    VibeDeskSyncNotificationTarget *oldTarget = nil;
    {
        std::lock_guard<std::mutex> lock(g_observerMutex);
        ++g_observerGeneration;
        g_observerCallback = nullptr;
        oldTarget = g_observerTarget;
        g_observerTarget = nil;
    }
    UnregisterObserverTarget(oldTarget);
}

extern "C" bool MacDeskSyncIsOnAcPower() {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (info == nullptr) {
        return false;
    }
    bool onAc = false;
    CFStringRef powerType = IOPSGetProvidingPowerSourceType(info);
    if (powerType != nullptr) {
        onAc = (CFStringCompare(powerType, CFSTR(kIOPSACPowerValue), 0) == kCFCompareEqualTo);
    }
    CFRelease(info);
    return onAc;
}

extern "C" int32_t MacDeskSyncBatteryPercent() {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (info == nullptr) {
        return -1;
    }
    CFArrayRef list = IOPSCopyPowerSourcesList(info);
    if (list == nullptr) {
        CFRelease(info);
        return -1;
    }

    int32_t fallbackPercent = -1;
    int32_t internalPercent = -1;
    const CFIndex count = CFArrayGetCount(list);
    for (CFIndex i = 0; i < count; ++i) {
        CFTypeRef ps = CFArrayGetValueAtIndex(list, i);
        CFDictionaryRef desc = IOPSGetPowerSourceDescription(info, ps);
        if (desc == nullptr) {
            continue;
        }
        int32_t pct = -1;
        if (!ExtractBatteryPercentFromDesc(desc, &pct)) {
            continue;
        }
        CFTypeRef typeVal = CFDictionaryGetValue(desc, CFSTR(kIOPSTypeKey));
        const bool isInternal =
            (typeVal != nullptr &&
             CFGetTypeID(typeVal) == CFStringGetTypeID() &&
             CFStringCompare(
                 static_cast<CFStringRef>(typeVal),
                 CFSTR(kIOPSInternalBatteryType),
                 0
             ) == kCFCompareEqualTo);
        if (isInternal) {
            internalPercent = pct;
            break;
        }
        if (fallbackPercent < 0) {
            fallbackPercent = pct;
        }
    }

    CFRelease(list);
    CFRelease(info);
    return internalPercent >= 0 ? internalPercent : fallbackPercent;
}

extern "C" uint32_t MacDeskSyncCreateKeepAwakeAssertion() {
    IOPMAssertionID assertionId = kIOPMNullAssertionID;
    const IOReturn ret = IOPMAssertionCreateWithName(
        kIOPMAssertionTypePreventUserIdleSystemSleep,
        kIOPMAssertionLevelOn,
        CFSTR("VibeRemote Desk Sync Keep Awake"),
        &assertionId
    );
    if (ret != kIOReturnSuccess || assertionId == kIOPMNullAssertionID) {
        return 0;
    }
    for (auto &slot : g_keepAwakeSlots) {
        uint32_t expected = 0;
        if (slot.compare_exchange_strong(expected, assertionId, std::memory_order_acq_rel)) {
            return assertionId;
        }
    }
    IOPMAssertionRelease(assertionId);
    return 0;
}

extern "C" bool MacDeskSyncReleaseKeepAwakeAssertion(uint32_t assertion_id) {
    if (assertion_id == 0) {
        return false;
    }
    for (auto &slot : g_keepAwakeSlots) {
        uint32_t expected = assertion_id;
        if (slot.compare_exchange_strong(expected, 0, std::memory_order_acq_rel)) {
            return IOPMAssertionRelease(static_cast<IOPMAssertionID>(assertion_id)) ==
                   kIOReturnSuccess;
        }
    }
    return false;
}

// Used by atexit shutdown hook: lock-free, allocation-free, zero logging.
extern "C" void MacDeskSyncReleaseAllKeepAwakeSilent() {
    for (auto &slot : g_keepAwakeSlots) {
        const uint32_t id = slot.exchange(0, std::memory_order_acq_rel);
        if (id != 0) {
            IOPMAssertionRelease(static_cast<IOPMAssertionID>(id));
        }
    }
    const uint32_t wakeId =
        g_wakeDisplayAssertionId.exchange(kIOPMNullAssertionID, std::memory_order_acq_rel);
    g_lastAsleepWakeNs.store(0, std::memory_order_release);
    g_lastAwakeActivityNs.store(0, std::memory_order_release);
    if (wakeId != kIOPMNullAssertionID) {
        IOPMAssertionRelease(static_cast<IOPMAssertionID>(wakeId));
    }
}

extern "C" bool MacDeskSyncIsWiredEthernetIface(const char *bsd_name) {
    if (bsd_name == nullptr || bsd_name[0] == '\0') {
        return false;
    }
    bool isWiredEthernet = false;
    @autoreleasepool {
        @try {
            CFStringRef targetBsd = CFStringCreateWithCString(
                kCFAllocatorDefault,
                bsd_name,
                kCFStringEncodingUTF8
            );
            if (targetBsd == nullptr) {
                return false;
            }
            CFArrayRef interfaces = SCNetworkInterfaceCopyAll();
            if (interfaces != nullptr) {
                const CFIndex count = CFArrayGetCount(interfaces);
                for (CFIndex i = 0; i < count; ++i) {
                    SCNetworkInterfaceRef iface =
                        static_cast<SCNetworkInterfaceRef>(CFArrayGetValueAtIndex(interfaces, i));
                    if (iface == nullptr) {
                        continue;
                    }
                    CFStringRef ifaceBsd = SCNetworkInterfaceGetBSDName(iface);
                    if (ifaceBsd == nullptr ||
                        CFStringCompare(ifaceBsd, targetBsd, 0) != kCFCompareEqualTo) {
                        continue;
                    }
                    CFStringRef ifaceType = SCNetworkInterfaceGetInterfaceType(iface);
                    if (ifaceType != nullptr &&
                        CFStringCompare(
                            ifaceType,
                            kSCNetworkInterfaceTypeEthernet,
                            0
                        ) == kCFCompareEqualTo) {
                        isWiredEthernet = true;
                    }
                    break;
                }
                CFRelease(interfaces);
            }
            CFRelease(targetBsd);
        } @catch (NSException *) {
            isWiredEthernet = false;
        }
    }
    return isWiredEthernet;
}

#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#include <IOKit/hidsystem/IOHIDParameter.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#import <Network/Network.h>
#include <Carbon/Carbon.h>
#include <CoreAudio/CoreAudio.h>
#include <Security/Authorization.h>
#include <Security/AuthorizationTags.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <dispatch/dispatch.h>

#include <CoreGraphics/CoreGraphics.h>
#include <net/if.h>
#include <net/if_media.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <vector>
#include <map>
#include <set>
#include <mutex>
#include <string>

extern "C" bool CanUseNewApiForScreenCaptureCheck() {
    #ifdef NO_InputMonitoringAuthStatus
    return false;
    #else
    NSOperatingSystemVersion version = [[NSProcessInfo processInfo] operatingSystemVersion];
    return version.majorVersion >= 11;
    #endif
}

extern "C" uint32_t majorVersion() {
    NSOperatingSystemVersion version = [[NSProcessInfo processInfo] operatingSystemVersion];
    return version.majorVersion;
}

extern "C" bool IsCanScreenRecording(bool prompt) {
    #ifdef NO_InputMonitoringAuthStatus
    return false;
    #else
    bool res = CGPreflightScreenCaptureAccess();
    if (!res && prompt) {
        CGRequestScreenCaptureAccess();
    }
    return res;
    #endif
}


// https://github.com/codebytere/node-mac-permissions/blob/main/permissions.mm

extern "C" bool InputMonitoringAuthStatus(bool prompt) {
    #ifdef NO_InputMonitoringAuthStatus
    return true;
    #else
    if (floor(NSAppKitVersionNumber) >= NSAppKitVersionNumber10_15) {
        IOHIDAccessType theType = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent);
        NSLog(@"IOHIDCheckAccess = %d, kIOHIDAccessTypeGranted = %d", theType, kIOHIDAccessTypeGranted);
        switch (theType) {
            case kIOHIDAccessTypeGranted:
                return true;
                break;
            case kIOHIDAccessTypeDenied: {
                if (prompt) {
                    NSString *urlString = @"x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent";
                    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:urlString]];
                }
                break;
            }
            case kIOHIDAccessTypeUnknown: {
                if (prompt) {
                    bool result = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent);
                    NSLog(@"IOHIDRequestAccess result = %d", result);
                }
                break;
            }
            default:
                break;
        }
    } else {
        return true;
    }
    return false;
    #endif
}

extern "C" bool Elevate(char* process, char** args) {
    AuthorizationRef authRef;
    OSStatus status;

    status = AuthorizationCreate(NULL, kAuthorizationEmptyEnvironment,
                                kAuthorizationFlagDefaults, &authRef);
    if (status != errAuthorizationSuccess) {
        printf("Failed to create AuthorizationRef\n");
        return false;
    }

    AuthorizationItem authItem = {kAuthorizationRightExecute, 0, NULL, 0};
    AuthorizationRights authRights = {1, &authItem};
    AuthorizationFlags flags = kAuthorizationFlagDefaults |
                                kAuthorizationFlagInteractionAllowed |
                                kAuthorizationFlagPreAuthorize |
                                kAuthorizationFlagExtendRights;
    status = AuthorizationCopyRights(authRef, &authRights, kAuthorizationEmptyEnvironment, flags, NULL);
    if (status != errAuthorizationSuccess) {
        printf("Failed to authorize\n");
        return false;
    }

    if (process != NULL) {
        FILE *pipe = NULL;
        status = AuthorizationExecuteWithPrivileges(authRef, process, kAuthorizationFlagDefaults, args, &pipe);
        if (status != errAuthorizationSuccess) {
            printf("Failed to run as root\n");
            AuthorizationFree(authRef, kAuthorizationFlagDefaults);
            return false;
        }
    }

    AuthorizationFree(authRef, kAuthorizationFlagDefaults);
    return true;
}

extern "C" bool MacCheckAdminAuthorization() {
    return Elevate(NULL, NULL);
}

// https://gist.github.com/briankc/025415e25900750f402235dbf1b74e42
extern "C" float BackingScaleFactor(uint32_t display) {
    @autoreleasepool {
        NSArray<NSScreen *> *screens = [NSScreen screens];
        for (NSScreen *screen in screens) {
            NSDictionary *deviceDescription = [screen deviceDescription];
            NSNumber *screenNumber = [deviceDescription objectForKey:@"NSScreenNumber"];
            CGDirectDisplayID screenDisplayID = [screenNumber unsignedIntValue];
            if (screenDisplayID == display) {
                return [screen backingScaleFactor];
            }
        }
        return 1;
    }
}

// https://github.com/jhford/screenresolution/blob/master/cg_utils.c
// https://github.com/jdoupe/screenres/blob/master/setgetscreen.m

size_t bitDepth(CGDisplayModeRef mode) {
    size_t depth = 0;
    // Deprecated, same display same bpp? 
    // https://stackoverflow.com/questions/8210824/how-to-avoid-cgdisplaymodecopypixelencoding-to-get-bpp
    // https://github.com/libsdl-org/SDL/pull/6628
	CFStringRef pixelEncoding = CGDisplayModeCopyPixelEncoding(mode);	
    if (pixelEncoding == NULL) {
        return depth;
    }
    // my numerical representation for kIO16BitFloatPixels and kIO32bitFloatPixels	
    // are made up and possibly non-sensical	
    if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO32BitFloatPixels), kCFCompareCaseInsensitive)) {	
        depth = 96;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO64BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 64;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO16BitFloatPixels), kCFCompareCaseInsensitive)) {	
        depth = 48;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(IO32BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 32;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO30BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 30;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(IO16BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 16;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(IO8BitIndexedPixels), kCFCompareCaseInsensitive)) {	
        depth = 8;	
    }	
    CFRelease(pixelEncoding);	
    return depth;	
}

static bool isHiDPIMode(CGDisplayModeRef mode) {
    // Check if the mode is HiDPI by comparing pixel width to width
    // If pixel width is greater than width, it's a HiDPI mode
    return CGDisplayModeGetPixelWidth(mode) > CGDisplayModeGetWidth(mode);
}

CFArrayRef getAllModes(CGDirectDisplayID display) {
    // Create options dictionary to include HiDPI modes
    CFMutableDictionaryRef options = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        0,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    // Include HiDPI modes
    CFDictionarySetValue(options, kCGDisplayShowDuplicateLowResolutionModes, kCFBooleanTrue);
    CFArrayRef allModes = CGDisplayCopyAllDisplayModes(display, options);
    CFRelease(options);
    return allModes;
}

extern "C" bool MacGetModeNum(CGDirectDisplayID display, uint32_t *numModes) {
    CFArrayRef allModes = getAllModes(display);
    if (allModes == NULL) {
        return false;
    }
    *numModes = CFArrayGetCount(allModes);
    CFRelease(allModes);
    return true;
}

extern "C" bool MacGetModes(CGDirectDisplayID display, uint32_t *widths, uint32_t *heights, bool *hidpis, uint32_t max, uint32_t *numModes) {
    CGDisplayModeRef currentMode = CGDisplayCopyDisplayMode(display);
    if (currentMode == NULL) {
        return false;
    }
    CFArrayRef allModes = getAllModes(display);
    if (allModes == NULL) {
        CGDisplayModeRelease(currentMode);
        return false;
    }
    uint32_t allModeCount = CFArrayGetCount(allModes);
    uint32_t realNum = 0;
    for (uint32_t i = 0; i < allModeCount && realNum < max; i++) {
        CGDisplayModeRef mode = (CGDisplayModeRef)CFArrayGetValueAtIndex(allModes, i);
        if (CGDisplayModeGetRefreshRate(currentMode) == CGDisplayModeGetRefreshRate(mode) &&
            bitDepth(currentMode) == bitDepth(mode)) {
            widths[realNum] = (uint32_t)CGDisplayModeGetWidth(mode);
            heights[realNum] = (uint32_t)CGDisplayModeGetHeight(mode);
            hidpis[realNum] = isHiDPIMode(mode);
            realNum++;
        }
    }
    *numModes = realNum;
    CGDisplayModeRelease(currentMode);
    CFRelease(allModes);
    return true;
}

extern "C" bool MacGetMode(CGDirectDisplayID display, uint32_t *width, uint32_t *height) {
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display);
    if (mode == NULL) {
        return false;
    }
    *width = (uint32_t)CGDisplayModeGetWidth(mode);
    *height = (uint32_t)CGDisplayModeGetHeight(mode);
    CGDisplayModeRelease(mode);
    return true;
}

extern "C" bool MacGetModeEx(
    CGDirectDisplayID display,
    uint32_t *width,
    uint32_t *height,
    bool *isHiDPI,
    double *refreshRate
) {
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display);
    if (mode == NULL) {
        return false;
    }
    if (width != NULL) {
        *width = (uint32_t)CGDisplayModeGetWidth(mode);
    }
    if (height != NULL) {
        *height = (uint32_t)CGDisplayModeGetHeight(mode);
    }
    if (isHiDPI != NULL) {
        *isHiDPI = isHiDPIMode(mode);
    }
    if (refreshRate != NULL) {
        *refreshRate = CGDisplayModeGetRefreshRate(mode);
    }
    CGDisplayModeRelease(mode);
    return true;
}

static bool setDisplayToMode(CGDirectDisplayID display, CGDisplayModeRef mode) {
    CGError rc;
    CGDisplayConfigRef config;
    rc = CGBeginDisplayConfiguration(&config);
    if (rc != kCGErrorSuccess) {
        return false;
    }
    rc = CGConfigureDisplayWithDisplayMode(config, display, mode, NULL);
    if (rc != kCGErrorSuccess) {
        CGCancelDisplayConfiguration(config);
        return false;
    }
    rc = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    if (rc != kCGErrorSuccess) {
        return false;
    }
    return true;
}

static bool refreshRateMatches(double a, double b) {
    return std::fabs(a - b) < 0.5;
}

static bool isSameDisplayMode(CGDisplayModeRef a, CGDisplayModeRef b) {
    return CGDisplayModeGetWidth(a) == CGDisplayModeGetWidth(b) &&
           CGDisplayModeGetHeight(a) == CGDisplayModeGetHeight(b) &&
           CGDisplayModeGetPixelWidth(a) == CGDisplayModeGetPixelWidth(b) &&
           CGDisplayModeGetPixelHeight(a) == CGDisplayModeGetPixelHeight(b) &&
           bitDepth(a) == bitDepth(b) &&
           refreshRateMatches(CGDisplayModeGetRefreshRate(a), CGDisplayModeGetRefreshRate(b));
}

struct MacDisplayModeCandidate {
    uint32_t width;
    uint32_t height;
    bool is_hidpi;
    uint32_t bit_depth;
    double refresh_rate;
};

static bool isBetterRefreshCandidate(
    double candidateRefresh,
    double bestRefresh,
    double targetRefresh
) {
    if (targetRefresh > 0.0) {
        double candDiff = std::fabs(candidateRefresh - targetRefresh);
        double bestDiff = std::fabs(bestRefresh - targetRefresh);
        if (candDiff + 1e-6 < bestDiff) {
            return true;
        }
        if (std::fabs(candDiff - bestDiff) <= 1e-6) {
            return candidateRefresh > bestRefresh;
        }
        return false;
    }
    return candidateRefresh > bestRefresh;
}

extern "C" int32_t MacSelectDisplayModeIndex(
    const MacDisplayModeCandidate *modes,
    uint32_t count,
    uint32_t targetWidth,
    uint32_t targetHeight,
    bool preferHiDPI,
    bool exactHiDPI,
    double preferredRefreshRate,
    uint32_t currentBitDepth,
    double currentRefreshRate
) {
    if (modes == NULL || count == 0) {
        return -1;
    }
    int32_t bestIdx = -1;
    int bestTier = 5;
    double bestRefresh = -1.0;
    double targetRefresh = exactHiDPI
        ? (preferredRefreshRate > 0.0 ? preferredRefreshRate : 0.0)
        : (preferredRefreshRate > 0.0 ? preferredRefreshRate : currentRefreshRate);
    for (uint32_t i = 0; i < count; i++) {
        const MacDisplayModeCandidate &m = modes[i];
        if (m.width != targetWidth || m.height != targetHeight) {
            continue;
        }
        bool hidpiMatch = (m.is_hidpi == preferHiDPI);
        bool depthMatch = (m.bit_depth == currentBitDepth);
        int tier = 5;
        if (!exactHiDPI) {
            if (!depthMatch) {
                continue;
            }
            bool refreshMatch = refreshRateMatches(m.refresh_rate, targetRefresh);
            if (hidpiMatch && refreshMatch) {
                tier = 1;
            } else if (hidpiMatch) {
                tier = 2;
            } else if (refreshMatch) {
                tier = 3;
            } else {
                tier = 4;
            }
        } else {
            bool refreshMatch = (preferredRefreshRate > 0.0) &&
                                refreshRateMatches(m.refresh_rate, preferredRefreshRate);
            if (hidpiMatch && depthMatch && refreshMatch) {
                tier = 1;
            } else if (hidpiMatch && depthMatch) {
                tier = 2;
            } else if (hidpiMatch) {
                tier = 3;
            } else {
                tier = 4;
            }
        }
        if (tier < bestTier ||
            (tier == bestTier &&
             isBetterRefreshCandidate(m.refresh_rate, bestRefresh, targetRefresh))) {
            bestTier = tier;
            bestIdx = (int32_t)i;
            bestRefresh = m.refresh_rate;
        }
    }
    return bestIdx;
}

extern "C" bool MacSetModeEx(
    CGDirectDisplayID display,
    uint32_t width,
    uint32_t height,
    bool preferHiDPI,
    bool exactHiDPI,
    double preferredRefreshRate
) {
    bool ret = false;
    CGDisplayModeRef currentMode = CGDisplayCopyDisplayMode(display);
    if (currentMode == NULL) {
        return ret;
    }
    CFArrayRef allModes = getAllModes(display);
    if (allModes == NULL) {
        CGDisplayModeRelease(currentMode);
        return ret;
    }

    CFIndex numModes = CFArrayGetCount(allModes);
    std::vector<MacDisplayModeCandidate> candidates;
    candidates.reserve((size_t)numModes);
    for (CFIndex i = 0; i < numModes; i++) {
        CGDisplayModeRef mode = (CGDisplayModeRef)CFArrayGetValueAtIndex(allModes, i);
        MacDisplayModeCandidate c;
        c.width = (uint32_t)CGDisplayModeGetWidth(mode);
        c.height = (uint32_t)CGDisplayModeGetHeight(mode);
        c.is_hidpi = isHiDPIMode(mode);
        c.bit_depth = (uint32_t)bitDepth(mode);
        c.refresh_rate = CGDisplayModeGetRefreshRate(mode);
        candidates.push_back(c);
    }

    int32_t bestIdx = MacSelectDisplayModeIndex(
        candidates.data(),
        (uint32_t)candidates.size(),
        width,
        height,
        preferHiDPI,
        exactHiDPI,
        preferredRefreshRate,
        (uint32_t)bitDepth(currentMode),
        CGDisplayModeGetRefreshRate(currentMode)
    );

    if (bestIdx >= 0 && bestIdx < numModes) {
        CGDisplayModeRef bestMode = (CGDisplayModeRef)CFArrayGetValueAtIndex(allModes, bestIdx);
        if (isSameDisplayMode(bestMode, currentMode)) {
            ret = true;
        } else {
            ret = setDisplayToMode(display, bestMode);
        }
    }

    CGDisplayModeRelease(currentMode);
    CFRelease(allModes);
    return ret;
}

extern "C" bool MacSetMode(CGDirectDisplayID display, uint32_t width, uint32_t height, bool tryHiDPI)
{
    return MacSetModeEx(display, width, height, tryHiDPI, false, 0.0);
}

static CFMachPortRef g_eventTap = NULL;
static CFRunLoopSourceRef g_runLoopSource = NULL;
static std::mutex g_privacyModeMutex;
static bool g_privacyModeActive = false;

// Flag to request asynchronous shutdown of privacy mode.
// This is set by DisplayReconfigurationCallback when an error occurs, instead of calling
// TurnOffPrivacyModeInternal() directly from within the callback. This avoids potential
// issues with unregistering a callback from within itself, which is not explicitly
// guaranteed to be safe by Apple documentation.
static bool g_privacyModeShutdownRequested = false;
static bool g_privacyModeShutdownByLocalEscape = false;

// Timestamp of the last display reconfiguration event (in milliseconds).
// Used for debouncing rapid successive changes (e.g., multiple resolution changes).
static uint64_t g_lastReconfigTimestamp = 0;

// Flag indicating whether a delayed blackout reapplication is already scheduled.
// Prevents multiple concurrent delayed tasks from being created.
static bool g_blackoutReapplicationScheduled = false;

// Use CFStringRef (UUID) as key instead of CGDirectDisplayID for stability across reconnections
// CGDirectDisplayID can change when displays are reconnected, but UUID remains stable
static std::map<std::string, std::vector<CGGammaValue>> g_originalGammas;

// The event source user data value used by enigo library for injected events.
// This allows us to distinguish remote input (which should be allowed) from local physical input.
// See: libs/enigo/src/macos/macos_impl.rs - ENIGO_INPUT_EXTRA_VALUE
static const int64_t ENIGO_INPUT_EXTRA_VALUE = 100;

// Duration in milliseconds to monitor and enforce blackout after display reconfiguration.
// macOS may restore default gamma (via ColorSync) at unpredictable times after display changes,
// so we need to actively monitor and reapply blackout during this period.
static const int64_t DISPLAY_RECONFIG_MONITOR_DURATION_MS = 5000;

// Interval in milliseconds between gamma checks during the monitoring period.
static const int64_t GAMMA_CHECK_INTERVAL_MS = 200;

// Helper function to get UUID string from DisplayID
static std::string GetDisplayUUID(CGDirectDisplayID displayId) {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(displayId);
    if (uuid == NULL) {
        return "";
    }
    CFStringRef uuidStr = CFUUIDCreateString(kCFAllocatorDefault, uuid);
    CFRelease(uuid);
    if (uuidStr == NULL) {
        return "";
    }
    char buffer[128];
    if (CFStringGetCString(uuidStr, buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
        CFRelease(uuidStr);
        return std::string(buffer);
    }
    CFRelease(uuidStr);
    return "";
}

// Helper function to find DisplayID by UUID from current online displays
static CGDirectDisplayID FindDisplayIdByUUID(const std::string& targetUuid) {
    uint32_t count = 0;
    CGGetOnlineDisplayList(0, NULL, &count);
    if (count == 0) return kCGNullDirectDisplay;
    
    std::vector<CGDirectDisplayID> displays(count);
    CGGetOnlineDisplayList(count, displays.data(), &count);
    
    for (uint32_t i = 0; i < count; i++) {
        std::string uuid = GetDisplayUUID(displays[i]);
        if (uuid == targetUuid) {
            return displays[i];
        }
    }
    return kCGNullDirectDisplay;
}

// Helper function to restore gamma values for all displays in g_originalGammas.
// Returns true if all displays were restored successfully, false if any failed.
// Note: This function does NOT clear g_originalGammas - caller should do that if needed.
static bool RestoreAllGammas() {
    bool allSuccess = true;
    for (auto const& [uuid, gamma] : g_originalGammas) {
        CGDirectDisplayID d = FindDisplayIdByUUID(uuid);
        if (d == kCGNullDirectDisplay) {
            NSLog(@"Display with UUID %s no longer online, skipping gamma restore", uuid.c_str());
            continue;
        }
        
        uint32_t sampleCount = gamma.size() / 3;
        if (sampleCount > 0) {
            const CGGammaValue* red = gamma.data();
            const CGGammaValue* green = red + sampleCount;
            const CGGammaValue* blue = green + sampleCount;
            CGError error = CGSetDisplayTransferByTable(d, sampleCount, red, green, blue);
            if (error != kCGErrorSuccess) {
                NSLog(@"Failed to restore gamma for display (ID: %u, UUID: %s, error: %d)", (unsigned)d, uuid.c_str(), error);
                allSuccess = false;
            }
        }
    }
    return allSuccess;
}

// Helper function to apply blackout to a single display
static bool ApplyBlackoutToDisplay(CGDirectDisplayID display) {
    uint32_t capacity = CGDisplayGammaTableCapacity(display);
    if (capacity > 0) {
        std::vector<CGGammaValue> zeros(capacity, 0.0f);
        CGError error = CGSetDisplayTransferByTable(display, capacity, zeros.data(), zeros.data(), zeros.data());
        if (error != kCGErrorSuccess) {
            NSLog(@"ApplyBlackoutToDisplay: Failed to set gamma for display %u (error %d)", (unsigned)display, error);
            return false;
        }
        return true;
    }
    NSLog(@"ApplyBlackoutToDisplay: Display %u has zero gamma table capacity, blackout not supported", (unsigned)display);
    return false;
}

using MacPrivacyAsyncShutdownCallback = void (*)(bool by_local_escape);
static std::atomic<MacPrivacyAsyncShutdownCallback> g_privacyAsyncShutdownCallback{nullptr};

extern "C" void MacSetPrivacyAsyncShutdownCallback(MacPrivacyAsyncShutdownCallback cb) {
    g_privacyAsyncShutdownCallback.store(cb, std::memory_order_release);
}

// Forward declaration - defined later in the file
// Must be called while holding g_privacyModeMutex
static bool TurnOffPrivacyModeInternal();

// Helper function to schedule asynchronous shutdown of privacy mode.
// This is called from DisplayReconfigurationCallback when an error occurs,
// or from MyEventTapCallback when the local emergency escape hotkey is pressed,
// instead of calling TurnOffPrivacyModeInternal() directly. This avoids
// potential issues with unregistering callbacks/event taps from within themselves.
// Note: This function should be called while holding g_privacyModeMutex.
static void ScheduleAsyncPrivacyModeShutdown(const char* reason, bool byLocalEscape = false) {
    if (g_privacyModeShutdownRequested) {
        if (byLocalEscape) {
            g_privacyModeShutdownByLocalEscape = true;
        }
        // Already requested, no need to schedule again
        return;
    }
    g_privacyModeShutdownRequested = true;
    g_privacyModeShutdownByLocalEscape = byLocalEscape;
    NSLog(@"Privacy mode shutdown requested: %s", reason);
    
    // Schedule the actual shutdown on the main queue asynchronously
    // This ensures we're outside the callback when we unregister it
    dispatch_async(dispatch_get_main_queue(), ^{
        bool didTurnOff = false;
        bool escapedLocally = false;
        {
            std::lock_guard<std::mutex> lock(g_privacyModeMutex);
            if (g_privacyModeShutdownRequested && g_privacyModeActive) {
                NSLog(@"Executing deferred privacy mode shutdown");
                escapedLocally = g_privacyModeShutdownByLocalEscape;
                TurnOffPrivacyModeInternal();
                didTurnOff = true;
            }
            g_privacyModeShutdownRequested = false;
            g_privacyModeShutdownByLocalEscape = false;
        }
        if (didTurnOff) {
            auto cb = g_privacyAsyncShutdownCallback.load(std::memory_order_acquire);
            if (cb != nullptr) {
                cb(escapedLocally);
            }
        }
    });
}

extern "C" bool MacIsVirtualDisplay(uint32_t display_id);

// Helper function to apply blackout to all online displays.
// Must be called while holding g_privacyModeMutex.
static void ApplyBlackoutToAllDisplays() {
    uint32_t onlineCount = 0;
    CGGetOnlineDisplayList(0, NULL, &onlineCount);
    std::vector<CGDirectDisplayID> onlineDisplays(onlineCount);
    CGGetOnlineDisplayList(onlineCount, onlineDisplays.data(), &onlineCount);
    
    for (uint32_t i = 0; i < onlineCount; i++) {
        if (MacIsVirtualDisplay(onlineDisplays[i])) {
            continue;
        }
        ApplyBlackoutToDisplay(onlineDisplays[i]);
    }
}

// Helper function to get current timestamp in milliseconds
static uint64_t GetCurrentTimestampMs() {
    return (uint64_t)(CFAbsoluteTimeGetCurrent() * 1000.0);
}

// Helper function to check if a display's gamma is currently blacked out (all zeros).
// Returns true if gamma appears to be blacked out, false otherwise.
static bool IsDisplayBlackedOut(CGDirectDisplayID display) {
    uint32_t capacity = CGDisplayGammaTableCapacity(display);
    if (capacity == 0) {
        return true; // Can't check, assume it's fine
    }
    
    std::vector<CGGammaValue> red(capacity), green(capacity), blue(capacity);
    uint32_t sampleCount = 0;
    if (CGGetDisplayTransferByTable(display, capacity, red.data(), green.data(), blue.data(), &sampleCount) != kCGErrorSuccess) {
        return true; // Can't read, assume it's fine
    }
    
    // Check if all values are zero (or very close to zero)
    for (uint32_t i = 0; i < sampleCount; i++) {
        if (red[i] > 0.01f || green[i] > 0.01f || blue[i] > 0.01f) {
            return false; // Not blacked out
        }
    }
    return true;
}

// Internal function that monitors and enforces blackout for a period after display reconfiguration.
// This function checks gamma values periodically and reapplies blackout if needed.
// Must NOT be called while holding g_privacyModeMutex (it acquires the lock internally).
static void RunBlackoutMonitor() {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(GAMMA_CHECK_INTERVAL_MS * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        std::lock_guard<std::mutex> lock(g_privacyModeMutex);
        
        if (!g_privacyModeActive) {
            g_blackoutReapplicationScheduled = false;
            return;
        }
        
        uint64_t now = GetCurrentTimestampMs();
        
        // Calculate effective end time based on the last reconfig event
        uint64_t effectiveEndTime = g_lastReconfigTimestamp + DISPLAY_RECONFIG_MONITOR_DURATION_MS;
        
        // Check all displays and reapply blackout if any has been restored
        uint32_t onlineCount = 0;
        CGGetOnlineDisplayList(0, NULL, &onlineCount);
        std::vector<CGDirectDisplayID> onlineDisplays(onlineCount);
        CGGetOnlineDisplayList(onlineCount, onlineDisplays.data(), &onlineCount);
        
        bool needsReapply = false;
        for (uint32_t i = 0; i < onlineCount; i++) {
            if (MacIsVirtualDisplay(onlineDisplays[i])) {
                continue;
            }
            if (!IsDisplayBlackedOut(onlineDisplays[i])) {
                needsReapply = true;
                break;
            }
        }
        
        if (needsReapply) {
            NSLog(@"Gamma was restored by system, reapplying blackout");
            ApplyBlackoutToAllDisplays();
        }
        
        // Continue monitoring if we haven't reached the end time
        if (now < effectiveEndTime) {
            RunBlackoutMonitor();
        } else {
            NSLog(@"Blackout monitoring period ended");
            g_blackoutReapplicationScheduled = false;
        }
    });
}

// Helper function to start monitoring and enforcing blackout after display reconfiguration.
// This is used after display reconfiguration events because macOS may restore
// default gamma (via ColorSync) at unpredictable times after display changes.
// Note: This function should be called while holding g_privacyModeMutex.
static void ScheduleDelayedBlackoutReapplication(const char* reason) {
    // Update timestamp to current time
    g_lastReconfigTimestamp = GetCurrentTimestampMs();
    
    NSLog(@"Starting blackout monitor: %s", reason);
    
    // Only schedule if not already scheduled
    if (!g_blackoutReapplicationScheduled) {
        g_blackoutReapplicationScheduled = true;
        RunBlackoutMonitor();
    }
    // If already scheduled, the running monitor will see the updated timestamp
    // and extend its monitoring period
}

// Display reconfiguration callback to handle display connect/disconnect events
//
// IMPORTANT: When errors occur in this callback, we use ScheduleAsyncPrivacyModeShutdown()
// instead of calling TurnOffPrivacyModeInternal() directly. This is because:
// 1. TurnOffPrivacyModeInternal() calls CGDisplayRemoveReconfigurationCallback to unregister
//    this callback, and unregistering a callback from within itself is not explicitly
//    guaranteed to be safe by Apple documentation.
// 2. Using async dispatch ensures we're completely outside the callback context when
//    performing the cleanup, avoiding any potential undefined behavior.
static void DisplayReconfigurationCallback(CGDirectDisplayID display, CGDisplayChangeSummaryFlags flags, void *userInfo) {
    (void)userInfo;
    
    // Note: We need to handle the callback carefully because:
    // 1. macOS may call this callback multiple times during display reconfiguration
    // 2. The system may restore ColorSync settings after our gamma change
    // 3. We should not hold the lock for too long in the callback
    
    // Skip begin configuration flag - wait for the actual change
    if (flags & kCGDisplayBeginConfigurationFlag) {
        return;
    }
    
    std::lock_guard<std::mutex> lock(g_privacyModeMutex);
    
    if (!g_privacyModeActive) {
        return;
    }
    
    if (flags & kCGDisplayAddFlag) {
        if (MacIsVirtualDisplay(display)) {
            NSLog(@"Virtual display %u added during privacy mode, skipping gamma blackout", (unsigned)display);
            ScheduleDelayedBlackoutReapplication("after virtual display added");
            return;
        }
        // A display was added - apply blackout to it
        NSLog(@"Display %u added during privacy mode, applying blackout", (unsigned)display);
        std::string uuid = GetDisplayUUID(display);
        if (uuid.empty()) {
            NSLog(@"Failed to get UUID for newly added display %u, exiting privacy mode", (unsigned)display);
            ScheduleAsyncPrivacyModeShutdown("Failed to get UUID for newly added display");
            return;
        }
        
        // Save original gamma if not already saved for this UUID
        if (g_originalGammas.find(uuid) == g_originalGammas.end()) {
            uint32_t capacity = CGDisplayGammaTableCapacity(display);
            if (capacity > 0) {
                std::vector<CGGammaValue> red(capacity), green(capacity), blue(capacity);
                uint32_t sampleCount = 0;
                if (CGGetDisplayTransferByTable(display, capacity, red.data(), green.data(), blue.data(), &sampleCount) == kCGErrorSuccess) {
                    std::vector<CGGammaValue> all;
                    all.insert(all.end(), red.begin(), red.begin() + sampleCount);
                    all.insert(all.end(), green.begin(), green.begin() + sampleCount);
                    all.insert(all.end(), blue.begin(), blue.begin() + sampleCount);
                    g_originalGammas[uuid] = all;
                } else {
                    NSLog(@"DisplayReconfigurationCallback: Failed to get gamma table for display %u (UUID: %s), exiting privacy mode", (unsigned)display, uuid.c_str());
                    ScheduleAsyncPrivacyModeShutdown("Failed to get gamma table for newly added display");
                    return;
                }
            } else {
                NSLog(@"DisplayReconfigurationCallback: Display %u (UUID: %s) has zero gamma table capacity, exiting privacy mode", (unsigned)display, uuid.c_str());
                ScheduleAsyncPrivacyModeShutdown("Newly added display has zero gamma table capacity");
                return;
            }
        }
        
        // Apply blackout to the new display immediately
        if (!ApplyBlackoutToDisplay(display)) {
            NSLog(@"DisplayReconfigurationCallback: Failed to blackout display %u (UUID: %s), exiting privacy mode", (unsigned)display, uuid.c_str());
            ScheduleAsyncPrivacyModeShutdown("Failed to blackout newly added display");
            return;
        }
        
        // Schedule a delayed re-application to handle ColorSync restoration
        // macOS may restore default gamma for ALL displays after a new display is added,
        // so we need to reapply blackout to all online displays, not just the new one
        ScheduleDelayedBlackoutReapplication("after new display added");
    } else if (flags & kCGDisplayRemoveFlag) {
        // A display was removed - update our mapping and reapply blackout to remaining displays
        NSLog(@"Display %u removed during privacy mode", (unsigned)display);
        std::string uuid = GetDisplayUUID(display);
        (void)uuid; // UUID retrieved for potential future use or logging
        
        // When a display is removed, macOS may reconfigure other displays and restore their gamma.
        // Schedule a delayed re-application of blackout to all remaining online displays.
        ScheduleDelayedBlackoutReapplication("after display removal");
    } else if (flags & kCGDisplaySetModeFlag) {
        // Display mode changed (resolution change, ColorSync/Night Shift interference, etc.)
        // macOS resets gamma to default when display mode changes, so we need to reapply blackout.
        // Schedule a delayed re-application because ColorSync restoration happens asynchronously.
        NSLog(@"Display %u mode changed during privacy mode, reapplying blackout", (unsigned)display);
        ScheduleDelayedBlackoutReapplication("after display mode change");
    }
}

CGEventRef MyEventTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    (void)refcon;
    
    // Handle EventTap being disabled by system timeout
    if (type == kCGEventTapDisabledByTimeout) {
        NSLog(@"EventTap was disabled by timeout, re-enabling");
        if (g_eventTap) {
            CGEventTapEnable(g_eventTap, true);
        }
        return event;
    }
    
    // Handle EventTap being disabled by user input
    if (type == kCGEventTapDisabledByUserInput) {
        NSLog(@"EventTap was disabled by user input, re-enabling");
        if (g_eventTap) {
            CGEventTapEnable(g_eventTap, true);
        }
        return event;
    }
    
    // Allow events explicitly injected by enigo (remote input), identified via custom user data.
    int64_t userData = CGEventGetIntegerValueField(event, kCGEventSourceUserData);
    if (userData == ENIGO_INPUT_EXTRA_VALUE) {
        return event;
    }
    // Block local physical HID input, except intercept the local emergency escape hotkey
    // (Ctrl+Opt+Cmd+Esc) to exit privacy mode safely without letting Esc reach foreground apps.
    if (CGEventGetIntegerValueField(event, kCGEventSourceStateID) == kCGEventSourceStateHIDSystemState) {
        if (type == kCGEventKeyDown) {
            int64_t keycode = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
            CGEventFlags flags = CGEventGetFlags(event);
            static constexpr CGEventFlags kEmergencyEscapeModifiers =
                kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand;
            if (keycode == kVK_Escape
                && (flags & kEmergencyEscapeModifiers) == kEmergencyEscapeModifiers) {
                std::lock_guard<std::mutex> lock(g_privacyModeMutex);
                if (g_privacyModeActive) {
                    ScheduleAsyncPrivacyModeShutdown(
                        "local emergency escape hotkey (Ctrl+Opt+Cmd+Esc)",
                        true);
                }
            }
        }
        return NULL;
    }
    return event;
}

// Helper function to set up EventTap on the main thread
// Returns true if EventTap was successfully created and enabled
static bool SetupEventTapOnMainThread() {
    __block bool success = false;
    
    void (^setupBlock)(void) = ^{
        if (g_eventTap) {
            // Already set up
            success = true;
            return;
        }
        
        // Note: kCGEventTapDisabledByTimeout and kCGEventTapDisabledByUserInput are special
        // notification types (0xFFFFFFFE and 0xFFFFFFFF) that are delivered via the callback's
        // type parameter, not through the event mask. They should NOT be included in eventMask
        // as bit-shifting by these values causes undefined behavior.
        CGEventMask eventMask = (1 << kCGEventKeyDown) | (1 << kCGEventKeyUp) |
                                (1 << kCGEventLeftMouseDown) | (1 << kCGEventLeftMouseUp) |
                                (1 << kCGEventRightMouseDown) | (1 << kCGEventRightMouseUp) |
                                (1 << kCGEventOtherMouseDown) | (1 << kCGEventOtherMouseUp) |
                                (1 << kCGEventLeftMouseDragged) | (1 << kCGEventRightMouseDragged) |
                                (1 << kCGEventOtherMouseDragged) |
                                (1 << kCGEventMouseMoved) | (1 << kCGEventScrollWheel);
        
        g_eventTap = CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                      eventMask, MyEventTapCallback, NULL);
        if (g_eventTap) {
            g_runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_eventTap, 0);
            CFRunLoopAddSource(CFRunLoopGetMain(), g_runLoopSource, kCFRunLoopCommonModes);
            CGEventTapEnable(g_eventTap, true);
            success = true;
        } else {
            NSLog(@"MacSetPrivacyMode: Failed to create CGEventTap; input blocking not enabled.");
            success = false;
        }
    };
    
    // Execute on main thread to ensure CFRunLoop operations are safe.
    // Callers enter MacSetPrivacyMode on the main queue before locking g_privacyModeMutex,
    // so the lock order is uniformly MainQueue -> g_privacyModeMutex and setupBlock runs directly.
    if ([NSThread isMainThread]) {
        setupBlock();
    } else {
        dispatch_sync(dispatch_get_main_queue(), setupBlock);
    }
    
    return success;
}

// Helper function to tear down EventTap on the main thread
static void TeardownEventTapOnMainThread() {
    void (^teardownBlock)(void) = ^{
        if (g_eventTap) {
            CGEventTapEnable(g_eventTap, false);
            CFRunLoopRemoveSource(CFRunLoopGetMain(), g_runLoopSource, kCFRunLoopCommonModes);
            CFRelease(g_runLoopSource);
            CFRelease(g_eventTap);
            g_eventTap = NULL;
            g_runLoopSource = NULL;
        }
    };
    
    // Execute on main thread to ensure CFRunLoop operations are safe.
    // Callers enter MacSetPrivacyMode / TurnOffPrivacyModeInternal on the main queue before
    // locking g_privacyModeMutex, preserving the global MainQueue -> g_privacyModeMutex order.
    if ([NSThread isMainThread]) {
        teardownBlock();
    } else {
        dispatch_sync(dispatch_get_main_queue(), teardownBlock);
    }
}

// Internal function to turn off privacy mode without acquiring the mutex
// Must be called while holding g_privacyModeMutex
static bool TurnOffPrivacyModeInternal() {
    if (!g_privacyModeActive) {
        return true;
    }
    
    // 1. Unregister display reconfiguration callback
    CGDisplayRemoveReconfigurationCallback(DisplayReconfigurationCallback, NULL);
    
    // 2. Input - restore (tear down EventTap on main thread)
    TeardownEventTapOnMainThread();

    // 3. Gamma - restore using UUID to find current DisplayID
    bool restoreSuccess = RestoreAllGammas();
    
    // 4. Fallback: Always call CGDisplayRestoreColorSyncSettings as a safety net
    // This ensures displays return to normal even if our restoration failed or
    // if the system (ColorSync/Night Shift) modified gamma during privacy mode
    CGDisplayRestoreColorSyncSettings();
    
    // Clean up
    g_originalGammas.clear();
    g_privacyModeActive = false;
    g_privacyModeShutdownRequested = false;
    g_privacyModeShutdownByLocalEscape = false;
    g_lastReconfigTimestamp = 0;
    g_blackoutReapplicationScheduled = false;
    
    return restoreSuccess;
}

extern "C" bool MacSetPrivacyMode(bool on) {
    if (![NSThread isMainThread]) {
        {
            std::lock_guard<std::mutex> lock(g_privacyModeMutex);
            if (g_privacyModeActive == on) {
                return true;
            }
        }
        // The blackout monitor, the reconfiguration callback, the event tap escape hotkey, and
        // the deferred shutdown lock g_privacyModeMutex on the main thread. Dispatch both turn-on
        // and turn-off onto the main queue before locking so lock acquisition order is globally
        // MainQueue -> g_privacyModeMutex (eliminating AB-BA deadlocks).
        __block bool result = false;
        dispatch_sync(dispatch_get_main_queue(), ^{
            result = MacSetPrivacyMode(on);
        });
        return result;
    }
    std::lock_guard<std::mutex> lock(g_privacyModeMutex);
    if (on) {
        // Already in privacy mode
        if (g_privacyModeActive) {
            return true;
        }
        
        // 1. Input Blocking - set up EventTap on main thread
        if (!SetupEventTapOnMainThread()) {
            return false;
        }

        // 2. Register display reconfiguration callback to handle hot-plug events
        CGDisplayRegisterReconfigurationCallback(DisplayReconfigurationCallback, NULL);

        // 3. Gamma Blackout
        uint32_t count = 0;
        CGGetOnlineDisplayList(0, NULL, &count);
        std::vector<CGDirectDisplayID> displays(count);
        CGGetOnlineDisplayList(count, displays.data(), &count);

        uint32_t blackoutSuccessCount = 0;
        uint32_t blackoutAttemptCount = 0;

        for (uint32_t i = 0; i < count; i++) {
            CGDirectDisplayID d = displays[i];
            if (MacIsVirtualDisplay(d)) {
                continue;
            }
            std::string uuid = GetDisplayUUID(d);
            
            if (uuid.empty()) {
                NSLog(@"MacSetPrivacyMode: Failed to get UUID for display %u, privacy mode requires all displays", (unsigned)d);
                // Privacy mode requires ALL connected displays to be successfully blacked out 
                // to ensure user privacy. If we can't identify a display (no UUID), 
                // we can't safely manage its state or restore it later.
                // Therefore, we must abort the entire operation and clean up any resources
                // already allocated (like event taps and reconfiguration callbacks).
                CGDisplayRemoveReconfigurationCallback(DisplayReconfigurationCallback, NULL);
                TeardownEventTapOnMainThread();
                // Restore gamma for displays that were already blacked out before this failure
                if (!RestoreAllGammas()) {
                    // If any display failed to restore, use system reset as fallback
                    CGDisplayRestoreColorSyncSettings();
                }
                g_originalGammas.clear();
                return false;
            }
            
            // Save original gamma using UUID as key (stable across reconnections)
            if (g_originalGammas.find(uuid) == g_originalGammas.end()) {
                uint32_t capacity = CGDisplayGammaTableCapacity(d);
                if (capacity > 0) {
                    std::vector<CGGammaValue> red(capacity), green(capacity), blue(capacity);
                    uint32_t sampleCount = 0;
                    if (CGGetDisplayTransferByTable(d, capacity, red.data(), green.data(), blue.data(), &sampleCount) == kCGErrorSuccess) {
                        std::vector<CGGammaValue> all;
                        all.insert(all.end(), red.begin(), red.begin() + sampleCount);
                        all.insert(all.end(), green.begin(), green.begin() + sampleCount);
                        all.insert(all.end(), blue.begin(), blue.begin() + sampleCount);
                        g_originalGammas[uuid] = all;
                    } else {
                        NSLog(@"MacSetPrivacyMode: Failed to get gamma table for display %u (UUID: %s)", (unsigned)d, uuid.c_str());
                    }
                } else {
                    NSLog(@"MacSetPrivacyMode: Display %u (UUID: %s) has zero gamma table capacity, not supported", (unsigned)d, uuid.c_str());
                }
            }

            // Set to black only if we have saved original gamma for this display
            if (g_originalGammas.find(uuid) != g_originalGammas.end()) {
                uint32_t capacity = CGDisplayGammaTableCapacity(d);
                if (capacity > 0) {
                    std::vector<CGGammaValue> zeros(capacity, 0.0f);
                    blackoutAttemptCount++;
                    CGError error = CGSetDisplayTransferByTable(d, capacity, zeros.data(), zeros.data(), zeros.data());
                    if (error != kCGErrorSuccess) {
                        NSLog(@"MacSetPrivacyMode: Failed to blackout display (ID: %u, UUID: %s, error: %d)", (unsigned)d, uuid.c_str(), error);
                    } else {
                        blackoutSuccessCount++;
                    }
                } else {
                    NSLog(@"MacSetPrivacyMode: Display %u (UUID: %s) has zero gamma table capacity for blackout", (unsigned)d, uuid.c_str());
                }
            }
        }
        
        // Return false if any display failed to blackout - privacy mode requires ALL displays to be blacked out
        if (blackoutAttemptCount > 0 && blackoutSuccessCount < blackoutAttemptCount) {
            NSLog(@"MacSetPrivacyMode: Failed to blackout all displays (%u/%u succeeded)", blackoutSuccessCount, blackoutAttemptCount);
            // Clean up: unregister callback and disable event tap since we're failing
            CGDisplayRemoveReconfigurationCallback(DisplayReconfigurationCallback, NULL);
            TeardownEventTapOnMainThread();
            // Restore gamma for displays that were successfully blacked out
            if (!RestoreAllGammas()) {
                // If any display failed to restore, use system reset as fallback
                NSLog(@"Some displays failed to restore gamma during cleanup, using CGDisplayRestoreColorSyncSettings as fallback");
                CGDisplayRestoreColorSyncSettings();
            }
            g_originalGammas.clear();
            return false;
        }
        
        g_privacyModeActive = true;
        return true;

    } else {
        return TurnOffPrivacyModeInternal();
    }
}

// Silent gamma restore for atexit shutdown hook: must not log or dispatch_sync to main queue.
static void RestoreAllGammasSilent() {
    for (auto const& [uuid, gamma] : g_originalGammas) {
        CGDirectDisplayID d = FindDisplayIdByUUID(uuid);
        if (d == kCGNullDirectDisplay) {
            continue;
        }
        uint32_t sampleCount = static_cast<uint32_t>(gamma.size() / 3);
        if (sampleCount > 0) {
            const CGGammaValue* red = gamma.data();
            const CGGammaValue* green = red + sampleCount;
            const CGGammaValue* blue = green + sampleCount;
            CGSetDisplayTransferByTable(d, sampleCount, red, green, blue);
        }
    }
}

extern "C" void MacRestorePrivacyModeSilent() {
    std::unique_lock<std::mutex> lock(g_privacyModeMutex, std::try_to_lock);
    if (!lock.owns_lock() || !g_privacyModeActive) {
        return;
    }
    CGDisplayRemoveReconfigurationCallback(DisplayReconfigurationCallback, NULL);
    RestoreAllGammasSilent();
    CGDisplayRestoreColorSyncSettings();
    g_originalGammas.clear();
    g_privacyModeActive = false;
    g_privacyModeShutdownRequested = false;
    g_privacyModeShutdownByLocalEscape = false;
    g_lastReconfigTimestamp = 0;
    g_blackoutReapplicationScheduled = false;
}

#if defined(__MAC_OS_X_VERSION_MAX_ALLOWED) && __MAC_OS_X_VERSION_MAX_ALLOWED >= 120000
static constexpr AudioObjectPropertyElement kVibeAudioElementMain = kAudioObjectPropertyElementMain;
#else
static constexpr AudioObjectPropertyElement kVibeAudioElementMain = kAudioObjectPropertyElementMaster;
#endif

static constexpr uint32_t MAC_AUDIO_MAX_CHANNELS = 8;
static constexpr uint8_t MAC_AUDIO_MODE_NONE = 0;
static constexpr uint8_t MAC_AUDIO_MODE_MUTE_MAIN = 1;
static constexpr uint8_t MAC_AUDIO_MODE_MUTE_CHANNELS = 2;
static constexpr uint8_t MAC_AUDIO_MODE_VOLUME_SCALAR = 3;

struct MacAudioMuteSnapshot {
    uint32_t device_id;
    uint8_t valid;
    uint8_t was_muted;
    uint8_t mode;
    uint8_t channel_count;
    uint32_t channels[MAC_AUDIO_MAX_CHANNELS];
    uint32_t prev_mute[MAC_AUDIO_MAX_CHANNELS];
    float prev_volume[MAC_AUDIO_MAX_CHANNELS];
};

static bool isAudioOutputPropertyWritable(
    AudioDeviceID deviceId,
    AudioObjectPropertySelector selector,
    AudioObjectPropertyElement element
) {
    AudioObjectPropertyAddress addr = {
        selector,
        kAudioObjectPropertyScopeOutput,
        element
    };
    if (!AudioObjectHasProperty(deviceId, &addr)) {
        return false;
    }
    Boolean settable = false;
    OSStatus status = AudioObjectIsPropertySettable(deviceId, &addr, &settable);
    return status == noErr && settable;
}

static uint32_t getAudioOutputChannelCount(AudioDeviceID deviceId) {
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyStreamConfiguration,
        kAudioObjectPropertyScopeOutput,
        kVibeAudioElementMain
    };
    UInt32 dataSize = 0;
    if (AudioObjectGetPropertyDataSize(deviceId, &addr, 0, NULL, &dataSize) != noErr || dataSize == 0) {
        return 2;
    }
    std::vector<uint8_t> buffer(dataSize);
    AudioBufferList* bufferList = reinterpret_cast<AudioBufferList*>(buffer.data());
    if (AudioObjectGetPropertyData(deviceId, &addr, 0, NULL, &dataSize, bufferList) != noErr) {
        return 2;
    }
    uint32_t totalChannels = 0;
    for (UInt32 i = 0; i < bufferList->mNumberBuffers; i++) {
        totalChannels += bufferList->mBuffers[i].mNumberChannels;
    }
    if (totalChannels == 0) {
        return 2;
    }
    return totalChannels > MAC_AUDIO_MAX_CHANNELS ? MAC_AUDIO_MAX_CHANNELS : totalChannels;
}

extern "C" bool MacCaptureAndMuteDefaultOutput(MacAudioMuteSnapshot* out_snapshot) {
    if (out_snapshot == NULL) {
        return false;
    }
    std::memset(out_snapshot, 0, sizeof(MacAudioMuteSnapshot));

    AudioDeviceID deviceId = kAudioObjectUnknown;
    UInt32 dataSize = sizeof(deviceId);
    AudioObjectPropertyAddress defaultAddr = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kVibeAudioElementMain
    };
    OSStatus status = AudioObjectGetPropertyData(
        kAudioObjectSystemObject,
        &defaultAddr,
        0,
        NULL,
        &dataSize,
        &deviceId
    );
    if (status != noErr || deviceId == kAudioObjectUnknown) {
        return false;
    }

    // 1. Prefer master/main output mute (element 0).
    if (isAudioOutputPropertyWritable(deviceId, kAudioDevicePropertyMute, kVibeAudioElementMain)) {
        AudioObjectPropertyAddress muteAddr = {
            kAudioDevicePropertyMute,
            kAudioObjectPropertyScopeOutput,
            kVibeAudioElementMain
        };
        UInt32 muted = 0;
        UInt32 muteSize = sizeof(muted);
        if (AudioObjectGetPropertyData(deviceId, &muteAddr, 0, NULL, &muteSize, &muted) == noErr) {
            out_snapshot->device_id = deviceId;
            out_snapshot->valid = 1;
            out_snapshot->mode = MAC_AUDIO_MODE_MUTE_MAIN;
            out_snapshot->channel_count = 1;
            out_snapshot->channels[0] = kVibeAudioElementMain;
            out_snapshot->prev_mute[0] = muted;
            if (muted != 0) {
                out_snapshot->was_muted = 1;
                return true;
            }
            UInt32 one = 1;
            if (AudioObjectSetPropertyData(deviceId, &muteAddr, 0, NULL, sizeof(one), &one) == noErr) {
                out_snapshot->was_muted = 0;
                return true;
            }
            std::memset(out_snapshot, 0, sizeof(MacAudioMuteSnapshot));
        }
    }

    uint32_t channelCount = getAudioOutputChannelCount(deviceId);

    // 2. Fallback to per-channel mute (channels 1..=channelCount).
    {
        uint8_t found = 0;
        bool allMuted = true;
        for (uint32_t ch = 1; ch <= channelCount && found < MAC_AUDIO_MAX_CHANNELS; ch++) {
            if (!isAudioOutputPropertyWritable(deviceId, kAudioDevicePropertyMute, ch)) {
                continue;
            }
            AudioObjectPropertyAddress muteAddr = {
                kAudioDevicePropertyMute,
                kAudioObjectPropertyScopeOutput,
                ch
            };
            UInt32 muted = 0;
            UInt32 muteSize = sizeof(muted);
            if (AudioObjectGetPropertyData(deviceId, &muteAddr, 0, NULL, &muteSize, &muted) != noErr) {
                continue;
            }
            out_snapshot->channels[found] = ch;
            out_snapshot->prev_mute[found] = muted;
            if (muted == 0) {
                allMuted = false;
            }
            found++;
        }
        if (found > 0) {
            out_snapshot->device_id = deviceId;
            out_snapshot->valid = 1;
            out_snapshot->mode = MAC_AUDIO_MODE_MUTE_CHANNELS;
            out_snapshot->channel_count = found;
            if (allMuted) {
                out_snapshot->was_muted = 1;
                return true;
            }
            uint8_t mutedAny = 0;
            UInt32 one = 1;
            for (uint8_t i = 0; i < found; i++) {
                if (out_snapshot->prev_mute[i] != 0) {
                    continue;
                }
                AudioObjectPropertyAddress muteAddr = {
                    kAudioDevicePropertyMute,
                    kAudioObjectPropertyScopeOutput,
                    out_snapshot->channels[i]
                };
                if (AudioObjectSetPropertyData(deviceId, &muteAddr, 0, NULL, sizeof(one), &one) == noErr) {
                    mutedAny++;
                }
            }
            if (mutedAny > 0) {
                out_snapshot->was_muted = 0;
                return true;
            }
            std::memset(out_snapshot, 0, sizeof(MacAudioMuteSnapshot));
        }
    }

    // 3. Fallback to output volume scalar (main element first, then per-channel).
    if (isAudioOutputPropertyWritable(deviceId, kAudioDevicePropertyVolumeScalar, kVibeAudioElementMain)) {
        AudioObjectPropertyAddress volAddr = {
            kAudioDevicePropertyVolumeScalar,
            kAudioObjectPropertyScopeOutput,
            kVibeAudioElementMain
        };
        Float32 vol = 0.0f;
        UInt32 volSize = sizeof(vol);
        if (AudioObjectGetPropertyData(deviceId, &volAddr, 0, NULL, &volSize, &vol) == noErr) {
            out_snapshot->device_id = deviceId;
            out_snapshot->valid = 1;
            out_snapshot->mode = MAC_AUDIO_MODE_VOLUME_SCALAR;
            out_snapshot->channel_count = 1;
            out_snapshot->channels[0] = kVibeAudioElementMain;
            out_snapshot->prev_volume[0] = vol;
            if (vol <= 0.001f) {
                out_snapshot->was_muted = 1;
                return true;
            }
            Float32 zero = 0.0f;
            if (AudioObjectSetPropertyData(deviceId, &volAddr, 0, NULL, sizeof(zero), &zero) == noErr) {
                out_snapshot->was_muted = 0;
                return true;
            }
            std::memset(out_snapshot, 0, sizeof(MacAudioMuteSnapshot));
        }
    }

    {
        uint8_t found = 0;
        bool allZero = true;
        for (uint32_t ch = 1; ch <= channelCount && found < MAC_AUDIO_MAX_CHANNELS; ch++) {
            if (!isAudioOutputPropertyWritable(deviceId, kAudioDevicePropertyVolumeScalar, ch)) {
                continue;
            }
            AudioObjectPropertyAddress volAddr = {
                kAudioDevicePropertyVolumeScalar,
                kAudioObjectPropertyScopeOutput,
                ch
            };
            Float32 vol = 0.0f;
            UInt32 volSize = sizeof(vol);
            if (AudioObjectGetPropertyData(deviceId, &volAddr, 0, NULL, &volSize, &vol) != noErr) {
                continue;
            }
            out_snapshot->channels[found] = ch;
            out_snapshot->prev_volume[found] = vol;
            if (vol > 0.001f) {
                allZero = false;
            }
            found++;
        }
        if (found > 0) {
            out_snapshot->device_id = deviceId;
            out_snapshot->valid = 1;
            out_snapshot->mode = MAC_AUDIO_MODE_VOLUME_SCALAR;
            out_snapshot->channel_count = found;
            if (allZero) {
                out_snapshot->was_muted = 1;
                return true;
            }
            uint8_t mutedAny = 0;
            Float32 zero = 0.0f;
            for (uint8_t i = 0; i < found; i++) {
                if (out_snapshot->prev_volume[i] <= 0.001f) {
                    continue;
                }
                AudioObjectPropertyAddress volAddr = {
                    kAudioDevicePropertyVolumeScalar,
                    kAudioObjectPropertyScopeOutput,
                    out_snapshot->channels[i]
                };
                if (AudioObjectSetPropertyData(deviceId, &volAddr, 0, NULL, sizeof(zero), &zero) == noErr) {
                    mutedAny++;
                }
            }
            if (mutedAny > 0) {
                out_snapshot->was_muted = 0;
                return true;
            }
            std::memset(out_snapshot, 0, sizeof(MacAudioMuteSnapshot));
        }
    }

    return false;
}

extern "C" bool MacRestoreOutputMute(const MacAudioMuteSnapshot* snapshot, bool silent) {
    if (snapshot == NULL || snapshot->valid == 0 || snapshot->was_muted != 0) {
        return true;
    }
    if (snapshot->mode == MAC_AUDIO_MODE_NONE) {
        return false;
    }
    AudioDeviceID deviceId = snapshot->device_id;
    if (deviceId == kAudioObjectUnknown) {
        return false;
    }

    AudioObjectPropertyAddress aliveAddr = {
        kAudioDevicePropertyDeviceIsAlive,
        kAudioObjectPropertyScopeGlobal,
        kVibeAudioElementMain
    };
    if (AudioObjectHasProperty(deviceId, &aliveAddr)) {
        UInt32 isAlive = 0;
        UInt32 aliveSize = sizeof(isAlive);
        if (AudioObjectGetPropertyData(deviceId, &aliveAddr, 0, NULL, &aliveSize, &isAlive) == noErr && isAlive == 0) {
            if (!silent) {
                NSLog(@"MacRestoreOutputMute: Audio device %u is no longer alive", (unsigned)deviceId);
            }
            return false;
        }
    }

    uint32_t count = snapshot->channel_count <= MAC_AUDIO_MAX_CHANNELS
        ? snapshot->channel_count
        : MAC_AUDIO_MAX_CHANNELS;

    if (snapshot->mode == MAC_AUDIO_MODE_MUTE_MAIN) {
        AudioObjectPropertyAddress muteAddr = {
            kAudioDevicePropertyMute,
            kAudioObjectPropertyScopeOutput,
            kVibeAudioElementMain
        };
        if (!AudioObjectHasProperty(deviceId, &muteAddr)) {
            return false;
        }
        UInt32 val = snapshot->prev_mute[0];
        OSStatus status = AudioObjectSetPropertyData(deviceId, &muteAddr, 0, NULL, sizeof(val), &val);
        if (status != noErr && !silent) {
            NSLog(@"MacRestoreOutputMute: Failed to restore main mute on device %u (status %d)", (unsigned)deviceId, (int)status);
        }
        return status == noErr;
    }

    if (snapshot->mode == MAC_AUDIO_MODE_MUTE_CHANNELS) {
        if (count == 0) {
            return false;
        }
        bool allOk = true;
        for (uint32_t i = 0; i < count; i++) {
            AudioObjectPropertyAddress muteAddr = {
                kAudioDevicePropertyMute,
                kAudioObjectPropertyScopeOutput,
                snapshot->channels[i]
            };
            if (!AudioObjectHasProperty(deviceId, &muteAddr)) {
                allOk = false;
                continue;
            }
            UInt32 val = snapshot->prev_mute[i];
            OSStatus status = AudioObjectSetPropertyData(deviceId, &muteAddr, 0, NULL, sizeof(val), &val);
            if (status != noErr) {
                allOk = false;
                if (!silent) {
                    NSLog(@"MacRestoreOutputMute: Failed to restore mute on device %u ch %u (status %d)", (unsigned)deviceId, (unsigned)snapshot->channels[i], (int)status);
                }
            }
        }
        return allOk;
    }

    if (snapshot->mode == MAC_AUDIO_MODE_VOLUME_SCALAR) {
        if (count == 0) {
            return false;
        }
        bool allOk = true;
        for (uint32_t i = 0; i < count; i++) {
            AudioObjectPropertyAddress volAddr = {
                kAudioDevicePropertyVolumeScalar,
                kAudioObjectPropertyScopeOutput,
                snapshot->channels[i]
            };
            if (!AudioObjectHasProperty(deviceId, &volAddr)) {
                allOk = false;
                continue;
            }
            Float32 val = snapshot->prev_volume[i];
            OSStatus status = AudioObjectSetPropertyData(deviceId, &volAddr, 0, NULL, sizeof(val), &val);
            if (status != noErr) {
                allOk = false;
                if (!silent) {
                    NSLog(@"MacRestoreOutputMute: Failed to restore volume on device %u ch %u (status %d)", (unsigned)deviceId, (unsigned)snapshot->channels[i], (int)status);
                }
            }
        }
        return allOk;
    }

    return false;
}

static void (*g_networkChangeCallback)(void) = nullptr;
static SCDynamicStoreRef g_networkStore = nullptr;
static nw_path_monitor_t g_nwPathMonitor = nullptr;
static dispatch_queue_t g_nwPathQueue = nullptr;
static bool g_nwHasInitialPath = false;
static nw_path_status_t g_nwLastStatus = nw_path_status_invalid;
static uint32_t g_nwLastPrimaryIfaceIndex = 0;
static uint32_t g_nwLastPrimaryIfaceType = 0;
static bool g_nwLastIsExpensive = false;
static bool g_nwLastIsConstrained = false;
static id g_wakeObserver = nil;
static IONotificationPortRef g_powerNotifyPort = nullptr;
static io_object_t g_powerNotifierObject = 0;
static io_connect_t g_powerRootPort = 0;
static dispatch_queue_t g_powerQueue = nullptr;
static std::once_flag g_networkMonitorOnce;

static void NetworkChangeDynamicStoreCallback(
    SCDynamicStoreRef store,
    CFArrayRef changedKeys,
    void* info
) {
    (void)store;
    (void)changedKeys;
    (void)info;
    if (g_networkChangeCallback != nullptr) {
        g_networkChangeCallback();
    }
}

static void StartDynamicStoreMonitor() {
    SCDynamicStoreContext ctx = {0, nullptr, nullptr, nullptr, nullptr};
    SCDynamicStoreRef store = SCDynamicStoreCreate(
        kCFAllocatorDefault,
        CFSTR("VibeRemoteNetworkMonitor"),
        NetworkChangeDynamicStoreCallback,
        &ctx
    );
    if (store == nullptr) {
        return;
    }
    CFStringRef keys[3] = {
        CFSTR("State:/Network/Global/IPv4"),
        CFSTR("State:/Network/Global/IPv6"),
        CFSTR("State:/Network/Global/DNS"),
    };
    CFArrayRef keyArray = CFArrayCreate(
        kCFAllocatorDefault,
        reinterpret_cast<const void**>(keys),
        3,
        &kCFTypeArrayCallBacks
    );
    CFStringRef patterns[2] = {
        CFSTR("State:/Network/Interface/bridge[0-9]+/(IPv4|Link)"),
        CFSTR("State:/Network/Interface/utun[0-9]+/(IPv4|IPv6|Link)"),
    };
    CFArrayRef patternArray = CFArrayCreate(
        kCFAllocatorDefault,
        reinterpret_cast<const void**>(patterns),
        2,
        &kCFTypeArrayCallBacks
    );
    if (keyArray != nullptr) {
        if (SCDynamicStoreSetNotificationKeys(store, keyArray, patternArray)) {
            dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
            if (SCDynamicStoreSetDispatchQueue(store, queue)) {
                g_networkStore = store;
                if (patternArray != nullptr) {
                    CFRelease(patternArray);
                }
                CFRelease(keyArray);
                return;
            }
        }
        CFRelease(keyArray);
    }
    if (patternArray != nullptr) {
        CFRelease(patternArray);
    }
    CFRelease(store);
}

static bool IsThunderboltBridgeDisplayName(CFStringRef displayName) {
    if (displayName == nullptr) {
        return false;
    }
    if (CFStringFind(displayName, CFSTR("Thunderbolt"), kCFCompareCaseInsensitive).location !=
        kCFNotFound) {
        return true;
    }
    if (CFStringFind(displayName, CFSTR("雷雳"), 0).location != kCFNotFound) {
        return true;
    }
    if (CFStringFind(displayName, CFSTR("雷電"), 0).location != kCFNotFound) {
        return true;
    }
    return false;
}

extern "C" bool MacIsActiveThunderboltBridge(const char* iface_name) {
    if (iface_name == nullptr) {
        return false;
    }
    const size_t len = std::strlen(iface_name);
    if (len < 7 || len >= IFNAMSIZ || std::strncmp(iface_name, "bridge", 6) != 0) {
        return false;
    }
    for (size_t i = 6; i < len; ++i) {
        if (iface_name[i] < '0' || iface_name[i] > '9') {
            return false;
        }
    }

    CFStringRef targetBsd = CFStringCreateWithCString(
        kCFAllocatorDefault,
        iface_name,
        kCFStringEncodingUTF8
    );
    if (targetBsd == nullptr) {
        return false;
    }
    bool isThunderboltBridge = false;
    CFArrayRef interfaces = SCNetworkInterfaceCopyAll();
    if (interfaces != nullptr) {
        CFIndex count = CFArrayGetCount(interfaces);
        for (CFIndex i = 0; i < count; ++i) {
            SCNetworkInterfaceRef iface =
                reinterpret_cast<SCNetworkInterfaceRef>(CFArrayGetValueAtIndex(interfaces, i));
            if (iface == nullptr) {
                continue;
            }
            CFStringRef bsdName = SCNetworkInterfaceGetBSDName(iface);
            if (bsdName == nullptr || CFStringCompare(bsdName, targetBsd, 0) != kCFCompareEqualTo) {
                continue;
            }
            CFStringRef ifaceType = SCNetworkInterfaceGetInterfaceType(iface);
            bool isBridgeType =
                (ifaceType != nullptr &&
                 CFStringCompare(ifaceType, CFSTR("Bridge"), 0) == kCFCompareEqualTo);
            CFStringRef displayName = SCNetworkInterfaceGetLocalizedDisplayName(iface);
            if (isBridgeType && IsThunderboltBridgeDisplayName(displayName)) {
                isThunderboltBridge = true;
            }
            break;
        }
        CFRelease(interfaces);
    }
    CFRelease(targetBsd);

    if (!isThunderboltBridge) {
        return false;
    }

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        return false;
    }

    struct ifreq ifr;
    std::memset(&ifr, 0, sizeof(ifr));
    std::strncpy(ifr.ifr_name, iface_name, IFNAMSIZ - 1);
    bool upAndRunning =
        (ioctl(fd, SIOCGIFFLAGS, &ifr) == 0) &&
        ((ifr.ifr_flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING));

    bool activeCarrier = false;
    if (upAndRunning) {
        struct ifmediareq ifmr;
        std::memset(&ifmr, 0, sizeof(ifmr));
        std::strncpy(ifmr.ifm_name, iface_name, IFNAMSIZ - 1);
        if (ioctl(fd, SIOCGIFMEDIA, &ifmr) == 0) {
            activeCarrier =
                ((ifmr.ifm_status & (IFM_AVALID | IFM_ACTIVE)) == (IFM_AVALID | IFM_ACTIVE));
        }
    }

    close(fd);
    return upAndRunning && activeCarrier;
}

static void StartNWPathMonitor() {
    nw_path_monitor_t monitor = nw_path_monitor_create();
    if (monitor == nullptr) {
        return;
    }
    dispatch_queue_t queue = dispatch_queue_create(
        "com.viberemote.network_path_monitor",
        DISPATCH_QUEUE_SERIAL
    );
    if (queue == nullptr) {
        nw_release(monitor);
        return;
    }
    g_nwPathMonitor = monitor;
    g_nwPathQueue = queue;
    nw_path_monitor_set_queue(monitor, queue);
    nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
        nw_path_status_t status = nw_path_get_status(path);
        // Track only the highest-priority primary interface so secondary USB/VPN
        // interface churn never needlessly resets `/api/vr/signal` or `hbbs`, while
        // primary route switches and same-interface IP/DNS changes (via SCDynamicStore)
        // are caught promptly.
        __block uint32_t primaryIfaceIndex = 0;
        __block uint32_t primaryIfaceType = 0;
        nw_path_enumerate_interfaces(path, ^bool(nw_interface_t iface) {
            primaryIfaceIndex = nw_interface_get_index(iface);
            primaryIfaceType = static_cast<uint32_t>(nw_interface_get_type(iface));
            return false;
        });
        bool isExpensive = nw_path_is_expensive(path);
        bool isConstrained = nw_path_is_constrained(path);
        // Ignore the initial startup snapshot fired immediately on nw_path_monitor_start.
        if (!g_nwHasInitialPath) {
            g_nwHasInitialPath = true;
            g_nwLastStatus = status;
            g_nwLastPrimaryIfaceIndex = primaryIfaceIndex;
            g_nwLastPrimaryIfaceType = primaryIfaceType;
            g_nwLastIsExpensive = isExpensive;
            g_nwLastIsConstrained = isConstrained;
            return;
        }
        bool changed = (status != g_nwLastStatus) ||
                       (primaryIfaceIndex != g_nwLastPrimaryIfaceIndex) ||
                       (primaryIfaceType != g_nwLastPrimaryIfaceType) ||
                       (isExpensive != g_nwLastIsExpensive) ||
                       (isConstrained != g_nwLastIsConstrained);
        g_nwLastStatus = status;
        g_nwLastPrimaryIfaceIndex = primaryIfaceIndex;
        g_nwLastPrimaryIfaceType = primaryIfaceType;
        g_nwLastIsExpensive = isExpensive;
        g_nwLastIsConstrained = isConstrained;
        if (changed && status == nw_path_status_satisfied && g_networkChangeCallback != nullptr) {
            g_networkChangeCallback();
        }
    });
    nw_path_monitor_start(monitor);
}

static void StartWorkspaceWakeMonitor() {
    // Dispatch onto the main queue so GUI apps register safely on AppKit's thread,
    // while headless LaunchDaemons without a Cocoa runloop rely on IORegisterForSystemPower.
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            @try {
                NSNotificationCenter* nc = [[NSWorkspace sharedWorkspace] notificationCenter];
                if (nc != nil) {
                    id observer = [nc addObserverForName:NSWorkspaceDidWakeNotification
                                                  object:nil
                                                   queue:nil
                                              usingBlock:^(NSNotification* note) {
                                                  (void)note;
                                                  if (g_networkChangeCallback != nullptr) {
                                                      g_networkChangeCallback();
                                                  }
                                              }];
                    g_wakeObserver = [observer retain];
                }
            } @catch (NSException* exception) {
                NSLog(@"VibeRemote: failed to register NSWorkspaceDidWakeNotification: %@", exception);
            }
        }
    });
}

static void PowerNotificationCallback(
    void* refCon,
    io_service_t service,
    natural_t messageType,
    void* messageArgument
) {
    (void)refCon;
    (void)service;
    switch (messageType) {
        case kIOMessageCanSystemSleep:
        case kIOMessageSystemWillSleep:
            // CRITICAL: always allow sleep immediately; never delay or veto system sleep.
            if (g_powerRootPort != 0) {
                IOAllowPowerChange(g_powerRootPort, (long)messageArgument);
            }
            break;
        case kIOMessageSystemHasPoweredOn:
            if (g_networkChangeCallback != nullptr) {
                g_networkChangeCallback();
            }
            break;
        default:
            break;
    }
}

static void StartIOPowerWakeMonitor() {
    io_connect_t rootPort = IORegisterForSystemPower(
        nullptr,
        &g_powerNotifyPort,
        PowerNotificationCallback,
        &g_powerNotifierObject
    );
    if (rootPort == 0 || g_powerNotifyPort == nullptr) {
        if (g_powerNotifyPort != nullptr) {
            IONotificationPortDestroy(g_powerNotifyPort);
            g_powerNotifyPort = nullptr;
        }
        return;
    }
    dispatch_queue_t queue = dispatch_queue_create(
        "com.viberemote.power_wake_monitor",
        DISPATCH_QUEUE_SERIAL
    );
    if (queue == nullptr) {
        IODeregisterForSystemPower(&g_powerNotifierObject);
        IONotificationPortDestroy(g_powerNotifyPort);
        IOServiceClose(rootPort);
        g_powerNotifyPort = nullptr;
        g_powerNotifierObject = 0;
        return;
    }
    g_powerRootPort = rootPort;
    g_powerQueue = queue;
    IONotificationPortSetDispatchQueue(g_powerNotifyPort, queue);
}

extern "C" void MacStartNetworkChangeMonitor(void (*callback)(void)) {
    if (callback == nullptr) {
        return;
    }
    std::call_once(g_networkMonitorOnce, [callback]() {
        g_networkChangeCallback = callback;
        StartDynamicStoreMonitor();
        StartNWPathMonitor();
        StartWorkspaceWakeMonitor();
        StartIOPowerWakeMonitor();
    });
}

// ---- Pinch-to-Zoom Magnify Gesture (NSEventTypeMagnify via CGEventType 29) ----

extern "C" CGEventRef MacCreateMagnifyGestureEvent(double magnification, uint32_t phase) {
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateCombinedSessionState);
    CGEventRef ev = CGEventCreate(source);
    if (source != NULL) {
        CFRelease(source);
    }
    if (ev == NULL) {
        return NULL;
    }
    // NSEventTypeGesture = 29
    CGEventSetType(ev, static_cast<CGEventType>(29));
    // kIOHIDEventTypeZoom = 8 on field 110
    CGEventSetIntegerValueField(ev, static_cast<CGEventField>(110), 8);
    // Magnification delta double on field 113
    CGEventSetDoubleValueField(ev, static_cast<CGEventField>(113), magnification);
    // Gesture phase on field 132 (1 = Began, 2 = Changed, 4 = Ended)
    CGEventSetIntegerValueField(ev, static_cast<CGEventField>(132), static_cast<int64_t>(phase));
    // Mark as remote-injected input so privacy-mode event tap lets it through
    CGEventSetIntegerValueField(ev, kCGEventSourceUserData, ENIGO_INPUT_EXTRA_VALUE);
    return ev;
}

extern "C" bool MacPostMagnifyGesture(double magnification, uint32_t phase) {
    CGEventRef ev = MacCreateMagnifyGestureEvent(magnification, phase);
    if (ev == NULL) {
        return false;
    }
    CGEventPost(kCGHIDEventTap, ev);
    CFRelease(ev);
    return true;
}

extern "C" bool MacVerifyMagnifyGestureEvent(double magnification, uint32_t phase, double *out_mag) {
    @autoreleasepool {
        CGEventRef ev = MacCreateMagnifyGestureEvent(magnification, phase);
        if (ev == NULL) {
            return false;
        }
        NSEvent *nsEvent = [NSEvent eventWithCGEvent:ev];
        bool ok = false;
        if (nsEvent != nil && nsEvent.type == NSEventTypeMagnify) {
            if (out_mag != NULL) {
                *out_mag = nsEvent.magnification;
            }
            ok = true;
        }
        CFRelease(ev);
        return ok;
    }
}

// ---- Remote CapsLock / ABC-CJK IME Switching ----

static std::mutex g_lastNonAsciiInputSourceMutex;
static std::string g_lastNonAsciiInputSourceId;

static std::string CFStringToStdString(CFStringRef str) {
    if (str == NULL) {
        return {};
    }
    CFIndex len = CFStringGetLength(str);
    CFIndex maxSize = CFStringGetMaximumSizeForEncoding(len, kCFStringEncodingUTF8) + 1;
    std::vector<char> buf(static_cast<size_t>(maxSize), 0);
    if (CFStringGetCString(str, buf.data(), maxSize, kCFStringEncodingUTF8)) {
        return std::string(buf.data());
    }
    return {};
}

static bool IsTisRomanSwitchEnabled() {
    CFPropertyListRef pref = CFPreferencesCopyAppValue(
        CFSTR("TISRomanSwitchState"),
        CFSTR("com.apple.HIToolbox")
    );
    if (pref == NULL) {
        return false;
    }
    bool enabled = false;
    CFTypeID typeId = CFGetTypeID(pref);
    if (typeId == CFBooleanGetTypeID()) {
        enabled = CFBooleanGetValue(static_cast<CFBooleanRef>(pref));
    } else if (typeId == CFNumberGetTypeID()) {
        int val = 0;
        if (CFNumberGetValue(static_cast<CFNumberRef>(pref), kCFNumberIntType, &val)) {
            enabled = (val != 0);
        }
    }
    CFRelease(pref);
    return enabled;
}

static bool TrySwitchTisRomanInputSource() {
    TISInputSourceRef current = TISCopyCurrentKeyboardInputSource();
    if (current == NULL) {
        return false;
    }
    CFBooleanRef isAsciiRef = static_cast<CFBooleanRef>(
        TISGetInputSourceProperty(current, kTISPropertyInputSourceIsASCIICapable)
    );
    bool isAscii = (isAsciiRef != NULL && CFBooleanGetValue(isAsciiRef));

    if (!isAscii) {
        CFStringRef curIdRef = static_cast<CFStringRef>(
            TISGetInputSourceProperty(current, kTISPropertyInputSourceID)
        );
        std::string curId = CFStringToStdString(curIdRef);
        if (!curId.empty()) {
            std::lock_guard<std::mutex> lock(g_lastNonAsciiInputSourceMutex);
            g_lastNonAsciiInputSourceId = curId;
        }
        CFRelease(current);

        TISInputSourceRef asciiSrc = TISCopyCurrentASCIICapableKeyboardInputSource();
        if (asciiSrc == NULL) {
            return false;
        }
        OSStatus status = TISSelectInputSource(asciiSrc);
        CFRelease(asciiSrc);
        return status == noErr;
    }

    CFRelease(current);

    std::string preferredId;
    {
        std::lock_guard<std::mutex> lock(g_lastNonAsciiInputSourceMutex);
        preferredId = g_lastNonAsciiInputSourceId;
    }

    const void *keys[3] = {
        kTISPropertyInputSourceCategory,
        kTISPropertyInputSourceIsSelectCapable,
        kTISPropertyInputSourceIsEnabled
    };
    const void *values[3] = {
        kTISCategoryKeyboardInputSource,
        kCFBooleanTrue,
        kCFBooleanTrue
    };
    CFDictionaryRef filter = CFDictionaryCreate(
        kCFAllocatorDefault,
        keys,
        values,
        3,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );
    if (filter == NULL) {
        return false;
    }
    CFArrayRef list = TISCreateInputSourceList(filter, false);
    CFRelease(filter);
    if (list == NULL) {
        return false;
    }

    TISInputSourceRef fallbackNonAscii = NULL;
    TISInputSourceRef preferredNonAscii = NULL;
    CFIndex count = CFArrayGetCount(list);
    for (CFIndex i = 0; i < count; i++) {
        TISInputSourceRef src = reinterpret_cast<TISInputSourceRef>(
            const_cast<void *>(CFArrayGetValueAtIndex(list, i))
        );
        if (src == NULL) {
            continue;
        }
        CFBooleanRef asciiProp = static_cast<CFBooleanRef>(
            TISGetInputSourceProperty(src, kTISPropertyInputSourceIsASCIICapable)
        );
        if (asciiProp != NULL && CFBooleanGetValue(asciiProp)) {
            continue;
        }
        if (fallbackNonAscii == NULL) {
            fallbackNonAscii = src;
        }
        if (!preferredId.empty()) {
            CFStringRef srcIdRef = static_cast<CFStringRef>(
                TISGetInputSourceProperty(src, kTISPropertyInputSourceID)
            );
            if (CFStringToStdString(srcIdRef) == preferredId) {
                preferredNonAscii = src;
                break;
            }
        }
    }

    TISInputSourceRef target = preferredNonAscii != NULL ? preferredNonAscii : fallbackNonAscii;
    bool switched = false;
    if (target != NULL) {
        switched = (TISSelectInputSource(target) == noErr);
    }
    CFRelease(list);
    return switched;
}

static bool ToggleIohidCapsLockState() {
#if defined(__MAC_OS_X_VERSION_MAX_ALLOWED) && __MAC_OS_X_VERSION_MAX_ALLOWED >= 120000
    mach_port_t mainPort = kIOMainPortDefault;
#else
    mach_port_t mainPort = kIOMasterPortDefault;
#endif
    io_service_t service = IOServiceGetMatchingService(
        mainPort,
        IOServiceMatching(kIOHIDSystemClass)
    );
    if (service == IO_OBJECT_NULL) {
        return false;
    }
    io_connect_t conn = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), kIOHIDParamConnectType, &conn);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS || conn == IO_OBJECT_NULL) {
        return false;
    }
    bool state = false;
    kr = IOHIDGetModifierLockState(conn, kIOHIDCapsLockState, &state);
    if (kr == KERN_SUCCESS) {
        kr = IOHIDSetModifierLockState(conn, kIOHIDCapsLockState, !state);
    }
    IOServiceClose(conn);
    return kr == KERN_SUCCESS;
}

extern "C" bool MacHandleRemoteCapsLockTap() {
    if (IsTisRomanSwitchEnabled() && TrySwitchTisRomanInputSource()) {
        return true;
    }
    return ToggleIohidCapsLockState();
}

// ---- Retina 2x Sharp Cursor Capture via CGBitmapContext ----

static void UnpremultiplyRgbaInPlace(uint8_t *buf, size_t pixelCount) {
    for (size_t i = 0; i < pixelCount; i++) {
        uint8_t *p = buf + i * 4;
        uint8_t a = p[3];
        if (a > 0 && a < 255) {
            uint32_t r = (static_cast<uint32_t>(p[0]) * 255u + (a / 2u)) / a;
            uint32_t g = (static_cast<uint32_t>(p[1]) * 255u + (a / 2u)) / a;
            uint32_t b = (static_cast<uint32_t>(p[2]) * 255u + (a / 2u)) / a;
            p[0] = static_cast<uint8_t>(r > 255u ? 255u : r);
            p[1] = static_cast<uint8_t>(g > 255u ? 255u : g);
            p[2] = static_cast<uint8_t>(b > 255u ? 255u : b);
        }
    }
}

static bool RenderCursorToRgba2x(
    NSCursor *c,
    uint8_t **out_rgba,
    uint32_t *out_len,
    int32_t *out_w,
    int32_t *out_h,
    int32_t *out_hotx,
    int32_t *out_hoty
) {
    if (c == nil || out_rgba == NULL || out_len == NULL || out_w == NULL || out_h == NULL ||
        out_hotx == NULL || out_hoty == NULL) {
        return false;
    }
    NSImage *img = [c image];
    if (img == nil) {
        return false;
    }
    NSSize size = [img size];
    NSPoint hot = [c hotSpot];
    if (!std::isfinite(size.width) || !std::isfinite(size.height) || size.width <= 0.0 ||
        size.height <= 0.0) {
        return false;
    }
    const CGFloat logicalW = std::min<CGFloat>(size.width, 256.0);
    const CGFloat logicalH = std::min<CGFloat>(size.height, 256.0);
    const CGFloat scale = 2.0;
    const int32_t pw = static_cast<int32_t>(std::ceil(logicalW * scale));
    const int32_t ph = static_cast<int32_t>(std::ceil(logicalH * scale));
    if (pw <= 0 || ph <= 0) {
        return false;
    }
    int32_t hotx = static_cast<int32_t>(std::llround(hot.x * scale));
    int32_t hoty = static_cast<int32_t>(std::llround(hot.y * scale));
    if (hotx < 0) hotx = 0;
    if (hoty < 0) hoty = 0;
    if (hotx >= pw) hotx = pw - 1;
    if (hoty >= ph) hoty = ph - 1;

    const size_t pixelCount = static_cast<size_t>(pw) * static_cast<size_t>(ph);
    const size_t len = pixelCount * 4;
    uint8_t *buf = static_cast<uint8_t *>(std::calloc(len, 1));
    if (buf == NULL) {
        return false;
    }

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (cs == NULL) {
        cs = CGColorSpaceCreateDeviceRGB();
    }
    if (cs == NULL) {
        std::free(buf);
        return false;
    }

    CGContextRef ctx = CGBitmapContextCreate(
        buf,
        static_cast<size_t>(pw),
        static_cast<size_t>(ph),
        8,
        static_cast<size_t>(pw) * 4,
        cs,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big
    );
    if (ctx == NULL) {
        CGColorSpaceRelease(cs);
        std::free(buf);
        return false;
    }

    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext *gc = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];
    if (gc == nil) {
        [NSGraphicsContext restoreGraphicsState];
        CGContextRelease(ctx);
        CGColorSpaceRelease(cs);
        std::free(buf);
        return false;
    }
    [NSGraphicsContext setCurrentContext:gc];
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextScaleCTM(ctx, scale, scale);
    [img drawInRect:NSMakeRect(0, 0, logicalW, logicalH)
           fromRect:NSZeroRect
          operation:NSCompositingOperationCopy
           fraction:1.0];
    [NSGraphicsContext restoreGraphicsState];

    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    UnpremultiplyRgbaInPlace(buf, pixelCount);

    *out_rgba = buf;
    *out_len = static_cast<uint32_t>(len);
    *out_w = pw;
    *out_h = ph;
    *out_hotx = hotx;
    *out_hoty = hoty;
    return true;
}

extern "C" bool MacGetCurrentCursorRgba2x(
    uint8_t **out_rgba,
    uint32_t *out_len,
    int32_t *out_w,
    int32_t *out_h,
    int32_t *out_hotx,
    int32_t *out_hoty
) {
    @autoreleasepool {
        NSCursor *c = [NSCursor currentSystemCursor];
        if (c == nil) {
            return false;
        }
        return RenderCursorToRgba2x(c, out_rgba, out_len, out_w, out_h, out_hotx, out_hoty);
    }
}

extern "C" bool MacTestRenderSyntheticCursorRgba2x(
    uint8_t **out_rgba,
    uint32_t *out_len,
    int32_t *out_w,
    int32_t *out_h,
    int32_t *out_hotx,
    int32_t *out_hoty
) {
    @autoreleasepool {
        // 16x16 logical cursor: top half opaque red (y in 8..16 in Cocoa bottom-up coords),
        // bottom half transparent, hotspot at (3, 2) from top-left.
        NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(16.0, 16.0)];
        [img lockFocus];
        [[NSColor clearColor] setFill];
        NSRectFill(NSMakeRect(0.0, 0.0, 16.0, 16.0));
        [[NSColor colorWithSRGBRed:1.0 green:0.0 blue:0.0 alpha:1.0] setFill];
        NSRectFill(NSMakeRect(0.0, 8.0, 16.0, 8.0));
        [img unlockFocus];

        NSCursor *c = [[NSCursor alloc] initWithImage:img hotSpot:NSMakePoint(3.0, 2.0)];
        bool ok = RenderCursorToRgba2x(c, out_rgba, out_len, out_w, out_h, out_hotx, out_hoty);
        [c release];
        [img release];
        return ok;
    }
}

extern "C" void MacFreeCursorRgba(uint8_t *ptr) {
    if (ptr != NULL) {
        std::free(ptr);
    }
}

extern "C" void MacUnpremultiplyRgbaForTest(uint8_t *buf, size_t pixelCount) {
    if (buf != NULL && pixelCount > 0) {
        UnpremultiplyRgbaInPlace(buf, pixelCount);
    }
}

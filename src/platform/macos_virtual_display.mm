#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <cstdint>
#include <mutex>
#include <unistd.h>
#include <unordered_map>
#include <utility>
#include <vector>

// Local protocol declarations for dynamic ObjC dispatch into CoreGraphics's
// runtime CGVirtualDisplay classes without linking private symbols.
@protocol VibeCGVirtualDisplayDescriptor <NSObject>
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, copy) NSString *name;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int vendorID;
@property(nonatomic) unsigned int serialNum;
@optional
@property(nonatomic) CGPoint redPrimary;
@property(nonatomic) CGPoint greenPrimary;
@property(nonatomic) CGPoint bluePrimary;
@property(nonatomic) CGPoint whitePoint;
@property(nonatomic, copy) void (^terminationHandler)(id display, id error);
@end

@protocol VibeCGVirtualDisplayMode <NSObject>
- (instancetype)initWithWidth:(unsigned int)width
                       height:(unsigned int)height
                  refreshRate:(double)refreshRate;
@end

@protocol VibeCGVirtualDisplaySettings <NSObject>
@property(nonatomic) unsigned int hiDPI;
@property(nonatomic, strong) NSArray *modes;
@end

@protocol VibeCGVirtualDisplay <NSObject>
- (instancetype)initWithDescriptor:(id)descriptor;
@property(nonatomic, readonly) CGDirectDisplayID displayID;
- (BOOL)applySettings:(id)settings;
@end

namespace {

constexpr uint32_t kMinMaxPixelsWide = 5120u;
constexpr uint32_t kMinMaxPixelsHigh = 2880u;
constexpr uint32_t kMaxPixelsWideCeiling = 6144u;
constexpr uint32_t kMaxPixelsHighCeiling = 3456u;
constexpr uint32_t kVibeVendorID = 0x5652u;
constexpr uint32_t kVibeSerialBase = 0x56520000u;
constexpr uint32_t kWaitOnlineTimeoutMs = 1000u;
constexpr uint32_t kWaitOnlinePollMs = 25u;

struct VirtualDisplayEntry {
    id<VibeCGVirtualDisplay> display = nil;
    uint32_t slot = 0;
    uint32_t max_pixels_wide = 0;
    uint32_t max_pixels_high = 0;
};

struct VirtualDisplayClasses {
    Class descriptor_cls = Nil;
    Class settings_cls = Nil;
    Class mode_cls = Nil;
    Class display_cls = Nil;
    bool supported = false;
};

std::mutex g_virtualDisplayMutex;
std::unordered_map<uint32_t, VirtualDisplayEntry> g_virtualDisplays;
void (*g_terminationCallback)(uint32_t display_id) = nullptr;

const VirtualDisplayClasses &ResolveClasses() {
    static const VirtualDisplayClasses classes = []() {
        VirtualDisplayClasses c;
        @autoreleasepool {
            c.descriptor_cls = NSClassFromString(@"CGVirtualDisplayDescriptor");
            c.settings_cls = NSClassFromString(@"CGVirtualDisplaySettings");
            c.mode_cls = NSClassFromString(@"CGVirtualDisplayMode");
            c.display_cls = NSClassFromString(@"CGVirtualDisplay");

            if (!c.descriptor_cls || !c.settings_cls || !c.mode_cls || !c.display_cls) {
                return c;
            }

            const BOOL descriptor_ok =
                [c.descriptor_cls instancesRespondToSelector:@selector(setQueue:)] &&
                [c.descriptor_cls instancesRespondToSelector:@selector(setName:)] &&
                [c.descriptor_cls instancesRespondToSelector:@selector(setMaxPixelsWide:)] &&
                [c.descriptor_cls instancesRespondToSelector:@selector(setMaxPixelsHigh:)] &&
                [c.descriptor_cls instancesRespondToSelector:@selector(setSizeInMillimeters:)] &&
                [c.descriptor_cls instancesRespondToSelector:@selector(setVendorID:)] &&
                [c.descriptor_cls instancesRespondToSelector:@selector(setProductID:)] &&
                [c.descriptor_cls instancesRespondToSelector:@selector(setSerialNum:)];

            const BOOL settings_ok =
                [c.settings_cls instancesRespondToSelector:@selector(setHiDPI:)] &&
                [c.settings_cls instancesRespondToSelector:@selector(setModes:)];

            const BOOL mode_ok =
                [c.mode_cls instancesRespondToSelector:@selector(initWithWidth:height:refreshRate:)];

            const BOOL display_ok =
                [c.display_cls instancesRespondToSelector:@selector(initWithDescriptor:)] &&
                [c.display_cls instancesRespondToSelector:@selector(displayID)] &&
                [c.display_cls instancesRespondToSelector:@selector(applySettings:)];

            c.supported = descriptor_ok && settings_ok && mode_ok && display_ok;
        }
        return c;
    }();
    return classes;
}

dispatch_queue_t SharedVirtualDisplayQueue() {
    static dispatch_queue_t queue = nullptr;
    static dispatch_once_t once_token;
    dispatch_once(&once_token, ^{
        queue = dispatch_queue_create("com.viberemote.virtual_display", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

id<VibeCGVirtualDisplaySettings> BuildSettings(
    const VirtualDisplayClasses &classes,
    uint32_t logical_w,
    uint32_t logical_h,
    bool effective_hidpi,
    double refresh_rate,
    uint32_t max_pixels_wide,
    uint32_t max_pixels_high
) {
    const double safe_refresh = (refresh_rate >= 24.0 && refresh_rate <= 240.0) ? refresh_rate : 60.0;
    const uint32_t scale = effective_hidpi ? 2u : 1u;
    const uint32_t max_logical_w = max_pixels_wide / scale;
    const uint32_t max_logical_h = max_pixels_high / scale;

    std::vector<std::pair<uint32_t, uint32_t>> mode_sizes;
    mode_sizes.reserve(6);
    mode_sizes.emplace_back(logical_w, logical_h);

    static constexpr std::pair<uint32_t, uint32_t> kStandardPresets[] = {
        {2560u, 1440u},
        {1920u, 1200u},
        {1920u, 1080u},
        {1680u, 1050u},
        {1440u, 900u},
    };
    for (const auto &preset : kStandardPresets) {
        if (preset.first <= max_logical_w && preset.second <= max_logical_h) {
            const bool duplicate = std::any_of(
                mode_sizes.begin(),
                mode_sizes.end(),
                [&preset](const auto &existing) {
                    return existing.first == preset.first && existing.second == preset.second;
                }
            );
            if (!duplicate) {
                mode_sizes.push_back(preset);
            }
        }
    }

    NSMutableArray *modes = [NSMutableArray arrayWithCapacity:mode_sizes.size()];
    for (const auto &sz : mode_sizes) {
        id<VibeCGVirtualDisplayMode> mode =
            [[classes.mode_cls alloc] initWithWidth:sz.first
                                             height:sz.second
                                        refreshRate:safe_refresh];
        if (mode != nil) {
            [modes addObject:mode];
        }
    }
    if ([modes count] == 0) {
        return nil;
    }

    id<VibeCGVirtualDisplaySettings> settings = [[classes.settings_cls alloc] init];
    if (settings == nil) {
        return nil;
    }
    settings.hiDPI = effective_hidpi ? 1u : 0u;
    settings.modes = modes;
    return settings;
}

} // namespace

extern "C" bool MacGetModeEx(
    uint32_t display,
    uint32_t *width,
    uint32_t *height,
    bool *is_hidpi,
    double *refresh_rate
);

extern "C" bool MacSetModeEx(
    uint32_t display,
    uint32_t width,
    uint32_t height,
    bool prefer_hidpi,
    bool exact_hidpi,
    double preferred_refresh_rate
);

namespace {

bool EnsureActiveVirtualDisplayMode(
    uint32_t display_id,
    uint32_t logical_w,
    uint32_t logical_h,
    bool effective_hidpi,
    double refresh_rate
) {
    uint32_t cur_w = 0;
    uint32_t cur_h = 0;
    bool cur_hidpi = false;
    double cur_refresh = 0.0;
    if (MacGetModeEx(display_id, &cur_w, &cur_h, &cur_hidpi, &cur_refresh) &&
        cur_w == logical_w &&
        cur_h == logical_h &&
        cur_hidpi == effective_hidpi) {
        return true;
    }
    const double safe_refresh =
        (refresh_rate >= 24.0 && refresh_rate <= 240.0) ? refresh_rate : 60.0;
    return MacSetModeEx(
        display_id,
        logical_w,
        logical_h,
        effective_hidpi,
        false,
        safe_refresh
    );
}

} // namespace

extern "C" bool MacVirtualDisplayIsSupported() {
    return ResolveClasses().supported;
}

extern "C" void MacVirtualDisplaySetTerminationCallback(void (*cb)(uint32_t display_id)) {
    std::lock_guard<std::mutex> lock(g_virtualDisplayMutex);
    g_terminationCallback = cb;
}

extern "C" bool MacIsVirtualDisplay(uint32_t display_id) {
    if (display_id == 0) {
        return false;
    }
    std::lock_guard<std::mutex> lock(g_virtualDisplayMutex);
    return g_virtualDisplays.find(display_id) != g_virtualDisplays.end();
}

extern "C" uint32_t MacVirtualDisplayCreate(
    uint32_t slot,
    uint32_t logical_w,
    uint32_t logical_h,
    bool hidpi,
    double refresh_rate,
    bool wait_online
) {
    const auto &classes = ResolveClasses();
    if (!classes.supported || logical_w == 0 || logical_h == 0) {
        return 0;
    }

    const bool effective_hidpi =
        hidpi &&
        (static_cast<uint64_t>(logical_w) * 2u <= kMaxPixelsWideCeiling) &&
        (static_cast<uint64_t>(logical_h) * 2u <= kMaxPixelsHighCeiling);
    const uint32_t scale = effective_hidpi ? 2u : 1u;

    const uint32_t max_pixels_wide = std::min<uint32_t>(
        std::max<uint32_t>(logical_w * scale, kMinMaxPixelsWide),
        kMaxPixelsWideCeiling
    );
    const uint32_t max_pixels_high = std::min<uint32_t>(
        std::max<uint32_t>(logical_h * scale, kMinMaxPixelsHigh),
        kMaxPixelsHighCeiling
    );

    if (logical_w > max_pixels_wide || logical_h > max_pixels_high) {
        return 0;
    }

    uint32_t display_id = 0;
    @autoreleasepool {
        id<VibeCGVirtualDisplayDescriptor> descriptor = [[classes.descriptor_cls alloc] init];
        if (descriptor == nil) {
            return 0;
        }

        descriptor.queue = SharedVirtualDisplayQueue();
        descriptor.name = (slot == 0)
            ? @"VibeRemote Virtual Display"
            : [NSString stringWithFormat:@"VibeRemote Virtual Display %u", slot];
        descriptor.maxPixelsWide = max_pixels_wide;
        descriptor.maxPixelsHigh = max_pixels_high;
        descriptor.sizeInMillimeters = CGSizeMake(
            static_cast<double>(logical_w) * 25.4 / 110.0,
            static_cast<double>(logical_h) * 25.4 / 110.0
        );
        descriptor.vendorID = kVibeVendorID;
        descriptor.productID = 0x0001u + slot;
        descriptor.serialNum = kVibeSerialBase + slot;

        // Display P3 D65 primaries when supported by the runtime descriptor class.
        if ([descriptor respondsToSelector:@selector(setRedPrimary:)]) {
            descriptor.redPrimary = CGPointMake(0.680, 0.320);
        }
        if ([descriptor respondsToSelector:@selector(setGreenPrimary:)]) {
            descriptor.greenPrimary = CGPointMake(0.265, 0.690);
        }
        if ([descriptor respondsToSelector:@selector(setBluePrimary:)]) {
            descriptor.bluePrimary = CGPointMake(0.150, 0.060);
        }
        if ([descriptor respondsToSelector:@selector(setWhitePoint:)]) {
            descriptor.whitePoint = CGPointMake(0.3127, 0.3290);
        }

        if ([descriptor respondsToSelector:@selector(setTerminationHandler:)]) {
            descriptor.terminationHandler = ^(id terminated_display, id /*error*/) {
                uint32_t terminated_id = 0;
                if (terminated_display != nil &&
                    [terminated_display respondsToSelector:@selector(displayID)]) {
                    terminated_id =
                        static_cast<uint32_t>([static_cast<id<VibeCGVirtualDisplay>>(terminated_display) displayID]);
                }
                if (terminated_id == 0) {
                    return;
                }

                VirtualDisplayEntry removed;
                bool was_tracked = false;
                void (*callback)(uint32_t) = nullptr;
                {
                    std::lock_guard<std::mutex> lock(g_virtualDisplayMutex);
                    auto it = g_virtualDisplays.find(terminated_id);
                    if (it != g_virtualDisplays.end()) {
                        removed = std::move(it->second);
                        g_virtualDisplays.erase(it);
                        was_tracked = true;
                    }
                    callback = g_terminationCallback;
                }
                // Release ObjC reference outside g_virtualDisplayMutex.
                removed.display = nil;

                if (was_tracked && callback != nullptr) {
                    callback(terminated_id);
                }
            };
        }

        id<VibeCGVirtualDisplaySettings> settings = BuildSettings(
            classes,
            logical_w,
            logical_h,
            effective_hidpi,
            refresh_rate,
            max_pixels_wide,
            max_pixels_high
        );
        if (settings == nil) {
            return 0;
        }

        id<VibeCGVirtualDisplay> display =
            [[classes.display_cls alloc] initWithDescriptor:descriptor];
        if (display == nil) {
            return 0;
        }
        display_id = static_cast<uint32_t>(display.displayID);
        if (display_id == 0) {
            display = nil;
            return 0;
        }

        // Register before applySettings: so MacIsVirtualDisplay() returns true
        // immediately if CoreGraphics fires DisplayReconfigurationCallback.
        {
            std::lock_guard<std::mutex> lock(g_virtualDisplayMutex);
            g_virtualDisplays[display_id] = VirtualDisplayEntry{
                display,
                slot,
                max_pixels_wide,
                max_pixels_high,
            };
        }

        const BOOL applied = [display applySettings:settings];
        if (!applied) {
            VirtualDisplayEntry failed;
            {
                std::lock_guard<std::mutex> lock(g_virtualDisplayMutex);
                auto it = g_virtualDisplays.find(display_id);
                if (it != g_virtualDisplays.end()) {
                    failed = std::move(it->second);
                    g_virtualDisplays.erase(it);
                }
            }
            failed.display = nil;
            display = nil;
            return 0;
        }
    }

    bool is_online = false;
    if (wait_online) {
        const uint32_t max_iters = kWaitOnlineTimeoutMs / kWaitOnlinePollMs;
        for (uint32_t i = 0; i < max_iters; ++i) {
            if (CGDisplayIsOnline(display_id) && CGDisplayPixelsWide(display_id) > 0) {
                is_online = true;
                break;
            }
            usleep(kWaitOnlinePollMs * 1000u);
        }
    } else {
        is_online = CGDisplayIsOnline(display_id) && CGDisplayPixelsWide(display_id) > 0;
    }

    if (is_online) {
        // WindowServer may activate the largest preset or a cached mode for a reused
        // (vendorID, productID, serialNum) instead of modes[0]; explicitly enforce the
        // requested logical dimensions and HiDPI state once online.
        EnsureActiveVirtualDisplayMode(
            display_id,
            logical_w,
            logical_h,
            effective_hidpi,
            refresh_rate
        );
    }

    return display_id;
}

extern "C" bool MacVirtualDisplayUpdateResolution(
    uint32_t display_id,
    uint32_t logical_w,
    uint32_t logical_h,
    bool hidpi,
    double refresh_rate
) {
    const auto &classes = ResolveClasses();
    if (!classes.supported || display_id == 0 || logical_w == 0 || logical_h == 0) {
        return false;
    }

    id<VibeCGVirtualDisplay> display = nil;
    uint32_t max_pixels_wide = 0;
    uint32_t max_pixels_high = 0;
    {
        std::lock_guard<std::mutex> lock(g_virtualDisplayMutex);
        auto it = g_virtualDisplays.find(display_id);
        if (it == g_virtualDisplays.end() || it->second.display == nil) {
            return false;
        }
        display = it->second.display;
        max_pixels_wide = it->second.max_pixels_wide;
        max_pixels_high = it->second.max_pixels_high;
    }

    if (logical_w > max_pixels_wide || logical_h > max_pixels_high) {
        return false;
    }

    const bool effective_hidpi =
        hidpi &&
        (static_cast<uint64_t>(logical_w) * 2u <= max_pixels_wide) &&
        (static_cast<uint64_t>(logical_h) * 2u <= max_pixels_high);

    BOOL ok = NO;
    @autoreleasepool {
        id<VibeCGVirtualDisplaySettings> settings = BuildSettings(
            classes,
            logical_w,
            logical_h,
            effective_hidpi,
            refresh_rate,
            max_pixels_wide,
            max_pixels_high
        );
        if (settings != nil) {
            ok = [display applySettings:settings];
        }
    }
    if (ok == YES) {
        if (!EnsureActiveVirtualDisplayMode(
                display_id,
                logical_w,
                logical_h,
                effective_hidpi,
                refresh_rate
            )) {
            return false;
        }
    }
    return ok == YES;
}

extern "C" bool MacVirtualDisplayDestroy(uint32_t display_id) {
    if (display_id == 0) {
        return false;
    }
    VirtualDisplayEntry removed;
    {
        std::lock_guard<std::mutex> lock(g_virtualDisplayMutex);
        auto it = g_virtualDisplays.find(display_id);
        if (it == g_virtualDisplays.end()) {
            return false;
        }
        removed = std::move(it->second);
        g_virtualDisplays.erase(it);
    }
    @autoreleasepool {
        removed.display = nil;
    }
    return true;
}

extern "C" uint32_t MacVirtualDisplayDestroyAll() {
    std::vector<VirtualDisplayEntry> removed;
    {
        std::lock_guard<std::mutex> lock(g_virtualDisplayMutex);
        removed.reserve(g_virtualDisplays.size());
        for (auto &kv : g_virtualDisplays) {
            removed.push_back(std::move(kv.second));
        }
        g_virtualDisplays.clear();
    }
    const uint32_t count = static_cast<uint32_t>(removed.size());
    @autoreleasepool {
        removed.clear();
    }
    return count;
}

// Used by atexit shutdown hook: must not block on contended mutex or emit logs.
extern "C" void MacVirtualDisplayDestroyAllSilent() {
    std::vector<VirtualDisplayEntry> removed;
    {
        std::unique_lock<std::mutex> lock(g_virtualDisplayMutex, std::try_to_lock);
        if (!lock.owns_lock() || g_virtualDisplays.empty()) {
            return;
        }
        removed.reserve(g_virtualDisplays.size());
        for (auto &kv : g_virtualDisplays) {
            removed.push_back(std::move(kv.second));
        }
        g_virtualDisplays.clear();
    }
    @autoreleasepool {
        removed.clear();
    }
}

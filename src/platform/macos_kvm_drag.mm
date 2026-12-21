// Native macOS AppKit / CoreDrag bridge for VibeRemote Cross-Edge File Drag & Drop (K4).
// Strictly public AppKit, CoreGraphics, Carbon, and UniformTypeIdentifiers APIs only.
// Privacy redline: NEVER log filenames, paths, or file contents.

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>

// Matches libs/enigo/src/macos/macos_impl.rs and src/platform/macos_kvm.mm.
static constexpr int64_t kEnigoInputExtraValue = 100;
static constexpr CGKeyCode kMacVkEscape = 53;
static constexpr CGFloat kAnchorPanelSize = 128.0;
static constexpr CGFloat kAnchorRecenterThresholdPx = 16.0;
static constexpr int64_t kAnchorPollIntervalNs = 5 * NSEC_PER_MSEC;
static constexpr int kAnchorMaxPollAttempts = 30;
static constexpr int64_t kAnchorMouseDownTimeoutNs = 150 * NSEC_PER_MSEC;

static std::atomic<uint64_t> g_left_up_seq{0};

typedef void (*MacKvmDragEndedCallback)(const char *drag_id, bool delivered, void *user_ctx);
typedef void (*MacKvmDragPromiseRequestedCallback)(const char *drag_id, void *user_ctx);

extern "C" void MacKvmDragNotifyLeftUp() {
    g_left_up_seq.fetch_add(1, std::memory_order_release);
}

extern "C" void MacKvmDragSendCancelEsc() {
    CGEventRef down = CGEventCreateKeyboardEvent(nullptr, kMacVkEscape, true);
    if (down != nullptr) {
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, kEnigoInputExtraValue);
        CGEventPost(kCGHIDEventTap, down);
        CFRelease(down);
    }
    CGEventRef up = CGEventCreateKeyboardEvent(nullptr, kMacVkEscape, false);
    if (up != nullptr) {
        CGEventSetIntegerValueField(up, kCGEventSourceUserData, kEnigoInputExtraValue);
        CGEventPost(kCGHIDEventTap, up);
        CFRelease(up);
    }
}

extern "C" void MacKvmDragSynthesizeLeftMouseButton(double cg_x, double cg_y, bool down) {
    if (!std::isfinite(cg_x) || !std::isfinite(cg_y)) {
        return;
    }
    const CGEventType ev_type = down ? kCGEventLeftMouseDown : kCGEventLeftMouseUp;
    CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStateCombinedSessionState);
    CGEventRef ev = CGEventCreateMouseEvent(
        src, ev_type, CGPointMake(cg_x, cg_y), kCGMouseButtonLeft);
    if (ev != nullptr) {
        CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kEnigoInputExtraValue);
        CGEventPost(kCGHIDEventTap, ev);
        CFRelease(ev);
    }
    if (src != nullptr) {
        CFRelease(src);
    }
}

@interface VibeKvmPendingPromise : NSObject
@property(nonatomic, strong) NSURL *destURL;
@property(nonatomic, copy) void (^completionHandler)(NSError *_Nullable error);
@end

@implementation VibeKvmPendingPromise
@end

@interface VibeKvmFulfilledPromise : NSObject
@property(nonatomic, assign) BOOL ok;
@property(nonatomic, copy, nullable) NSString *stagedPath;
@property(nonatomic, copy, nullable) NSString *errorMsg;
@end

@implementation VibeKvmFulfilledPromise
@end

@interface VibeKvmDragSessionHost
    : NSObject <NSDraggingSource, NSFilePromiseProviderDelegate>
@property(nonatomic, copy) NSString *dragId;
@property(nonatomic, strong, nullable) NSPanel *panel;
@property(nonatomic, strong) NSOperationQueue *promiseQueue;
@property(nonatomic, assign) BOOL synthesizedMouseDown;
@property(nonatomic, assign) BOOL postedMouseDown;
@property(nonatomic, assign) BOOL dragSessionStarted;
@property(nonatomic, assign) uint64_t launchLeftUpSeq;
@property(nonatomic, assign) double lastCgX;
@property(nonatomic, assign) double lastCgY;
@property(nonatomic, assign) BOOL endedNotified;
@property(nonatomic, assign) BOOL promiseRequestedNotified;
@property(nonatomic, assign) BOOL cancelled;
@property(nonatomic, assign) MacKvmDragEndedCallback endCallback;
@property(nonatomic, assign) MacKvmDragPromiseRequestedCallback promiseReqCallback;
@property(nonatomic, assign) void *userCtx;
@property(nonatomic, strong)
    NSMutableDictionary<NSNumber *, VibeKvmPendingPromise *> *pendingPromises;
@property(nonatomic, strong)
    NSMutableDictionary<NSNumber *, VibeKvmFulfilledPromise *> *preFulfilledPromises;
@property(nonatomic, assign) NSUInteger expectedPromiseCount;
@property(nonatomic, assign) NSUInteger fulfilledPromiseCount;
- (void)failLaunchBeforeBeginOnMain;
@end

@interface VibeKvmDragAnchorPanel : NSPanel
@end

@implementation VibeKvmDragAnchorPanel

- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen *)screen {
    (void)screen;
    return frameRect;
}

- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (BOOL)canBecomeMainWindow {
    return NO;
}

@end

@interface VibeKvmDragAnchorView : NSView
@property(nonatomic, weak, nullable) VibeKvmDragSessionHost *host;
@property(nonatomic, strong, nullable) NSArray<NSDraggingItem *> *pendingItems;
@end

@implementation VibeKvmDragAnchorView

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    VibeKvmDragSessionHost *host = self.host;
    NSArray<NSDraggingItem *> *items = self.pendingItems;
    self.pendingItems = nil;
    if (host == nil || host.cancelled || host.dragSessionStarted || items.count == 0) {
        return;
    }

    const NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    for (NSDraggingItem *item in items) {
        item.draggingFrame = NSMakeRect(pt.x - 24.0, pt.y - 24.0, 48.0, 48.0);
    }

    NSDraggingSession *session =
        [self beginDraggingSessionWithItems:items event:event source:host];
    if (session == nil) {
        [host failLaunchBeforeBeginOnMain];
        return;
    }
    host.dragSessionStarted = YES;
}

@end

static VibeKvmDragSessionHost *g_active_drag_host = nil;
static NSMutableDictionary<NSString *, VibeKvmDragSessionHost *> *g_promise_hosts = nil;

static NSMutableDictionary<NSString *, VibeKvmDragSessionHost *> *PromiseHostsMap() {
    if (g_promise_hosts == nil) {
        g_promise_hosts = [NSMutableDictionary dictionary];
    }
    return g_promise_hosts;
}

static NSError *MakeDragError(NSInteger code, NSString *_Nullable desc) {
    NSDictionary *userInfo =
        (desc.length > 0) ? @{NSLocalizedDescriptionKey : desc} : nil;
    return [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:userInfo];
}

static NSError *_Nullable DeliverStagedFileToDest(NSString *stagedPath, NSURL *destURL) {
    if (stagedPath.length == 0 || destURL == nil) {
        return MakeDragError(NSFileReadUnknownError, @"invalid_promise_path");
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *srcURL = [NSURL fileURLWithPath:stagedPath];
    NSError *err = nil;
    if ([fm fileExistsAtPath:destURL.path]) {
        [fm removeItemAtURL:destURL error:nil];
    }
    if ([fm moveItemAtURL:srcURL toURL:destURL error:&err]) {
        return nil;
    }
    err = nil;
    if ([fm copyItemAtURL:srcURL toURL:destURL error:&err]) {
        return nil;
    }
    return err ?: MakeDragError(NSFileWriteUnknownError, @"deliver_failed");
}

static CGPoint CurrentLiveCgCursor(double fallback_x, double fallback_y) {
    CGEventRef ev = CGEventCreate(nullptr);
    if (ev != nullptr) {
        const CGPoint pt = CGEventGetLocation(ev);
        CFRelease(ev);
        if (std::isfinite(pt.x) && std::isfinite(pt.y)) {
            return pt;
        }
    }
    return CGPointMake(fallback_x, fallback_y);
}

@implementation VibeKvmDragSessionHost

- (instancetype)initWithDragId:(NSString *)dragId {
    self = [super init];
    if (self != nil) {
        _dragId = [dragId copy];
        _promiseQueue = [[NSOperationQueue alloc] init];
        _promiseQueue.name = @"com.viberemote.kvm.drag.promise";
        _promiseQueue.maxConcurrentOperationCount = 1;
        _pendingPromises = [NSMutableDictionary dictionary];
        _preFulfilledPromises = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)closePanelOnMain {
    NSPanel *p = self.panel;
    self.panel = nil;
    if (p != nil) {
        [p orderOut:nil];
        [p close];
    }
}

- (void)failAllPendingPromises:(NSError *)error {
    NSArray<VibeKvmPendingPromise *> *pending = nil;
    @synchronized(self) {
        self.cancelled = YES;
        pending = [self.pendingPromises allValues];
        [self.pendingPromises removeAllObjects];
        [self.preFulfilledPromises removeAllObjects];
    }
    for (VibeKvmPendingPromise *item in pending) {
        if (item.completionHandler != nil) {
            item.completionHandler(error);
        }
    }
}

- (void)fulfillFileIndex:(uint32_t)fileIndex
              stagedPath:(NSString *_Nullable)stagedPath
                      ok:(BOOL)ok
                errorMsg:(NSString *_Nullable)errorMsg {
    NSNumber *key = @(fileIndex);
    VibeKvmPendingPromise *pending = nil;
    @synchronized(self) {
        if (self.cancelled) {
            return;
        }
        pending = self.pendingPromises[key];
        if (pending != nil) {
            [self.pendingPromises removeObjectForKey:key];
        } else {
            VibeKvmFulfilledPromise *record = [[VibeKvmFulfilledPromise alloc] init];
            record.ok = ok;
            record.stagedPath = stagedPath;
            record.errorMsg = errorMsg;
            self.preFulfilledPromises[key] = record;
            return;
        }
    }
    NSString *stagedCopy = [stagedPath copy];
    NSString *errCopy = [errorMsg copy];
    [self.promiseQueue addOperationWithBlock:^{
        if (pending.completionHandler != nil) {
            NSError *err = nil;
            if (ok) {
                err = DeliverStagedFileToDest(stagedCopy ?: @"", pending.destURL);
            } else {
                err = MakeDragError(NSUserCancelledError, errCopy);
            }
            pending.completionHandler(err);
        }
        BOOL doneAll = NO;
        @synchronized(self) {
            self.fulfilledPromiseCount += 1;
            if (self.expectedPromiseCount > 0 &&
                self.fulfilledPromiseCount >= self.expectedPromiseCount) {
                doneAll = YES;
            }
        }
        if (doneAll) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (g_promise_hosts[self.dragId] == self) {
                    [g_promise_hosts removeObjectForKey:self.dragId];
                }
            });
        }
    }];
}

- (void)failLaunchBeforeBeginOnMain {
    [self failAllPendingPromises:MakeDragError(NSUserCancelledError, @"drag_failed")];
    [self closePanelOnMain];

    if (g_active_drag_host == self) {
        g_active_drag_host = nil;
    }
    if (g_promise_hosts[self.dragId] == self) {
        [g_promise_hosts removeObjectForKey:self.dragId];
    }

    if (self.synthesizedMouseDown && self.postedMouseDown) {
        self.postedMouseDown = NO;
        const CGPoint cur = CurrentLiveCgCursor(self.lastCgX, self.lastCgY);
        MacKvmDragSynthesizeLeftMouseButton(cur.x, cur.y, false);
    } else {
        self.postedMouseDown = NO;
    }
    self.synthesizedMouseDown = NO;
    self.dragSessionStarted = NO;

    const BOOL shouldNotify = !self.endedNotified;
    self.endedNotified = YES;
    if (shouldNotify && self.endCallback != nullptr) {
        self.endCallback(self.dragId.UTF8String, false, self.userCtx);
    }
}

- (void)cancelActiveSessionOnMain:(BOOL)postEsc {
    [self failAllPendingPromises:MakeDragError(NSUserCancelledError, @"drag_cancelled")];
    [self closePanelOnMain];

    const BOOL wasActive = !self.endedNotified;
    const BOOL wasDragStarted = self.dragSessionStarted;
    const BOOL shouldReleaseButton = self.synthesizedMouseDown && self.postedMouseDown;
    self.endedNotified = YES;
    self.dragSessionStarted = NO;
    self.postedMouseDown = NO;
    self.synthesizedMouseDown = NO;

    if (wasActive && postEsc) {
        if (wasDragStarted) {
            MacKvmDragSendCancelEsc();
        }
        if (shouldReleaseButton) {
            const CGPoint cur = CurrentLiveCgCursor(self.lastCgX, self.lastCgY);
            MacKvmDragSynthesizeLeftMouseButton(cur.x, cur.y, false);
        }
    }
}

#pragma mark - NSDraggingSource

- (NSDragOperation)draggingSession:(NSDraggingSession *)session
    sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    (void)context;
    return NSDragOperationCopy;
}

- (void)draggingSession:(NSDraggingSession *)session willBeginAtPoint:(NSPoint)screenPoint {
    (void)session;
    (void)screenPoint;
    if (self.panel != nil) {
        self.panel.ignoresMouseEvents = YES;
        self.panel.alphaValue = 0.0;
    }
}

- (void)draggingSession:(NSDraggingSession *)session
           endedAtPoint:(NSPoint)screenPoint
              operation:(NSDragOperation)operation {
    (void)session;
    (void)screenPoint;
    [self closePanelOnMain];

    const BOOL delivered = (operation != NSDragOperationNone);
    if (!delivered) {
        [self failAllPendingPromises:MakeDragError(NSUserCancelledError, @"drag_cancelled")];
        if (g_promise_hosts[self.dragId] == self) {
            [g_promise_hosts removeObjectForKey:self.dragId];
        }
    }

    const BOOL shouldNotify = !self.endedNotified;
    self.endedNotified = YES;
    self.synthesizedMouseDown = NO;
    self.postedMouseDown = NO;
    self.dragSessionStarted = NO;

    if (g_active_drag_host == self) {
        g_active_drag_host = nil;
    }

    if (shouldNotify && self.endCallback != nullptr) {
        self.endCallback(self.dragId.UTF8String, delivered, self.userCtx);
    }
}

#pragma mark - NSFilePromiseProviderDelegate

- (NSString *)filePromiseProvider:(NSFilePromiseProvider *)filePromiseProvider
                  fileNameForType:(NSString *)fileType {
    (void)fileType;
    NSDictionary *info = [filePromiseProvider.userInfo isKindOfClass:[NSDictionary class]]
                             ? (NSDictionary *)filePromiseProvider.userInfo
                             : nil;
    NSString *name = info[@"name"];
    return name.length > 0 ? name : @"file";
}

- (NSOperationQueue *)operationQueueForFilePromiseProvider:
    (NSFilePromiseProvider *)filePromiseProvider {
    (void)filePromiseProvider;
    return self.promiseQueue;
}

- (void)filePromiseProvider:(NSFilePromiseProvider *)filePromiseProvider
          writePromiseToURL:(NSURL *)url
          completionHandler:(void (^)(NSError *_Nullable errorOrNil))completionHandler {
    NSDictionary *info = [filePromiseProvider.userInfo isKindOfClass:[NSDictionary class]]
                             ? (NSDictionary *)filePromiseProvider.userInfo
                             : nil;
    NSNumber *indexNum = info[@"file_index"];
    if (indexNum == nil) {
        completionHandler(MakeDragError(NSFileReadUnknownError, @"missing_file_index"));
        return;
    }

    VibeKvmFulfilledPromise *pre = nil;
    BOOL shouldFireRequest = NO;
    BOOL alreadyCancelled = NO;
    @synchronized(self) {
        if (self.cancelled) {
            alreadyCancelled = YES;
        } else {
            pre = self.preFulfilledPromises[indexNum];
            if (pre != nil) {
                [self.preFulfilledPromises removeObjectForKey:indexNum];
            } else {
                VibeKvmPendingPromise *pending = [[VibeKvmPendingPromise alloc] init];
                pending.destURL = url;
                pending.completionHandler = completionHandler;
                self.pendingPromises[indexNum] = pending;
            }
            if (!self.promiseRequestedNotified) {
                self.promiseRequestedNotified = YES;
                shouldFireRequest = YES;
            }
        }
    }

    if (alreadyCancelled) {
        completionHandler(MakeDragError(NSUserCancelledError, @"drag_cancelled"));
        return;
    }

    if (shouldFireRequest && self.promiseReqCallback != nullptr) {
        self.promiseReqCallback(self.dragId.UTF8String, self.userCtx);
    }

    if (pre != nil) {
        NSError *err = nil;
        if (pre.ok) {
            err = DeliverStagedFileToDest(pre.stagedPath ?: @"", url);
        } else {
            err = MakeDragError(NSUserCancelledError, pre.errorMsg);
        }
        completionHandler(err);
        BOOL doneAll = NO;
        @synchronized(self) {
            self.fulfilledPromiseCount += 1;
            if (self.expectedPromiseCount > 0 &&
                self.fulfilledPromiseCount >= self.expectedPromiseCount) {
                doneAll = YES;
            }
        }
        if (doneAll) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (g_promise_hosts[self.dragId] == self) {
                    [g_promise_hosts removeObjectForKey:self.dragId];
                }
            });
        }
    }
}

@end

namespace {

CGFloat ConvertCgYToAppKitY(double cg_y) {
    CGFloat primaryHeight = CGDisplayBounds(CGMainDisplayID()).size.height;
    if (primaryHeight <= 0.0) {
        NSArray<NSScreen *> *screens = [NSScreen screens];
        primaryHeight =
            (screens.count > 0) ? screens.firstObject.frame.size.height : 0.0;
    }
    return primaryHeight - static_cast<CGFloat>(cg_y);
}

NSRect AnchorFrameForCgPoint(double cg_x, double cg_y) {
    const CGFloat half = kAnchorPanelSize * 0.5;
    return NSMakeRect(
        static_cast<CGFloat>(cg_x) - half,
        ConvertCgYToAppKitY(cg_y) - half,
        kAnchorPanelSize,
        kAnchorPanelSize);
}

// Keep the anchor panel opaque with alphaValue = 0.01 so WindowServer hit-testing
// never passes our synthetic LeftMouseDown through to underlying windows (e.g. Teams
// borders or Finder desktop), while remaining visually invisible and non-activating.
NSPanel *CreateAnchorPanelOnMain(
    double cg_x,
    double cg_y,
    VibeKvmDragSessionHost *host,
    NSArray<NSDraggingItem *> *items) {
    const NSRect frame = AnchorFrameForCgPoint(cg_x, cg_y);
    VibeKvmDragAnchorPanel *panel = [[VibeKvmDragAnchorPanel alloc]
        initWithContentRect:frame
                  styleMask:(NSWindowStyleMaskBorderless |
                             NSWindowStyleMaskNonactivatingPanel)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    panel.level = NSScreenSaverWindowLevel;
    panel.hasShadow = NO;
    panel.opaque = YES;
    panel.backgroundColor = [NSColor blackColor];
    panel.alphaValue = 0.01;
    panel.ignoresMouseEvents = NO;
    panel.hidesOnDeactivate = NO;
    panel.releasedWhenClosed = NO;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorTransient;

    VibeKvmDragAnchorView *view = [[VibeKvmDragAnchorView alloc]
        initWithFrame:NSMakeRect(0.0, 0.0, kAnchorPanelSize, kAnchorPanelSize)];
    view.host = host;
    view.pendingItems = items;
    panel.contentView = view;
    [panel display];
    [panel orderFrontRegardless];
    return panel;
}

void PollAnchorPanelAndTriggerDragOnMain(
    VibeKvmDragSessionHost *host,
    double fallback_x,
    double fallback_y,
    int attempt) {
    if (host == nil || host.cancelled || g_active_drag_host != host ||
        host.dragSessionStarted || host.postedMouseDown) {
        return;
    }

    if (g_left_up_seq.load(std::memory_order_acquire) != host.launchLeftUpSeq) {
        [host failLaunchBeforeBeginOnMain];
        return;
    }

    NSPanel *panel = host.panel;
    if (panel == nil) {
        [host failLaunchBeforeBeginOnMain];
        return;
    }

    const CGPoint cur = CurrentLiveCgCursor(fallback_x, fallback_y);
    const double hit_x = cur.x;
    const double hit_y = (cur.y >= 0.0 && cur.y < 1.0) ? 1.0 : cur.y;
    const NSPoint appKitPt = NSMakePoint(
        static_cast<CGFloat>(hit_x), ConvertCgYToAppKitY(hit_y));

    const NSRect curFrame = panel.frame;
    const CGFloat centerX = NSMidX(curFrame);
    const CGFloat centerY = NSMidY(curFrame);
    if (std::fabs(appKitPt.x - centerX) > kAnchorRecenterThresholdPx ||
        std::fabs(appKitPt.y - centerY) > kAnchorRecenterThresholdPx) {
        [panel setFrame:AnchorFrameForCgPoint(hit_x, hit_y) display:NO];
        [panel orderFrontRegardless];
    }

    const NSInteger topWin =
        [NSWindow windowNumberAtPoint:appKitPt belowWindowWithWindowNumber:0];
    if (topWin == panel.windowNumber) {
        host.postedMouseDown = YES;
        host.lastCgX = hit_x;
        host.lastCgY = hit_y;
        MacKvmDragSynthesizeLeftMouseButton(hit_x, hit_y, true);

        dispatch_after(
            dispatch_time(DISPATCH_TIME_NOW, kAnchorMouseDownTimeoutNs),
            dispatch_get_main_queue(),
            ^{
                if (!host.cancelled && g_active_drag_host == host &&
                    !host.dragSessionStarted) {
                    [host failLaunchBeforeBeginOnMain];
                }
            });
        return;
    }

    if (attempt >= kAnchorMaxPollAttempts) {
        [host failLaunchBeforeBeginOnMain];
        return;
    }

    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, kAnchorPollIntervalNs),
        dispatch_get_main_queue(),
        ^{
            PollAnchorPanelAndTriggerDragOnMain(host, fallback_x, fallback_y, attempt + 1);
        });
}

void TeardownExistingHostOnMain() {
    if (g_active_drag_host != nil) {
        VibeKvmDragSessionHost *old = g_active_drag_host;
        g_active_drag_host = nil;
        if (g_promise_hosts[old.dragId] == old) {
            [g_promise_hosts removeObjectForKey:old.dragId];
        }
        [old cancelActiveSessionOnMain:NO];
    }
}

BOOL StartFileUrlSessionOnMain(
    NSString *dragId,
    double cg_x,
    double cg_y,
    NSArray<NSString *> *paths,
    bool synthesize_mouse_down,
    uint64_t launch_left_up_seq,
    MacKvmDragEndedCallback end_cb,
    void *user_ctx) {
    TeardownExistingHostOnMain();

    if (g_left_up_seq.load(std::memory_order_acquire) != launch_left_up_seq) {
        return NO;
    }

    NSMutableArray<NSDraggingItem *> *items = [NSMutableArray arrayWithCapacity:paths.count];
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    for (NSString *path in paths) {
        if (![path isKindOfClass:[NSString class]] || path.length == 0) {
            continue;
        }
        NSURL *url = [NSURL fileURLWithPath:path];
        if (url == nil || !url.isFileURL) {
            continue;
        }
        NSImage *icon = [ws iconForFile:path];
        if (icon == nil) {
            icon = [NSImage imageWithSystemSymbolName:@"doc" accessibilityDescription:nil];
        }
        icon.size = NSMakeSize(48.0, 48.0);
        NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:url];
        [item setDraggingFrame:NSMakeRect(0.0, 0.0, 48.0, 48.0) contents:icon];
        [items addObject:item];
    }
    if (items.count == 0) {
        return NO;
    }

    const CGPoint live = CurrentLiveCgCursor(cg_x, cg_y);
    VibeKvmDragSessionHost *host = [[VibeKvmDragSessionHost alloc] initWithDragId:dragId];
    host.synthesizedMouseDown = synthesize_mouse_down ? YES : NO;
    host.launchLeftUpSeq = launch_left_up_seq;
    host.lastCgX = live.x;
    host.lastCgY = live.y;
    host.endCallback = end_cb;
    host.userCtx = user_ctx;

    NSPanel *panel = CreateAnchorPanelOnMain(live.x, live.y, host, items);
    if (panel == nil) {
        return NO;
    }
    host.panel = panel;
    g_active_drag_host = host;

    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, kAnchorPollIntervalNs),
        dispatch_get_main_queue(),
        ^{
            PollAnchorPanelAndTriggerDragOnMain(host, live.x, live.y, 0);
        });
    return YES;
}

BOOL StartPromiseSessionOnMain(
    NSString *dragId,
    double cg_x,
    double cg_y,
    NSArray<NSDictionary *> *metas,
    bool synthesize_mouse_down,
    uint64_t launch_left_up_seq,
    MacKvmDragPromiseRequestedCallback req_cb,
    MacKvmDragEndedCallback end_cb,
    void *user_ctx) {
    TeardownExistingHostOnMain();

    if (g_left_up_seq.load(std::memory_order_acquire) != launch_left_up_seq) {
        return NO;
    }

    const CGPoint live = CurrentLiveCgCursor(cg_x, cg_y);
    VibeKvmDragSessionHost *host = [[VibeKvmDragSessionHost alloc] initWithDragId:dragId];
    host.synthesizedMouseDown = synthesize_mouse_down ? YES : NO;
    host.launchLeftUpSeq = launch_left_up_seq;
    host.lastCgX = live.x;
    host.lastCgY = live.y;
    host.promiseReqCallback = req_cb;
    host.endCallback = end_cb;
    host.userCtx = user_ctx;

    NSMutableArray<NSDraggingItem *> *items = [NSMutableArray arrayWithCapacity:metas.count];
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    for (NSDictionary *entry in metas) {
        if (![entry isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSNumber *fileIndex = entry[@"file_index"];
        NSString *name = entry[@"name"];
        if (![fileIndex isKindOfClass:[NSNumber class]] ||
            ![name isKindOfClass:[NSString class]] || name.length == 0) {
            continue;
        }
        NSString *ext = [name pathExtension];
        NSString *fileType = @"public.data";
        NSImage *icon = nil;
        if (@available(macOS 11.0, *)) {
            UTType *ut = (ext.length > 0) ? [UTType typeWithFilenameExtension:ext] : nil;
            if (ut == nil) {
                ut = UTTypeData;
            }
            fileType = ut.identifier;
            icon = [ws iconForContentType:ut];
        }
        if (icon == nil) {
            icon = [NSImage imageWithSystemSymbolName:@"doc" accessibilityDescription:nil];
        }
        icon.size = NSMakeSize(48.0, 48.0);

        NSFilePromiseProvider *provider =
            [[NSFilePromiseProvider alloc] initWithFileType:fileType delegate:host];
        provider.userInfo = @{
            @"drag_id" : dragId,
            @"file_index" : fileIndex,
            @"name" : name,
        };
        NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:provider];
        [item setDraggingFrame:NSMakeRect(0.0, 0.0, 48.0, 48.0) contents:icon];
        [items addObject:item];
    }

    if (items.count == 0) {
        return NO;
    }

    NSPanel *panel = CreateAnchorPanelOnMain(live.x, live.y, host, items);
    if (panel == nil) {
        return NO;
    }
    host.panel = panel;
    host.expectedPromiseCount = items.count;
    g_active_drag_host = host;
    PromiseHostsMap()[dragId] = host;

    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, kAnchorPollIntervalNs),
        dispatch_get_main_queue(),
        ^{
            PollAnchorPanelAndTriggerDragOnMain(host, live.x, live.y, 0);
        });
    return YES;
}

}  // namespace

extern "C" int64_t MacKvmDragGetPasteboardChangeCount() {
    @autoreleasepool {
        NSPasteboard *pb = [NSPasteboard pasteboardWithName:NSPasteboardNameDrag];
        return static_cast<int64_t>(pb.changeCount);
    }
}

extern "C" char *MacKvmDragCopyPasteboardFileUrlsJson() {
    @autoreleasepool {
        NSPasteboard *pb = [NSPasteboard pasteboardWithName:NSPasteboardNameDrag];
        NSDictionary *options = @{NSPasteboardURLReadingFileURLsOnlyKey : @YES};
        NSArray *urls = [pb readObjectsForClasses:@[[NSURL class]] options:options];
        if (urls.count == 0) {
            return nullptr;
        }
        NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:urls.count];
        for (id obj in urls) {
            if ([obj isKindOfClass:[NSURL class]]) {
                NSURL *url = (NSURL *)obj;
                if (url.isFileURL && url.path.length > 0) {
                    [paths addObject:url.path];
                }
            }
        }
        if (paths.count == 0) {
            return nullptr;
        }
        NSError *err = nil;
        NSData *jsonData =
            [NSJSONSerialization dataWithJSONObject:paths options:0 error:&err];
        if (err != nil || jsonData == nil || jsonData.length == 0) {
            return nullptr;
        }
        char *out = static_cast<char *>(std::malloc(jsonData.length + 1));
        if (out == nullptr) {
            return nullptr;
        }
        std::memcpy(out, jsonData.bytes, jsonData.length);
        out[jsonData.length] = '\0';
        return out;
    }
}

extern "C" void MacKvmDragFreeString(char *ptr) {
    if (ptr != nullptr) {
        std::free(ptr);
    }
}

extern "C" bool MacKvmDragStartSession(
    const char *drag_id,
    double cg_x,
    double cg_y,
    const char *paths_json,
    bool synthesize_mouse_down,
    MacKvmDragEndedCallback end_cb,
    void *user_ctx) {
    @autoreleasepool {
        if (drag_id == nullptr || drag_id[0] == '\0' || paths_json == nullptr ||
            !std::isfinite(cg_x) || !std::isfinite(cg_y)) {
            return false;
        }
        NSString *dragIdStr = [NSString stringWithUTF8String:drag_id];
        NSData *jsonData = [NSData dataWithBytes:paths_json length:std::strlen(paths_json)];
        if (dragIdStr.length == 0 || jsonData.length == 0) {
            return false;
        }
        id parsed = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
        if (![parsed isKindOfClass:[NSArray class]]) {
            return false;
        }
        NSArray<NSString *> *paths = (NSArray<NSString *> *)parsed;
        if (paths.count == 0) {
            return false;
        }

        const uint64_t launch_left_up_seq = g_left_up_seq.load(std::memory_order_acquire);
        if ([NSThread isMainThread]) {
            return StartFileUrlSessionOnMain(
                dragIdStr,
                cg_x,
                cg_y,
                paths,
                synthesize_mouse_down,
                launch_left_up_seq,
                end_cb,
                user_ctx);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            const BOOL ok = StartFileUrlSessionOnMain(
                dragIdStr,
                cg_x,
                cg_y,
                paths,
                synthesize_mouse_down,
                launch_left_up_seq,
                end_cb,
                user_ctx);
            if (!ok && end_cb != nullptr) {
                end_cb(dragIdStr.UTF8String, false, user_ctx);
            }
        });
        return true;
    }
}

extern "C" bool MacKvmDragStartPromiseSession(
    const char *drag_id,
    double cg_x,
    double cg_y,
    const char *metas_json,
    bool synthesize_mouse_down,
    MacKvmDragPromiseRequestedCallback req_cb,
    MacKvmDragEndedCallback end_cb,
    void *user_ctx) {
    @autoreleasepool {
        if (drag_id == nullptr || drag_id[0] == '\0' || metas_json == nullptr ||
            !std::isfinite(cg_x) || !std::isfinite(cg_y)) {
            return false;
        }
        NSString *dragIdStr = [NSString stringWithUTF8String:drag_id];
        NSData *jsonData = [NSData dataWithBytes:metas_json length:std::strlen(metas_json)];
        if (dragIdStr.length == 0 || jsonData.length == 0) {
            return false;
        }
        id parsed = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
        if (![parsed isKindOfClass:[NSArray class]]) {
            return false;
        }
        NSArray<NSDictionary *> *metas = (NSArray<NSDictionary *> *)parsed;
        if (metas.count == 0) {
            return false;
        }

        const uint64_t launch_left_up_seq = g_left_up_seq.load(std::memory_order_acquire);
        if ([NSThread isMainThread]) {
            return StartPromiseSessionOnMain(
                dragIdStr,
                cg_x,
                cg_y,
                metas,
                synthesize_mouse_down,
                launch_left_up_seq,
                req_cb,
                end_cb,
                user_ctx);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            const BOOL ok = StartPromiseSessionOnMain(
                dragIdStr,
                cg_x,
                cg_y,
                metas,
                synthesize_mouse_down,
                launch_left_up_seq,
                req_cb,
                end_cb,
                user_ctx);
            if (!ok && end_cb != nullptr) {
                end_cb(dragIdStr.UTF8String, false, user_ctx);
            }
        });
        return true;
    }
}

extern "C" void MacKvmDragFulfillPromiseFile(
    const char *drag_id,
    uint32_t file_index,
    const char *staged_path,
    bool ok,
    const char *error_msg) {
    @autoreleasepool {
        if (drag_id == nullptr || drag_id[0] == '\0') {
            return;
        }
        NSString *dragIdStr = [NSString stringWithUTF8String:drag_id];
        NSString *stagedStr =
            (staged_path != nullptr && staged_path[0] != '\0')
                ? [NSString stringWithUTF8String:staged_path]
                : nil;
        NSString *errStr =
            (error_msg != nullptr && error_msg[0] != '\0')
                ? [NSString stringWithUTF8String:error_msg]
                : nil;

        dispatch_block_t work = ^{
            VibeKvmDragSessionHost *host = g_promise_hosts[dragIdStr];
            if (host == nil && g_active_drag_host != nil &&
                [g_active_drag_host.dragId isEqualToString:dragIdStr]) {
                host = g_active_drag_host;
            }
            if (host != nil) {
                [host fulfillFileIndex:file_index
                            stagedPath:stagedStr
                                    ok:(ok ? YES : NO)
                              errorMsg:errStr];
            }
        };
        if ([NSThread isMainThread]) {
            work();
        } else {
            dispatch_async(dispatch_get_main_queue(), work);
        }
    }
}

extern "C" void MacKvmDragCancelSession(const char *drag_id) {
    @autoreleasepool {
        NSString *targetId =
            (drag_id != nullptr && drag_id[0] != '\0')
                ? [NSString stringWithUTF8String:drag_id]
                : nil;
        dispatch_block_t work = ^{
            if (targetId == nil) {
                if (g_active_drag_host != nil) {
                    VibeKvmDragSessionHost *host = g_active_drag_host;
                    g_active_drag_host = nil;
                    [g_promise_hosts removeObjectForKey:host.dragId];
                    [host cancelActiveSessionOnMain:YES];
                }
                if (g_promise_hosts.count > 0) {
                    NSArray<VibeKvmDragSessionHost *> *allHosts = [g_promise_hosts allValues];
                    [g_promise_hosts removeAllObjects];
                    for (VibeKvmDragSessionHost *h in allHosts) {
                        [h cancelActiveSessionOnMain:NO];
                    }
                }
                return;
            }

            if (g_active_drag_host != nil &&
                [g_active_drag_host.dragId isEqualToString:targetId]) {
                VibeKvmDragSessionHost *host = g_active_drag_host;
                g_active_drag_host = nil;
                [g_promise_hosts removeObjectForKey:targetId];
                [host cancelActiveSessionOnMain:YES];
                return;
            }

            VibeKvmDragSessionHost *promiseHost = g_promise_hosts[targetId];
            if (promiseHost != nil) {
                [g_promise_hosts removeObjectForKey:targetId];
                [promiseHost cancelActiveSessionOnMain:NO];
            }
        };
        if ([NSThread isMainThread]) {
            work();
        } else {
            dispatch_async(dispatch_get_main_queue(), work);
        }
    }
}

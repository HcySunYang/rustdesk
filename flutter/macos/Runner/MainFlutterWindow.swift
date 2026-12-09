import Cocoa
import AVFoundation
import FlutterMacOS
import UserNotifications
import desktop_multi_window
// import bitsdojo_window_macos

import desktop_drop
import device_info_plus
import flutter_custom_cursor
import package_info_plus
import path_provider_foundation
import screen_retriever
import sqflite
// import tray_manager
import uni_links_desktop
import url_launcher_macos
import wakelock_plus
import window_manager
import window_size
import texture_rgba_renderer

// Global state for relative mouse mode
// All properties and methods must be accessed on the main thread since they
// interact with NSEvent monitors, CoreGraphics APIs, and Flutter channels.
// Note: We avoid @MainActor to maintain macOS 10.14 compatibility.
class RelativeMouseState {
    static let shared = RelativeMouseState()

    var enabled = false
    var eventMonitor: Any?
    var deltaChannel: FlutterMethodChannel?
    var accumulatedDeltaX: CGFloat = 0
    var accumulatedDeltaY: CGFloat = 0

    private init() {}
}

private final class VibePipWindowSnapshot: NSObject {
    let frame: NSRect
    let styleMask: NSWindow.StyleMask
    let level: NSWindow.Level
    let collectionBehavior: NSWindow.CollectionBehavior
    let titlebarAppearsTransparent: Bool
    let titleVisibility: NSWindow.TitleVisibility
    let minSize: NSSize
    let contentAspectRatio: NSSize
    let resizeIncrements: NSSize
    let isMovable: Bool
    let isMovableByWindowBackground: Bool
    let hasShadow: Bool
    let closeButtonHidden: Bool
    let miniaturizeButtonHidden: Bool
    let zoomButtonHidden: Bool

    init(window: NSWindow) {
        self.frame = window.frame
        self.styleMask = window.styleMask
        self.level = window.level
        self.collectionBehavior = window.collectionBehavior
        self.titlebarAppearsTransparent = window.titlebarAppearsTransparent
        self.titleVisibility = window.titleVisibility
        self.minSize = window.minSize
        self.contentAspectRatio = window.contentAspectRatio
        self.resizeIncrements = window.resizeIncrements
        self.isMovable = window.isMovable
        self.isMovableByWindowBackground = window.isMovableByWindowBackground
        self.hasShadow = window.hasShadow
        self.closeButtonHidden = window.standardWindowButton(.closeButton)?.isHidden ?? false
        self.miniaturizeButtonHidden = window.standardWindowButton(.miniaturizeButton)?.isHidden ?? false
        self.zoomButtonHidden = window.standardWindowButton(.zoomButton)?.isHidden ?? false
        super.init()
    }
}

class MainFlutterWindow: NSWindow {
    private(set) var mainHostChannel: FlutterMethodChannel?
    private var pendingHostMethod: String?

    private static let vibePipSnapshots = NSMapTable<NSWindow, VibePipWindowSnapshot>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .strongMemory
    )
    private static let fullscreenWorkAreaSizes = NSMapTable<NSWindow, NSValue>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .strongMemory
    )
    private static let fullscreenObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.willEnterFullScreenNotification,
        object: nil,
        queue: .main
    ) { notification in
        guard let window = notification.object as? NSWindow,
              let screen = window.screen else {
            return
        }
        fullscreenWorkAreaSizes.setObject(
            NSValue(size: screen.visibleFrame.size),
            forKey: window
        )
    }

    override func awakeFromNib() {
        rustdesk_core_main();
        _ = MainFlutterWindow.fullscreenObserver
        let flutterViewController = FlutterViewController.init()
        let windowFrame = self.frame
        self.contentViewController = flutterViewController
        self.setFrame(windowFrame, display: true)
        // register self method handler
        let registrar = flutterViewController.registrar(forPlugin: "VibeRemotePlugin")
        setMethodHandler(registrar: registrar, isMainWindow: true)
        DispatchQueue.main.async { [weak self] in
            self?.updateMenuBarLanguage(locale: Locale.preferredLanguages.first ?? "en")
        }

        RegisterGeneratedPlugins(registry: flutterViewController)

        FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
            // Register the plugin which you want access from other isolate.
            // DesktopLifecyclePlugin.register(with: controller.registrar(forPlugin: "DesktopLifecyclePlugin"))
            // Note: copy below from above RegisterGeneratedPlugins
            self.setMethodHandler(registrar: controller.registrar(forPlugin: "VibeRemotePlugin"))
            DesktopDropPlugin.register(with: controller.registrar(forPlugin: "DesktopDropPlugin"))
            DeviceInfoPlusMacosPlugin.register(with: controller.registrar(forPlugin: "DeviceInfoPlusMacosPlugin"))
            FlutterCustomCursorPlugin.register(with: controller.registrar(forPlugin: "FlutterCustomCursorPlugin"))
            FPPPackageInfoPlusPlugin.register(with: controller.registrar(forPlugin: "FPPPackageInfoPlusPlugin"))
            PathProviderPlugin.register(with: controller.registrar(forPlugin: "PathProviderPlugin"))
            SqflitePlugin.register(with: controller.registrar(forPlugin: "SqflitePlugin"))
            // TrayManagerPlugin.register(with: controller.registrar(forPlugin: "TrayManagerPlugin"))
            UniLinksDesktopPlugin.register(with: controller.registrar(forPlugin: "UniLinksDesktopPlugin"))
            UrlLauncherPlugin.register(with: controller.registrar(forPlugin: "UrlLauncherPlugin"))
            WakelockPlusMacosPlugin.register(with: controller.registrar(forPlugin: "WakelockPlusMacosPlugin"))
            WindowSizePlugin.register(with: controller.registrar(forPlugin: "WindowSizePlugin"))
            TextureRgbaRendererPlugin.register(with: controller.registrar(forPlugin: "TextureRgbaRendererPlugin"))
        }

        super.awakeFromNib()
    }

    override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        hiddenWindowAtLaunch()
    }

    /// Override window theme.
    public func setWindowInterfaceMode(window: NSWindow, themeName: String) {
        window.appearance = NSAppearance(named: themeName == "light" ? .aqua : .darkAqua)
    }

    private func enableNativeRelativeMouseMode(channel: FlutterMethodChannel) -> Bool {
        assert(Thread.isMainThread, "enableNativeRelativeMouseMode must be called on the main thread")
        let state = RelativeMouseState.shared
        if state.enabled {
            // Already enabled: update the channel so this caller receives deltas.
            state.deltaChannel = channel
            return true
        }

        // Dissociate mouse from cursor position - this locks the cursor in place
        // Do this FIRST before setting any state
        let result = CGAssociateMouseAndMouseCursorPosition(0)
        if result != CGError.success {
            NSLog("[VibeRemote] Failed to dissociate mouse from cursor position: %d", result.rawValue)
            return false
        }

        // Only set state after CG call succeeds
        state.deltaChannel = channel
        state.accumulatedDeltaX = 0
        state.accumulatedDeltaY = 0

        // Add local event monitor to capture mouse delta.
        // Note: Local event monitors are always called on the main thread,
        // so accessing main-thread-only state is safe here.
        state.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { [weak state] event in
            guard let state = state else { return event }
            // Guard against race: mode may be disabled between weak capture and this check.
            guard state.enabled else { return event }
            let deltaX = event.deltaX
            let deltaY = event.deltaY

            if deltaX != 0 || deltaY != 0 {
                // Accumulate delta (main thread only - NSEvent local monitors always run on main thread)
                state.accumulatedDeltaX += deltaX
                state.accumulatedDeltaY += deltaY

                // Only send if we have integer movement
                let intX = Int(state.accumulatedDeltaX)
                let intY = Int(state.accumulatedDeltaY)

                if intX != 0 || intY != 0 {
                    state.accumulatedDeltaX -= CGFloat(intX)
                    state.accumulatedDeltaY -= CGFloat(intY)

                    // Send delta to Flutter (already on main thread)
                    state.deltaChannel?.invokeMethod("onMouseDelta", arguments: ["dx": intX, "dy": intY])
                }
            }

            return event
        }

        // Check if monitor was created successfully
        if state.eventMonitor == nil {
            NSLog("[VibeRemote] Failed to create event monitor for relative mouse mode")
            // Re-associate mouse since we failed
            CGAssociateMouseAndMouseCursorPosition(1)
            state.deltaChannel = nil
            return false
        }

        // Set enabled LAST after everything succeeds
        state.enabled = true
        return true
    }

    private func disableNativeRelativeMouseMode() {
        assert(Thread.isMainThread, "disableNativeRelativeMouseMode must be called on the main thread")
        let state = RelativeMouseState.shared
        if !state.enabled { return }

        state.enabled = false

        // Remove event monitor
        if let monitor = state.eventMonitor {
            NSEvent.removeMonitor(monitor)
            state.eventMonitor = nil
        }

        state.deltaChannel = nil
        state.accumulatedDeltaX = 0
        state.accumulatedDeltaY = 0

        // Re-associate mouse with cursor position (non-blocking with async retry)
        let result = CGAssociateMouseAndMouseCursorPosition(1)
        if result != CGError.success {
            NSLog("[VibeRemote] Failed to re-associate mouse with cursor position: %d, scheduling retry...", result.rawValue)
            // Non-blocking retry after 50ms
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                let retryResult = CGAssociateMouseAndMouseCursorPosition(1)
                if retryResult != CGError.success {
                    NSLog("[VibeRemote] Retry failed to re-associate mouse: %d. Cursor may remain locked.", retryResult.rawValue)
                }
            }
        }
    }

    private func runOnMainThread(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    private func clampRect(_ rect: NSRect, within visibleFrame: NSRect) -> NSRect {
        let clampedW = min(rect.size.width, max(100.0, visibleFrame.size.width))
        let clampedH = min(rect.size.height, max(100.0, visibleFrame.size.height))
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - clampedW)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - clampedH)
        let clampedX = min(max(rect.origin.x, visibleFrame.minX), maxX)
        let clampedY = min(max(rect.origin.y, visibleFrame.minY), maxY)
        return NSRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }

    private func screenContainingOrIntersecting(_ rect: NSRect) -> NSScreen? {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        if let containing = NSScreen.screens.first(where: { $0.visibleFrame.contains(center) }) {
            return containing
        }
        var bestScreen: NSScreen?
        var bestArea: CGFloat = 0
        for screen in NSScreen.screens {
            let inter = screen.visibleFrame.intersection(rect)
            if !inter.isNull && !inter.isEmpty {
                let area = inter.width * inter.height
                if area > bestArea {
                    bestArea = area
                    bestScreen = screen
                }
            }
        }
        return bestScreen
    }

    private func enterVibePipMode(window: NSWindow, arguments: [String: Any]?) -> Bool {
        assert(Thread.isMainThread, "enterVibePipMode must run on the main thread")
        if window.styleMask.contains(.fullScreen) {
            return false
        }

        if MainFlutterWindow.vibePipSnapshots.object(forKey: window) == nil {
            MainFlutterWindow.vibePipSnapshots.setObject(
                VibePipWindowSnapshot(window: window),
                forKey: window
            )
        }

        let minPipSize = NSSize(width: 320.0, height: 200.0)
        let rawWidth = (arguments?["width"] as? NSNumber)?.doubleValue ?? 460.0
        let rawHeight = (arguments?["height"] as? NSNumber)?.doubleValue ?? 288.0
        var targetWidth = (rawWidth.isFinite && rawWidth > 0) ? max(minPipSize.width, CGFloat(rawWidth)) : 460.0
        var targetHeight = (rawHeight.isFinite && rawHeight > 0) ? max(minPipSize.height, CGFloat(rawHeight)) : 288.0

        var aspectW = targetWidth
        var aspectH = targetHeight
        if let rawRatio = (arguments?["aspectRatio"] as? NSNumber)?.doubleValue,
           rawRatio.isFinite && rawRatio > 0.2 && rawRatio < 5.0 {
            aspectW = CGFloat(rawRatio * 1000.0)
            aspectH = 1000.0
        }

        let fallbackScreen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        let fallbackVisible = fallbackScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        targetWidth = min(targetWidth, max(minPipSize.width, fallbackVisible.width - 40.0))
        targetHeight = min(targetHeight, max(minPipSize.height, fallbackVisible.height - 40.0))

        var targetFrame: NSRect
        if let rawX = (arguments?["x"] as? NSNumber)?.doubleValue,
           let rawY = (arguments?["y"] as? NSNumber)?.doubleValue,
           rawX.isFinite && rawY.isFinite {
            let candidate = NSRect(x: CGFloat(rawX), y: CGFloat(rawY), width: targetWidth, height: targetHeight)
            if let matchedScreen = screenContainingOrIntersecting(candidate) {
                targetFrame = clampRect(candidate, within: matchedScreen.visibleFrame)
            } else {
                let margin: CGFloat = 20.0
                let defaultRect = NSRect(
                    x: fallbackVisible.maxX - targetWidth - margin,
                    y: fallbackVisible.minY + margin,
                    width: targetWidth,
                    height: targetHeight
                )
                targetFrame = clampRect(defaultRect, within: fallbackVisible)
            }
        } else {
            let margin: CGFloat = 20.0
            let defaultRect = NSRect(
                x: fallbackVisible.maxX - targetWidth - margin,
                y: fallbackVisible.minY + margin,
                width: targetWidth,
                height: targetHeight
            )
            targetFrame = clampRect(defaultRect, within: fallbackVisible)
        }

        var nextStyleMask = window.styleMask
        nextStyleMask.insert(.resizable)
        nextStyleMask.insert(.fullSizeContentView)
        window.styleMask = nextStyleMask

        window.level = .floating
        var nextBehavior = window.collectionBehavior
        nextBehavior.remove([.moveToActiveSpace, .fullScreenPrimary, .fullScreenNone])
        nextBehavior.insert(.canJoinAllSpaces)
        nextBehavior.insert(.fullScreenAuxiliary)
        window.collectionBehavior = nextBehavior

        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.minSize = minPipSize
        if aspectW > 0 && aspectH > 0 {
            window.contentAspectRatio = NSSize(width: aspectW, height: aspectH)
        }
        window.isMovable = true
        window.isMovableByWindowBackground = false
        window.hasShadow = true
        window.setFrame(targetFrame, display: true, animate: false)
        window.makeKeyAndOrderFront(nil)
        return true
    }

    private func exitVibePipMode(window: NSWindow) -> Bool {
        assert(Thread.isMainThread, "exitVibePipMode must run on the main thread")
        guard let snapshot = MainFlutterWindow.vibePipSnapshots.object(forKey: window) else {
            return true
        }
        MainFlutterWindow.vibePipSnapshots.removeObject(forKey: window)

        window.level = snapshot.level
        window.collectionBehavior = snapshot.collectionBehavior
        let restoredStyleMask = snapshot.styleMask.subtracting(.fullScreen)
        window.styleMask = restoredStyleMask
        window.titlebarAppearsTransparent = snapshot.titlebarAppearsTransparent
        window.titleVisibility = snapshot.titleVisibility
        window.standardWindowButton(.closeButton)?.isHidden = snapshot.closeButtonHidden
        window.standardWindowButton(.miniaturizeButton)?.isHidden = snapshot.miniaturizeButtonHidden
        window.standardWindowButton(.zoomButton)?.isHidden = snapshot.zoomButtonHidden
        window.minSize = snapshot.minSize
        // Reset resizeIncrements to clear contentAspectRatio lock.
        let restoredIncrements = (snapshot.resizeIncrements.width > 0 && snapshot.resizeIncrements.height > 0)
            ? snapshot.resizeIncrements
            : NSSize(width: 1.0, height: 1.0)
        window.resizeIncrements = restoredIncrements
        window.isMovable = snapshot.isMovable
        window.isMovableByWindowBackground = snapshot.isMovableByWindowBackground
        window.hasShadow = snapshot.hasShadow

        var restoredFrame = snapshot.frame
        if screenContainingOrIntersecting(restoredFrame) == nil {
            let fallbackVisible = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            restoredFrame = clampRect(restoredFrame, within: fallbackVisible)
        }
        window.setFrame(restoredFrame, display: true, animate: false)
        window.makeKeyAndOrderFront(nil)
        return true
    }

    public func triggerCheckForUpdates() {
        dispatchHostMethod("vibeTriggerCheckUpdate")
    }

    public func triggerOpenUpdateDialog() {
        dispatchHostMethod("vibeOpenUpdateDialog")
    }

    public func triggerOpenPreferences() {
        dispatchHostMethod("vibeOpenSettings")
    }

    private func dispatchHostMethod(_ method: String) {
        runOnMainThread { [weak self] in
            guard let self = self else { return }
            NSApp.activate(ignoringOtherApps: true)
            if self.isMiniaturized {
                self.deminiaturize(nil)
            }
            self.makeKeyAndOrderFront(nil)
            guard let channel = self.mainHostChannel else {
                self.pendingHostMethod = method
                return
            }
            channel.invokeMethod(method, arguments: nil) { [weak self] result in
                if let obj = result as? NSObject, obj === FlutterMethodNotImplemented {
                    self?.pendingHostMethod = method
                }
            }
        }
    }

    private func showUpdateNotification(
        version: String,
        title: String,
        body: String,
        onlyWhenBackground: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        runOnMainThread {
            if onlyWhenBackground && NSApp.isActive && self.isVisible && !self.isMiniaturized {
                completion(false)
                return
            }
            guard Bundle.main.bundleURL.pathExtension == "app",
                  let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty else {
                completion(false)
                return
            }
            let safeVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !safeVersion.isEmpty, !title.isEmpty else {
                completion(false)
                return
            }
            let center = UNUserNotificationCenter.current()
            let deliver: () -> Void = {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                content.sound = .default
                let request = UNNotificationRequest(
                    identifier: "vibe-update-\(safeVersion)",
                    content: content,
                    trigger: nil
                )
                center.add(request) { error in
                    DispatchQueue.main.async {
                        completion(error == nil)
                    }
                }
            }
            center.getNotificationSettings { settings in
                switch settings.authorizationStatus {
                case .authorized, .provisional:
                    deliver()
                case .notDetermined:
                    center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                        if granted {
                            deliver()
                        } else {
                            DispatchQueue.main.async {
                                completion(false)
                            }
                        }
                    }
                default:
                    DispatchQueue.main.async {
                        completion(false)
                    }
                }
            }
        }
    }

    private func updateMenuBarLanguage(locale: String) {
        assert(Thread.isMainThread, "updateMenuBarLanguage must run on the main thread")
        guard let mainMenu = NSApp.mainMenu else { return }
        let isZh = locale.lowercased().hasPrefix("zh")

        let actionTitles: [String: (zh: String, en: String)] = [
            "orderFrontStandardAboutPanel:": ("关于 VibeRemote", "About VibeRemote"),
            "checkForUpdates:": ("检查更新…", "Check for Updates…"),
            "openPreferences:": ("设置…", "Settings…"),
            "hide:": ("隐藏 VibeRemote", "Hide VibeRemote"),
            "hideOtherApplications:": ("隐藏其他", "Hide Others"),
            "unhideAllApplications:": ("全部显示", "Show All"),
            "terminate:": ("退出 VibeRemote", "Quit VibeRemote"),
            "undo:": ("撤销", "Undo"),
            "redo:": ("重做", "Redo"),
            "cut:": ("剪切", "Cut"),
            "copy:": ("拷贝", "Copy"),
            "paste:": ("粘贴", "Paste"),
            "pasteAsPlainText:": ("粘贴并匹配样式", "Paste and Match Style"),
            "delete:": ("删除", "Delete"),
            "selectAll:": ("全选", "Select All"),
            "centerSelectionInVisibleArea:": ("跳到所选内容", "Jump to Selection"),
            "showGuessPanel:": ("显示拼写和语法", "Show Spelling and Grammar"),
            "checkSpelling:": ("立即检查文稿", "Check Document Now"),
            "toggleContinuousSpellChecking:": ("键入时检查拼写", "Check Spelling While Typing"),
            "toggleGrammarChecking:": ("检查拼写和语法", "Check Grammar With Spelling"),
            "toggleAutomaticSpellingCorrection:": ("自动纠正拼写", "Correct Spelling Automatically"),
            "orderFrontSubstitutionsPanel:": ("显示替换", "Show Substitutions"),
            "toggleSmartInsertDelete:": ("智能拷贝/粘贴", "Smart Copy/Paste"),
            "toggleAutomaticQuoteSubstitution:": ("智能引号", "Smart Quotes"),
            "toggleAutomaticDashSubstitution:": ("智能破折号", "Smart Dashes"),
            "toggleAutomaticLinkDetection:": ("智能链接", "Smart Links"),
            "toggleAutomaticDataDetection:": ("数据检测器", "Data Detectors"),
            "toggleAutomaticTextReplacement:": ("文本替换", "Text Replacement"),
            "uppercaseWord:": ("变为大写", "Make Upper Case"),
            "lowercaseWord:": ("变为小写", "Make Lower Case"),
            "capitalizeWord:": ("首字母大写", "Capitalize"),
            "startSpeaking:": ("开始朗读", "Start Speaking"),
            "stopSpeaking:": ("停止朗读", "Stop Speaking"),
            "toggleFullScreen:": ("进入全屏幕", "Enter Full Screen"),
            "performMiniaturize:": ("最小化", "Minimize"),
            "performZoom:": ("缩放", "Zoom"),
            "arrangeInFront:": ("前置全部窗口", "Bring All to Front"),
        ]

        let findTagTitles: [Int: (zh: String, en: String)] = [
            1: ("查找…", "Find…"),
            12: ("查找和替换…", "Find and Replace…"),
            2: ("查找下一个", "Find Next"),
            3: ("查找上一个", "Find Previous"),
            7: ("查找所选内容", "Use Selection for Find"),
        ]

        let submenuFirstActionTitles: [String: (zh: String, en: String)] = [
            "performFindPanelAction:": ("查找", "Find"),
            "showGuessPanel:": ("拼写和语法", "Spelling and Grammar"),
            "orderFrontSubstitutionsPanel:": ("替换", "Substitutions"),
            "uppercaseWord:": ("转换", "Transformations"),
            "startSpeaking:": ("语音", "Speech"),
        ]

        func applyMenu(_ menu: NSMenu) {
            for item in menu.items {
                if let action = item.action {
                    let sel = NSStringFromSelector(action)
                    if sel == "performFindPanelAction:",
                       let pair = findTagTitles[item.tag] {
                        item.title = isZh ? pair.zh : pair.en
                    } else if let pair = actionTitles[sel] {
                        item.title = isZh ? pair.zh : pair.en
                    }
                } else if item.keyEquivalent == "," {
                    item.title = isZh ? "设置…" : "Settings…"
                }
                if let submenu = item.submenu {
                    if submenu == NSApp.servicesMenu {
                        item.title = isZh ? "服务" : "Services"
                        submenu.title = item.title
                    } else {
                        if let firstAction = submenu.items.first(where: { $0.action != nil })?.action,
                           let pair = submenuFirstActionTitles[NSStringFromSelector(firstAction)] {
                            item.title = isZh ? pair.zh : pair.en
                            submenu.title = item.title
                        }
                        applyMenu(submenu)
                    }
                }
            }
        }

        // Top-level menu bar items by stable XIB order: App, Edit, View, Window, Help.
        let topBarPairs: [(Int, String, String)] = [
            (1, "编辑", "Edit"),
            (2, "显示", "View"),
            (3, "窗口", "Window"),
            (4, "帮助", "Help"),
        ]
        for (idx, zhTitle, enTitle) in topBarPairs {
            if idx < mainMenu.numberOfItems, let topItem = mainMenu.item(at: idx) {
                let title = isZh ? zhTitle : enTitle
                topItem.title = title
                topItem.submenu?.title = title
            }
        }
        applyMenu(mainMenu)
    }

    public func setMethodHandler(registrar: FlutterPluginRegistrar, isMainWindow: Bool = false) {
        let channel = FlutterMethodChannel(name: "viberemote/host", binaryMessenger: registrar.messenger)
        if isMainWindow {
            self.mainHostChannel = channel
        }
        channel.setMethodCallHandler({
            (call, result) -> Void in
                switch call.method {
                case "setWindowTheme":
                    let arg = call.arguments as! [String: Any]
                    let themeName = arg["themeName"] as? String
                    guard let window = registrar.view?.window else {
                        result(nil)
                        return
                    }
                    self.setWindowInterfaceMode(window: window,themeName: themeName ?? "light")
                    result(nil)
                    break;
                case "terminate":
                    NSApplication.shared.terminate(self)
                    result(nil)
                case "canRecordAudio":
                    switch AVCaptureDevice.authorizationStatus(for: .audio) {
                    case .authorized:
                        result(1)
                        break
                    case .notDetermined:
                        result(0)
                        break
                    default:
                        result(-1)
                        break
                    }
                case "requestRecordAudio":
                    AVCaptureDevice.requestAccess(for: .audio, completionHandler: { granted in
                        DispatchQueue.main.async {
                            result(granted)
                        }
                    })
                    break
                case "bumpMouse":
                    var dx = 0
                    var dy = 0

                    if let argMap = call.arguments as? [String: Any] {
                        dx = (argMap["dx"] as? Int) ?? 0
                        dy = (argMap["dy"] as? Int) ?? 0
                    }
                    else if let argList = call.arguments as? [Any] {
                        dx = argList.count >= 1 ? (argList[0] as? Int) ?? 0 : 0
                        dy = argList.count >= 2 ? (argList[1] as? Int) ?? 0 : 0
                    }

                    var mouseLoc: CGPoint

                    if let dummyEvent = CGEvent(source: nil) { // can this ever fail?
                        mouseLoc = dummyEvent.location
                    }
                    else if let screenFrame = NSScreen.screens.first?.frame {
                        // NeXTStep: Origin is lower-left of primary screen, positive is up
                        // Cocoa Core Graphics: Origin is upper-left of primary screen, positive is down
                        let nsMouseLoc = NSEvent.mouseLocation

                        mouseLoc = CGPoint(
                            x: nsMouseLoc.x,
                            y: NSHeight(screenFrame) - nsMouseLoc.y)
                    }
                    else {
                        result(false)
                        break
                    }

                    let newLoc = CGPoint(x: mouseLoc.x + CGFloat(dx), y: mouseLoc.y + CGFloat(dy))

                    CGDisplayMoveCursorToPoint(0, newLoc)

                    // By default, Cocoa suppresses mouse events briefly after a call to warp the
                    // cursor to a new location. This is good if you want to draw the user's
                    // attention to the fact that the mouse is now in a particular location, but
                    // it's bad in this case; we get called as part of the handling of edge
                    // scrolling, which means the mouse is typically still in motion, and we want
                    // the cursor to keep moving smoothly uninterrupted.
                    //
                    // This function's main action is to toggle whether the mouse cursor is
                    // associated with the mouse position, but setting it to true when it's
                    // already true has the side-effect of cancelling this motion suppression.
                    //
                    // However, we must NOT call this when relative mouse mode is active,
                    // as it would break the pointer lock established by enableNativeRelativeMouseMode.
                    if !RelativeMouseState.shared.enabled {
                        CGAssociateMouseAndMouseCursorPosition(1 /* true */)
                    }

                    result(true)

                case "enableNativeRelativeMouseMode":
                    let success = self.enableNativeRelativeMouseMode(channel: channel)
                    result(success)

                case "disableNativeRelativeMouseMode":
                    self.disableNativeRelativeMouseMode()
                    result(true)

                case "getMacOSWorkAreaSize":
                    guard Thread.isMainThread,
                          let window = registrar.view?.window,
                          let size = MainFlutterWindow.fullscreenWorkAreaSizes
                            .object(forKey: window)?.sizeValue else {
                        result(nil)
                        break
                    }
                    result([Double(size.width), Double(size.height)])

                case "enterVibePipMode":
                    let args = call.arguments as? [String: Any]
                    self.runOnMainThread {
                        guard let window = registrar.view?.window else {
                            result(false)
                            return
                        }
                        result(self.enterVibePipMode(window: window, arguments: args))
                    }

                case "exitVibePipMode":
                    self.runOnMainThread {
                        guard let window = registrar.view?.window else {
                            result(false)
                            return
                        }
                        result(self.exitVibePipMode(window: window))
                    }

                case "isMacOSWindowFullScreen":
                    self.runOnMainThread {
                        let isFs = registrar.view?.window?.styleMask.contains(.fullScreen) ?? false
                        result(isFs)
                    }

                case "startVibeWindowDrag":
                    self.runOnMainThread {
                        guard let window = registrar.view?.window,
                              let event = window.currentEvent ?? NSApp.currentEvent,
                              event.type == .leftMouseDown || event.type == .leftMouseDragged else {
                            result(false)
                            return
                        }
                        window.isMovable = true
                        window.performDrag(with: event)
                        result(true)
                    }

                case "getVibeWindowFrame":
                    self.runOnMainThread {
                        guard let frame = registrar.view?.window?.frame else {
                            result(nil)
                            return
                        }
                        result([
                            Double(frame.origin.x),
                            Double(frame.origin.y),
                            Double(frame.size.width),
                            Double(frame.size.height),
                        ])
                    }

                case "updateMenuBarLanguage":
                    let locale = (call.arguments as? [String: Any])?["locale"] as? String ?? "en"
                    self.runOnMainThread {
                        self.updateMenuBarLanguage(locale: locale)
                        result(true)
                    }

                case "vibeConsumePendingHostMethod":
                    self.runOnMainThread {
                        let method = self.pendingHostMethod
                        self.pendingHostMethod = nil
                        result(method)
                    }

                case "vibeShowUpdateNotification":
                    let args = call.arguments as? [String: Any]
                    let version = args?["version"] as? String ?? ""
                    let title = args?["title"] as? String ?? ""
                    let body = args?["body"] as? String ?? ""
                    let onlyWhenBackground = args?["onlyWhenBackground"] as? Bool ?? true
                    self.showUpdateNotification(
                        version: version,
                        title: title,
                        body: body,
                        onlyWhenBackground: onlyWhenBackground
                    ) { delivered in
                        result(delivered)
                    }

                default:
                    result(FlutterMethodNotImplemented)
                }
        })
    }
}

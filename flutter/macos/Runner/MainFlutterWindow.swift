import Cocoa
import AVFoundation
import Carbon.HIToolbox
import CoreVideo
import Darwin
import FlutterMacOS
import Network
import QuartzCore
import UserNotifications
import desktop_multi_window
// import bitsdojo_window_macos

import desktop_drop
import device_info_plus
import file_picker
import flutter_custom_cursor
import package_info_plus
import path_provider_foundation
import screen_retriever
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

private final class VibeZeroCopyTexture: NSObject, FlutterTexture {
    private let lock = NSLock()
    private var currentBuffer: CVPixelBuffer?
    private var unregistered = false
    private weak var registry: FlutterTextureRegistry?
    private(set) var textureId: Int64 = -1

    init(registry: FlutterTextureRegistry) {
        self.registry = registry
        super.init()
    }

    func attachTextureId(_ tid: Int64) {
        lock.lock()
        textureId = tid
        lock.unlock()
    }

    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
        lock.lock()
        defer { lock.unlock() }
        if unregistered {
            return nil
        }
        guard let buf = currentBuffer else {
            return nil
        }
        return Unmanaged.passRetained(buf)
    }

    func updateFrame(_ pixelBuffer: CVPixelBuffer) -> Bool {
        lock.lock()
        if unregistered || textureId < 0 {
            lock.unlock()
            return false
        }
        currentBuffer = pixelBuffer
        let reg = registry
        let tid = textureId
        lock.unlock()
        // Notify Flutter outside the lock to prevent lock-order inversion with
        // Flutter's raster thread calling copyPixelBuffer().
        reg?.textureFrameAvailable(tid)
        return true
    }

    func invalidate() {
        lock.lock()
        unregistered = true
        currentBuffer = nil
        registry = nil
        lock.unlock()
    }

    func belongsTo(_ candidate: FlutterTextureRegistry) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let reg = registry else {
            return false
        }
        return (reg as AnyObject) === (candidate as AnyObject)
    }

    func currentTextureId() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return textureId
    }
}

private final class VibeZeroCopyTextureManager {
    static let shared = VibeZeroCopyTextureManager()

    private let lock = NSLock()
    private var textures: [UInt64: VibeZeroCopyTexture] = [:]
    private var nextHandleId: UInt64 = 1

    private init() {}

    func createTexture(registry: FlutterTextureRegistry) -> (textureId: Int64, handleId: UInt64)? {
        assert(Thread.isMainThread, "createTexture must run on the main thread")
        let tex = VibeZeroCopyTexture(registry: registry)
        let tid = registry.register(tex)
        guard tid >= 0 else {
            tex.invalidate()
            return nil
        }
        tex.attachTextureId(tid)

        lock.lock()
        var seq = nextHandleId & VIBE_HANDLE_SEQ_MASK
        if seq == 0 {
            seq = 1
        }
        let handleId = seq
        nextHandleId = (seq &+ 1) & VIBE_HANDLE_SEQ_MASK
        if nextHandleId == 0 {
            nextHandleId = 1
        }
        textures[handleId] = tex
        lock.unlock()
        return (tid, handleId)
    }

    func setFrame(handleId: UInt64, pixelBufferPtr: UnsafeMutableRawPointer?) -> Bool {
        guard handleId != 0, let rawPtr = pixelBufferPtr else {
            return false
        }
        if (handleId & VIBE_METAL_CANVAS_HANDLE_BIT) != 0 {
            return VibeMetalCanvasManager.shared.setFrame(
                handleId: handleId,
                pixelBufferPtr: rawPtr
            )
        }
        lock.lock()
        let tex = textures[handleId]
        lock.unlock()
        guard let tex = tex else {
            return false
        }
        let buf = Unmanaged<CVPixelBuffer>.fromOpaque(rawPtr).takeUnretainedValue()
        return tex.updateFrame(buf)
    }

    func metalCanvasTelemetry(for handleId: UInt64) -> VibeMetalCanvasTelemetry? {
        return VibeMetalCanvasManager.shared.telemetry(for: handleId)
    }

    func latestMetalCanvasTelemetry() -> VibeMetalCanvasTelemetry? {
        return VibeMetalCanvasManager.shared.latestActiveTelemetry()
    }

    func destroyTexture(
        handleId: UInt64,
        textureId: Int64,
        registry: FlutterTextureRegistry?
    ) {
        let tex: VibeZeroCopyTexture?
        if handleId != 0 {
            lock.lock()
            tex = textures.removeValue(forKey: handleId)
            lock.unlock()
        } else {
            tex = nil
        }
        let resolvedTid: Int64
        if let tex = tex {
            resolvedTid = textureId >= 0 ? textureId : tex.currentTextureId()
            tex.invalidate()
        } else if handleId == 0 && textureId >= 0 {
            resolvedTid = textureId
        } else {
            return
        }
        guard resolvedTid >= 0, let reg = registry else {
            return
        }
        if Thread.isMainThread {
            reg.unregisterTexture(resolvedTid)
        } else {
            DispatchQueue.main.async {
                reg.unregisterTexture(resolvedTid)
            }
        }
    }

    func destroyAll(for registry: FlutterTextureRegistry) {
        var removed: [(VibeZeroCopyTexture, Int64)] = []
        lock.lock()
        let keysToRemove = textures.compactMap { (key, value) -> UInt64? in
            value.belongsTo(registry) ? key : nil
        }
        for key in keysToRemove {
            if let tex = textures.removeValue(forKey: key) {
                removed.append((tex, tex.currentTextureId()))
            }
        }
        lock.unlock()

        if removed.isEmpty {
            return
        }
        for (tex, _) in removed {
            tex.invalidate()
        }
        let tids = removed.map { $0.1 }.filter { $0 >= 0 }
        if tids.isEmpty {
            return
        }
        let unregisterBlock = {
            for tid in tids {
                registry.unregisterTexture(tid)
            }
        }
        if Thread.isMainThread {
            unregisterBlock()
        } else {
            DispatchQueue.main.async(execute: unregisterBlock)
        }
    }
}

@_cdecl("VibeMacZeroCopyTextureSetFrame")
public func vibeMacZeroCopyTextureSetFrame(
    _ handleId: UInt64,
    _ pixelBufferPtr: UnsafeMutableRawPointer?
) -> Bool {
    return VibeZeroCopyTextureManager.shared.setFrame(
        handleId: handleId,
        pixelBufferPtr: pixelBufferPtr
    )
}

private func registerZeroCopyTextureCallbackWithCore() {
    typealias SetFrameFn = @convention(c) (UInt64, UnsafeMutableRawPointer?) -> Bool
    typealias RegisterFn = @convention(c) (SetFrameFn?) -> Void
    // RTLD_DEFAULT is (void *)-2 on Darwin and resolves symbols across all loaded images
    // without requiring edits to gitignored bridge_generated.h.
    guard let sym = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2),
        "vibe_macos_register_zerocopy_texture_cb"
    ) else {
        NSLog("[VibeRemote] vibe_macos_register_zerocopy_texture_cb symbol not found; zero-copy GPU texture disabled")
        return
    }
    let registerFn = unsafeBitCast(sym, to: RegisterFn.self)
    registerFn(vibeMacZeroCopyTextureSetFrame)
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

private func vibeSystemPrefersChinese() -> Bool {
    guard let primary = Locale.preferredLanguages.first?.lowercased() else {
        return false
    }
    return primary.hasPrefix("zh")
}

private func vibeLocalizedFallback(zh: String, en: String) -> String {
    return vibeSystemPrefersChinese() ? zh : en
}

private final class VibeStatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private var currentAllowIncoming = true
    private var latestTrayPayload: [String: Any] = [:]
    private var latestKvmPayload: [String: Any] = [:]
    private var latestDeskSyncPayload: [String: Any] = [:]

    var onConnect: ((String, String) -> Void)?
    var onToggleIncoming: ((Bool) -> Void)?
    var onKvmAction: ((String) -> Void)?
    var onDeskSyncAction: ((String, Int) -> Void)?
    var onOpenWorkbench: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onQuit: (() -> Void)?

    override init() {
        self.statusItem = NSStatusBar.system.statusItem(
            withLength: NSStatusItem.variableLength
        )
        super.init()
        if let button = statusItem.button {
            button.image = VibeStatusBarController.makeTemplateIcon()
            button.imagePosition = .imageLeading
            button.title = ""
            button.toolTip = "VibeRemote"
        }
        update(payload: [:])
    }

    func invalidate() {
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private static func makeTemplateIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.labelColor.setStroke()
            NSColor.labelColor.setFill()

            let screenRect = NSRect(x: 2.0, y: 5.5, width: 14.0, height: 10.0)
            let screenPath = NSBezierPath(
                roundedRect: screenRect,
                xRadius: 2.2,
                yRadius: 2.2
            )
            screenPath.lineWidth = 1.5
            screenPath.stroke()

            let stand = NSBezierPath()
            stand.lineWidth = 1.5
            stand.lineCapStyle = .round
            stand.move(to: NSPoint(x: 9.0, y: 5.5))
            stand.line(to: NSPoint(x: 9.0, y: 3.0))
            stand.move(to: NSPoint(x: 6.2, y: 3.0))
            stand.line(to: NSPoint(x: 11.8, y: 3.0))
            stand.stroke()

            let orbitArc = NSBezierPath()
            orbitArc.lineWidth = 1.25
            orbitArc.lineCapStyle = .round
            orbitArc.appendArc(
                withCenter: NSPoint(x: 9.0, y: 10.5),
                radius: 3.0,
                startAngle: 25.0,
                endAngle: 215.0,
                clockwise: false
            )
            orbitArc.stroke()

            let coreDot = NSBezierPath(
                ovalIn: NSRect(x: 7.75, y: 9.25, width: 2.5, height: 2.5)
            )
            coreDot.fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    func update(payload: [String: Any]) {
        assert(Thread.isMainThread, "VibeStatusBarController.update must run on main thread")
        latestTrayPayload = payload
        rebuildMenu()
    }

    func updateKvm(payload: [String: Any]) {
        assert(Thread.isMainThread, "VibeStatusBarController.updateKvm must run on main thread")
        latestKvmPayload = payload
        rebuildMenu()
    }

    func updateDeskSync(payload: [String: Any]) {
        assert(Thread.isMainThread, "VibeStatusBarController.updateDeskSync must run on main thread")
        latestDeskSyncPayload = payload
        rebuildMenu()
    }

    private func rebuildMenu() {
        let payload = latestTrayPayload
        let allowIncoming = (payload["allowIncoming"] as? Bool) ?? true
        let svcStatus = (payload["svcStatus"] as? String) ?? "connecting"
        let activeIncomingCount = max(
            0,
            (payload["activeIncomingCount"] as? NSNumber)?.intValue ?? 0
        )
        let rawDevices = (payload["devices"] as? [[String: Any]]) ?? []
        let labels = (payload["labels"] as? [String: String]) ?? [:]
        currentAllowIncoming = allowIncoming

        let kvmActive = (latestKvmPayload["active"] as? Bool) ?? false
        let kvmStatus = (latestKvmPayload["status"] as? String) ?? "idle"
        let kvmShortPeer = (latestKvmPayload["shortPeerName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Mac"
        let kvmLabels = (latestKvmPayload["labels"] as? [String: String]) ?? [:]

        let hasDeskSyncPayload = !latestDeskSyncPayload.isEmpty
        let deskEnabled = (latestDeskSyncPayload["enabled"] as? Bool) ?? true
        let deskPeerConnected = (latestDeskSyncPayload["peerConnected"] as? Bool) ?? false
        let deskMeetingActive = (latestDeskSyncPayload["meetingActive"] as? Bool) ?? false
        let deskLabels = (latestDeskSyncPayload["labels"] as? [String: String]) ?? [:]

        func label(_ key: String, fallback: String) -> String {
            if let value = labels[key], !value.isEmpty {
                return value
            }
            return fallback
        }

        func kvmLabel(_ key: String, fallback: String) -> String {
            if let value = kvmLabels[key], !value.isEmpty {
                return value
            }
            return fallback
        }

        func deskLabel(_ key: String, fallback: String) -> String {
            if let value = deskLabels[key], !value.isEmpty {
                return value
            }
            return fallback
        }

        let defaultSvcLabel: String
        if !allowIncoming {
            defaultSvcLabel = vibeLocalizedFallback(zh: "已暂停被控", en: "Incoming Paused")
        } else {
            switch svcStatus {
            case "ready":
                defaultSvcLabel = vibeLocalizedFallback(zh: "服务就绪", en: "Ready")
            case "connecting":
                defaultSvcLabel = vibeLocalizedFallback(zh: "正在连接服务…", en: "Connecting…")
            default:
                defaultSvcLabel = vibeLocalizedFallback(zh: "服务未就绪", en: "Offline")
            }
        }
        let svcStatusLabel = label("svcStatusLabel", fallback: defaultSvcLabel)

        if let button = statusItem.button {
            if deskMeetingActive {
                if kvmActive && kvmStatus == "active_remote" {
                    button.title = " 🔕 → \(kvmShortPeer)"
                } else if kvmActive && kvmStatus == "paused" {
                    button.title = " 🔕 ⏸"
                } else if kvmActive && kvmStatus == "connecting" {
                    button.title = " 🔕 ↻"
                } else {
                    let rawMeetingTitle = deskLabel(
                        "statusBarMeetingTitle",
                        fallback: vibeLocalizedFallback(zh: " 🔕 会议中", en: " 🔕 Meeting")
                    )
                    button.title = rawMeetingTitle.hasPrefix(" ")
                        ? rawMeetingTitle
                        : " \(rawMeetingTitle)"
                }
                let deskHeader = deskLabel(
                    "header",
                    fallback: vibeLocalizedFallback(zh: "VibeRemote · 联动作息", en: "VibeRemote · Desk Sync")
                )
                button.toolTip = deskHeader
            } else if kvmActive {
                switch kvmStatus {
                case "active_remote":
                    button.title = " → \(kvmShortPeer)"
                case "paused":
                    button.title = " ⏸"
                case "connecting":
                    button.title = " ↻"
                default:
                    button.title = activeIncomingCount > 0 ? " \(activeIncomingCount)" : " •"
                }
                let kvmHeader = kvmLabel(
                    "header",
                    fallback: vibeLocalizedFallback(zh: "VibeRemote · 键鼠共享", en: "VibeRemote · Input Share")
                )
                let routeSummary = kvmLabel("routeSummary", fallback: "")
                button.toolTip = routeSummary.isEmpty ? kvmHeader : "\(kvmHeader) · \(routeSummary)"
            } else {
                button.title = activeIncomingCount > 0 ? " \(activeIncomingCount)" : ""
                let fallbackTooltip = activeIncomingCount > 0
                    ? vibeLocalizedFallback(
                        zh: "VibeRemote · \(activeIncomingCount) 个活跃连入",
                        en: "VibeRemote · \(activeIncomingCount) active"
                    )
                    : "VibeRemote"
                button.toolTip = label("tooltip", fallback: fallbackTooltip)
            }
        }

        let onlineDevices: [[String: Any]] = Array(
            rawDevices.filter { dev in
                let online = (dev["online"] as? Bool) ?? false
                let isSelf = (dev["isSelf"] as? Bool) ?? false
                let id = (dev["id"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return online && !isSelf && !id.isEmpty
            }.prefix(12)
        )

        let menu = NSMenu()
        menu.autoenablesItems = false

        if kvmActive {
            let kvmHeaderItem = NSMenuItem(
                title: kvmLabel("header", fallback: "Input Share Active"),
                action: nil,
                keyEquivalent: ""
            )
            kvmHeaderItem.isEnabled = false
            menu.addItem(kvmHeaderItem)

            let routeSummary = kvmLabel("routeSummary", fallback: "")
            if !routeSummary.isEmpty {
                let routeItem = NSMenuItem(
                    title: "  \(routeSummary)",
                    action: nil,
                    keyEquivalent: ""
                )
                routeItem.isEnabled = false
                menu.addItem(routeItem)
            }

            if kvmStatus == "active_local" || kvmStatus == "active_remote" {
                let switchItem = NSMenuItem(
                    title: kvmLabel("switchFocus", fallback: "Switch Focus"),
                    action: #selector(handleKvmMenuItem(_:)),
                    keyEquivalent: ""
                )
                switchItem.target = self
                switchItem.representedObject = "switchFocus"
                menu.addItem(switchItem)

                let pauseItem = NSMenuItem(
                    title: kvmLabel("pause", fallback: "Pause Input Share"),
                    action: #selector(handleKvmMenuItem(_:)),
                    keyEquivalent: ""
                )
                pauseItem.target = self
                pauseItem.representedObject = "pause"
                menu.addItem(pauseItem)
            } else if kvmStatus == "paused" {
                let resumeItem = NSMenuItem(
                    title: kvmLabel("resume", fallback: "Resume Input Share"),
                    action: #selector(handleKvmMenuItem(_:)),
                    keyEquivalent: ""
                )
                resumeItem.target = self
                resumeItem.representedObject = "resume"
                menu.addItem(resumeItem)
            }

            let setupItem = NSMenuItem(
                title: kvmLabel("openSetup", fallback: "Display Layout & Preferences…"),
                action: #selector(handleKvmMenuItem(_:)),
                keyEquivalent: ""
            )
            setupItem.target = self
            setupItem.representedObject = "openSetup"
            menu.addItem(setupItem)

            let stopItem = NSMenuItem(
                title: kvmLabel("disconnect", fallback: "Disconnect Input Share"),
                action: #selector(handleKvmMenuItem(_:)),
                keyEquivalent: ""
            )
            stopItem.target = self
            stopItem.representedObject = "stop"
            menu.addItem(stopItem)

            menu.addItem(NSMenuItem.separator())
        }

        if hasDeskSyncPayload {
            if !deskEnabled {
                let disabledHeaderItem = NSMenuItem(
                    title: deskLabel(
                        "disabledHeader",
                        fallback: deskLabel("header", fallback: "Desk Sync · Disabled")
                    ),
                    action: nil,
                    keyEquivalent: ""
                )
                disabledHeaderItem.isEnabled = false
                menu.addItem(disabledHeaderItem)

                if deskMeetingActive {
                    let endItem = NSMenuItem(
                        title: deskLabel("endMeeting", fallback: "End Meeting Mode"),
                        action: #selector(handleDeskSyncMenuItem(_:)),
                        keyEquivalent: ""
                    )
                    endItem.target = self
                    endItem.state = .on
                    endItem.representedObject = [
                        "action": "meetingOff",
                        "autoEndSecs": 0,
                    ]
                    menu.addItem(endItem)
                }

                let deskSettingsItem = NSMenuItem(
                    title: deskLabel("openSettings", fallback: "Desk Sync Preferences…"),
                    action: #selector(handleDeskSyncMenuItem(_:)),
                    keyEquivalent: ""
                )
                deskSettingsItem.target = self
                deskSettingsItem.representedObject = [
                    "action": "openSettings",
                    "autoEndSecs": 0,
                ]
                menu.addItem(deskSettingsItem)
            } else if deskPeerConnected || deskMeetingActive {
                let deskHeaderItem = NSMenuItem(
                    title: deskLabel("header", fallback: "Desk Sync"),
                    action: nil,
                    keyEquivalent: ""
                )
                deskHeaderItem.isEnabled = false
                menu.addItem(deskHeaderItem)

                if deskMeetingActive {
                    let endItem = NSMenuItem(
                        title: deskLabel("endMeeting", fallback: "End Meeting Mode"),
                        action: #selector(handleDeskSyncMenuItem(_:)),
                        keyEquivalent: ""
                    )
                    endItem.target = self
                    endItem.state = .on
                    endItem.representedObject = [
                        "action": "meetingOff",
                        "autoEndSecs": 0,
                    ]
                    menu.addItem(endItem)

                    let extendItem = NSMenuItem(
                        title: deskLabel("extendMeeting15m", fallback: "Extend Meeting +15 min"),
                        action: #selector(handleDeskSyncMenuItem(_:)),
                        keyEquivalent: ""
                    )
                    extendItem.target = self
                    extendItem.representedObject = [
                        "action": "meetingExtend15m",
                        "autoEndSecs": 0,
                    ]
                    menu.addItem(extendItem)
                } else {
                    let startItem = NSMenuItem(
                        title: deskLabel("startMeeting", fallback: "Start Meeting Mode"),
                        action: #selector(handleDeskSyncMenuItem(_:)),
                        keyEquivalent: ""
                    )
                    startItem.target = self
                    startItem.representedObject = [
                        "action": "meetingToggle",
                        "autoEndSecs": 0,
                    ]
                    menu.addItem(startItem)

                    let timedMenuItem = NSMenuItem(
                        title: deskLabel("timedMeetingMenu", fallback: "Timed Meeting Mode"),
                        action: nil,
                        keyEquivalent: ""
                    )
                    let timedSubmenu = NSMenu()
                    timedSubmenu.autoenablesItems = false
                    let timedEntries: [(String, String, Int)] = [
                        ("meetingManual", "Until Turned Off", 0),
                        ("meeting30m", "Auto-End in 30 min", 1800),
                        ("meeting60m", "Auto-End in 60 min", 3600),
                    ]
                    for (labelKey, fallbackTitle, secs) in timedEntries {
                        let subItem = NSMenuItem(
                            title: deskLabel(labelKey, fallback: fallbackTitle),
                            action: #selector(handleDeskSyncMenuItem(_:)),
                            keyEquivalent: ""
                        )
                        subItem.target = self
                        subItem.representedObject = [
                            "action": "meetingOn",
                            "autoEndSecs": secs,
                        ]
                        timedSubmenu.addItem(subItem)
                    }
                    timedMenuItem.submenu = timedSubmenu
                    menu.addItem(timedMenuItem)
                }

                let lockItem = NSMenuItem(
                    title: deskLabel("lockDesk", fallback: "Lock Desk"),
                    action: #selector(handleDeskSyncMenuItem(_:)),
                    keyEquivalent: ""
                )
                lockItem.target = self
                lockItem.representedObject = [
                    "action": "lockDesk",
                    "autoEndSecs": 0,
                ]
                menu.addItem(lockItem)

                let lunchItem = NSMenuItem(
                    title: deskLabel("lunchBreak", fallback: "Lunch Break"),
                    action: #selector(handleDeskSyncMenuItem(_:)),
                    keyEquivalent: ""
                )
                lunchItem.target = self
                lunchItem.representedObject = [
                    "action": "lunchBreak",
                    "autoEndSecs": 0,
                ]
                menu.addItem(lunchItem)

                if deskPeerConnected {
                    let wakeItem = NSMenuItem(
                        title: deskLabel("wakePeer", fallback: "Wake Linked Mac Display"),
                        action: #selector(handleDeskSyncMenuItem(_:)),
                        keyEquivalent: ""
                    )
                    wakeItem.target = self
                    wakeItem.representedObject = [
                        "action": "wakeReady",
                        "autoEndSecs": 0,
                    ]
                    menu.addItem(wakeItem)
                }

                let deskSettingsItem = NSMenuItem(
                    title: deskLabel("openSettings", fallback: "Desk Sync Preferences…"),
                    action: #selector(handleDeskSyncMenuItem(_:)),
                    keyEquivalent: ""
                )
                deskSettingsItem.target = self
                deskSettingsItem.representedObject = [
                    "action": "openSettings",
                    "autoEndSecs": 0,
                ]
                menu.addItem(deskSettingsItem)
            } else {
                let standaloneItem = NSMenuItem(
                    title: deskLabel("standaloneMeeting", fallback: "Meeting Mode (This Mac Only)"),
                    action: #selector(handleDeskSyncMenuItem(_:)),
                    keyEquivalent: ""
                )
                standaloneItem.target = self
                standaloneItem.representedObject = [
                    "action": "meetingToggle",
                    "autoEndSecs": 0,
                ]
                menu.addItem(standaloneItem)

                let hintItem = NSMenuItem(
                    title: deskLabel("standaloneHint", fallback: "Start Input Share to sync across Macs"),
                    action: nil,
                    keyEquivalent: ""
                )
                hintItem.isEnabled = false
                menu.addItem(hintItem)

                let deskSettingsItem = NSMenuItem(
                    title: deskLabel("openSettings", fallback: "Desk Sync Preferences…"),
                    action: #selector(handleDeskSyncMenuItem(_:)),
                    keyEquivalent: ""
                )
                deskSettingsItem.target = self
                deskSettingsItem.representedObject = [
                    "action": "openSettings",
                    "autoEndSecs": 0,
                ]
                menu.addItem(deskSettingsItem)
            }

            menu.addItem(NSMenuItem.separator())
        }

        let headerItem = NSMenuItem(
            title: "VibeRemote · \(svcStatusLabel)",
            action: nil,
            keyEquivalent: ""
        )
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(NSMenuItem.separator())

        let devicesHeader = NSMenuItem(
            title: label(
                "onlineDevicesHeader",
                fallback: vibeLocalizedFallback(
                    zh: "在线设备（点击直连桌面）",
                    en: "Online Devices (Click for Desktop)"
                )
            ),
            action: nil,
            keyEquivalent: ""
        )
        devicesHeader.isEnabled = false
        menu.addItem(devicesHeader)

        if onlineDevices.isEmpty {
            let emptyItem = NSMenuItem(
                title: label(
                    "noOnlineDevices",
                    fallback: vibeLocalizedFallback(
                        zh: "暂无其他在线设备",
                        en: "No other online devices"
                    )
                ),
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for dev in onlineDevices {
                let id = (dev["id"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let rawTitle = (dev["title"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let title = rawTitle.isEmpty ? id : rawTitle
                let subtitle = (dev["subtitle"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let item = NSMenuItem(
                    title: "● \(title)",
                    action: #selector(handleConnectMenuItem(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = ["id": id, "action": "desktop"]
                if !subtitle.isEmpty {
                    item.toolTip = subtitle
                }
                menu.addItem(item)
            }

            let moreItem = NSMenuItem(
                title: label(
                    "moreActions",
                    fallback: vibeLocalizedFallback(
                        zh: "文件 / 终端 / 端口转发",
                        en: "File / Terminal / Port Forward"
                    )
                ),
                action: nil,
                keyEquivalent: ""
            )
            let moreSubmenu = NSMenu()
            moreSubmenu.autoenablesItems = false
            let actionEntries: [(String, String, String)] = [
                ("desktop", "actionDesktop", vibeLocalizedFallback(zh: "进入桌面", en: "Desktop")),
                ("fileTransfer", "actionFileTransfer", vibeLocalizedFallback(zh: "文件传输", en: "File Transfer")),
                ("terminal", "actionTerminal", vibeLocalizedFallback(zh: "辅助终端", en: "Terminal")),
                ("portForward", "actionPortForward", vibeLocalizedFallback(zh: "端口转发", en: "Port Forward")),
            ]
            for dev in onlineDevices {
                let id = (dev["id"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let rawTitle = (dev["title"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let title = rawTitle.isEmpty ? id : rawTitle
                let deviceItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let deviceSubmenu = NSMenu()
                deviceSubmenu.autoenablesItems = false
                for (actionKey, labelKey, fallbackTitle) in actionEntries {
                    let actItem = NSMenuItem(
                        title: label(labelKey, fallback: fallbackTitle),
                        action: #selector(handleConnectMenuItem(_:)),
                        keyEquivalent: ""
                    )
                    actItem.target = self
                    actItem.representedObject = ["id": id, "action": actionKey]
                    deviceSubmenu.addItem(actItem)
                }
                deviceItem.submenu = deviceSubmenu
                moreSubmenu.addItem(deviceItem)
            }
            moreItem.submenu = moreSubmenu
            menu.addItem(moreItem)
        }

        menu.addItem(NSMenuItem.separator())

        let toggleItem = NSMenuItem(
            title: label(
                "allowIncoming",
                fallback: vibeLocalizedFallback(
                    zh: "允许本设备被控",
                    en: "Allow Incoming Connections"
                )
            ),
            action: #selector(handleToggleIncoming(_:)),
            keyEquivalent: ""
        )
        toggleItem.target = self
        toggleItem.state = allowIncoming ? .on : .off
        menu.addItem(toggleItem)

        let activeSessionsItem = NSMenuItem(
            title: label(
                "activeSessions",
                fallback: vibeLocalizedFallback(
                    zh: "当前活跃连入: \(activeIncomingCount)",
                    en: "Active incoming sessions: \(activeIncomingCount)"
                )
            ),
            action: nil,
            keyEquivalent: ""
        )
        activeSessionsItem.isEnabled = false
        menu.addItem(activeSessionsItem)

        menu.addItem(NSMenuItem.separator())

        let openItem = NSMenuItem(
            title: label(
                "openWorkbench",
                fallback: vibeLocalizedFallback(zh: "打开工作台", en: "Open Workbench")
            ),
            action: #selector(handleOpenWorkbench(_:)),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        let updateItem = NSMenuItem(
            title: label(
                "checkUpdates",
                fallback: vibeLocalizedFallback(zh: "检查更新…", en: "Check for Updates…")
            ),
            action: #selector(handleCheckForUpdates(_:)),
            keyEquivalent: ""
        )
        updateItem.target = self
        menu.addItem(updateItem)

        let quitItem = NSMenuItem(
            title: label(
                "quit",
                fallback: vibeLocalizedFallback(zh: "退出 VibeRemote", en: "Quit VibeRemote")
            ),
            action: #selector(handleQuit(_:)),
            keyEquivalent: ""
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func handleConnectMenuItem(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: String],
              let id = info["id"], !id.isEmpty,
              let action = info["action"], !action.isEmpty else {
            return
        }
        onConnect?(id, action)
    }

    @objc private func handleToggleIncoming(_ sender: NSMenuItem) {
        onToggleIncoming?(!currentAllowIncoming)
    }

    @objc private func handleKvmMenuItem(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? String, !action.isEmpty else {
            return
        }
        onKvmAction?(action)
    }

    @objc private func handleDeskSyncMenuItem(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: Any],
              let action = info["action"] as? String, !action.isEmpty else {
            return
        }
        let autoEndSecs = (info["autoEndSecs"] as? NSNumber)?.intValue ?? 0
        onDeskSyncAction?(action, autoEndSecs)
    }

    @objc private func handleOpenWorkbench(_ sender: NSMenuItem) {
        onOpenWorkbench?()
    }

    @objc private func handleCheckForUpdates(_ sender: NSMenuItem) {
        onCheckForUpdates?()
    }

    @objc private func handleQuit(_ sender: NSMenuItem) {
        onQuit?()
    }
}

private final class VibeWakeNetworkObserver {
    private let onTrigger: (String) -> Void
    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(
        label: "com.viberemote.client.nwpathmonitor",
        qos: .utility
    )
    private var wakeObserver: NSObjectProtocol?
    private var hasInitialPath = false
    private var lastSatisfied = false
    private var lastSignature = ""
    private var debounceWorkItem: DispatchWorkItem?
    private var pendingReason: String?

    init(onTrigger: @escaping (String) -> Void) {
        self.onTrigger = onTrigger
        start()
    }

    deinit {
        stop()
    }

    private func start() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleNotify(reason: "wake")
        }

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            let satisfied = path.status == .satisfied
            // Track only the highest-priority primary interface (`availableInterfaces.first`
            // is ordered by macOS routing priority) so secondary USB/VPN interface churn
            // never tears down healthy remote sessions while primary route switches are caught.
            let primaryIface = path.availableInterfaces.first
                .map { "\($0.type):\($0.name)" } ?? "none"
            let signature = "\(primaryIface)|exp:\(path.isExpensive)|con:\(path.isConstrained)"

            if !self.hasInitialPath {
                self.hasInitialPath = true
                self.lastSatisfied = satisfied
                self.lastSignature = signature
                return
            }

            let recoveredFromDrop = !self.lastSatisfied && satisfied
            let interfaceChanged = satisfied && signature != self.lastSignature
            self.lastSatisfied = satisfied
            self.lastSignature = signature

            if recoveredFromDrop || interfaceChanged {
                self.scheduleNotify(reason: "network")
            }
        }
        monitor.start(queue: monitorQueue)
    }

    private func scheduleNotify(reason: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.pendingReason != "wake" || reason == "wake" {
                self.pendingReason = reason
            }
            self.debounceWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                let resolved = self.pendingReason ?? reason
                self.pendingReason = nil
                self.debounceWorkItem = nil
                self.onTrigger(resolved)
            }
            self.debounceWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
    }

    func stop() {
        monitor.cancel()
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
        let work = debounceWorkItem
        debounceWorkItem = nil
        pendingReason = nil
        work?.cancel()
    }
}

/// Pure native `NSWindow` overlay rendering the 3px breathing edge glow strip
/// and 1.2s auto-fading focus-switch capsule (`K03`). Uses CoreAnimation GPU
/// compositing with zero `BackdropFilter` / `NSVisualEffectView` and full
/// click-through (`ignoresMouseEvents = true`).
private final class VibeKvmEdgeOverlayController {
    private var glowWindow: NSWindow?
    private var glowGradientLayer: CAGradientLayer?
    private var glowGeneration: UInt64 = 0

    private var capsuleWindow: NSWindow?
    private var capsuleHideWorkItem: DispatchWorkItem?
    private var capsuleGeneration: UInt64 = 0

    func showEdgeGlow(payload: [String: Any]) {
        assert(Thread.isMainThread, "showEdgeGlow must run on main thread")
        let displayId = (payload["displayId"] as? NSNumber)?.uint32Value ?? 0
        let edge = ((payload["edge"] as? String) ?? "right").lowercased()
        let isDark = (payload["isDark"] as? Bool) ?? false
        let isThunderbolt = (payload["isThunderbolt"] as? Bool) ?? false
        let deadzonePx = max(0.0, (payload["deadzonePx"] as? NSNumber)?.doubleValue ?? 60.0)

        guard let screen = resolveScreen(displayId: displayId) else {
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let activeStart = (payload["activeStart"] as? NSNumber)?.doubleValue
        let activeEnd = (payload["activeEnd"] as? NSNumber)?.doubleValue

        let glowFrame = computeGlowFrame(
            screen: screen,
            primaryHeight: primaryHeight,
            edge: edge,
            activeStart: activeStart,
            activeEnd: activeEnd,
            deadzonePx: deadzonePx
        )

        glowGeneration &+= 1
        let window = ensureGlowWindow(frame: glowFrame)
        window.setFrame(glowFrame, display: true)

        let startColor: NSColor
        let endColor: NSColor
        if isThunderbolt {
            startColor = NSColor(srgbRed: 0x06 / 255.0, green: 0xB6 / 255.0, blue: 0xD4 / 255.0, alpha: 1.0)
            endColor = NSColor(srgbRed: 0x38 / 255.0, green: 0xBD / 255.0, blue: 0xF8 / 255.0, alpha: 1.0)
        } else if isDark {
            startColor = NSColor(srgbRed: 0x81 / 255.0, green: 0x8C / 255.0, blue: 0xF8 / 255.0, alpha: 1.0)
            endColor = NSColor(srgbRed: 0x2D / 255.0, green: 0xD4 / 255.0, blue: 0xBF / 255.0, alpha: 1.0)
        } else {
            startColor = NSColor(srgbRed: 0x63 / 255.0, green: 0x66 / 255.0, blue: 0xF1 / 255.0, alpha: 1.0)
            endColor = NSColor(srgbRed: 0x38 / 255.0, green: 0xBD / 255.0, blue: 0xF8 / 255.0, alpha: 1.0)
        }

        if let grad = glowGradientLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            grad.frame = NSRect(origin: .zero, size: glowFrame.size)
            grad.colors = [startColor.cgColor, endColor.cgColor]
            let isVertical = (edge == "left" || edge == "right")
            grad.startPoint = isVertical ? CGPoint(x: 0.5, y: 0.0) : CGPoint(x: 0.0, y: 0.5)
            grad.endPoint = isVertical ? CGPoint(x: 0.5, y: 1.0) : CGPoint(x: 1.0, y: 0.5)
            grad.cornerRadius = 1.5
            CATransaction.commit()

            grad.removeAnimation(forKey: "vibeKvmBreath")
            let breath = CABasicAnimation(keyPath: "opacity")
            breath.fromValue = 0.35
            breath.toValue = 0.78
            breath.duration = 1.5
            breath.autoreverses = true
            breath.repeatCount = .infinity
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            grad.opacity = 0.78
            grad.add(breath, forKey: "vibeKvmBreath")
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.0
            window.animator().alphaValue = 1.0
        }
        window.orderFrontRegardless()

        let showCapsule = (payload["showCapsule"] as? Bool) ?? false
        if showCapsule,
           let capsuleText = (payload["capsuleText"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !capsuleText.isEmpty {
            let tone = (payload["capsuleTone"] as? String) ?? "remote"
            let durationMs = max(
                600,
                (payload["capsuleDurationMs"] as? NSNumber)?.intValue ?? 1200
            )
            presentCapsule(
                text: capsuleText,
                tone: tone,
                isDark: isDark,
                screen: screen,
                edge: edge,
                anchorFrame: glowFrame,
                durationMs: durationMs
            )
        }
    }

    func hideEdgeGlow(payload: [String: Any]) {
        assert(Thread.isMainThread, "hideEdgeGlow must run on main thread")
        glowGeneration &+= 1
        let expectedGen = glowGeneration

        if let window = glowWindow, window.isVisible {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                window.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self, self.glowGeneration == expectedGen else {
                        return
                    }
                    self.glowGradientLayer?.removeAnimation(forKey: "vibeKvmBreath")
                    self.glowWindow?.orderOut(nil)
                }
            })
        } else {
            glowGradientLayer?.removeAnimation(forKey: "vibeKvmBreath")
            glowWindow?.orderOut(nil)
        }

        if let capsuleText = (payload["capsuleText"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !capsuleText.isEmpty {
            let displayId = (payload["displayId"] as? NSNumber)?.uint32Value ?? 0
            let edge = ((payload["edge"] as? String) ?? "right").lowercased()
            let isDark = (payload["isDark"] as? Bool) ?? false
            let tone = (payload["capsuleTone"] as? String) ?? "local"
            let durationMs = max(
                600,
                (payload["capsuleDurationMs"] as? NSNumber)?.intValue ?? 1200
            )
            if let screen = resolveScreen(displayId: displayId) {
                let anchor: NSRect
                if let gf = glowWindow?.frame, gf.intersects(screen.frame) {
                    anchor = gf
                } else {
                    anchor = screen.visibleFrame
                }
                presentCapsule(
                    text: capsuleText,
                    tone: tone,
                    isDark: isDark,
                    screen: screen,
                    edge: edge,
                    anchorFrame: anchor,
                    durationMs: durationMs
                )
            }
        }
    }

    func invalidate() {
        glowGeneration &+= 1
        capsuleGeneration &+= 1
        capsuleHideWorkItem?.cancel()
        capsuleHideWorkItem = nil
        glowGradientLayer?.removeAllAnimations()
        glowWindow?.orderOut(nil)
        glowWindow = nil
        glowGradientLayer = nil
        capsuleWindow?.orderOut(nil)
        capsuleWindow = nil
    }

    private func resolveScreen(displayId: UInt32) -> NSScreen? {
        if displayId != 0 {
            for screen in NSScreen.screens {
                if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                   num.uint32Value == displayId {
                    return screen
                }
            }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func computeGlowFrame(
        screen: NSScreen,
        primaryHeight: CGFloat,
        edge: String,
        activeStart: Double?,
        activeEnd: Double?,
        deadzonePx: Double
    ) -> NSRect {
        let thickness: CGFloat = 3.0
        let sf = screen.frame
        let isVertical = (edge == "left" || edge == "right")

        if isVertical {
            let cocoaBottom: CGFloat
            let spanHeight: CGFloat
            if let cgTop = activeStart, let cgBottom = activeEnd, cgBottom > cgTop {
                let rawBottom = primaryHeight - CGFloat(cgBottom)
                let rawTop = primaryHeight - CGFloat(cgTop)
                let clampedBottom = max(sf.minY, min(sf.maxY, rawBottom))
                let clampedTop = max(clampedBottom + 12.0, min(sf.maxY, rawTop))
                cocoaBottom = clampedBottom
                spanHeight = max(12.0, clampedTop - clampedBottom)
            } else {
                let dz = min(CGFloat(deadzonePx), sf.height / 6.0)
                cocoaBottom = sf.minY + dz
                spanHeight = max(12.0, sf.height - dz * 2.0)
            }
            let x = (edge == "left") ? sf.minX : (sf.maxX - thickness)
            return NSRect(x: x, y: cocoaBottom, width: thickness, height: spanHeight)
        } else {
            let xStart: CGFloat
            let spanWidth: CGFloat
            if let cgLeft = activeStart, let cgRight = activeEnd, cgRight > cgLeft {
                let clampedLeft = max(sf.minX, min(sf.maxX, CGFloat(cgLeft)))
                let clampedRight = max(clampedLeft + 12.0, min(sf.maxX, CGFloat(cgRight)))
                xStart = clampedLeft
                spanWidth = max(12.0, clampedRight - clampedLeft)
            } else {
                let dz = min(CGFloat(deadzonePx), sf.width / 6.0)
                xStart = sf.minX + dz
                spanWidth = max(12.0, sf.width - dz * 2.0)
            }
            let y = (edge == "top") ? (sf.maxY - thickness) : sf.minY
            return NSRect(x: xStart, y: y, width: spanWidth, height: thickness)
        }
    }

    private func ensureGlowWindow(frame: NSRect) -> NSWindow {
        if let existing = glowWindow {
            return existing
        }
        let window = NSWindow(
            contentRect: frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        window.isReleasedWhenClosed = false

        let contentView = NSView(frame: NSRect(origin: .zero, size: frame.size))
        contentView.wantsLayer = true
        let grad = CAGradientLayer()
        grad.frame = contentView.bounds
        contentView.layer?.addSublayer(grad)
        window.contentView = contentView

        self.glowWindow = window
        self.glowGradientLayer = grad
        return window
    }

    private func presentCapsule(
        text: String,
        tone: String,
        isDark: Bool,
        screen: NSScreen,
        edge: String,
        anchorFrame: NSRect,
        durationMs: Int
    ) {
        capsuleHideWorkItem?.cancel()
        capsuleGeneration &+= 1
        let expectedGen = capsuleGeneration

        let accent: NSColor
        let bgColor: NSColor
        let textColor: NSColor

        switch tone {
        case "thunderbolt":
            accent = NSColor(srgbRed: 0x06 / 255.0, green: 0xB6 / 255.0, blue: 0xD4 / 255.0, alpha: 1.0)
            bgColor = isDark
                ? NSColor(srgbRed: 14 / 255.0, green: 34 / 255.0, blue: 48 / 255.0, alpha: 0.92)
                : NSColor(srgbRed: 236 / 255.0, green: 254 / 255.0, blue: 255 / 255.0, alpha: 0.94)
            textColor = isDark
                ? NSColor(srgbRed: 0xE0 / 255.0, green: 0xF2 / 255.0, blue: 0xFE / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x0E / 255.0, green: 0x74 / 255.0, blue: 0x90 / 255.0, alpha: 1.0)
        case "local":
            accent = isDark
                ? NSColor(srgbRed: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x10 / 255.0, green: 0xB9 / 255.0, blue: 0x81 / 255.0, alpha: 1.0)
            bgColor = isDark
                ? NSColor(srgbRed: 16 / 255.0, green: 42 / 255.0, blue: 38 / 255.0, alpha: 0.92)
                : NSColor(srgbRed: 230 / 255.0, green: 251 / 255.0, blue: 243 / 255.0, alpha: 0.95)
            textColor = isDark
                ? NSColor(srgbRed: 0xD1 / 255.0, green: 0xFA / 255.0, blue: 0xE5 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x04 / 255.0, green: 0x78 / 255.0, blue: 0x57 / 255.0, alpha: 1.0)
        case "relay_warn":
            accent = isDark
                ? NSColor(srgbRed: 0xFB / 255.0, green: 0xBF / 255.0, blue: 0x24 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0, alpha: 1.0)
            bgColor = isDark
                ? NSColor(srgbRed: 48 / 255.0, green: 36 / 255.0, blue: 14 / 255.0, alpha: 0.94)
                : NSColor(srgbRed: 255 / 255.0, green: 251 / 255.0, blue: 235 / 255.0, alpha: 0.96)
            textColor = isDark
                ? NSColor(srgbRed: 0xFE / 255.0, green: 0xF3 / 255.0, blue: 0xC7 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0xB4 / 255.0, green: 0x53 / 255.0, blue: 0x09 / 255.0, alpha: 1.0)
        case "escape":
            accent = isDark
                ? NSColor(srgbRed: 0xFD / 255.0, green: 0xA4 / 255.0, blue: 0xAF / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0xFB / 255.0, green: 0x71 / 255.0, blue: 0x85 / 255.0, alpha: 1.0)
            bgColor = isDark
                ? NSColor(srgbRed: 54 / 255.0, green: 22 / 255.0, blue: 32 / 255.0, alpha: 0.94)
                : NSColor(srgbRed: 255 / 255.0, green: 241 / 255.0, blue: 242 / 255.0, alpha: 0.96)
            textColor = isDark
                ? NSColor(srgbRed: 0xFF / 255.0, green: 0xE4 / 255.0, blue: 0xE6 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0xBE / 255.0, green: 0x12 / 255.0, blue: 0x3C / 255.0, alpha: 1.0)
        default: // "remote"
            accent = isDark
                ? NSColor(srgbRed: 0x81 / 255.0, green: 0x8C / 255.0, blue: 0xF8 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x63 / 255.0, green: 0x66 / 255.0, blue: 0xF1 / 255.0, alpha: 1.0)
            bgColor = isDark
                ? NSColor(srgbRed: 24 / 255.0, green: 32 / 255.0, blue: 52 / 255.0, alpha: 0.92)
                : NSColor(srgbRed: 255 / 255.0, green: 255 / 255.0, blue: 255 / 255.0, alpha: 0.94)
            textColor = isDark
                ? NSColor(srgbRed: 0xF1 / 255.0, green: 0xF5 / 255.0, blue: 0xF9 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x0F / 255.0, green: 0x17 / 255.0, blue: 0x2A / 255.0, alpha: 1.0)
        }

        let font = NSFont.systemFont(ofSize: 12.0, weight: .semibold)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let capsuleH: CGFloat = 30.0
        let capsuleW = min(440.0, max(136.0, ceil(textSize.width) + 40.0))

        let vf = screen.visibleFrame
        let margin: CGFloat = 16.0
        var originX: CGFloat
        var originY: CGFloat
        switch edge {
        case "left":
            originX = vf.minX + margin
            originY = anchorFrame.midY - capsuleH / 2.0
        case "right":
            originX = vf.maxX - margin - capsuleW
            originY = anchorFrame.midY - capsuleH / 2.0
        case "top":
            originX = anchorFrame.midX - capsuleW / 2.0
            originY = vf.maxY - margin - capsuleH
        case "bottom":
            originX = anchorFrame.midX - capsuleW / 2.0
            originY = vf.minY + margin
        default:
            originX = vf.maxX - margin - capsuleW
            originY = vf.midY - capsuleH / 2.0
        }
        originX = max(vf.minX + 12.0, min(vf.maxX - capsuleW - 12.0, originX))
        originY = max(vf.minY + 12.0, min(vf.maxY - capsuleH - 12.0, originY))
        let capsuleFrame = NSRect(x: originX, y: originY, width: capsuleW, height: capsuleH)

        let window: NSWindow
        if let existing = capsuleWindow {
            window = existing
            window.setFrame(capsuleFrame, display: true)
        } else {
            let created = NSWindow(
                contentRect: capsuleFrame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = true
            created.ignoresMouseEvents = true
            created.level = .screenSaver
            created.collectionBehavior = [
                .canJoinAllSpaces,
                .fullScreenAuxiliary,
                .stationary,
                .ignoresCycle,
            ]
            created.isReleasedWhenClosed = false
            self.capsuleWindow = created
            window = created
        }

        let container = NSView(frame: NSRect(origin: .zero, size: capsuleFrame.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = bgColor.cgColor
        container.layer?.cornerRadius = capsuleH / 2.0
        container.layer?.borderWidth = 1.0
        container.layer?.borderColor = accent.withAlphaComponent(isDark ? 0.65 : 0.55).cgColor

        let dotSize: CGFloat = 7.0
        let dotView = NSView(
            frame: NSRect(
                x: 13.0,
                y: (capsuleH - dotSize) / 2.0,
                width: dotSize,
                height: dotSize
            )
        )
        dotView.wantsLayer = true
        dotView.layer?.backgroundColor = accent.cgColor
        dotView.layer?.cornerRadius = dotSize / 2.0
        container.addSubview(dotView)

        let labelField = NSTextField(labelWithString: text)
        labelField.font = font
        labelField.textColor = textColor
        labelField.lineBreakMode = .byTruncatingTail
        labelField.alignment = .left
        labelField.frame = NSRect(
            x: 26.0,
            y: (capsuleH - ceil(textSize.height)) / 2.0 - 0.5,
            width: capsuleW - 36.0,
            height: ceil(textSize.height) + 2.0
        )
        container.addSubview(labelField)

        window.contentView = container
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.0
            window.animator().alphaValue = 1.0
        }
        window.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.capsuleGeneration == expectedGen,
                  let win = self.capsuleWindow else {
                return
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                win.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self, self.capsuleGeneration == expectedGen else {
                        return
                    }
                    self.capsuleWindow?.orderOut(nil)
                }
            })
        }
        capsuleHideWorkItem = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Double(durationMs) / 1000.0,
            execute: work
        )
    }
}

/// Pure native non-activating `280 x 56 px` `NSPanel` overlay for K6 large-file
/// cross-edge drag progress (`K03`). Zero `NSVisualEffectView` / `BackdropFilter`;
/// reuses its subviews cleanly across 10Hz updates and supports clicking cancel
/// without activating the app or stealing focus.
private final class VibeKvmDragProgressOverlayController: NSObject {
    private static let panelWidth: CGFloat = 280.0
    private static let panelHeight: CGFloat = 56.0
    private static let edgeMargin: CGFloat = 16.0
    private static let trackWidth: CGFloat = 256.0
    private static let trackHeight: CGFloat = 4.0

    var onCancel: ((String) -> Void)?

    private var panel: NSPanel?
    private var containerView: NSView?
    private var titleField: NSTextField?
    private var cancelButton: NSButton?
    private var progressTrackLayer: CALayer?
    private var progressFillLayer: CAGradientLayer?
    private var subtitleField: NSTextField?
    private var percentField: NSTextField?

    private var currentDragId: String = ""
    private var generation: UInt64 = 0
    private var autoHideWorkItem: DispatchWorkItem?

    func update(payload: [String: Any]) {
        assert(Thread.isMainThread, "VibeKvmDragProgressOverlayController.update must run on main thread")
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
        generation &+= 1
        let expectedGen = generation

        let dragId = ((payload["dragId"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = ((payload["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = ((payload["subtitle"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let percentText = ((payload["percentText"] as? String) ?? "0%")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawFraction = (payload["fraction"] as? NSNumber)?.doubleValue ?? 0.0
        let fraction = max(0.0, min(1.0, rawFraction.isFinite ? rawFraction : 0.0))
        let phase = ((payload["phase"] as? String) ?? "transferring").lowercased()
        let isDark = (payload["isDark"] as? Bool) ?? false
        let isThunderbolt = (payload["isThunderbolt"] as? Bool) ?? false
        let displayId = (payload["displayId"] as? NSNumber)?.uint32Value ?? 0
        let defaultCancelTooltip = vibeLocalizedFallback(zh: "取消传输", en: "Cancel transfer")
        let rawCancelTooltip = ((payload["cancelTooltip"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cancelTooltip = rawCancelTooltip.isEmpty ? defaultCancelTooltip : rawCancelTooltip
        let autoHideDelayMs = max(0, (payload["autoHideDelayMs"] as? NSNumber)?.intValue ?? 0)

        currentDragId = dragId

        guard let screen = resolveScreen(displayId: displayId) else {
            return
        }
        let targetFrame = computeFrame(for: screen)
        let win = ensurePanel(frame: targetFrame)
        if !NSEqualRects(win.frame, targetFrame) {
            win.setFrame(targetFrame, display: true)
        }

        let isCompleted = (phase == "completed")

        let bgColor = isDark
            ? NSColor(srgbRed: 22.0 / 255.0, green: 30.0 / 255.0, blue: 48.0 / 255.0, alpha: 0.94)
            : NSColor(srgbRed: 252.0 / 255.0, green: 253.0 / 255.0, blue: 255.0 / 255.0, alpha: 0.95)
        let borderColor: NSColor
        if isCompleted {
            borderColor = NSColor(
                srgbRed: 0x10 / 255.0,
                green: 0xB9 / 255.0,
                blue: 0x81 / 255.0,
                alpha: isDark ? 0.60 : 0.50
            )
        } else if isThunderbolt {
            borderColor = NSColor(
                srgbRed: 0x06 / 255.0,
                green: 0xB6 / 255.0,
                blue: 0xD4 / 255.0,
                alpha: isDark ? 0.60 : 0.48
            )
        } else {
            borderColor = isDark
                ? NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.16)
                : NSColor(srgbRed: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 0.12)
        }

        let primaryTextColor = isDark
            ? NSColor(srgbRed: 0xF1 / 255.0, green: 0xF5 / 255.0, blue: 0xF9 / 255.0, alpha: 1.0)
            : NSColor(srgbRed: 0x0F / 255.0, green: 0x17 / 255.0, blue: 0x2A / 255.0, alpha: 1.0)
        let secondaryTextColor = isDark
            ? NSColor(srgbRed: 0x94 / 255.0, green: 0xA3 / 255.0, blue: 0xB8 / 255.0, alpha: 1.0)
            : NSColor(srgbRed: 0x47 / 255.0, green: 0x55 / 255.0, blue: 0x69 / 255.0, alpha: 1.0)
        let trackBgColor = isDark
            ? NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.12)
            : NSColor(srgbRed: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 0.10)

        let gradStart: NSColor
        let gradEnd: NSColor
        if isCompleted {
            gradStart = NSColor(srgbRed: 0x10 / 255.0, green: 0xB9 / 255.0, blue: 0x81 / 255.0, alpha: 1.0)
            gradEnd = NSColor(srgbRed: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0, alpha: 1.0)
        } else if isThunderbolt {
            gradStart = NSColor(srgbRed: 0x06 / 255.0, green: 0xB6 / 255.0, blue: 0xD4 / 255.0, alpha: 1.0)
            gradEnd = NSColor(srgbRed: 0x38 / 255.0, green: 0xBD / 255.0, blue: 0xF8 / 255.0, alpha: 1.0)
        } else if isDark {
            gradStart = NSColor(srgbRed: 0x81 / 255.0, green: 0x8C / 255.0, blue: 0xF8 / 255.0, alpha: 1.0)
            gradEnd = NSColor(srgbRed: 0x2D / 255.0, green: 0xD4 / 255.0, blue: 0xBF / 255.0, alpha: 1.0)
        } else {
            gradStart = NSColor(srgbRed: 0x63 / 255.0, green: 0x66 / 255.0, blue: 0xF1 / 255.0, alpha: 1.0)
            gradEnd = NSColor(srgbRed: 0x38 / 255.0, green: 0xBD / 255.0, blue: 0xF8 / 255.0, alpha: 1.0)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerView?.layer?.backgroundColor = bgColor.cgColor
        containerView?.layer?.borderColor = borderColor.cgColor
        progressTrackLayer?.backgroundColor = trackBgColor.cgColor
        if let fill = progressFillLayer {
            let fillWidth = fraction > 0.0
                ? max(4.0, Self.trackWidth * CGFloat(fraction))
                : 0.0
            fill.frame = NSRect(x: 0.0, y: 0.0, width: fillWidth, height: Self.trackHeight)
            fill.colors = [gradStart.cgColor, gradEnd.cgColor]
        }
        CATransaction.commit()

        if let tf = titleField {
            tf.stringValue = title
            tf.textColor = primaryTextColor
            tf.frame = NSRect(
                x: 12.0,
                y: 33.0,
                width: isCompleted ? 256.0 : 224.0,
                height: 16.0
            )
        }
        if let btn = cancelButton {
            btn.isHidden = isCompleted
            btn.toolTip = cancelTooltip
            btn.setAccessibilityLabel(cancelTooltip)
            btn.contentTintColor = secondaryTextColor
            btn.layer?.backgroundColor = (
                isDark
                    ? NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.10)
                    : NSColor(srgbRed: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 0.06)
            ).cgColor
        }
        if let sf = subtitleField {
            sf.stringValue = subtitle
            sf.textColor = isCompleted ? gradStart : secondaryTextColor
        }
        if let pf = percentField {
            pf.stringValue = percentText
            pf.textColor = isCompleted ? gradStart : primaryTextColor
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.0
            win.animator().alphaValue = 1.0
        }
        win.orderFrontRegardless()

        if isCompleted && autoHideDelayMs > 0 {
            let work = DispatchWorkItem { [weak self] in
                guard let self = self,
                      self.generation == expectedGen,
                      let panel = self.panel else {
                    return
                }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.22
                    panel.animator().alphaValue = 0.0
                }, completionHandler: { [weak self] in
                    DispatchQueue.main.async {
                        guard let self = self, self.generation == expectedGen else {
                            return
                        }
                        self.panel?.orderOut(nil)
                    }
                })
            }
            autoHideWorkItem = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + Double(autoHideDelayMs) / 1000.0,
                execute: work
            )
        }
    }

    func hide() {
        assert(Thread.isMainThread, "VibeKvmDragProgressOverlayController.hide must run on main thread")
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
        generation &+= 1
        let expectedGen = generation

        if let panel = self.panel, panel.isVisible {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                panel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self, self.generation == expectedGen else {
                        return
                    }
                    self.panel?.orderOut(nil)
                }
            })
        } else {
            panel?.orderOut(nil)
        }
    }

    func invalidate() {
        generation &+= 1
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
        panel?.orderOut(nil)
        panel = nil
        containerView = nil
        titleField = nil
        cancelButton = nil
        progressTrackLayer = nil
        progressFillLayer = nil
        subtitleField = nil
        percentField = nil
    }

    @objc private func handleCancelClicked(_ sender: Any?) {
        onCancel?(currentDragId)
    }

    private func resolveScreen(displayId: UInt32) -> NSScreen? {
        if displayId != 0 {
            for screen in NSScreen.screens {
                if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                   num.uint32Value == displayId {
                    return screen
                }
            }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func computeFrame(for screen: NSScreen) -> NSRect {
        let vf = screen.visibleFrame
        let x = max(vf.minX + Self.edgeMargin, vf.maxX - Self.panelWidth - Self.edgeMargin)
        let y = max(vf.minY + Self.edgeMargin, vf.maxY - Self.panelHeight - Self.edgeMargin)
        return NSRect(x: x, y: y, width: Self.panelWidth, height: Self.panelHeight)
    }

    private func ensurePanel(frame: NSRect) -> NSPanel {
        if let existing = panel {
            return existing
        }
        let created = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isFloatingPanel = true
        created.becomesKeyOnlyIfNeeded = true
        created.hidesOnDeactivate = false
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.level = .screenSaver
        created.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        created.isReleasedWhenClosed = false

        let container = NSView(
            frame: NSRect(x: 0.0, y: 0.0, width: Self.panelWidth, height: Self.panelHeight)
        )
        container.wantsLayer = true
        container.layer?.cornerRadius = 14.0
        container.layer?.borderWidth = 1.0
        container.layer?.masksToBounds = true

        let title = NSTextField(labelWithString: "")
        title.font = NSFont.systemFont(ofSize: 12.0, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.alignment = .left
        title.frame = NSRect(x: 12.0, y: 33.0, width: 224.0, height: 16.0)
        container.addSubview(title)

        let cancelBtn = NSButton(
            frame: NSRect(x: 248.0, y: 30.0, width: 22.0, height: 22.0)
        )
        cancelBtn.isBordered = false
        cancelBtn.bezelStyle = .regularSquare
        cancelBtn.setButtonType(.momentaryChange)
        cancelBtn.refusesFirstResponder = true
        cancelBtn.wantsLayer = true
        cancelBtn.layer?.cornerRadius = 11.0
        cancelBtn.target = self
        cancelBtn.action = #selector(handleCancelClicked(_:))
        let defaultCancelLabel = vibeLocalizedFallback(zh: "取消传输", en: "Cancel transfer")
        cancelBtn.setAccessibilityLabel(defaultCancelLabel)
        if #available(macOS 11.0, *),
           let img = NSImage(systemSymbolName: "xmark", accessibilityDescription: defaultCancelLabel) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.0, weight: .semibold)
            cancelBtn.image = img.withSymbolConfiguration(cfg) ?? img
            cancelBtn.imagePosition = .imageOnly
        } else {
            cancelBtn.title = "✕"
            cancelBtn.font = NSFont.systemFont(ofSize: 11.0, weight: .semibold)
        }
        container.addSubview(cancelBtn)

        let track = CALayer()
        track.frame = NSRect(
            x: 12.0,
            y: 23.0,
            width: Self.trackWidth,
            height: Self.trackHeight
        )
        track.cornerRadius = Self.trackHeight / 2.0
        track.masksToBounds = true

        let fill = CAGradientLayer()
        fill.frame = NSRect(x: 0.0, y: 0.0, width: 0.0, height: Self.trackHeight)
        fill.startPoint = CGPoint(x: 0.0, y: 0.5)
        fill.endPoint = CGPoint(x: 1.0, y: 0.5)
        fill.cornerRadius = Self.trackHeight / 2.0
        track.addSublayer(fill)
        container.layer?.addSublayer(track)

        let subtitle = NSTextField(labelWithString: "")
        subtitle.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.alignment = .left
        subtitle.frame = NSRect(x: 12.0, y: 6.0, width: 208.0, height: 14.0)
        container.addSubview(subtitle)

        let percent = NSTextField(labelWithString: "0%")
        percent.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        percent.lineBreakMode = .byClipping
        percent.alignment = .right
        percent.frame = NSRect(x: 226.0, y: 6.0, width: 42.0, height: 14.0)
        container.addSubview(percent)

        created.contentView = container
        self.panel = created
        self.containerView = container
        self.titleField = title
        self.cancelButton = cancelBtn
        self.progressTrackLayer = track
        self.progressFillLayer = fill
        self.subtitleField = subtitle
        self.percentField = percent
        return created
    }
}

/// Aligns macOS standard window buttons (close / minimize / zoom) vertically
/// and horizontally with VibeRemote's custom Liquid Glass titlebar heights
/// (`52pt` workbench, `54pt` file transfer, `48pt` port forward / terminal,
/// `40pt` connection manager, `28pt` remote desktop).
private final class VibeTrafficLightAligner {
    private weak var window: NSWindow?
    private weak var observedCloseButton: NSView?
    private weak var observedTitlebarContainer: NSView?
    private var titleBarHeight: CGFloat
    private var leftInset: CGFloat
    private var miniSpacing: CGFloat?
    private var zoomSpacing: CGFloat?
    private var isAdjusting = false
    private var pendingAsyncApply = false
    private var windowObservers: [NSObjectProtocol] = []
    private var viewObservers: [NSObjectProtocol] = []
    private let onWindowClose: (NSWindow) -> Void

    init(
        window: NSWindow,
        titleBarHeight: CGFloat,
        leftInset: CGFloat,
        onWindowClose: @escaping (NSWindow) -> Void
    ) {
        self.window = window
        self.titleBarHeight = titleBarHeight
        self.leftInset = leftInset
        self.onWindowClose = onWindowClose
        installWindowObservers(for: window)
        ensureViewObservers()
        apply()
    }

    deinit {
        invalidate()
    }

    func update(titleBarHeight: CGFloat, leftInset: CGFloat) {
        self.titleBarHeight = titleBarHeight
        self.leftInset = leftInset
        ensureViewObservers()
        apply()
        scheduleAsyncApply()
    }

    private func scheduleAsyncApply() {
        guard !pendingAsyncApply else { return }
        pendingAsyncApply = true
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.pendingAsyncApply = false
            self.apply()
        }
    }

    func invalidate() {
        pendingAsyncApply = false
        let nc = NotificationCenter.default
        for observer in windowObservers {
            nc.removeObserver(observer)
        }
        windowObservers.removeAll()
        for observer in viewObservers {
            nc.removeObserver(observer)
        }
        viewObservers.removeAll()
        observedCloseButton = nil
        observedTitlebarContainer = nil
    }

    private func installWindowObservers(for window: NSWindow) {
        let nc = NotificationCenter.default
        let syncEvents: [Notification.Name] = [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
        ]
        for name in syncEvents {
            windowObservers.append(
                nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.apply()
                }
            )
        }
        windowObservers.append(
            nc.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                guard let self = self else { return }
                self.ensureViewObservers()
                self.apply()
                DispatchQueue.main.async { [weak self] in
                    self?.ensureViewObservers()
                    self?.apply()
                }
            }
        )
        windowObservers.append(
            nc.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] notification in
                guard let self = self else { return }
                self.invalidate()
                if let closingWindow = notification.object as? NSWindow {
                    self.onWindowClose(closingWindow)
                }
            }
        )
    }

    private func ensureViewObservers() {
        guard let window = window,
              let close = window.standardWindowButton(.closeButton),
              let titlebarView = close.superview,
              let titlebarContainer = titlebarView.superview else {
            return
        }
        if observedCloseButton === close && observedTitlebarContainer === titlebarContainer {
            return
        }
        let nc = NotificationCenter.default
        for observer in viewObservers {
            nc.removeObserver(observer)
        }
        viewObservers.removeAll()

        close.postsFrameChangedNotifications = true
        titlebarContainer.postsFrameChangedNotifications = true
        observedCloseButton = close
        observedTitlebarContainer = titlebarContainer

        viewObservers.append(
            nc.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: close,
                queue: .main
            ) { [weak self] _ in
                guard let self = self, !self.isAdjusting else { return }
                self.apply()
                self.scheduleAsyncApply()
            }
        )
        viewObservers.append(
            nc.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: titlebarContainer,
                queue: .main
            ) { [weak self] _ in
                guard let self = self, !self.isAdjusting else { return }
                self.apply()
                self.scheduleAsyncApply()
            }
        )
    }

    func apply() {
        guard !isAdjusting, let window = window else { return }
        guard !window.styleMask.contains(.fullScreen),
              window.styleMask.contains(.fullSizeContentView),
              window.titleVisibility == .hidden else {
            return
        }
        guard let close = window.standardWindowButton(.closeButton),
              let mini = window.standardWindowButton(.miniaturizeButton),
              let zoom = window.standardWindowButton(.zoomButton),
              !close.isHidden,
              let titlebarView = close.superview,
              let titlebarContainer = titlebarView.superview,
              let themeFrame = titlebarContainer.superview,
              titlebarContainer.window === window else {
            return
        }

        ensureViewObservers()

        if miniSpacing == nil {
            let dm = mini.frame.minX - close.frame.minX
            let dz = zoom.frame.minX - close.frame.minX
            if dm > 0 && dz > dm {
                miniSpacing = dm
                zoomSpacing = dz
            }
        }
        let dm = miniSpacing ?? 20.0
        let dz = zoomSpacing ?? 40.0

        isAdjusting = true
        defer { isAdjusting = false }

        let targetContainerHeight = max(titleBarHeight, close.frame.height + 12.0)
        let targetContainerY = themeFrame.bounds.height - targetContainerHeight
        let targetContainerW = themeFrame.bounds.width

        var changed = false
        let cf = titlebarContainer.frame
        if abs(cf.origin.x) > 0.25 ||
           abs(cf.origin.y - targetContainerY) > 0.25 ||
           abs(cf.size.width - targetContainerW) > 0.25 ||
           abs(cf.size.height - targetContainerHeight) > 0.25 {
            titlebarContainer.frame = NSRect(
                x: 0.0,
                y: targetContainerY,
                width: targetContainerW,
                height: targetContainerHeight
            )
            changed = true
        }
        let tf = titlebarView.frame
        if abs(tf.origin.x) > 0.25 ||
           abs(tf.origin.y) > 0.25 ||
           abs(tf.size.width - targetContainerW) > 0.25 ||
           abs(tf.size.height - targetContainerHeight) > 0.25 {
            titlebarView.frame = titlebarContainer.bounds
            changed = true
        }

        let centerYInTitlebar = targetContainerHeight - (titleBarHeight / 2.0)
        let targets: [(NSButton, CGFloat)] = [
            (close, leftInset),
            (mini, leftInset + dm),
            (zoom, leftInset + dz),
        ]
        for (button, targetX) in targets {
            let targetY = round(centerYInTitlebar - button.frame.height / 2.0)
            if abs(button.frame.origin.x - targetX) > 0.25 ||
               abs(button.frame.origin.y - targetY) > 0.25 {
                var frame = button.frame
                frame.origin.x = targetX
                frame.origin.y = targetY
                button.frame = frame
                changed = true
            }
        }

        if changed {
            titlebarView.updateTrackingAreas()
            titlebarContainer.updateTrackingAreas()
            themeFrame.updateTrackingAreas()
        }
    }
}

/// Zero-TCC-permission global hotkey manager for Desk Sync (`Phase 1M · D4`)
/// backed by Carbon `RegisterEventHotKey`. Never activates or focuses the app
/// window when triggered.
private final class VibeDeskSyncHotkeyManager {
    private static let signature: OSType = 0x56524453 // 'VRDS'
    private static let lockDeskId: UInt32 = 1
    private static let meetingModeId: UInt32 = 2

    private struct SlotBinding: Equatable {
        let keycode: UInt32
        let control: Bool
        let option: Bool
        let command: Bool
        let shift: Bool

        var carbonModifiers: UInt32 {
            var mods: UInt32 = 0
            if control { mods |= UInt32(controlKey) }
            if option { mods |= UInt32(optionKey) }
            if command { mods |= UInt32(cmdKey) }
            if shift { mods |= UInt32(shiftKey) }
            return mods
        }
    }

    var onHotkeyTriggered: ((String) -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var registeredHotkeys: [UInt32: EventHotKeyRef] = [:]

    deinit {
        invalidate()
    }

    func update(payload: [String: Any]) {
        assert(Thread.isMainThread, "VibeDeskSyncHotkeyManager.update must run on main thread")
        unregisterAllHotkeys()

        let enabled = (payload["enabled"] as? Bool) ?? false
        guard enabled else {
            return
        }

        let lockBinding = parseValidBinding(payload["lockDesk"] as? [String: Any])
        var meetingBinding = parseValidBinding(payload["meetingMode"] as? [String: Any])
        if let lb = lockBinding, let mb = meetingBinding, lb == mb {
            meetingBinding = nil
        }

        guard lockBinding != nil || meetingBinding != nil else {
            return
        }

        installEventHandlerIfNeeded()

        if let lb = lockBinding {
            registerSlot(id: Self.lockDeskId, binding: lb)
        }
        if let mb = meetingBinding {
            registerSlot(id: Self.meetingModeId, binding: mb)
        }
    }

    func invalidate() {
        unregisterAllHotkeys()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func parseValidBinding(_ raw: [String: Any]?) -> SlotBinding? {
        guard let raw = raw,
              let keycodeNum = raw["keycode"] as? NSNumber else {
            return nil
        }
        let keycodeInt = keycodeNum.intValue
        guard keycodeInt >= 0 && keycodeInt <= 255 else {
            return nil
        }
        let control = (raw["control"] as? Bool) ?? false
        let option = (raw["option"] as? Bool) ?? false
        let command = (raw["command"] as? Bool) ?? false
        let shift = (raw["shift"] as? Bool) ?? false

        // Reject ⌃⌥⌘Esc and bare Esc (reserved for Input Share hard escape).
        if keycodeInt == 53 {
            let isHardEscape = control && option && command
            let isBareEsc = !control && !option && !command && !shift
            if isHardEscape || isBareEsc {
                return nil
            }
        }
        // Reject ⌃⌘Q (macOS native lock screen shortcut).
        if keycodeInt == 12 && control && command && !option && !shift {
            return nil
        }
        // Require at least one of Control / Option / Command.
        if !control && !option && !command {
            return nil
        }

        return SlotBinding(
            keycode: UInt32(keycodeInt),
            control: control,
            option: option,
            command: command,
            shift: shift
        )
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event = event, let userData = userData else {
                    return OSStatus(eventNotHandledErr)
                }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == VibeDeskSyncHotkeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<VibeDeskSyncHotkeyManager>
                    .fromOpaque(userData)
                    .takeUnretainedValue()
                manager.handleCarbonHotKey(id: hotKeyID.id)
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        if status != noErr {
            NSLog("[VibeRemote] Failed to install Desk Sync Carbon hotkey handler: %d", Int32(status))
            eventHandlerRef = nil
        }
    }

    private func registerSlot(id: UInt32, binding: SlotBinding) {
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(
            binding.keycode,
            binding.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status == noErr, let ref = hotKeyRef {
            registeredHotkeys[id] = ref
        } else {
            NSLog("[VibeRemote] Failed to register Desk Sync Carbon hotkey slot %u: %d", id, Int32(status))
        }
    }

    private func unregisterAllHotkeys() {
        for (_, ref) in registeredHotkeys {
            UnregisterEventHotKey(ref)
        }
        registeredHotkeys.removeAll()
    }

    private func handleCarbonHotKey(id: UInt32) {
        let slotName: String
        switch id {
        case Self.lockDeskId:
            slotName = "lock_desk"
        case Self.meetingModeId:
            slotName = "meeting_mode"
        default:
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.onHotkeyTriggered?(slotName)
        }
    }
}

/// Pure native borderless transparent `NSWindow` rendering top-center `34 px`
/// Desk Sync status toast capsules (`ui-ux-spec.md §3.4`). Uses CoreAnimation
/// layers only (0 `NSVisualEffectView`, `ignoresMouseEvents = true`).
private final class VibeDeskSyncCapsuleOverlayController {
    private static let capsuleHeight: CGFloat = 34.0
    private static let cornerRadius: CGFloat = 17.0

    private var capsuleWindow: NSWindow?
    private var hideWorkItem: DispatchWorkItem?
    private var generation: UInt64 = 0

    func show(payload: [String: Any]) {
        assert(Thread.isMainThread, "VibeDeskSyncCapsuleOverlayController.show must run on main thread")
        guard let rawText = payload["text"] as? String else { return }
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        let tone = ((payload["tone"] as? String) ?? "orbit").lowercased()
        let isDark = (payload["isDark"] as? Bool) ?? false
        let durationMs = max(
            800,
            (payload["durationMs"] as? NSNumber)?.intValue ?? 1600
        )

        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return
        }

        hideWorkItem?.cancel()
        generation &+= 1
        let expectedGen = generation

        let accent: NSColor
        let bgColor: NSColor
        let textColor: NSColor

        switch tone {
        case "success":
            accent = isDark
                ? NSColor(srgbRed: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x10 / 255.0, green: 0xB9 / 255.0, blue: 0x81 / 255.0, alpha: 1.0)
            bgColor = isDark
                ? NSColor(srgbRed: 16 / 255.0, green: 42 / 255.0, blue: 38 / 255.0, alpha: 0.94)
                : NSColor(srgbRed: 230 / 255.0, green: 251 / 255.0, blue: 243 / 255.0, alpha: 0.96)
            textColor = isDark
                ? NSColor(srgbRed: 0xD1 / 255.0, green: 0xFA / 255.0, blue: 0xE5 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x04 / 255.0, green: 0x78 / 255.0, blue: 0x57 / 255.0, alpha: 1.0)
        case "warning":
            accent = isDark
                ? NSColor(srgbRed: 0xFB / 255.0, green: 0xBF / 255.0, blue: 0x24 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0, alpha: 1.0)
            bgColor = isDark
                ? NSColor(srgbRed: 48 / 255.0, green: 36 / 255.0, blue: 14 / 255.0, alpha: 0.95)
                : NSColor(srgbRed: 255 / 255.0, green: 251 / 255.0, blue: 235 / 255.0, alpha: 0.97)
            textColor = isDark
                ? NSColor(srgbRed: 0xFE / 255.0, green: 0xF3 / 255.0, blue: 0xC7 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0xB4 / 255.0, green: 0x53 / 255.0, blue: 0x09 / 255.0, alpha: 1.0)
        case "info":
            accent = isDark
                ? NSColor(srgbRed: 0x94 / 255.0, green: 0xA3 / 255.0, blue: 0xB8 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x47 / 255.0, green: 0x55 / 255.0, blue: 0x69 / 255.0, alpha: 1.0)
            bgColor = isDark
                ? NSColor(srgbRed: 28 / 255.0, green: 36 / 255.0, blue: 56 / 255.0, alpha: 0.94)
                : NSColor(srgbRed: 248 / 255.0, green: 250 / 255.0, blue: 252 / 255.0, alpha: 0.96)
            textColor = isDark
                ? NSColor(srgbRed: 0xE2 / 255.0, green: 0xE8 / 255.0, blue: 0xF0 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x1E / 255.0, green: 0x29 / 255.0, blue: 0x3B / 255.0, alpha: 1.0)
        default: // "orbit"
            accent = isDark
                ? NSColor(srgbRed: 0x81 / 255.0, green: 0x8C / 255.0, blue: 0xF8 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x63 / 255.0, green: 0x66 / 255.0, blue: 0xF1 / 255.0, alpha: 1.0)
            bgColor = isDark
                ? NSColor(srgbRed: 24 / 255.0, green: 32 / 255.0, blue: 52 / 255.0, alpha: 0.94)
                : NSColor(srgbRed: 255 / 255.0, green: 255 / 255.0, blue: 255 / 255.0, alpha: 0.96)
            textColor = isDark
                ? NSColor(srgbRed: 0xF1 / 255.0, green: 0xF5 / 255.0, blue: 0xF9 / 255.0, alpha: 1.0)
                : NSColor(srgbRed: 0x0F / 255.0, green: 0x17 / 255.0, blue: 0x2A / 255.0, alpha: 1.0)
        }

        let font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let maxW = min(560.0, max(240.0, screen.visibleFrame.width - 48.0))
        let capsuleW = min(maxW, max(168.0, ceil(textSize.width) + 46.0))
        let capsuleH = Self.capsuleHeight

        let sf = screen.frame
        let vf = screen.visibleFrame
        let rawX = sf.midX - capsuleW / 2.0
        let originX = max(vf.minX + 16.0, min(vf.maxX - capsuleW - 16.0, rawX))
        let rawY = min(sf.maxY - 48.0 - capsuleH, vf.maxY - 12.0 - capsuleH)
        let originY = max(vf.minY + 16.0, min(vf.maxY - capsuleH - 8.0, rawY))
        let capsuleFrame = NSRect(x: originX, y: originY, width: capsuleW, height: capsuleH)

        let window: NSWindow
        if let existing = capsuleWindow {
            window = existing
            window.setFrame(capsuleFrame, display: true)
        } else {
            let created = NSWindow(
                contentRect: capsuleFrame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = true
            created.ignoresMouseEvents = true
            created.level = .screenSaver
            created.collectionBehavior = [
                .canJoinAllSpaces,
                .fullScreenAuxiliary,
                .stationary,
                .ignoresCycle,
            ]
            created.isReleasedWhenClosed = false
            self.capsuleWindow = created
            window = created
        }

        let container = NSView(frame: NSRect(origin: .zero, size: capsuleFrame.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = bgColor.cgColor
        container.layer?.cornerRadius = Self.cornerRadius
        container.layer?.borderWidth = 1.0
        container.layer?.borderColor = accent.withAlphaComponent(isDark ? 0.65 : 0.55).cgColor

        let dotSize: CGFloat = 7.5
        let dotView = NSView(
            frame: NSRect(
                x: 14.0,
                y: (capsuleH - dotSize) / 2.0,
                width: dotSize,
                height: dotSize
            )
        )
        dotView.wantsLayer = true
        dotView.layer?.backgroundColor = accent.cgColor
        dotView.layer?.cornerRadius = dotSize / 2.0
        container.addSubview(dotView)

        let labelField = NSTextField(labelWithString: text)
        labelField.font = font
        labelField.textColor = textColor
        labelField.lineBreakMode = .byTruncatingTail
        labelField.alignment = .left
        labelField.frame = NSRect(
            x: 28.0,
            y: (capsuleH - ceil(textSize.height)) / 2.0 - 0.5,
            width: capsuleW - 42.0,
            height: ceil(textSize.height) + 2.0
        )
        container.addSubview(labelField)

        window.contentView = container
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.0
            window.animator().alphaValue = 1.0
        }
        window.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            guard let self = self,
                  self.generation == expectedGen,
                  let win = self.capsuleWindow else {
                return
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.20
                win.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self, self.generation == expectedGen else {
                        return
                    }
                    self.capsuleWindow?.orderOut(nil)
                }
            })
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Double(durationMs) / 1000.0,
            execute: work
        )
    }

    func invalidate() {
        generation &+= 1
        hideWorkItem?.cancel()
        hideWorkItem = nil
        capsuleWindow?.orderOut(nil)
        capsuleWindow = nil
    }
}

class MainFlutterWindow: NSWindow {
    private(set) var mainHostChannel: FlutterMethodChannel?
    private var pendingHostMethod: String?
    private var pendingHostEvents: [[String: Any]] = []
    private var statusBarController: VibeStatusBarController?
    private var kvmEdgeOverlayController: VibeKvmEdgeOverlayController?
    private var kvmDragProgressOverlayController: VibeKvmDragProgressOverlayController?
    private var deskSyncHotkeyManager: VibeDeskSyncHotkeyManager?
    private var deskSyncCapsuleController: VibeDeskSyncCapsuleOverlayController?
    private var wakeNetworkObserver: VibeWakeNetworkObserver?

    deinit {
        wakeNetworkObserver?.stop()
        deskSyncHotkeyManager?.invalidate()
        deskSyncCapsuleController?.invalidate()
        kvmDragProgressOverlayController?.invalidate()
        kvmEdgeOverlayController?.invalidate()
        statusBarController?.invalidate()
    }

    private static let vibePipSnapshots = NSMapTable<NSWindow, VibePipWindowSnapshot>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .strongMemory
    )
    private static let trafficLightAligners = NSMapTable<NSWindow, VibeTrafficLightAligner>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .strongMemory
    )
    private static let fullscreenWorkAreaSizes = NSMapTable<NSWindow, NSValue>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .strongMemory
    )
    private static let observedZeroCopyWindows = NSHashTable<NSWindow>.weakObjects()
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

    private static let vibeLightWindowBg = NSColor(
        srgbRed: 0xF3 / 255.0,
        green: 0xF6 / 255.0,
        blue: 0xFC / 255.0,
        alpha: 1.0
    )
    private static let vibeDarkWindowBg = NSColor(
        srgbRed: 0x0E / 255.0,
        green: 0x13 / 255.0,
        blue: 0x20 / 255.0,
        alpha: 1.0
    )
    private static let vibeDynamicWindowBg = NSColor(
        name: NSColor.Name("VibeGlassWindowBg")
    ) { appearance in
        let best = appearance.bestMatch(from: [.darkAqua, .aqua])
        return best == .darkAqua ? vibeDarkWindowBg : vibeLightWindowBg
    }

    private func applyVibeWindowBackground(_ window: NSWindow, themeName: String? = nil) {
        if let themeName = themeName {
            let isDark = themeName != "light"
            window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            window.backgroundColor = isDark
                ? MainFlutterWindow.vibeDarkWindowBg
                : MainFlutterWindow.vibeLightWindowBg
        } else {
            if let inheritedAppearance = self.appearance, window !== self {
                window.appearance = inheritedAppearance
            }
            window.backgroundColor = MainFlutterWindow.vibeDynamicWindowBg
        }
    }

    private func configureTrafficLightAlignment(
        for window: NSWindow,
        titleBarHeight: CGFloat,
        leftInset: CGFloat
    ) {
        assert(Thread.isMainThread, "configureTrafficLightAlignment must run on the main thread")
        if let existing = MainFlutterWindow.trafficLightAligners.object(forKey: window) {
            existing.update(titleBarHeight: titleBarHeight, leftInset: leftInset)
            return
        }
        let aligner = VibeTrafficLightAligner(
            window: window,
            titleBarHeight: titleBarHeight,
            leftInset: leftInset
        ) { closingWindow in
            MainFlutterWindow.trafficLightAligners.removeObject(forKey: closingWindow)
        }
        MainFlutterWindow.trafficLightAligners.setObject(aligner, forKey: window)
    }

    override func awakeFromNib() {
        rustdesk_core_main();
        registerZeroCopyTextureCallbackWithCore()
        _ = MainFlutterWindow.fullscreenObserver
        applyVibeWindowBackground(self)
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.styleMask.insert(.fullSizeContentView)
        let flutterViewController = FlutterViewController.init()
        let windowFrame = self.frame
        self.contentViewController = flutterViewController
        self.setFrame(windowFrame, display: true)
        // register self method handler
        let registrar = flutterViewController.registrar(forPlugin: "VibeRemotePlugin")
        setMethodHandler(registrar: registrar, isMainWindow: true)
        let isConnectionManagerProcess =
            ProcessInfo.processInfo.arguments.dropFirst().contains("--cm")
        configureTrafficLightAlignment(
            for: self,
            titleBarHeight: isConnectionManagerProcess ? 40.0 : 52.0,
            leftInset: isConnectionManagerProcess ? 14.0 : 16.0
        )
        if !isConnectionManagerProcess {
            let statusBar = VibeStatusBarController()
            statusBar.onConnect = { [weak self] id, action in
                self?.dispatchHostEvent(
                    "vibeTrayConnect",
                    arguments: ["id": id, "action": action],
                    activateWindow: false,
                    activateApp: true
                )
            }
            statusBar.onToggleIncoming = { [weak self] allowIncoming in
                self?.dispatchHostEvent(
                    "vibeTrayToggleIncoming",
                    arguments: ["allowIncoming": allowIncoming],
                    activateWindow: false
                )
            }
            statusBar.onKvmAction = { [weak self] action in
                let shouldActivate = (action == "openSetup")
                self?.dispatchHostEvent(
                    "vibeKvmTrayAction",
                    arguments: ["action": action],
                    activateWindow: shouldActivate,
                    activateApp: shouldActivate
                )
            }
            statusBar.onDeskSyncAction = { [weak self] action, autoEndSecs in
                let shouldActivate = (action == "openSettings")
                self?.dispatchHostEvent(
                    "vibeDeskSyncTrayAction",
                    arguments: [
                        "action": action,
                        "autoEndSecs": autoEndSecs,
                    ],
                    activateWindow: shouldActivate,
                    activateApp: shouldActivate
                )
            }
            statusBar.onOpenWorkbench = { [weak self] in
                self?.openWorkbenchWindow()
            }
            statusBar.onCheckForUpdates = { [weak self] in
                self?.triggerCheckForUpdates()
            }
            statusBar.onQuit = {
                NSApp.terminate(nil)
            }
            self.statusBarController = statusBar
            self.kvmEdgeOverlayController = VibeKvmEdgeOverlayController()
            let dragOverlay = VibeKvmDragProgressOverlayController()
            dragOverlay.onCancel = { [weak self] dragId in
                self?.dispatchHostEvent(
                    "vibeKvmDragCancel",
                    arguments: ["dragId": dragId],
                    activateWindow: false,
                    activateApp: false
                )
            }
            self.kvmDragProgressOverlayController = dragOverlay

            let hotkeyManager = VibeDeskSyncHotkeyManager()
            hotkeyManager.onHotkeyTriggered = { [weak self] slotName in
                self?.dispatchHostEvent(
                    "vibeDeskSyncHotkeyTriggered",
                    arguments: ["slot": slotName],
                    activateWindow: false,
                    activateApp: false
                )
            }
            self.deskSyncHotkeyManager = hotkeyManager
            self.deskSyncCapsuleController = VibeDeskSyncCapsuleOverlayController()

            self.wakeNetworkObserver = VibeWakeNetworkObserver { [weak self] reason in
                self?.mainHostChannel?.invokeMethod(
                    "vibeSystemWakeOrNetworkChanged",
                    arguments: ["reason": reason]
                )
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.updateMenuBarLanguage(locale: Locale.preferredLanguages.first ?? "en")
        }

        RegisterGeneratedPlugins(registry: flutterViewController)

        FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
            if let subWindow = controller.view.window {
                self.applyVibeWindowBackground(subWindow)
            }
            // Register the plugin which you want access from other isolate.
            // DesktopLifecyclePlugin.register(with: controller.registrar(forPlugin: "DesktopLifecyclePlugin"))
            // Note: copy below from above RegisterGeneratedPlugins
            self.setMethodHandler(registrar: controller.registrar(forPlugin: "VibeRemotePlugin"))
            DesktopDropPlugin.register(with: controller.registrar(forPlugin: "DesktopDropPlugin"))
            DeviceInfoPlusMacosPlugin.register(with: controller.registrar(forPlugin: "DeviceInfoPlusMacosPlugin"))
            FilePickerPlugin.register(with: controller.registrar(forPlugin: "FilePickerPlugin"))
            FlutterCustomCursorPlugin.register(with: controller.registrar(forPlugin: "FlutterCustomCursorPlugin"))
            FPPPackageInfoPlusPlugin.register(with: controller.registrar(forPlugin: "FPPPackageInfoPlusPlugin"))
            PathProviderPlugin.register(with: controller.registrar(forPlugin: "PathProviderPlugin"))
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
        applyVibeWindowBackground(window, themeName: themeName)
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

    private func attachZeroCopyCloseObserverIfNeeded(
        window: NSWindow?,
        registry: FlutterTextureRegistry
    ) {
        assert(Thread.isMainThread, "attachZeroCopyCloseObserverIfNeeded must run on the main thread")
        guard let window = window else { return }
        if MainFlutterWindow.observedZeroCopyWindows.contains(window) {
            return
        }
        MainFlutterWindow.observedZeroCopyWindows.add(window)
        var observerToken: NSObjectProtocol?
        observerToken = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak registry, weak window] _ in
            if let token = observerToken {
                NotificationCenter.default.removeObserver(token)
                observerToken = nil
            }
            if let closingWindow = window {
                MainFlutterWindow.observedZeroCopyWindows.remove(closingWindow)
            }
            if let reg = registry {
                VibeZeroCopyTextureManager.shared.destroyAll(for: reg)
            }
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
        MainFlutterWindow.trafficLightAligners.object(forKey: window)?.apply()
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

    public func openWorkbenchWindow() {
        dispatchHostEvent("vibeTrayOpenWorkbench", arguments: nil, activateWindow: true)
    }

    private func enqueuePendingHostEvent(method: String, arguments: [String: Any]?) {
        if pendingHostEvents.count >= 16 {
            pendingHostEvents.removeFirst()
        }
        pendingHostEvents.append([
            "method": method,
            "arguments": arguments ?? [:],
        ])
    }

    private func dispatchHostEvent(
        _ method: String,
        arguments: [String: Any]?,
        activateWindow: Bool,
        activateApp: Bool = false
    ) {
        runOnMainThread { [weak self] in
            guard let self = self else { return }
            if activateWindow || activateApp {
                NSApp.activate(ignoringOtherApps: true)
            }
            if activateWindow {
                if self.isMiniaturized {
                    self.deminiaturize(nil)
                }
                self.makeKeyAndOrderFront(nil)
            }
            guard let channel = self.mainHostChannel else {
                self.enqueuePendingHostEvent(method: method, arguments: arguments)
                return
            }
            channel.invokeMethod(method, arguments: arguments) { [weak self] result in
                if let obj = result as? NSObject, obj === FlutterMethodNotImplemented {
                    self?.enqueuePendingHostEvent(method: method, arguments: arguments)
                }
            }
        }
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
                case "setMacOSTitleBarMetrics":
                    let args = call.arguments as? [String: Any]
                    let rawHeight = (args?["height"] as? NSNumber)?.doubleValue ?? 52.0
                    let rawLeftInset = (args?["leftInset"] as? NSNumber)?.doubleValue
                    guard rawHeight.isFinite, rawHeight >= 24.0, rawHeight <= 96.0 else {
                        result(false)
                        break
                    }
                    let resolvedLeftInset: CGFloat
                    if let rawLeftInset = rawLeftInset,
                       rawLeftInset.isFinite,
                       rawLeftInset >= 6.0,
                       rawLeftInset <= 40.0 {
                        resolvedLeftInset = CGFloat(rawLeftInset)
                    } else {
                        resolvedLeftInset = rawHeight <= 32.0 ? 10.0 : (rawHeight <= 44.0 ? 14.0 : 16.0)
                    }
                    self.runOnMainThread {
                        guard let window = registrar.view?.window else {
                            result(false)
                            return
                        }
                        self.configureTrafficLightAlignment(
                            for: window,
                            titleBarHeight: CGFloat(rawHeight),
                            leftInset: resolvedLeftInset
                        )
                        result(true)
                    }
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

                case "vibeConsumePendingHostEvents":
                    guard isMainWindow else {
                        result([])
                        break
                    }
                    self.runOnMainThread {
                        let events = self.pendingHostEvents
                        self.pendingHostEvents.removeAll()
                        result(events)
                    }

                case "vibeUpdateStatusBarMenu":
                    guard isMainWindow,
                          let payload = call.arguments as? [String: Any] else {
                        result(false)
                        break
                    }
                    self.runOnMainThread {
                        self.statusBarController?.update(payload: payload)
                        result(true)
                    }

                case "kvmUpdateStatusBar":
                    guard isMainWindow,
                          let payload = call.arguments as? [String: Any] else {
                        result(false)
                        break
                    }
                    self.runOnMainThread {
                        self.statusBarController?.updateKvm(payload: payload)
                        result(true)
                    }

                case "deskSyncUpdateStatusBar":
                    guard isMainWindow,
                          let payload = call.arguments as? [String: Any] else {
                        result(false)
                        break
                    }
                    self.runOnMainThread {
                        self.statusBarController?.updateDeskSync(payload: payload)
                        result(true)
                    }

                case "deskSyncUpdateHotkeys":
                    guard isMainWindow,
                          let payload = call.arguments as? [String: Any] else {
                        result(false)
                        break
                    }
                    self.runOnMainThread {
                        self.deskSyncHotkeyManager?.update(payload: payload)
                        result(true)
                    }

                case "deskSyncShowToastCapsule":
                    guard isMainWindow,
                          let payload = call.arguments as? [String: Any] else {
                        result(false)
                        break
                    }
                    self.runOnMainThread {
                        self.deskSyncCapsuleController?.show(payload: payload)
                        result(true)
                    }

                case "deskSyncOpenBundledShortcut":
                    guard isMainWindow else {
                        result(false)
                        break
                    }
                    let rawKind: String
                    if let args = call.arguments as? [String: Any],
                       let kind = args["kind"] as? String {
                        rawKind = kind
                    } else if let kind = call.arguments as? String {
                        rawKind = kind
                    } else {
                        rawKind = "on"
                    }
                    let fileBase = rawKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "off"
                        ? "VibeRemote Focus Off"
                        : "VibeRemote Focus On"
                    self.runOnMainThread {
                        var candidateUrl = Bundle.main.url(
                            forResource: fileBase,
                            withExtension: "shortcut",
                            subdirectory: "shortcuts"
                        )
                        if candidateUrl == nil,
                           let fallbackUrl = Bundle.main.resourceURL?
                               .appendingPathComponent("shortcuts", isDirectory: true)
                               .appendingPathComponent("\(fileBase).shortcut"),
                           FileManager.default.fileExists(atPath: fallbackUrl.path) {
                            candidateUrl = fallbackUrl
                        }
                        guard let url = candidateUrl else {
                            result(false)
                            return
                        }
                        result(NSWorkspace.shared.open(url))
                    }

                case "kvmShowEdgeGlow":
                    guard isMainWindow,
                          let payload = call.arguments as? [String: Any] else {
                        result(false)
                        break
                    }
                    self.runOnMainThread {
                        self.kvmEdgeOverlayController?.showEdgeGlow(payload: payload)
                        result(true)
                    }

                case "kvmHideEdgeGlow":
                    guard isMainWindow else {
                        result(false)
                        break
                    }
                    let payload = (call.arguments as? [String: Any]) ?? [:]
                    self.runOnMainThread {
                        self.kvmEdgeOverlayController?.hideEdgeGlow(payload: payload)
                        result(true)
                    }

                case "kvmUpdateDragProgress":
                    guard isMainWindow,
                          let payload = call.arguments as? [String: Any] else {
                        result(false)
                        break
                    }
                    self.runOnMainThread {
                        self.kvmDragProgressOverlayController?.update(payload: payload)
                        result(true)
                    }

                case "kvmHideDragProgress":
                    guard isMainWindow else {
                        result(false)
                        break
                    }
                    self.runOnMainThread {
                        self.kvmDragProgressOverlayController?.hide()
                        result(true)
                    }

                case "kvmTriggerLocalDragSession":
                    guard isMainWindow,
                          let payload = call.arguments as? [String: Any],
                          let rawDragId = payload["dragId"] as? String else {
                        result(false)
                        break
                    }
                    let dragId = rawDragId.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !dragId.isEmpty,
                          let xNum = payload["x"] as? NSNumber,
                          let yNum = payload["y"] as? NSNumber,
                          let rawPaths = payload["paths"] as? [String] else {
                        result(false)
                        break
                    }
                    let x = xNum.doubleValue
                    let y = yNum.doubleValue
                    let paths = rawPaths.filter { !$0.isEmpty }
                    guard x.isFinite && y.isFinite,
                          !paths.isEmpty,
                          let pathsData = try? JSONSerialization.data(
                              withJSONObject: paths,
                              options: []
                          ),
                          let pathsJson = String(data: pathsData, encoding: .utf8) else {
                        result(false)
                        break
                    }
                    let synthesizeMouseDown = (payload["synthesizeMouseDown"] as? Bool) ?? false
                    typealias StartDragFn = @convention(c) (
                        UnsafePointer<CChar>?,
                        Double,
                        Double,
                        UnsafePointer<CChar>?,
                        Bool
                    ) -> Bool
                    self.runOnMainThread {
                        guard let sym = dlsym(
                            UnsafeMutableRawPointer(bitPattern: -2),
                            "vibe_macos_kvm_drag_start_session"
                        ) else {
                            NSLog("[VibeRemote] vibe_macos_kvm_drag_start_session symbol not found")
                            result(false)
                            return
                        }
                        let startFn = unsafeBitCast(sym, to: StartDragFn.self)
                        let started = dragId.withCString { dragIdPtr in
                            pathsJson.withCString { pathsPtr in
                                startFn(dragIdPtr, x, y, pathsPtr, synthesizeMouseDown)
                            }
                        }
                        result(started)
                    }

                case "kvmCancelLocalDragSession":
                    guard isMainWindow else {
                        result(false)
                        break
                    }
                    let dragId = ((call.arguments as? [String: Any])?["dragId"] as? String)
                        ?? (call.arguments as? String)
                        ?? ""
                    typealias CancelDragFn = @convention(c) (UnsafePointer<CChar>?) -> Void
                    self.runOnMainThread {
                        guard let sym = dlsym(
                            UnsafeMutableRawPointer(bitPattern: -2),
                            "vibe_macos_kvm_drag_cancel_session"
                        ) else {
                            NSLog("[VibeRemote] vibe_macos_kvm_drag_cancel_session symbol not found")
                            result(false)
                            return
                        }
                        let cancelFn = unsafeBitCast(sym, to: CancelDragFn.self)
                        dragId.withCString { dragIdPtr in
                            cancelFn(dragIdPtr)
                        }
                        result(true)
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

                case "vibeCreateZeroCopyTexture":
                    self.runOnMainThread {
                        self.attachZeroCopyCloseObserverIfNeeded(
                            window: registrar.view?.window,
                            registry: registrar.textures
                        )
                        guard let created = VibeZeroCopyTextureManager.shared.createTexture(
                            registry: registrar.textures
                        ) else {
                            result(nil)
                            return
                        }
                        result([
                            "textureId": created.textureId,
                            "outputPtr": Int64(bitPattern: created.handleId),
                        ])
                    }

                case "vibeDestroyZeroCopyTexture":
                    let args = call.arguments as? [String: Any]
                    let textureId = (args?["textureId"] as? NSNumber)?.int64Value ?? -1
                    let outputPtr = (args?["outputPtr"] as? NSNumber)?.int64Value ?? 0
                    self.runOnMainThread {
                        VibeZeroCopyTextureManager.shared.destroyTexture(
                            handleId: UInt64(bitPattern: outputPtr),
                            textureId: textureId,
                            registry: registrar.textures
                        )
                        result(true)
                    }

                case "vibeCreateMetalCanvas":
                    self.runOnMainThread {
                        guard let handleId = VibeMetalCanvasManager.shared.createCanvas(
                            registrar: registrar
                        ) else {
                            result(nil)
                            return
                        }
                        result([
                            "outputPtr": Int64(bitPattern: handleId),
                        ])
                    }

                case "vibeUpdateMetalCanvasLayout":
                    let args = call.arguments as? [String: Any]
                    self.runOnMainThread {
                        result(VibeMetalCanvasManager.shared.updateLayout(arguments: args))
                    }

                case "vibeSetMetalCanvasShaderOptions":
                    let args = call.arguments as? [String: Any]
                    self.runOnMainThread {
                        result(VibeMetalCanvasManager.shared.setShaderOptions(arguments: args))
                    }

                case "vibeDestroyMetalCanvas":
                    let args = call.arguments as? [String: Any]
                    self.runOnMainThread {
                        result(VibeMetalCanvasManager.shared.destroyCanvas(arguments: args))
                    }

                case "vibeReadDesktopWallpaperCover":
                    let args = call.arguments as? [String: Any]
                    VibeMacCoverProvider.shared.readDesktopWallpaperCover(arguments: args) { payload in
                        result(payload)
                    }

                default:
                    result(FlutterMethodNotImplemented)
                }
        })
    }
}

import Flutter
import Foundation
import Network
import UIKit

/// Observes primary iOS network path switches (`NWPathMonitor`) and foreground
/// wake transitions (`UIApplication.willEnterForegroundNotification`) and emits
/// debounced structured events over `EventChannel("viberemote/ios_events")`.
///
/// Mirrors macOS `VibeWakeNetworkObserver` by tracking only the highest-priority
/// primary interface (`path.availableInterfaces.first`) with a 400ms debounce so
/// secondary VPN/USB interface churn never tears down healthy remote sessions.
final class VibeIosNetworkMonitor: NSObject, FlutterStreamHandler {
  private let stateLock = NSLock()
  private let monitorQueue = DispatchQueue(
    label: "com.viberemote.ios.nwpathmonitor",
    qos: .utility
  )
  private var monitor: NWPathMonitor?
  private var foregroundObserver: NSObjectProtocol?
  private var backgroundObserver: NSObjectProtocol?
  private var eventSink: FlutterEventSink?
  private var backgroundEnteredAt: Date?
  private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid

  private var hasInitialPath = false
  private var lastSatisfied = false
  private var lastSignature = ""
  private var lastInterfaceType = "none"

  private var debounceWorkItem: DispatchWorkItem?
  private var pendingReason: String?
  private var pendingSatisfied = true
  private var pendingInterfaceType = "none"
  private var pendingBackgroundDurationMs = 0

  deinit {
    stop()
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    stop()
    stateLock.lock()
    eventSink = events
    stateLock.unlock()
    start()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stop()
    return nil
  }

  private func start() {
    let bgObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.stateLock.lock()
      self.backgroundEnteredAt = Date()
      self.stateLock.unlock()
      // Request a standard iOS short background execution window (~25-30s) so
      // brief app switches (e.g. copying text/screenshots in Safari/WeChat)
      // keep active remote sockets alive without disconnecting on return.
      self.beginShortBackgroundKeepAlive()
    }

    let fgObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.willEnterForegroundNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.endBackgroundTaskIfNeeded()
      self.stateLock.lock()
      let satisfied = self.hasInitialPath ? self.lastSatisfied : true
      let ifaceType = self.lastInterfaceType
      let durationMs: Int
      if let enteredAt = self.backgroundEnteredAt {
        durationMs = max(0, Int(Date().timeIntervalSince(enteredAt) * 1000.0))
      } else {
        durationMs = 0
      }
      self.backgroundEnteredAt = nil
      self.stateLock.unlock()
      self.scheduleEmit(
        reason: "wake",
        satisfied: satisfied,
        interfaceType: ifaceType,
        backgroundDurationMs: durationMs
      )
    }

    let pathMonitor = NWPathMonitor()
    pathMonitor.pathUpdateHandler = { [weak self] path in
      guard let self = self else { return }
      let satisfied = path.status == .satisfied
      let primary = path.availableInterfaces.first
      let ifaceType = Self.interfaceTypeName(primary?.type)
      let primaryIface = primary.map { "\(ifaceType):\($0.name)" } ?? "none"
      let signature = "\(primaryIface)|exp:\(path.isExpensive)|con:\(path.isConstrained)"

      self.stateLock.lock()
      if !self.hasInitialPath {
        self.hasInitialPath = true
        self.lastSatisfied = satisfied
        self.lastSignature = signature
        self.lastInterfaceType = ifaceType
        self.stateLock.unlock()
        return
      }

      let recoveredFromDrop = !self.lastSatisfied && satisfied
      let interfaceChanged = satisfied && signature != self.lastSignature
      self.lastSatisfied = satisfied
      self.lastSignature = signature
      self.lastInterfaceType = ifaceType
      self.stateLock.unlock()

      if recoveredFromDrop || interfaceChanged {
        self.scheduleEmit(
          reason: "network",
          satisfied: satisfied,
          interfaceType: ifaceType,
          backgroundDurationMs: 0
        )
      }
    }

    stateLock.lock()
    backgroundObserver = bgObserver
    foregroundObserver = fgObserver
    monitor = pathMonitor
    stateLock.unlock()
    pathMonitor.start(queue: monitorQueue)
  }

  private func stop() {
    endBackgroundTaskIfNeeded()

    stateLock.lock()
    let bgObserver = backgroundObserver
    backgroundObserver = nil
    let fgObserver = foregroundObserver
    foregroundObserver = nil
    let activeMonitor = monitor
    monitor = nil
    let workItem = debounceWorkItem
    debounceWorkItem = nil
    pendingReason = nil
    pendingBackgroundDurationMs = 0
    backgroundEnteredAt = nil
    hasInitialPath = false
    lastSatisfied = false
    lastSignature = ""
    lastInterfaceType = "none"
    eventSink = nil
    stateLock.unlock()

    if let bgObserver = bgObserver {
      NotificationCenter.default.removeObserver(bgObserver)
    }
    if let fgObserver = fgObserver {
      NotificationCenter.default.removeObserver(fgObserver)
    }
    workItem?.cancel()
    activeMonitor?.cancel()
  }

  private func beginShortBackgroundKeepAlive() {
    let startTask = { [weak self] in
      guard let self = self else { return }
      self.endBackgroundTaskOnMain()
      var taskId: UIBackgroundTaskIdentifier = .invalid
      taskId = UIApplication.shared.beginBackgroundTask(
        withName: "com.viberemote.ios.shortBackgroundKeepAlive"
      ) { [weak self] in
        self?.endBackgroundTaskIfNeeded()
      }
      self.stateLock.lock()
      self.backgroundTaskId = taskId
      self.stateLock.unlock()
    }
    if Thread.isMainThread {
      startTask()
    } else {
      DispatchQueue.main.async(execute: startTask)
    }
  }

  private func endBackgroundTaskIfNeeded() {
    if Thread.isMainThread {
      endBackgroundTaskOnMain()
    } else {
      DispatchQueue.main.async { [weak self] in
        self?.endBackgroundTaskOnMain()
      }
    }
  }

  private func endBackgroundTaskOnMain() {
    stateLock.lock()
    let taskId = backgroundTaskId
    backgroundTaskId = .invalid
    stateLock.unlock()
    if taskId != .invalid {
      UIApplication.shared.endBackgroundTask(taskId)
    }
  }

  private func scheduleEmit(
    reason: String,
    satisfied: Bool,
    interfaceType: String,
    backgroundDurationMs: Int
  ) {
    stateLock.lock()
    // Preserve genuine primary-interface "network" changes over routine
    // foreground "wake" when both arrive inside the 400ms debounce window.
    if pendingReason != "network" {
      pendingReason = reason
    }
    pendingSatisfied = satisfied
    pendingInterfaceType = interfaceType
    if backgroundDurationMs > pendingBackgroundDurationMs {
      pendingBackgroundDurationMs = backgroundDurationMs
    }

    debounceWorkItem?.cancel()
    let workItem = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      self.stateLock.lock()
      let emitReason = self.pendingReason ?? reason
      let emitSatisfied = self.pendingSatisfied
      let emitInterfaceType = self.pendingInterfaceType
      let emitBgDurationMs = self.pendingBackgroundDurationMs
      let sink = self.eventSink
      self.pendingReason = nil
      self.pendingBackgroundDurationMs = 0
      self.debounceWorkItem = nil
      self.stateLock.unlock()

      guard let sink = sink else { return }
      DispatchQueue.main.async {
        sink([
          "type": "networkPathChanged",
          "reason": emitReason,
          "satisfied": emitSatisfied,
          "interfaceType": emitInterfaceType,
          "backgroundDurationMs": emitBgDurationMs,
        ])
      }
    }
    debounceWorkItem = workItem
    stateLock.unlock()
    monitorQueue.asyncAfter(deadline: .now() + .milliseconds(400), execute: workItem)
  }

  private static func interfaceTypeName(_ type: NWInterface.InterfaceType?) -> String {
    guard let type = type else {
      return "none"
    }
    switch type {
    case .wifi:
      return "wifi"
    case .cellular:
      return "cellular"
    case .wiredEthernet:
      return "wired"
    case .loopback, .other:
      return "other"
    @unknown default:
      return "other"
    }
  }
}

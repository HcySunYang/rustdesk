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
  private var eventSink: FlutterEventSink?

  private var hasInitialPath = false
  private var lastSatisfied = false
  private var lastSignature = ""
  private var lastInterfaceType = "none"

  private var debounceWorkItem: DispatchWorkItem?
  private var pendingReason: String?
  private var pendingSatisfied = true
  private var pendingInterfaceType = "none"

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
    let observer = NotificationCenter.default.addObserver(
      forName: UIApplication.willEnterForegroundNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.stateLock.lock()
      let satisfied = self.hasInitialPath ? self.lastSatisfied : true
      let ifaceType = self.lastInterfaceType
      self.stateLock.unlock()
      self.scheduleEmit(
        reason: "wake",
        satisfied: satisfied,
        interfaceType: ifaceType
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
          interfaceType: ifaceType
        )
      }
    }

    stateLock.lock()
    foregroundObserver = observer
    monitor = pathMonitor
    stateLock.unlock()
    pathMonitor.start(queue: monitorQueue)
  }

  private func stop() {
    stateLock.lock()
    let observer = foregroundObserver
    foregroundObserver = nil
    let activeMonitor = monitor
    monitor = nil
    let workItem = debounceWorkItem
    debounceWorkItem = nil
    pendingReason = nil
    hasInitialPath = false
    lastSatisfied = false
    lastSignature = ""
    lastInterfaceType = "none"
    eventSink = nil
    stateLock.unlock()

    if let observer = observer {
      NotificationCenter.default.removeObserver(observer)
    }
    workItem?.cancel()
    activeMonitor?.cancel()
  }

  private func scheduleEmit(
    reason: String,
    satisfied: Bool,
    interfaceType: String
  ) {
    stateLock.lock()
    // Preserve explicit "wake" over "network" if both arrive within the 400ms window.
    if pendingReason != "wake" {
      pendingReason = reason
    }
    pendingSatisfied = satisfied
    pendingInterfaceType = interfaceType

    debounceWorkItem?.cancel()
    let workItem = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      self.stateLock.lock()
      let emitReason = self.pendingReason ?? reason
      let emitSatisfied = self.pendingSatisfied
      let emitInterfaceType = self.pendingInterfaceType
      let sink = self.eventSink
      self.pendingReason = nil
      self.debounceWorkItem = nil
      self.stateLock.unlock()

      guard let sink = sink else { return }
      DispatchQueue.main.async {
        sink([
          "type": "networkPathChanged",
          "reason": emitReason,
          "satisfied": emitSatisfied,
          "interfaceType": emitInterfaceType,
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

import Flutter
import Foundation
import GameController

/// Observes external hardware keyboards (`GCKeyboard`, e.g. iPad Magic Keyboard
/// or Bluetooth keyboards) and external pointing devices (`GCMouse`, e.g. Magic
/// Trackpad / Bluetooth mice) and emits deduplicated state snapshots over
/// `EventChannel("viberemote/ios_events")`.
///
/// Paired with `UIApplicationSupportsIndirectInputEvents = true` in `Info.plist`,
/// this lets Flutter automatically enter external peripheral passthrough mode
/// without conflicting screen-touch interception.
final class VibeIosInputObserver: NSObject, FlutterStreamHandler {
  private let stateLock = NSLock()
  private var observers: [NSObjectProtocol] = []
  private var eventSink: FlutterEventSink?
  private var lastHasKeyboard: Bool?
  private var lastHasMouse: Bool?
  private var lastKeyboardName: String = ""
  private var lastMouseName: String = ""

  deinit {
    stop()
  }

  /// Returns a snapshot of currently connected external hardware input devices.
  /// Safe to call from any thread (reads `GCKeyboard` / `GCMouse` on main or
  /// synchronously on main queue).
  func currentStateDictionary() -> [String: Any] {
    let keyboard = GCKeyboard.coalesced
    let mice = GCMouse.mice()
    let hasKeyboard = keyboard != nil
    let hasMouse = !mice.isEmpty
    let keyboardName = Self.sanitizeVendorName(keyboard?.vendorName)
    let mouseName = Self.sanitizeVendorName(mice.first?.vendorName)
    return [
      "type": "inputPeripheralsChanged",
      "hasExternalKeyboard": hasKeyboard,
      "hasExternalMouse": hasMouse,
      "keyboardName": keyboardName,
      "mouseName": mouseName,
    ]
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
    emitCurrentState(force: true)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stop()
    return nil
  }

  private func start() {
    let names: [NSNotification.Name] = [
      .GCKeyboardDidConnect,
      .GCKeyboardDidDisconnect,
      .GCMouseDidConnect,
      .GCMouseDidDisconnect,
    ]
    let registered = names.map { name in
      NotificationCenter.default.addObserver(
        forName: name,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.emitCurrentState(force: false)
      }
    }
    stateLock.lock()
    observers = registered
    stateLock.unlock()
  }

  private func stop() {
    stateLock.lock()
    let currentObservers = observers
    observers = []
    eventSink = nil
    lastHasKeyboard = nil
    lastHasMouse = nil
    lastKeyboardName = ""
    lastMouseName = ""
    stateLock.unlock()

    for observer in currentObservers {
      NotificationCenter.default.removeObserver(observer)
    }
  }

  private func emitCurrentState(force: Bool) {
    let emitBlock = { [weak self] in
      guard let self = self else { return }
      let payload = self.currentStateDictionary()
      let hasKeyboard = (payload["hasExternalKeyboard"] as? Bool) ?? false
      let hasMouse = (payload["hasExternalMouse"] as? Bool) ?? false
      let keyboardName = (payload["keyboardName"] as? String) ?? ""
      let mouseName = (payload["mouseName"] as? String) ?? ""

      self.stateLock.lock()
      let sink = self.eventSink
      let unchanged = !force &&
        self.lastHasKeyboard == hasKeyboard &&
        self.lastHasMouse == hasMouse &&
        self.lastKeyboardName == keyboardName &&
        self.lastMouseName == mouseName
      if !unchanged {
        self.lastHasKeyboard = hasKeyboard
        self.lastHasMouse = hasMouse
        self.lastKeyboardName = keyboardName
        self.lastMouseName = mouseName
      }
      self.stateLock.unlock()

      if !unchanged, let sink = sink {
        sink(payload)
      }
    }

    if Thread.isMainThread {
      emitBlock()
    } else {
      DispatchQueue.main.async(execute: emitBlock)
    }
  }

  private static func sanitizeVendorName(_ raw: String?) -> String {
    guard let raw = raw else { return "" }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.count <= 48 {
      return trimmed
    }
    return String(trimmed.prefix(48))
  }
}

/// Multiplexes multiple native iOS `FlutterStreamHandler` producers (such as
/// `VibeIosNetworkMonitor` and `VibeIosInputObserver`) onto the single shared
/// `EventChannel("viberemote/ios_events")`.
final class VibeIosEventsMultiplexer: NSObject, FlutterStreamHandler {
  private let handlers: [FlutterStreamHandler]

  init(handlers: [FlutterStreamHandler]) {
    self.handlers = handlers
    super.init()
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    for handler in handlers {
      if let err = handler.onListen(withArguments: arguments, eventSink: events) {
        return err
      }
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    var firstError: FlutterError?
    for handler in handlers {
      if let err = handler.onCancel(withArguments: arguments), firstError == nil {
        firstError = err
      }
    }
    return firstError
  }
}

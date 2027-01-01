import CryptoKit
import Flutter
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Native iOS clipboard bridge supporting:
/// 1. Zero-prompt metadata probing (`vibeIosPeekClipboard`) via `changeCount` /
///    `hasStrings` / `hasImages` / `hasURLs` without touching clipboard values.
/// 2. Controlled foreground reading (`vibeIosReadClipboard`) with Text -> raw PNG
///    (before UIImage re-encoding) -> URL fallback, size caps (4 MiB text / 12 MiB
///    PNG), SHA-256 digest, and single-shot permission-denial detection (`denied`)
///    to prevent duplicate iOS 16+ paste prompts.
/// 3. Loop-safe local-only writing (`vibeIosWriteClipboard`) that records
///    `lastRemoteWriteChangeCount` and SHA-256 digest while suppressing self-echoes.
/// 4. Foreground-only `UIPasteboard.changedNotification` metadata streaming over
///    `EventChannel("viberemote/ios_events")` (never reads clipboard values).
///
/// SECURITY: Never log clipboard plaintext, URLs, Base64 payloads, or raw bytes.
final class VibeIosClipboardBridge: NSObject, FlutterStreamHandler {
  private static let maxTextBytes = 4 * 1024 * 1024
  private static let maxPngBytes = 12 * 1024 * 1024
  private static let maxPngBase64Bytes = 16 * 1024 * 1024
  private static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  private let stateLock = NSLock()
  private var eventSink: FlutterEventSink?
  private var pasteboardObserver: NSObjectProtocol?
  private var isPerformingRemoteWrite = false
  private var lastRemoteWriteChangeCount: Int?
  private var lastRemoteWriteDigest: String?
  private var lastEmittedChangeCount: Int?

  deinit {
    stop()
  }

  // MARK: - MethodChannel APIs (must be invoked on main queue)

  /// Zero-prompt metadata probe. Strictly avoids `.string`, `.image`, `.url`,
  /// `.items`, and `data(forPasteboardType:)` so iOS 16+ never displays a paste
  /// permission prompt.
  func peekClipboard() -> [String: Any] {
    let pasteboard = UIPasteboard.general
    let changeCount = pasteboard.changeCount
    let hasStrings = pasteboard.hasStrings
    let hasImages = pasteboard.hasImages
    let hasURLs = pasteboard.hasURLs
    let hasContent = hasStrings || hasImages || hasURLs
    let isActive = UIApplication.shared.applicationState == .active

    stateLock.lock()
    let isRemoteWrite = (lastRemoteWriteChangeCount == changeCount)
    stateLock.unlock()

    return [
      "changeCount": changeCount,
      "hasStrings": hasStrings,
      "hasImages": hasImages,
      "hasURLs": hasURLs,
      "hasContent": hasContent,
      "isActive": isActive,
      "isRemoteWrite": isRemoteWrite,
    ]
  }

  /// Controlled foreground read with exact `status` classification:
  /// `ok | empty | denied | too_large | inactive`.
  func readClipboard(completion: @escaping ([String: Any]) -> Void) {
    let pasteboard = UIPasteboard.general
    let changeCount = pasteboard.changeCount

    guard UIApplication.shared.applicationState == .active else {
      completion([
        "status": "inactive",
        "changeCount": changeCount,
      ])
      return
    }

    let hasStrings = pasteboard.hasStrings
    let hasImages = pasteboard.hasImages
    let hasURLs = pasteboard.hasURLs

    guard hasStrings || hasImages || hasURLs else {
      completion([
        "status": "empty",
        "changeCount": changeCount,
      ])
      return
    }

    var sawPermissionGranted = false

    // Priority 1: Plain text
    if hasStrings {
      if let text = pasteboard.string {
        sawPermissionGranted = true
        if !text.isEmpty {
          let utf8Data = Data(text.utf8)
          if utf8Data.count > Self.maxTextBytes {
            completion([
              "status": "too_large",
              "format": "text",
              "byteLength": utf8Data.count,
              "changeCount": changeCount,
            ])
            return
          }
          let digest = Self.sha256Hex(utf8Data)
          completion([
            "status": "ok",
            "format": "text",
            "text": text,
            "digest": digest,
            "byteLength": utf8Data.count,
            "changeCount": changeCount,
          ])
          return
        }
      } else {
        // `hasStrings` was true yet reading `.string` returned nil -> stop
        // immediately so we never trigger a second iOS 16+ permission prompt.
        completion([
          "status": "denied",
          "changeCount": changeCount,
        ])
        return
      }
    }

    // Priority 2: Image (prefer raw UTType.png bytes before UIImage re-encoding)
    if hasImages {
      let pngTypeId = UTType.png.identifier
      if pasteboard.contains(pasteboardTypes: [pngTypeId]) {
        if let rawPng = pasteboard.data(forPasteboardType: pngTypeId) {
          sawPermissionGranted = true
          if !rawPng.isEmpty && Self.hasValidPngMagic(rawPng) {
            if rawPng.count > Self.maxPngBytes {
              completion([
                "status": "too_large",
                "format": "png",
                "byteLength": rawPng.count,
                "changeCount": changeCount,
              ])
              return
            }
            DispatchQueue.global(qos: .userInitiated).async {
              let digest = Self.sha256Hex(rawPng)
              let base64 = rawPng.base64EncodedString()
              DispatchQueue.main.async {
                completion([
                  "status": "ok",
                  "format": "png",
                  "base64": base64,
                  "digest": digest,
                  "byteLength": rawPng.count,
                  "changeCount": changeCount,
                ])
              }
            }
            return
          }
          // Raw PNG item was present (permission granted) but empty or not valid
          // PNG bytes; fall through to UIImage conversion below.
        } else if !sawPermissionGranted {
          completion([
            "status": "denied",
            "changeCount": changeCount,
          ])
          return
        }
      }

      if let image = pasteboard.image {
        sawPermissionGranted = true
        DispatchQueue.global(qos: .userInitiated).async {
          guard let pngData = image.pngData(),
                !pngData.isEmpty,
                Self.hasValidPngMagic(pngData) else {
            DispatchQueue.main.async {
              completion([
                "status": "empty",
                "changeCount": changeCount,
              ])
            }
            return
          }
          if pngData.count > Self.maxPngBytes {
            DispatchQueue.main.async {
              completion([
                "status": "too_large",
                "format": "png",
                "byteLength": pngData.count,
                "changeCount": changeCount,
              ])
            }
            return
          }
          let digest = Self.sha256Hex(pngData)
          let base64 = pngData.base64EncodedString()
          DispatchQueue.main.async {
            completion([
              "status": "ok",
              "format": "png",
              "base64": base64,
              "digest": digest,
              "byteLength": pngData.count,
              "changeCount": changeCount,
            ])
          }
        }
        return
      } else if !sawPermissionGranted {
        completion([
          "status": "denied",
          "changeCount": changeCount,
        ])
        return
      }
    }

    // Priority 3: URL fallback
    if hasURLs {
      if let url = pasteboard.url {
        sawPermissionGranted = true
        let urlString = url.absoluteString
        if !urlString.isEmpty {
          let utf8Data = Data(urlString.utf8)
          if utf8Data.count > Self.maxTextBytes {
            completion([
              "status": "too_large",
              "format": "text",
              "byteLength": utf8Data.count,
              "changeCount": changeCount,
            ])
            return
          }
          let digest = Self.sha256Hex(utf8Data)
          completion([
            "status": "ok",
            "format": "text",
            "text": urlString,
            "digest": digest,
            "byteLength": utf8Data.count,
            "changeCount": changeCount,
          ])
          return
        }
      } else if !sawPermissionGranted {
        completion([
          "status": "denied",
          "changeCount": changeCount,
        ])
        return
      }
    }

    completion([
      "status": sawPermissionGranted ? "empty" : "denied",
      "changeCount": changeCount,
    ])
  }

  /// Writes remote Mac clipboard payload locally using `.localOnly: true` and
  /// records `lastRemoteWriteChangeCount` + SHA-256 digest to prevent echo loops.
  func writeClipboard(
    arguments: [String: Any]?,
    completion: @escaping ([String: Any]) -> Void
  ) {
    guard UIApplication.shared.applicationState == .active else {
      completion([
        "ok": false,
        "reason": "inactive",
      ])
      return
    }

    guard let args = arguments,
          let format = args["format"] as? String else {
      completion([
        "ok": false,
        "reason": "invalid_format",
      ])
      return
    }

    switch format {
    case "text":
      guard let text = args["text"] as? String, !text.isEmpty else {
        completion([
          "ok": false,
          "reason": "empty",
        ])
        return
      }
      let utf8Data = Data(text.utf8)
      if utf8Data.count > Self.maxTextBytes {
        completion([
          "ok": false,
          "reason": "too_large",
        ])
        return
      }
      let digest = Self.sha256Hex(utf8Data)
      let newChangeCount = performLocalOnlyWrite(
        item: [UTType.utf8PlainText.identifier: text],
        digest: digest
      )
      completion([
        "ok": true,
        "changeCount": newChangeCount,
        "digest": digest,
      ])

    case "png":
      guard let rawBase64 = args["base64"] as? String else {
        completion([
          "ok": false,
          "reason": "empty",
        ])
        return
      }
      let trimmed = rawBase64.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        completion([
          "ok": false,
          "reason": "empty",
        ])
        return
      }
      if trimmed.utf8.count > Self.maxPngBase64Bytes {
        completion([
          "ok": false,
          "reason": "too_large",
        ])
        return
      }

      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        guard let pngData = Data(base64Encoded: trimmed), !pngData.isEmpty else {
          DispatchQueue.main.async {
            completion([
              "ok": false,
              "reason": "invalid_payload",
            ])
          }
          return
        }
        if pngData.count > Self.maxPngBytes {
          DispatchQueue.main.async {
            completion([
              "ok": false,
              "reason": "too_large",
            ])
          }
          return
        }
        guard Self.hasValidPngMagic(pngData) else {
          DispatchQueue.main.async {
            completion([
              "ok": false,
              "reason": "invalid_png",
            ])
          }
          return
        }
        let digest = Self.sha256Hex(pngData)
        DispatchQueue.main.async {
          guard let self = self else {
            completion([
              "ok": false,
              "reason": "not_ready",
            ])
            return
          }
          guard UIApplication.shared.applicationState == .active else {
            completion([
              "ok": false,
              "reason": "inactive",
            ])
            return
          }
          let newChangeCount = self.performLocalOnlyWrite(
            item: [UTType.png.identifier: pngData],
            digest: digest
          )
          completion([
            "ok": true,
            "changeCount": newChangeCount,
            "digest": digest,
          ])
        }
      }

    default:
      completion([
        "ok": false,
        "reason": "invalid_format",
      ])
    }
  }

  // MARK: - FlutterStreamHandler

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

  // MARK: - Private helpers

  private func start() {
    let observer = NotificationCenter.default.addObserver(
      forName: UIPasteboard.changedNotification,
      object: UIPasteboard.general,
      queue: .main
    ) { [weak self] _ in
      self?.handlePasteboardChangedNotification()
    }
    stateLock.lock()
    pasteboardObserver = observer
    stateLock.unlock()
  }

  private func stop() {
    stateLock.lock()
    let observer = pasteboardObserver
    pasteboardObserver = nil
    eventSink = nil
    lastEmittedChangeCount = nil
    stateLock.unlock()

    if let observer = observer {
      NotificationCenter.default.removeObserver(observer)
    }
  }

  /// Strictly zero-prompt metadata notification handler (foreground `.active` only).
  /// Never reads `.string`, `.image`, `.url`, `.items`, or pasteboard item data.
  private func handlePasteboardChangedNotification() {
    guard UIApplication.shared.applicationState == .active else {
      return
    }

    let pasteboard = UIPasteboard.general
    let changeCount = pasteboard.changeCount
    let hasStrings = pasteboard.hasStrings
    let hasImages = pasteboard.hasImages
    let hasURLs = pasteboard.hasURLs
    let hasContent = hasStrings || hasImages || hasURLs

    stateLock.lock()
    let suppressed = isPerformingRemoteWrite
      || lastRemoteWriteChangeCount == changeCount
      || lastEmittedChangeCount == changeCount
    let sink = suppressed ? nil : eventSink
    if !suppressed && sink != nil {
      lastEmittedChangeCount = changeCount
    }
    stateLock.unlock()

    guard let sink = sink else {
      return
    }
    sink([
      "type": "clipboardChanged",
      "changeCount": changeCount,
      "hasStrings": hasStrings,
      "hasImages": hasImages,
      "hasURLs": hasURLs,
      "hasContent": hasContent,
      "isActive": true,
      "isRemoteWrite": false,
    ])
  }

  private func performLocalOnlyWrite(item: [String: Any], digest: String) -> Int {
    stateLock.lock()
    isPerformingRemoteWrite = true
    stateLock.unlock()

    let pasteboard = UIPasteboard.general
    pasteboard.setItems([item], options: [.localOnly: true])
    let newChangeCount = pasteboard.changeCount

    stateLock.lock()
    lastRemoteWriteChangeCount = newChangeCount
    lastRemoteWriteDigest = digest
    lastEmittedChangeCount = newChangeCount
    isPerformingRemoteWrite = false
    stateLock.unlock()

    return newChangeCount
  }

  private static func hasValidPngMagic(_ data: Data) -> Bool {
    guard data.count >= pngMagic.count else {
      return false
    }
    return data.prefix(pngMagic.count).elementsEqual(pngMagic)
  }

  private static func sha256Hex(_ data: Data) -> String {
    let digest = SHA256.hash(data: data)
    return digest.map { String(format: "%02x", $0) }.joined()
  }
}

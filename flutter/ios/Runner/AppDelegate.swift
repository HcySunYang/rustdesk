import UIKit
import Flutter
import AVFoundation

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var iosHostChannel: FlutterMethodChannel?
  private var iosEventsChannel: FlutterEventChannel?
  private var iosNetworkMonitor: VibeIosNetworkMonitor?
  private var iosInputObserver: VibeIosInputObserver?
  private var iosPipController: VibeIosPipController?
  private var iosEventsMultiplexer: VibeIosEventsMultiplexer?
  private var pendingLaunchUrl: String?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    do {
      // Mix remote audio with other apps while still respecting silent mode.
      try AVAudioSession.sharedInstance().setCategory(.ambient)
    } catch {
      NSLog("Failed to configure audio mixing: %@", error.localizedDescription)
    }
    dummyMethodToEnforceBundling();
    VibeIosMetalCanvasManager.shared.ensureCallbackRegistered()
    let handled = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    if !handled, let launchURL = launchOptions?[.url] as? URL {
      // Security: fallback only when plugins did not consume the URL;
      // never log raw activate URLs or sensitive query parameters.
      pendingLaunchUrl = launchURL.absoluteString
    }
    return handled
  }

  // With the UIScene life cycle, the FlutterViewController only exists once the scene
  // connects, and FlutterAppDelegate reaches its engine through `window`. A launch URL
  // also arrives with the scene instead of in launchOptions, so forward it to plugins here.
  func sceneWillConnect(window: UIWindow?, launchURL: URL?) {
    self.window = window
    GeneratedPluginRegistrant.register(with: self)
    registerIosHostChannelIfNeeded(window: window)
    var launchOptions: [UIApplication.LaunchOptionsKey: Any] = [:]
    if let launchURL = launchURL {
      launchOptions[.url] = launchURL
    }
    let handled = super.application(UIApplication.shared, didFinishLaunchingWithOptions: launchOptions)
    if !handled, let launchURL = launchURL {
      // Security: store in memory only as fallback when uni_links did not consume it;
      // never log raw URLs / codes / tokens.
      pendingLaunchUrl = launchURL.absoluteString
    }
  }

  @discardableResult
  func handleSceneOpenURL(_ url: URL) -> Bool {
    let handled = super.application(UIApplication.shared, open: url, options: [:])
    if handled {
      return true
    }
    let urlString = url.absoluteString
    if let channel = iosHostChannel {
      DispatchQueue.main.async {
        channel.invokeMethod("onOpenUrl", arguments: urlString)
      }
    } else {
      pendingLaunchUrl = urlString
    }
    return false
  }

  private func registerIosHostChannelIfNeeded(window: UIWindow?) {
    VibeIosMetalCanvasManager.shared.ensureCallbackRegistered()
    guard iosHostChannel == nil else { return }
    guard let controller = window?.rootViewController as? FlutterViewController else {
      return
    }
    let channel = FlutterMethodChannel(
      name: "viberemote/ios_host",
      binaryMessenger: controller.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self, weak controller] call, result in
      switch call.method {
      case "openAppSettings":
        guard let settingsUrl = URL(string: UIApplication.openSettingsURLString) else {
          result(false)
          return
        }
        DispatchQueue.main.async {
          if UIApplication.shared.canOpenURL(settingsUrl) {
            UIApplication.shared.open(settingsUrl, options: [:]) { opened in
              result(opened)
            }
          } else {
            result(false)
          }
        }
      case "consumePendingLaunchUrl":
        let pending = self?.pendingLaunchUrl
        self?.pendingLaunchUrl = nil
        result(pending)
      case "vibeIosCreateMetalCanvas":
        DispatchQueue.main.async {
          guard let vc = controller,
                let handleId = VibeIosMetalCanvasManager.shared.createCanvas(controller: vc) else {
            result(nil)
            return
          }
          result(["outputPtr": NSNumber(value: Int64(bitPattern: handleId))])
        }
      case "vibeIosUpdateMetalCanvasLayout":
        let args = call.arguments as? [String: Any]
        DispatchQueue.main.async {
          result(VibeIosMetalCanvasManager.shared.updateLayout(arguments: args))
        }
      case "vibeIosSetMetalCanvasShaderOptions":
        let args = call.arguments as? [String: Any]
        DispatchQueue.main.async {
          result(VibeIosMetalCanvasManager.shared.setShaderOptions(arguments: args))
        }
      case "vibeIosDestroyMetalCanvas":
        let args = call.arguments as? [String: Any]
        DispatchQueue.main.async {
          result(VibeIosMetalCanvasManager.shared.destroyCanvas(arguments: args))
        }
      case "vibeIosReadClipboard":
        DispatchQueue.main.async {
          // Security: never log clipboard plaintext or image payloads.
          let pasteboard = UIPasteboard.general
          let maxTextBytes = 4 * 1024 * 1024
          let maxPngBytes = 12 * 1024 * 1024

          if pasteboard.hasStrings {
            if let text = pasteboard.string, !text.isEmpty {
              if text.utf8.count > maxTextBytes {
                result(["format": "error", "reason": "too_large"])
                return
              }
              result(["format": "text", "text": text])
              return
            }
          }

          if pasteboard.hasImages, let image = pasteboard.image {
            DispatchQueue.global(qos: .userInitiated).async {
              guard let pngData = image.pngData(), !pngData.isEmpty else {
                DispatchQueue.main.async { result(nil) }
                return
              }
              if pngData.count > maxPngBytes {
                DispatchQueue.main.async {
                  result(["format": "error", "reason": "too_large"])
                }
                return
              }
              let base64 = pngData.base64EncodedString()
              DispatchQueue.main.async {
                result(["format": "png", "base64": base64])
              }
            }
            return
          }

          result(nil)
        }
      case "vibeIosGetInputPeripherals":
        DispatchQueue.main.async {
          let observer = self?.iosInputObserver ?? VibeIosInputObserver()
          result(observer.currentStateDictionary())
        }
      case "vibeIosOpenInAppSafari":
        let args = call.arguments as? [String: Any]
        let rawUrl = (args?["url"] as? String) ?? ""
        DispatchQueue.main.async {
          guard let vc = controller else {
            result(false)
            return
          }
          VibeIosSafariPresenter.shared.presentInAppSafari(
            rawUrl: rawUrl,
            from: vc
          ) { presented in
            result(presented)
          }
        }
      case "vibeIosShareFile":
        let args = call.arguments as? [String: Any]
        let rawPath = (args?["path"] as? String) ?? ""
        DispatchQueue.main.async {
          guard let vc = controller else {
            result(false)
            return
          }
          VibeIosSafariPresenter.shared.shareLocalFile(
            path: rawPath,
            from: vc
          ) { presented in
            result(presented)
          }
        }
      case "vibeIosIsPipSupported":
        DispatchQueue.main.async {
          result(self?.iosPipController?.isPipSupported() ?? false)
        }
      case "vibeIosStartPip":
        let args = call.arguments as? [String: Any]
        let handleId = (args?["handleId"] as? NSNumber).map {
          UInt64(bitPattern: $0.int64Value)
        }
        let autoStart = args?["autoStart"] as? Bool
        DispatchQueue.main.async {
          guard let pip = self?.iosPipController else {
            result(["ok": false, "reason": "not_ready"])
            return
          }
          result(pip.startPip(handleId: handleId, autoStart: autoStart))
        }
      case "vibeIosStopPip":
        let args = call.arguments as? [String: Any]
        let teardown = (args?["teardown"] as? Bool) ?? false
        DispatchQueue.main.async {
          result(self?.iosPipController?.stopPip(teardown: teardown) ?? false)
        }
      case "vibeIosSetPipAutoStart":
        let args = call.arguments as? [String: Any]
        let enabled = (args?["enabled"] as? Bool) ?? false
        let handleId = (args?["handleId"] as? NSNumber).map {
          UInt64(bitPattern: $0.int64Value)
        }
        let sessionActive = args?["sessionActive"] as? Bool
        DispatchQueue.main.async {
          result(
            self?.iosPipController?.setAutoStart(
              enabled: enabled,
              handleId: handleId,
              sessionActive: sessionActive
            ) ?? false
          )
        }
      case "vibeIosGetPipAutoStart":
        DispatchQueue.main.async {
          result(self?.iosPipController?.getAutoStart() ?? false)
        }
      case "vibeIosFeedPipSoftFrame":
        let args = call.arguments as? [String: Any]
        let bytes = (args?["bytes"] as? FlutterStandardTypedData)?.data
        let width = (args?["width"] as? NSNumber)?.intValue ?? 0
        let height = (args?["height"] as? NSNumber)?.intValue ?? 0
        let stride = (args?["stride"] as? NSNumber)?.intValue
        DispatchQueue.main.async {
          guard let pip = self?.iosPipController, let bytes = bytes else {
            result(false)
            return
          }
          result(
            pip.feedSoftBgraFrame(
              data: bytes,
              width: width,
              height: height,
              stride: stride
            )
          )
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    iosHostChannel = channel

    if iosEventsChannel == nil {
      let eventsChannel = FlutterEventChannel(
        name: "viberemote/ios_events",
        binaryMessenger: controller.binaryMessenger
      )
      let monitor = VibeIosNetworkMonitor()
      let inputObserver = VibeIosInputObserver()
      let pipController = VibeIosPipController(controller: controller)
      let multiplexer = VibeIosEventsMultiplexer(
        handlers: [monitor, inputObserver, pipController]
      )
      eventsChannel.setStreamHandler(multiplexer)
      iosEventsChannel = eventsChannel
      iosNetworkMonitor = monitor
      iosInputObserver = inputObserver
      iosPipController = pipController
      iosEventsMultiplexer = multiplexer
    }
  }

  public func dummyMethodToEnforceBundling() {
    dummy_method_to_enforce_bundling();
    session_get_rgba(nil, 0);
  }
}

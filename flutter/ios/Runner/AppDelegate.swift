import UIKit
import Flutter
import AVFoundation

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var iosHostChannel: FlutterMethodChannel?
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
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    iosHostChannel = channel
  }

  public func dummyMethodToEnforceBundling() {
    dummy_method_to_enforce_bundling();
    session_get_rgba(nil, 0);
  }
}

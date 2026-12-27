import UIKit
import SafariServices

/// Presents strict-allowlisted URLs inside an in-app `SFSafariViewController`
/// (keeping VibeRemote foregrounded so local loopback port-forward tunnels and
/// HMR WebSockets are never suspended by iOS) and exports downloaded files via
/// native `UIActivityViewController`.
final class VibeIosSafariPresenter {
  static let shared = VibeIosSafariPresenter()

  private init() {}

  /// Validates and parses an in-app Safari URL against the strict security
  /// allowlist (`docs/viberemote/ios/spec.md` §3.1):
  /// - `http://127.0.0.1:<1..65535>(/.*)?` (loopback port-forward preview only)
  /// - `https://<host>(:<1..65535>)?(/.*)?`
  /// Rejects credentials (`user:pass@`), non-loopback plain HTTP, invalid
  /// ports, and any non-HTTP(S) schemes (`javascript:`, `file:`, `data:`, etc.).
  static func validatedUrl(from raw: String) -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let components = URLComponents(string: trimmed),
          let scheme = components.scheme?.lowercased(),
          components.user == nil,
          components.password == nil,
          let host = components.host?.lowercased(),
          !host.isEmpty else {
      return nil
    }

    if let port = components.port, !(1...65535).contains(port) {
      return nil
    }

    switch scheme {
    case "http":
      guard host == "127.0.0.1",
            let port = components.port,
            (1...65535).contains(port) else {
        return nil
      }
      return components.url
    case "https":
      guard !host.contains(where: { $0.isWhitespace }) else {
        return nil
      }
      return components.url
    default:
      return nil
    }
  }

  /// Presents [rawUrl] in an in-app `SFSafariViewController` on the main thread.
  func presentInAppSafari(
    rawUrl: String,
    from rootController: UIViewController,
    completion: @escaping (Bool) -> Void
  ) {
    guard let url = Self.validatedUrl(from: rawUrl) else {
      completion(false)
      return
    }

    DispatchQueue.main.async {
      let topVC = Self.topMostViewController(from: rootController)
      let config = SFSafariViewController.Configuration()
      config.entersReaderIfAvailable = false
      config.barCollapsingEnabled = true

      let safari = SFSafariViewController(url: url, configuration: config)
      safari.dismissButtonStyle = .done
      safari.modalPresentationStyle = .pageSheet

      let isDark = topVC.traitCollection.userInterfaceStyle == .dark
      safari.preferredBarTintColor = isDark
        ? UIColor(red: 13.0 / 255.0, green: 19.0 / 255.0, blue: 38.0 / 255.0, alpha: 1.0)
        : UIColor(red: 248.0 / 255.0, green: 250.0 / 255.0, blue: 255.0 / 255.0, alpha: 1.0)
      safari.preferredControlTintColor = isDark
        ? UIColor(red: 129.0 / 255.0, green: 140.0 / 255.0, blue: 248.0 / 255.0, alpha: 1.0)
        : UIColor(red: 99.0 / 255.0, green: 102.0 / 255.0, blue: 241.0 / 255.0, alpha: 1.0)

      if let activeSafari = topVC as? SFSafariViewController,
         let presenter = activeSafari.presentingViewController {
        activeSafari.dismiss(animated: false) {
          presenter.present(safari, animated: true) {
            completion(true)
          }
        }
        return
      }

      if topVC.presentedViewController != nil {
        completion(false)
        return
      }

      topVC.present(safari, animated: true) {
        completion(true)
      }
    }
  }

  /// Presents a native iOS share/save sheet (`UIActivityViewController`) for a
  /// regular, readable local file.
  func shareLocalFile(
    path rawPath: String,
    from rootController: UIViewController,
    completion: @escaping (Bool) -> Void
  ) {
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      completion(false)
      return
    }
    let fileUrl = URL(fileURLWithPath: trimmed).standardizedFileURL
    let standardizedPath = fileUrl.path
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: standardizedPath, isDirectory: &isDir),
          !isDir.boolValue,
          FileManager.default.isReadableFile(atPath: standardizedPath) else {
      completion(false)
      return
    }

    DispatchQueue.main.async {
      let topVC = Self.topMostViewController(from: rootController)
      if topVC.presentedViewController != nil {
        completion(false)
        return
      }
      let activity = UIActivityViewController(
        activityItems: [fileUrl],
        applicationActivities: nil
      )
      if let popover = activity.popoverPresentationController {
        popover.sourceView = topVC.view
        let bounds = topVC.view.bounds
        popover.sourceRect = CGRect(
          x: bounds.midX,
          y: bounds.maxY - 64.0,
          width: 1.0,
          height: 1.0
        )
        popover.permittedArrowDirections = []
      }
      topVC.present(activity, animated: true) {
        completion(true)
      }
    }
  }

  private static func topMostViewController(
    from root: UIViewController
  ) -> UIViewController {
    var current = root
    while let presented = current.presentedViewController,
          !presented.isBeingDismissed {
      current = presented
    }
    return current
  }
}

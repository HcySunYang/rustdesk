import Cocoa
import FlutterMacOS
import UserNotifications

@main
class AppDelegate: FlutterAppDelegate, UNUserNotificationCenterDelegate {
    var launched = false;
    override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        dummy_method_to_enforce_bundling()
      // https://github.com/leanflutter/window_manager/issues/214
      return false
    }

    override func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        if !flag {
            resolveMainFlutterWindow()?.openWorkbenchWindow()
        }
        return true
    }
    
    override func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if (launched) {
            handle_applicationShouldOpenUntitledFile();
        }
        return true
    }
    
    override func applicationDidFinishLaunching(_ aNotification: Notification) {
        launched = true;
        let isConnectionManagerProcess =
            ProcessInfo.processInfo.arguments.dropFirst().contains("--cm")
        if !isConnectionManagerProcess,
           Bundle.main.bundleURL.pathExtension == "app",
           let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty {
            UNUserNotificationCenter.current().delegate = self
        }
        NSApplication.shared.activate(ignoringOtherApps: true);
    }

    @IBAction func checkForUpdates(_ sender: Any?) {
        if let mainWindow = resolveMainFlutterWindow() {
            mainWindow.triggerCheckForUpdates()
        }
    }

    @IBAction func openPreferences(_ sender: Any?) {
        if let mainWindow = resolveMainFlutterWindow() {
            mainWindow.triggerOpenPreferences()
        }
    }

    private func resolveMainFlutterWindow() -> MainFlutterWindow? {
        if let mainWindow = mainFlutterWindow as? MainFlutterWindow {
            return mainWindow
        }
        return NSApp.windows.first(where: { $0 is MainFlutterWindow }) as? MainFlutterWindow
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
               response.notification.request.identifier.hasPrefix("vibe-update-") {
                self?.resolveMainFlutterWindow()?.triggerOpenUpdateDialog()
            }
            completionHandler()
        }
    }
}

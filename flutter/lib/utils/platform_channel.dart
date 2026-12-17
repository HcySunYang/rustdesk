import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/main.dart';
import 'package:flutter_hbb/common.dart';

enum SystemWindowTheme { light, dark }

/// The platform channel for RustDesk.
class RdPlatformChannel {
  RdPlatformChannel._();

  static final RdPlatformChannel _windowUtil = RdPlatformChannel._();

  static RdPlatformChannel get instance => _windowUtil;

  final MethodChannel _hostMethodChannel =
      MethodChannel("viberemote/host");

  /// Bump the position of the mouse cursor, if applicable
  Future<bool> bumpMouse({required int dx, required int dy}) async {
    // No debug output; this call is too chatty.

    bool? result = await _hostMethodChannel
      .invokeMethod("bumpMouse", {"dx": dx, "dy": dy});

    return result ?? false;
  }

  /// Change the theme of the system window
  Future<void> changeSystemWindowTheme(SystemWindowTheme theme) {
    assert(isMacOS);
    if (kDebugMode) {
      print(
          "[Window ${kWindowId ?? 'Main'}] change system window theme to ${theme.name}");
    }
    return _hostMethodChannel
        .invokeMethod("setWindowTheme", {"themeName": theme.name});
  }

  /// Terminate .app manually.
  Future<void> terminate() {
    assert(isMacOS);
    return _hostMethodChannel.invokeMethod("terminate");
  }

  /// Synchronize macOS top menu bar titles (`NSApp.mainMenu`) with the active
  /// VibeRemote language (`"zh-cn"` or `"en"`).
  Future<void> updateMenuBarLanguage(String locale) async {
    if (!isMacOS || isWeb) return;
    await _hostMethodChannel.invokeMethod(
      "updateMenuBarLanguage",
      {"locale": locale},
    );
  }

  /// Align macOS native traffic light buttons (`close` / `miniaturize` / `zoom`)
  /// vertically with the window's custom titlebar height and horizontal inset.
  Future<void> setMacOSTitleBarMetrics({
    required double height,
    double? leftInset,
  }) async {
    if (!isMacOS || isWeb) return;
    try {
      await _hostMethodChannel.invokeMethod(
        'setMacOSTitleBarMetrics',
        <String, dynamic>{
          'height': height,
          if (leftInset != null) 'leftInset': leftInset,
        },
      );
    } catch (_) {}
  }

  /// Enter macOS always-on-top Picture-in-Picture cruise window mode.
  Future<bool> enterVibePipMode({
    double width = 460.0,
    double height = 288.0,
    double? aspectRatio,
    double? x,
    double? y,
  }) async {
    if (!isMacOS || isWeb) return false;
    try {
      final args = <String, dynamic>{
        'width': width,
        'height': height,
        if (aspectRatio != null && aspectRatio.isFinite && aspectRatio > 0)
          'aspectRatio': aspectRatio,
        if (x != null && x.isFinite) 'x': x,
        if (y != null && y.isFinite) 'y': y,
      };
      final result = await _hostMethodChannel.invokeMethod<bool>(
        'enterVibePipMode',
        args,
      );
      return result ?? false;
    } catch (e) {
      debugPrint('enterVibePipMode failed: $e');
      return false;
    }
  }

  /// Exit macOS PiP cruise window mode and restore original NSWindow frame & chrome.
  Future<bool> exitVibePipMode() async {
    if (!isMacOS || isWeb) return false;
    try {
      final result = await _hostMethodChannel.invokeMethod<bool>(
        'exitVibePipMode',
      );
      return result ?? false;
    } catch (e) {
      debugPrint('exitVibePipMode failed: $e');
      return false;
    }
  }

  /// Query native NSWindow fullscreen state on macOS.
  Future<bool> isMacOSWindowFullScreen() async {
    if (!isMacOS || isWeb) return false;
    try {
      final result = await _hostMethodChannel.invokeMethod<bool>(
        'isMacOSWindowFullScreen',
      );
      return result ?? false;
    } catch (e) {
      debugPrint('isMacOSWindowFullScreen failed: $e');
      return false;
    }
  }

  /// Begin native NSWindow dragging from the current mouse event (PiP header bar).
  Future<bool> startVibeWindowDrag() async {
    if (!isMacOS || isWeb) return false;
    try {
      final result = await _hostMethodChannel.invokeMethod<bool>(
        'startVibeWindowDrag',
      );
      return result ?? false;
    } catch (e) {
      debugPrint('startVibeWindowDrag failed: $e');
      return false;
    }
  }

  /// Read current NSWindow frame `[x, y, width, height]` in Cocoa coordinates.
  Future<Rect?> getVibeWindowFrame() async {
    if (!isMacOS || isWeb) return null;
    try {
      final raw = await _hostMethodChannel.invokeMethod<List<dynamic>>(
        'getVibeWindowFrame',
      );
      if (raw == null || raw.length < 4) return null;
      final x = (raw[0] as num?)?.toDouble();
      final y = (raw[1] as num?)?.toDouble();
      final w = (raw[2] as num?)?.toDouble();
      final h = (raw[3] as num?)?.toDouble();
      if (x == null || y == null || w == null || h == null) return null;
      if (!x.isFinite || !y.isFinite || !w.isFinite || !h.isFinite) return null;
      if (w <= 0 || h <= 0) return null;
      return Rect.fromLTWH(x, y, w, h);
    } catch (e) {
      debugPrint('getVibeWindowFrame failed: $e');
      return null;
    }
  }
}

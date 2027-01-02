import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';

/// Platform-neutral mobile native bridge (`docs/viberemote/android/spec.md` §3.3).
///
/// Routes to `viberemote/ios_host` / `viberemote/ios_events` on iOS and
/// `viberemote/android_host` / `viberemote/android_events` on Android while
/// keeping legacy iOS method names untouched so iOS Swift and existing iOS tests
/// remain 100% compatible.
class VibeMobileHostChannel {
  VibeMobileHostChannel._();

  static const MethodChannel iosHostChannel =
      MethodChannel('viberemote/ios_host');
  static const EventChannel iosEventsChannel =
      EventChannel('viberemote/ios_events');

  static const MethodChannel androidHostChannel =
      MethodChannel('viberemote/android_host');
  static const EventChannel androidEventsChannel =
      EventChannel('viberemote/android_events');

  static MethodChannel get hostChannel =>
      isAndroid ? androidHostChannel : iosHostChannel;

  static EventChannel get eventsChannel =>
      isAndroid ? androidEventsChannel : iosEventsChannel;

  /// Resolves the active host channel name for a given platform.
  static String resolveHostChannelName({required bool android}) =>
      android ? 'viberemote/android_host' : 'viberemote/ios_host';

  /// Resolves the platform-specific method name for shared capabilities.
  static String resolveMethodName(String capability, {required bool android}) {
    switch (capability) {
      case 'shareLocalFile':
        return android ? 'shareLocalFile' : 'vibeIosShareFile';
      case 'openInAppBrowser':
        return android ? 'openInAppBrowser' : 'vibeIosOpenInAppSafari';
      case 'createNativeCanvas':
        return android ? 'createNativeCanvas' : 'vibeIosCreateMetalCanvas';
      case 'updateNativeCanvasLayout':
        return android
            ? 'updateNativeCanvasLayout'
            : 'vibeIosUpdateMetalCanvasLayout';
      case 'setNativeCanvasShaderOptions':
        return android
            ? 'setNativeCanvasShaderOptions'
            : 'vibeIosSetMetalCanvasShaderOptions';
      case 'destroyNativeCanvas':
        return android ? 'destroyNativeCanvas' : 'vibeIosDestroyMetalCanvas';
      case 'peekClipboard':
        return android ? 'peekClipboard' : 'vibeIosPeekClipboard';
      case 'readClipboard':
        return android ? 'readClipboard' : 'vibeIosReadClipboard';
      case 'writeClipboard':
        return android ? 'writeClipboard' : 'vibeIosWriteClipboard';
      case 'isPipSupported':
        return android ? 'isPipSupported' : 'vibeIosIsPipSupported';
      case 'startPip':
        return android ? 'startPip' : 'vibeIosStartPip';
      case 'stopPip':
        return android ? 'stopPip' : 'vibeIosStopPip';
      case 'setPipAutoStart':
        return android ? 'setPipAutoStart' : 'vibeIosSetPipAutoStart';
      case 'getPipAutoStart':
        return android ? 'getPipAutoStart' : 'vibeIosGetPipAutoStart';
      case 'getInputPeripherals':
        return android ? 'getInputPeripherals' : 'vibeIosGetInputPeripherals';
      case 'setPointerCapture':
        return 'setPointerCapture';
      case 'updatePipAspectRatio':
        return 'updatePipAspectRatio';
      case 'setGestureExclusionZones':
        return 'setGestureExclusionZones';
      case 'getPosture':
        return 'getPosture';
      default:
        return capability;
    }
  }

  static Future<bool> openAppSettings({MethodChannel? channel}) async {
    final target = channel ?? hostChannel;
    try {
      final opened = await target.invokeMethod<bool>('openAppSettings');
      return opened == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> shareLocalFile(
    String path, {
    MethodChannel? channel,
  }) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;
    final target = channel ?? hostChannel;
    final method = resolveMethodName(
      'shareLocalFile',
      android: target.name == androidHostChannel.name,
    );
    try {
      final shared = await target.invokeMethod<bool>(
        method,
        <String, dynamic>{'path': trimmed},
      );
      return shared == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openInAppBrowser(
    Uri uri, {
    bool? partialSheet,
    MethodChannel? channel,
  }) async {
    final target = channel ?? hostChannel;
    final method = resolveMethodName(
      'openInAppBrowser',
      android: target.name == androidHostChannel.name,
    );
    try {
      final opened = await target.invokeMethod<bool>(
        method,
        <String, dynamic>{
          'url': uri.toString(),
          if (partialSheet != null) 'partialSheet': partialSheet,
        },
      );
      return opened == true;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> consumePendingLaunchUrl({
    MethodChannel? channel,
  }) async {
    final target = channel ?? hostChannel;
    try {
      final raw =
          await target.invokeMethod<String>('consumePendingLaunchUrl');
      final trimmed = raw?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    } catch (_) {
      return null;
    }
  }

  static void setOnOpenUrlHandler(
    ValueChanged<String>? handler, {
    MethodChannel? channel,
  }) {
    final target = channel ?? hostChannel;
    if (handler == null) {
      target.setMethodCallHandler(null);
      return;
    }
    target.setMethodCallHandler((call) async {
      if (call.method == 'onOpenUrl') {
        final raw = call.arguments?.toString().trim() ?? '';
        if (raw.isNotEmpty) {
          handler(raw);
        }
      }
      return null;
    });
  }

  // ---------------------------------------------------------------------------
  // Android VibeForegroundService & Remote Assistance Host Lifecycle
  // ---------------------------------------------------------------------------

  static Future<bool> setClientSessionActive(
    bool active, {
    MethodChannel? channel,
  }) async {
    if (!isAndroid && channel == null) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok = await target.invokeMethod<bool>(
        'setClientSessionActive',
        <String, dynamic>{'active': active},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<Map<String, dynamic>> hostGetStatus({
    MethodChannel? channel,
  }) async {
    if (!isAndroid && channel == null) return const <String, dynamic>{};
    final target = channel ?? androidHostChannel;
    try {
      final raw = await target.invokeMethod<dynamic>('hostGetStatus');
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {}
    return const <String, dynamic>{};
  }

  static Future<bool> hostStartAssist({
    bool requestMediaProjection = false,
    MethodChannel? channel,
  }) async {
    if (!isAndroid && channel == null) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok = await target.invokeMethod<bool>(
        'hostStartAssist',
        <String, dynamic>{'requestMediaProjection': requestMediaProjection},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hostStopAssist({MethodChannel? channel}) async {
    if (!isAndroid && channel == null) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok = await target.invokeMethod<bool>('hostStopAssist');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hostStartCapture({MethodChannel? channel}) async {
    if (!isAndroid && channel == null) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok = await target.invokeMethod<bool>('hostStartCapture');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hostStopInput({MethodChannel? channel}) async {
    if (!isAndroid && channel == null) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok = await target.invokeMethod<bool>('hostStopInput');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hostCancelNotification(
    int id, {
    MethodChannel? channel,
  }) async {
    if (!isAndroid && channel == null) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok = await target.invokeMethod<bool>(
        'hostCancelNotification',
        <String, dynamic>{'id': id},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hostOpenAccessibilitySettings({
    MethodChannel? channel,
  }) async {
    if (!isAndroid && channel == null) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok =
          await target.invokeMethod<bool>('hostOpenAccessibilitySettings');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hostOpenBatteryOptimizationSettings({
    MethodChannel? channel,
  }) async {
    if (!isAndroid && channel == null) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok = await target
          .invokeMethod<bool>('hostOpenBatteryOptimizationSettings');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Android Pointer Capture, PiP Aspect Ratio, Gesture Exclusion & Foldable Posture
  // ---------------------------------------------------------------------------

  static Future<bool> setPointerCapture(
    bool enabled, {
    MethodChannel? channel,
  }) async {
    if (!isAndroid && channel == null) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok = await target.invokeMethod<bool>(
        'setPointerCapture',
        <String, dynamic>{'enabled': enabled},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> updatePipAspectRatio({
    required int width,
    required int height,
    MethodChannel? channel,
  }) async {
    if (!isAndroid && channel == null) return false;
    if (width <= 0 || height <= 0) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok = await target.invokeMethod<bool>(
        'updatePipAspectRatio',
        <String, dynamic>{'width': width, 'height': height},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setGestureExclusionZones({
    required bool enabled,
    double topRatio = 0.25,
    double bottomRatio = 0.75,
    MethodChannel? channel,
  }) async {
    if (!isAndroid && channel == null) return false;
    final target = channel ?? androidHostChannel;
    try {
      final ok = await target.invokeMethod<bool>(
        'setGestureExclusionZones',
        <String, dynamic>{
          'enabled': enabled,
          'topRatio': topRatio,
          'bottomRatio': bottomRatio,
        },
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<Map<String, dynamic>> getPosture({
    MethodChannel? channel,
  }) async {
    if (!isAndroid && channel == null) return const <String, dynamic>{};
    final target = channel ?? androidHostChannel;
    try {
      final raw = await target.invokeMethod<dynamic>('getPosture');
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {}
    return const <String, dynamic>{};
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_device_cover_store.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_form_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_mobile_host_channel.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_port_forward_controller.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/common/widgets/overlay.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart'
    show togglePrivacyModeTime;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/pages/file_manager_page.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart'
    show ImagePaint, handleMobileLocalKeyEvent;
import 'package:flutter_hbb/mobile/pages/terminal_page.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_home_page.dart'
    show VibeIosHostBridge;
import 'package:flutter_hbb/mobile/pages/vibe_ios_port_forward_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_android_tabletop_dock.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_action_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_bottom_action_bar.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_clipboard_coordinator.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_cursor_paint.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_diagnostics_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_direct_ime_controller.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_floating_mouse_overlay.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_keyboard_dock.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_prompt_bar.dart'
    show
        VibeIosLongPromptSheet,
        VibeIosPromptDeliveryMode,
        VibeIosPromptDeliveryResult,
        sendVibeIosPrompt;
import 'package:flutter_hbb/mobile/widgets/vibe_ios_quick_shortcut_strip.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_reconnect_capsule.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_signal_badge.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_virtual_mac_keyboard.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/ios_render_texture.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/shortcut_model.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

export 'package:flutter_hbb/mobile/widgets/vibe_ios_clipboard_coordinator.dart'
    show
        kVibeIosClipboardMaxPngBase64Bytes,
        kVibeIosClipboardMaxPngBytes,
        kVibeIosClipboardMaxTextBytes;

/// Minimum non-PiP background duration (ms) before a routine iOS foreground
/// `wake` event proactively triggers silent reconnect. Brief app switches
/// (e.g. copying text/screenshots in Safari/WeChat/OpenCode) keep the live
/// connection intact without tearing it down.
const int kVibeIosWakeReconnectMinBackgroundMs = 25000;

/// Pure decision gate for `networkPathChanged` (`network` | `wake`) events on
/// iOS / iPadOS.
///
/// - Genuine primary-interface changes (`reason == 'network'`) reconnect
///   immediately whenever `satisfied == true`.
/// - Routine foreground returns (`reason == 'wake'`) never tear down a live,
///   healthy session on brief app switches or PiP restores; they only trigger
///   proactive reconnect when reconnect is already active or when the app
///   remained in non-PiP background for `>= minWakeBackgroundMs`.
bool shouldTriggerVibeIosWakeOrNetworkReconnect({
  required String reason,
  required bool satisfied,
  required bool reconnectAlreadyActive,
  required bool isPipActive,
  required int backgroundDurationMs,
  int minWakeBackgroundMs = kVibeIosWakeReconnectMinBackgroundMs,
}) {
  if (reason == 'network') {
    return satisfied;
  }
  if (reconnectAlreadyActive) return true;
  if (isPipActive) return false;
  return backgroundDurationMs >= minWakeBackgroundMs;
}

/// Pure permission & toggle gate mirroring Rust Core's
/// `can_send_ios_upstream_clipboard`.
bool canSendVibeIosUpstreamClipboard({
  required bool clipboardSyncEnabled,
  required bool viewOnly,
  required bool clipboardPermissionAllowed,
  required bool keyboardPermissionAllowed,
}) {
  return clipboardSyncEnabled &&
      !viewOnly &&
      clipboardPermissionAllowed &&
      keyboardPermissionAllowed;
}

enum VibeIosClipboardPreflightStatus {
  ok,
  disabledOrDenied,
  empty,
  tooLarge,
  invalidFormat,
}

/// Validates iOS upstream clipboard permissions, format, and size limits before
/// calling one-way `sessionSetCommon('vibe-ios-send-clipboard', ...)` so users
/// never receive a false-positive success toast when Rust drops the payload.
VibeIosClipboardPreflightStatus validateVibeIosClipboardPayload({
  required bool clipboardSyncEnabled,
  required bool viewOnly,
  required bool clipboardPermissionAllowed,
  required bool keyboardPermissionAllowed,
  required Map<String, dynamic>? payload,
}) {
  if (!canSendVibeIosUpstreamClipboard(
    clipboardSyncEnabled: clipboardSyncEnabled,
    viewOnly: viewOnly,
    clipboardPermissionAllowed: clipboardPermissionAllowed,
    keyboardPermissionAllowed: keyboardPermissionAllowed,
  )) {
    return VibeIosClipboardPreflightStatus.disabledOrDenied;
  }
  if (payload == null) {
    return VibeIosClipboardPreflightStatus.empty;
  }
  final format = payload['format']?.toString() ?? '';
  if (format == 'error') {
    final reason = payload['reason']?.toString() ?? '';
    return reason == 'too_large'
        ? VibeIosClipboardPreflightStatus.tooLarge
        : VibeIosClipboardPreflightStatus.invalidFormat;
  }
  if (format == 'text') {
    final text = payload['text']?.toString() ?? '';
    if (text.isEmpty) {
      return VibeIosClipboardPreflightStatus.empty;
    }
    if (utf8.encode(text).length > kVibeIosClipboardMaxTextBytes) {
      return VibeIosClipboardPreflightStatus.tooLarge;
    }
    return VibeIosClipboardPreflightStatus.ok;
  }
  if (format == 'png') {
    final b64 = (payload['base64']?.toString() ?? '').trim();
    if (b64.isEmpty) {
      return VibeIosClipboardPreflightStatus.empty;
    }
    if (b64.length > kVibeIosClipboardMaxPngBase64Bytes) {
      return VibeIosClipboardPreflightStatus.tooLarge;
    }
    final padding = b64.endsWith('==') ? 2 : (b64.endsWith('=') ? 1 : 0);
    final decodedBytes = (b64.length ~/ 4) * 3 - padding;
    if (decodedBytes <= 0) {
      return VibeIosClipboardPreflightStatus.invalidFormat;
    }
    if (decodedBytes > kVibeIosClipboardMaxPngBytes) {
      return VibeIosClipboardPreflightStatus.tooLarge;
    }
    return VibeIosClipboardPreflightStatus.ok;
  }
  return VibeIosClipboardPreflightStatus.invalidFormat;
}

/// Computes the estimated bottom-panel occlusion height (logical px) for the
/// iOS remote canvas across both the unified Keyboard Dock (`输入法` / `电脑键盘`)
/// and the portrait Action Sheet (`操作`), returning `0.0` when closed or when
/// the Action Sheet docks as a landscape / iPad right-side drawer.
///
/// Serves as the pre-layout fallback and change-detection signal; once laid
/// out, `VibeIosRemotePage` prefers the exact `RenderBox` top-edge measurement
/// so the remote screen stays pixel-flush above dynamic-height panels.
/// Pure exit-confirmation gate for [VibeIosRemotePage].
///
/// Only an established, interactive remote session (`isPeerInfoSet` with first
/// frame received and not currently reconnecting) needs a single darkroom
/// confirmation dialog. Exiting while still connecting, waiting for the first
/// frame, or reconnecting disconnects immediately with zero extra prompts.
bool shouldConfirmVibeIosRemoteExit({
  required bool isPeerInfoSet,
  required bool isWaitingForFirstImage,
  required bool isReconnecting,
}) {
  return isPeerInfoSet && !isWaitingForFirstImage && !isReconnecting;
}

/// Computes the bottom inset reserved below the centered iOS reconnect card so
/// the card stays centered in the unobstructed upper canvas above the bottom
/// bar, pinned shortcut strip, open keyboard dock, or portrait Action Sheet.
double computeVibeIosReconnectBottomInset({
  required double viewportHeight,
  required double reservedBottomHeight,
  required double bottomPanelOcclusionHeight,
  required bool showPinnedShortcutStrip,
  double pinnedShortcutStripHeight =
      VibeIosQuickShortcutStrip.kPinnedFloatingMouseOffset,
  double minCardRegionHeight = 150.0,
}) {
  final baseBottom = reservedBottomHeight +
      (showPinnedShortcutStrip ? pinnedShortcutStripHeight : 0.0);
  final rawInset = math.max(baseBottom, bottomPanelOcclusionHeight);
  final maxInset = math.max(0.0, viewportHeight - minCardRegionHeight);
  return rawInset.clamp(0.0, maxInset).toDouble();
}

double computeVibeIosBottomPanelFallbackOcclusionHeight({
  required bool keyboardDockOpen,
  required VibeIosKeyboardDockTab keyboardDockTab,
  required bool showShortcutStrip,
  required double systemKeyboardInsetBottom,
  required bool actionSheetOpen,
  required double reservedBottomHeight,
  required Size viewportSize,
  required EdgeInsets viewPadding,
}) {
  if (keyboardDockOpen) {
    return computeVibeIosKeyboardDockOcclusionHeight(
      isOpen: true,
      activeTab: keyboardDockTab,
      showShortcutStrip: showShortcutStrip,
      systemKeyboardInsetBottom: systemKeyboardInsetBottom,
      viewportSize: viewportSize,
      viewPadding: viewPadding,
    );
  }
  if (actionSheetOpen && !VibeIosActionSheet.useSideDrawerLayout(viewportSize)) {
    final availAboveBar =
        math.max(0.0, viewportSize.height - reservedBottomHeight);
    final maxSheetHeight = math.min(viewportSize.height * 0.56, availAboveBar);
    return math.min(
      viewportSize.height,
      reservedBottomHeight + math.max(220.0, maxSheetHeight),
    );
  }
  return 0.0;
}

enum _VibeIosBottomOcclusionSource {
  none,
  keyboardDock,
  portraitActionSheet,
}

/// Returns `true` when `CanvasModel.updateViewStyle()` has genuinely recomputed
/// canvas geometry since the last bottom-panel occlusion sync (e.g. same-display
/// resolution change, cross-display switch with different dimensions, virtual
/// display change, view-style toggle, or HiDPI/DPR change), requiring the saved
/// baseline to refresh and re-dock.
///
/// Returns `false` when no snapshot is active or when geometry is unchanged
/// (e.g. same-resolution multi-display switch or user manual pinch/pan),
/// ensuring manual gestures are never hijacked.
bool shouldResyncVibeIosBottomOcclusionForGeometryChange({
  required ViewStyle? previousViewStyle,
  required double? previousDisplayScale,
  required double? previousDevicePixelRatio,
  required ViewStyle currentViewStyle,
  required double? currentDisplayScale,
  required double currentDevicePixelRatio,
}) {
  if (previousViewStyle == null) return false;
  if (previousViewStyle != currentViewStyle) return true;
  if (previousDisplayScale != currentDisplayScale) return true;
  if (previousDevicePixelRatio != null &&
      (previousDevicePixelRatio - currentDevicePixelRatio).abs() > 0.001) {
    return true;
  }
  return false;
}

/// Aligns the iOS remote video canvas viewport 1:1 with `CanvasModel.getSize()`
/// (`left`/`right` safe-area insets in all orientations, `top` inset in
/// portrait, full bleed at bottom) while painting opaque `kColorCanvas` bezels
/// outside the safe area so native `CAMetalLayer` transparent hole-punching
/// never bleeds the underlying window color on notched / Dynamic Island devices.
class VibeIosCanvasSafeAreaFrame extends StatelessWidget {
  const VibeIosCanvasSafeAreaFrame({
    super.key,
    required this.viewportKey,
    required this.useNativeMetal,
    required this.child,
  });

  final GlobalKey viewportKey;
  final bool useNativeMetal;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mediaSize = MediaQuery.sizeOf(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final isPortrait = mediaSize.height > mediaSize.width;
    final topInset = isPortrait ? mediaPadding.top : 0.0;
    final leftInset = mediaPadding.left;
    final rightInset = mediaPadding.right;

    return Stack(
      fit: StackFit.expand,
      children: [
        if (topInset > 0)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topInset,
            child: const ColoredBox(color: kColorCanvas),
          ),
        if (leftInset > 0)
          Positioned(
            top: topInset,
            bottom: 0,
            left: 0,
            width: leftInset,
            child: const ColoredBox(color: kColorCanvas),
          ),
        if (rightInset > 0)
          Positioned(
            top: topInset,
            bottom: 0,
            right: 0,
            width: rightInset,
            child: const ColoredBox(color: kColorCanvas),
          ),
        SafeArea(
          left: true,
          right: true,
          top: isPortrait,
          bottom: false,
          child: Container(
            key: viewportKey,
            color: useNativeMetal ? Colors.transparent : kColorCanvas,
            child: child,
          ),
        ),
      ],
    );
  }
}

/// Pushes a nested child route above an active iOS remote desktop page and
/// supplies an idempotent `onClose` callback that pops ONLY the child route
/// itself (never calling `popUntil("/")` or popping the underlying remote page).
Future<T?> pushVibeIosNestedSubRoute<T>(
  NavigatorState navigator,
  Widget Function(VoidCallback onClose) builder,
) {
  late final MaterialPageRoute<T> subRoute;
  var closed = false;
  void closeSelf() {
    if (closed) return;
    closed = true;
    if (!navigator.mounted || !subRoute.isActive) return;
    if (subRoute.isCurrent && navigator.canPop()) {
      navigator.pop();
    } else {
      navigator.removeRoute(subRoute);
    }
  }

  subRoute = MaterialPageRoute<T>(builder: (_) => builder(closeSelf));
  return navigator.push<T>(subRoute);
}

/// Resolves focus handoff when the user touches/clicks the remote video canvas:
/// - Unfocuses the bottom Prompt input field and restores physical keyboard focus.
/// - Preserves an active Control-Center soft keyboard (`mobileFocusNode`) or
///   chat input (`chatInputNode`) so touching/panning the canvas never dismisses
///   a manually opened system keyboard.
void handleVibeIosCanvasPointerDownFocus({
  required bool comboEditorOpen,
  required bool promptFieldFocused,
  required FocusNode physicalFocusNode,
  required FocusNode mobileFocusNode,
  required FocusNode chatInputNode,
}) {
  if (comboEditorOpen) return;
  if (promptFieldFocused) {
    FocusManager.instance.primaryFocus?.unfocus();
    physicalFocusNode.requestFocus();
  } else if (!mobileFocusNode.hasFocus &&
      !chatInputNode.hasFocus &&
      !physicalFocusNode.hasPrimaryFocus) {
    physicalFocusNode.requestFocus();
  }
}

/// Lifecycle state of iOS system Picture-in-Picture (IOS-8).
enum VibeIosPipStatus {
  inactive,
  starting,
  active,
  unsupported,
  failed,
}

/// Immutable snapshot of iOS PiP capability, active state, and auto-start pref.
class VibeIosPipStateSnapshot {
  const VibeIosPipStateSnapshot({
    required this.supported,
    required this.status,
    required this.autoStart,
    this.lastFailureReason,
  });

  static const VibeIosPipStateSnapshot initial = VibeIosPipStateSnapshot(
    supported: true,
    status: VibeIosPipStatus.inactive,
    autoStart: false,
  );

  final bool supported;
  final VibeIosPipStatus status;
  final bool autoStart;
  final String? lastFailureReason;

  bool get isActive => status == VibeIosPipStatus.active;
  bool get isStarting => status == VibeIosPipStatus.starting;
  bool get shouldFeedSoftFrames =>
      supported &&
      (autoStart ||
          status == VibeIosPipStatus.starting ||
          status == VibeIosPipStatus.active);

  VibeIosPipStateSnapshot copyWith({
    bool? supported,
    VibeIosPipStatus? status,
    bool? autoStart,
    String? lastFailureReason,
    bool clearFailureReason = false,
  }) {
    return VibeIosPipStateSnapshot(
      supported: supported ?? this.supported,
      status: status ?? this.status,
      autoStart: autoStart ?? this.autoStart,
      lastFailureReason: clearFailureReason
          ? null
          : (lastFailureReason ?? this.lastFailureReason),
    );
  }
}

/// Host bridge abstraction for iOS native `VibeIosPipController`.
abstract class VibeIosPipHostBackend {
  Future<bool> isPipSupported();
  Future<({bool ok, String? reason})> startPip({
    int? handleId,
    bool? autoStart,
  });
  Future<bool> stopPip({bool teardown = false});
  Future<bool> setPipAutoStart({
    required bool enabled,
    int? handleId,
    bool? sessionActive,
  });
  Future<bool> getPipAutoStart();
  Future<bool> feedPipSoftFrame({
    required Uint8List bytes,
    required int width,
    required int height,
    int? stride,
  });
}

class _MethodChannelVibeIosPipHostBackend implements VibeIosPipHostBackend {
  const _MethodChannelVibeIosPipHostBackend();

  MethodChannel get _channel => VibeMobileHostChannel.hostChannel;
  bool get _isAndroid =>
      _channel.name == VibeMobileHostChannel.androidHostChannel.name;

  @override
  Future<bool> isPipSupported() async {
    try {
      final method = VibeMobileHostChannel.resolveMethodName(
        'isPipSupported',
        android: _isAndroid,
      );
      return await _channel.invokeMethod<bool>(method) ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<({bool ok, String? reason})> startPip({
    int? handleId,
    bool? autoStart,
  }) async {
    try {
      final method = VibeMobileHostChannel.resolveMethodName(
        'startPip',
        android: _isAndroid,
      );
      final raw = await _channel.invokeMethod<dynamic>(
        method,
        <String, dynamic>{
          if (handleId != null && handleId != 0) 'handleId': handleId,
          if (autoStart != null) 'autoStart': autoStart,
        },
      );
      if (raw is Map) {
        return (
          ok: raw['ok'] == true,
          reason: raw['reason']?.toString(),
        );
      }
      return (ok: false, reason: 'system_error');
    } catch (_) {
      return (ok: false, reason: 'system_error');
    }
  }

  @override
  Future<bool> stopPip({bool teardown = false}) async {
    try {
      final method = VibeMobileHostChannel.resolveMethodName(
        'stopPip',
        android: _isAndroid,
      );
      return await _channel.invokeMethod<bool>(
            method,
            <String, dynamic>{'teardown': teardown},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> setPipAutoStart({
    required bool enabled,
    int? handleId,
    bool? sessionActive,
  }) async {
    try {
      final method = VibeMobileHostChannel.resolveMethodName(
        'setPipAutoStart',
        android: _isAndroid,
      );
      return await _channel.invokeMethod<bool>(
            method,
            <String, dynamic>{
              'enabled': enabled,
              if (handleId != null && handleId != 0) 'handleId': handleId,
              if (sessionActive != null) 'sessionActive': sessionActive,
            },
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> getPipAutoStart() async {
    try {
      final method = VibeMobileHostChannel.resolveMethodName(
        'getPipAutoStart',
        android: _isAndroid,
      );
      return await _channel.invokeMethod<bool>(method) ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> feedPipSoftFrame({
    required Uint8List bytes,
    required int width,
    required int height,
    int? stride,
  }) async {
    try {
      return await _channel.invokeMethod<bool>(
            'vibeIosFeedPipSoftFrame',
            <String, dynamic>{
              'bytes': bytes,
              'width': width,
              'height': height,
              if (stride != null) 'stride': stride,
            },
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }
}

/// Pure decision gate governing whether Android `View.requestPointerCapture()`
/// should be active right now. Returns `false` whenever ANY modal, drawer,
/// dialog, sub-route, keyboard dock, PiP, reconnect overlay, or view-only lock
/// is active so the local mouse cursor is never hidden over interactive Flutter UI.
bool shouldEnableAndroidPointerCapture({
  required bool pointerCaptureEnabled,
  required bool hasExternalMouse,
  required AppLifecycleState lifecycleState,
  required bool isPipActive,
  required bool isWaitingForFirstImage,
  required bool hasOverlayDialog,
  required bool controlCenterOpen,
  required bool diagnosticsOpen,
  required bool shortcutManagerOpen,
  required bool longPromptSheetOpen,
  required bool portForwardSheetOpen,
  required bool exitConfirmInFlight,
  required bool keyboardDockOpen,
  required bool obscuredBySubRoute,
  required bool isReconnecting,
  required bool viewOnly,
}) {
  return pointerCaptureEnabled &&
      hasExternalMouse &&
      lifecycleState == AppLifecycleState.resumed &&
      !isPipActive &&
      !isWaitingForFirstImage &&
      !hasOverlayDialog &&
      !controlCenterOpen &&
      !diagnosticsOpen &&
      !shortcutManagerOpen &&
      !longPromptSheetOpen &&
      !portForwardSheetOpen &&
      !exitConfirmInFlight &&
      !keyboardDockOpen &&
      !obscuredBySubRoute &&
      !isReconnecting &&
      !viewOnly;
}

/// Converts Android `PointerCapture` `AXIS_HSCROLL` / `AXIS_VSCROLL` detent
/// deltas (`±1.0` per wheel notch) into RustDesk `type: "wheel"` line units.
///
/// - Never multiplies by Windows `WHEEL_DELTA` (`120`), which caused 120-line
///   jumps per notch on macOS `ScrollUnit::Line`.
/// - Aligns polarity with Rust `MOUSE_TYPE_WHEEL` (where positive `y` scrolls
///   upward / traditional wheel-up; natural scrolling inverts both axes).
/// - Preserves non-zero sign for fractional high-resolution wheel ticks and
///   clamps safely to `[-24, 24]` lines per event.
({int x, int y}) computeAndroidCapturedWheelDelta({
  required double scrollX,
  required double scrollY,
  required bool naturalScroll,
  int linesPerNotch = 3,
}) {
  int scaleAxis(double raw) {
    if (raw == 0.0 || !raw.isFinite) return 0;
    final oriented = naturalScroll ? -raw : raw;
    final scaled = oriented * linesPerNotch;
    final rounded = scaled.round();
    final nonZero = rounded == 0 ? (oriented > 0 ? 1 : -1) : rounded;
    return nonZero.clamp(-24, 24);
  }

  return (
    x: scaleAxis(scrollX),
    y: scaleAxis(scrollY),
  );
}

/// Pure policy deciding whether Flutter software/Impeller frame & cursor
/// decoding must pause on iOS to prevent background GPU termination.
bool shouldPauseVibeIosFlutterRendering({
  required bool isIOSHost,
  required AppLifecycleState lifecycleState,
  required bool isPipActive,
}) {
  if (!isIOSHost) {
    return false;
  }
  return lifecycleState == AppLifecycleState.paused ||
      lifecycleState == AppLifecycleState.hidden;
}

/// Returns `true` when [state] represents an iOS app lifecycle transition away
/// from the active foreground (`inactive`, `paused`, `hidden`, `detached`) that
/// must immediately clear held touch pointers, gesture timers, and floating
/// mouse buttons.
bool shouldResetVibeIosInputForLifecycle(AppLifecycleState state) {
  return state == AppLifecycleState.inactive ||
      state == AppLifecycleState.paused ||
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.detached;
}

/// Coordinates external lifecycle, reconnect, and display-switch resets across
/// [VibeIosTouchGestureRegion] and [VibeIosFloatingMouseOverlay], executing
/// synchronously even when backgrounded without a frame pump and strictly
/// deduplicating floating Left-button `up` releases against page-level drag
/// teardown (`docs/viberemote/input-resilience-spec.md` §2.3).
class VibeIosRemoteInputResetCoordinator {
  final ValueNotifier<int> touchResetSignal = ValueNotifier<int>(0);
  final ValueNotifier<int> floatingMouseResetSignal = ValueNotifier<int>(0);

  bool _isFloatingLeftButtonDown = false;
  bool _isTouchLeftDragDown = false;
  bool _disposed = false;

  bool get isFloatingLeftButtonDown => _isFloatingLeftButtonDown;
  bool get isTouchLeftDragDown => _isTouchLeftDragDown;

  void handleFloatingLeftDown(VoidCallback sendLeftDown) {
    _isFloatingLeftButtonDown = true;
    sendLeftDown();
  }

  /// Releases a held floating Left mouse button at most once.
  void handleFloatingLeftUp({
    required VoidCallback sendLeftUp,
    VoidCallback? onStopEdgeCrawl,
  }) {
    onStopEdgeCrawl?.call();
    if (!_isFloatingLeftButtonDown) return;
    _isFloatingLeftButtonDown = false;
    sendLeftUp();
  }

  void handleTouchLeftDragStart(VoidCallback sendLeftDown) {
    _isTouchLeftDragDown = true;
    sendLeftDown();
  }

  /// Releases an active touch-gesture Left drag at most once.
  void handleTouchLeftDragEnd({
    required VoidCallback sendLeftUp,
    VoidCallback? onStopEdgeCrawl,
  }) {
    onStopEdgeCrawl?.call();
    if (!_isTouchLeftDragDown) return;
    _isTouchLeftDragDown = false;
    sendLeftUp();
  }

  /// Synchronously resets [VibeIosTouchGestureRegion] (e.g. display switch).
  void resetTouchGestureRegion() {
    if (_disposed) return;
    touchResetSignal.value++;
  }

  /// Synchronously resets [VibeIosFloatingMouseOverlay] so all held button &
  /// scroll-rail pointer IDs clear and emit `up` / `scrollCancel` immediately.
  void resetFloatingMouseOverlay() {
    if (_disposed) return;
    floatingMouseResetSignal.value++;
  }

  /// Coordinates full teardown for background lifecycle, reconnect activation,
  /// view-only lock, or page disposal while guaranteeing a held floating Left
  /// button never emits duplicate `MouseUp` events.
  void resetForLifecycleOrReconnect({
    required bool sendUp,
    required void Function(bool sendUp) releaseResidualDrags,
    required void Function(bool emitEnd) endResidualScroll,
  }) {
    if (sendUp) {
      resetFloatingMouseOverlay();
      resetTouchGestureRegion();
    } else {
      _isFloatingLeftButtonDown = false;
      _isTouchLeftDragDown = false;
    }
    endResidualScroll(sendUp);
    releaseResidualDrags(sendUp);
  }

  /// Fallback release invoked inside `_releaseActiveTouchDrags` for any held
  /// left-button state not already cleared by widget-level reset callbacks.
  void releaseResidualLeftButtons({
    required bool sendUp,
    required VoidCallback sendLeftUp,
  }) {
    if (_isFloatingLeftButtonDown) {
      _isFloatingLeftButtonDown = false;
      if (sendUp) {
        sendLeftUp();
      }
    }
    if (_isTouchLeftDragDown) {
      _isTouchLeftDragDown = false;
      if (sendUp) {
        sendLeftUp();
      }
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    touchResetSignal.dispose();
    floatingMouseResetSignal.dispose();
  }
}

/// Testable state machine orchestrating iOS PiP lifecycle, auto-start sync,
/// native event transitions, and throttled single-flight software BGRA bypass.
class VibeIosPipStateController extends ChangeNotifier {
  VibeIosPipStateController({
    VibeIosPipHostBackend? backend,
    DateTime Function()? nowProvider,
    Duration softFrameMinInterval = const Duration(milliseconds: 66),
  })  : _backend = backend ?? const _MethodChannelVibeIosPipHostBackend(),
        _nowProvider = nowProvider ?? DateTime.now,
        _softFrameMinInterval = softFrameMinInterval;

  static const int kMaxSoftFrameDimension = 8192;

  final VibeIosPipHostBackend _backend;
  final DateTime Function() _nowProvider;
  final Duration _softFrameMinInterval;

  VibeIosPipStateSnapshot _snapshot = VibeIosPipStateSnapshot.initial;
  VibeIosPipStateSnapshot get snapshot => _snapshot;

  bool _initialized = false;
  bool _disposed = false;
  bool _teardownSent = false;
  bool _sessionActive = false;
  int _activeHandleId = 0;
  bool _softFrameInFlight = false;
  DateTime? _lastSoftFrameSentAt;

  void _updateSnapshot(VibeIosPipStateSnapshot next) {
    if (_disposed) return;
    final changed = next.supported != _snapshot.supported ||
        next.status != _snapshot.status ||
        next.autoStart != _snapshot.autoStart ||
        next.lastFailureReason != _snapshot.lastFailureReason;
    _snapshot = next;
    if (changed) {
      notifyListeners();
    }
  }

  Future<VibeIosPipStateSnapshot> initialize({
    int handleId = 0,
    bool sessionActive = false,
  }) async {
    if (_disposed) return _snapshot;
    _activeHandleId = handleId;
    _sessionActive = sessionActive;

    final supported = await _backend.isPipSupported();
    final autoStart = supported ? await _backend.getPipAutoStart() : false;
    if (_disposed) return _snapshot;

    _initialized = true;
    _teardownSent = false;
    if (!supported) {
      _updateSnapshot(
        const VibeIosPipStateSnapshot(
          supported: false,
          status: VibeIosPipStatus.unsupported,
          autoStart: false,
        ),
      );
      return _snapshot;
    }

    _updateSnapshot(
      VibeIosPipStateSnapshot(
        supported: true,
        status: VibeIosPipStatus.inactive,
        autoStart: autoStart,
      ),
    );
    if (autoStart && _sessionActive) {
      await _backend.setPipAutoStart(
        enabled: true,
        handleId: _activeHandleId > 0 ? _activeHandleId : null,
        sessionActive: true,
      );
    }
    return _snapshot;
  }

  Future<({bool ok, String? reason})> startPip({int? handleId}) async {
    if (_disposed) return (ok: false, reason: 'disposed');
    if (!_initialized) {
      await initialize(
        handleId: handleId ?? _activeHandleId,
        sessionActive: true,
      );
      if (_disposed) return (ok: false, reason: 'disposed');
    }
    if (!_snapshot.supported) {
      _updateSnapshot(
        _snapshot.copyWith(
          supported: false,
          status: VibeIosPipStatus.unsupported,
          autoStart: false,
          lastFailureReason: 'unsupported',
        ),
      );
      return (ok: false, reason: 'unsupported');
    }

    _sessionActive = true;
    _teardownSent = false;
    if (handleId != null && handleId > 0) {
      _activeHandleId = handleId;
    }
    _updateSnapshot(
      _snapshot.copyWith(
        status: VibeIosPipStatus.starting,
        clearFailureReason: true,
      ),
    );

    final res = await _backend.startPip(
      handleId: _activeHandleId > 0 ? _activeHandleId : null,
      autoStart: _snapshot.autoStart,
    );
    if (_disposed) return (ok: false, reason: 'disposed');
    if (!res.ok) {
      final reason = res.reason ?? 'system_error';
      if (reason == 'unsupported') {
        _updateSnapshot(
          _snapshot.copyWith(
            supported: false,
            status: VibeIosPipStatus.unsupported,
            autoStart: false,
            lastFailureReason: reason,
          ),
        );
      } else {
        _updateSnapshot(
          _snapshot.copyWith(
            status: VibeIosPipStatus.failed,
            lastFailureReason: reason,
          ),
        );
      }
    }
    return res;
  }

  Future<bool> stopPip({bool teardown = false}) async {
    if (teardown) {
      if (_teardownSent) return true;
      _teardownSent = true;
      _sessionActive = false;
      _activeHandleId = 0;
      _softFrameInFlight = false;
      _lastSoftFrameSentAt = null;
      if (!_disposed) {
        _updateSnapshot(
          _snapshot.copyWith(
            status: _snapshot.supported
                ? VibeIosPipStatus.inactive
                : VibeIosPipStatus.unsupported,
            clearFailureReason: true,
          ),
        );
      }
      return await _backend.stopPip(teardown: true);
    }

    final ok = await _backend.stopPip(teardown: false);
    if (!_disposed && _snapshot.supported) {
      _updateSnapshot(
        _snapshot.copyWith(
          status: VibeIosPipStatus.inactive,
          clearFailureReason: true,
        ),
      );
    }
    return ok;
  }

  Future<bool> setAutoStart(
    bool enabled, {
    int? handleId,
    bool? sessionActive,
  }) async {
    if (_disposed) return false;
    if (enabled && !_snapshot.supported) return false;

    if (handleId != null && handleId > 0) {
      _activeHandleId = handleId;
    }
    if (sessionActive != null) {
      _sessionActive = sessionActive;
    }
    _teardownSent = false;

    final ok = await _backend.setPipAutoStart(
      enabled: enabled,
      handleId: _activeHandleId > 0 ? _activeHandleId : null,
      sessionActive: _sessionActive,
    );
    if (_disposed) return false;
    if (ok) {
      _updateSnapshot(_snapshot.copyWith(autoStart: enabled));
    }
    return ok;
  }

  Future<void> syncSessionActiveHandle(
    int handleId, {
    bool sessionActive = true,
  }) async {
    if (_disposed) return;
    final changed =
        handleId != _activeHandleId || sessionActive != _sessionActive;
    _activeHandleId = handleId;
    _sessionActive = sessionActive;
    if (sessionActive) {
      _teardownSent = false;
    }
    if (!_initialized || !_snapshot.supported) return;
    if (changed &&
        (_snapshot.autoStart || _snapshot.isActive || _snapshot.isStarting)) {
      await _backend.setPipAutoStart(
        enabled: _snapshot.autoStart,
        handleId: _activeHandleId > 0 ? _activeHandleId : null,
        sessionActive: _sessionActive,
      );
    }
  }

  /// Processes a native `pipStateChanged` event map and returns the normalized
  /// state string (`active` | `restored` | `stopped` | `failed`) if handled.
  String? handleNativeEvent(Map<dynamic, dynamic> event) {
    if (_disposed) return null;
    if (event['type']?.toString() != 'pipStateChanged') return null;
    final state = event['state']?.toString() ?? '';
    final reason = event['reason']?.toString();
    switch (state) {
      case 'active':
        _updateSnapshot(
          _snapshot.copyWith(
            supported: true,
            status: VibeIosPipStatus.active,
            clearFailureReason: true,
          ),
        );
        return 'active';
      case 'restored':
        _updateSnapshot(
          _snapshot.copyWith(
            status: VibeIosPipStatus.inactive,
            clearFailureReason: true,
          ),
        );
        return 'restored';
      case 'stopped':
        _updateSnapshot(
          _snapshot.copyWith(
            status: _snapshot.supported
                ? VibeIosPipStatus.inactive
                : VibeIosPipStatus.unsupported,
            clearFailureReason: true,
          ),
        );
        return 'stopped';
      case 'dismissed':
        _sessionActive = false;
        _updateSnapshot(
          _snapshot.copyWith(
            status: _snapshot.supported
                ? VibeIosPipStatus.inactive
                : VibeIosPipStatus.unsupported,
            clearFailureReason: true,
          ),
        );
        return 'dismissed';
      case 'failed':
        if (reason == 'unsupported') {
          _updateSnapshot(
            _snapshot.copyWith(
              supported: false,
              status: VibeIosPipStatus.unsupported,
              autoStart: false,
              lastFailureReason: reason,
            ),
          );
        } else {
          _updateSnapshot(
            _snapshot.copyWith(
              status: VibeIosPipStatus.failed,
              lastFailureReason: reason ?? 'system_error',
            ),
          );
        }
        return 'failed';
      default:
        return null;
    }
  }

  /// Forwards a software-decoded BGRA frame to native `AVSampleBufferDisplayLayer`
  /// when PiP is active/starting or auto-start is armed, enforcing single-flight
  /// backpressure, ~15fps throttling, and strict bounds checking.
  bool onSoftRgbaFrame(int display, Uint8List bgra, int width, int height) {
    if (_disposed || !_snapshot.shouldFeedSoftFrames || _softFrameInFlight) {
      return false;
    }
    if (width < 1 ||
        width > kMaxSoftFrameDimension ||
        height < 1 ||
        height > kMaxSoftFrameDimension) {
      return false;
    }
    final stride = width * 4;
    final requiredBytes = stride * height;
    if (bgra.length < requiredBytes) {
      return false;
    }
    final now = _nowProvider();
    if (_lastSoftFrameSentAt != null &&
        now.difference(_lastSoftFrameSentAt!) < _softFrameMinInterval) {
      return false;
    }

    _softFrameInFlight = true;
    _lastSoftFrameSentAt = now;
    final frameCopy = Uint8List.fromList(
      Uint8List.sublistView(bgra, 0, requiredBytes),
    );
    unawaited(
      _backend
          .feedPipSoftFrame(
        bytes: frameCopy,
        width: width,
        height: height,
        stride: stride,
      )
          .whenComplete(() {
        _softFrameInFlight = false;
      }),
    );
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    if (!_teardownSent) {
      unawaited(stopPip(teardown: true));
    }
    super.dispose();
  }
}

/// Builds the locked Always-Dark Cinema Chrome [ThemeData] (`Brightness.dark` +
/// [VibeGlassTheme.cinema]) for the iOS/iPadOS remote desktop viewport so iOS
/// Light Mode never bleaches remote overlays, sheets, or controls.
ThemeData buildVibeIosDarkroomTheme(ThemeData base) {
  const cinema = VibeGlassTheme.cinema;
  const darkScheme = ColorScheme.dark(
    primary: Color(0xFFFFFFFF),
    onPrimary: Color(0xFF111318),
    secondary: Color(0xFFE5E7EB),
    onSecondary: Color(0xFF111318),
    error: Color(0xFFFB7185),
    onError: Colors.white,
    surface: Color(0xFF1A1D24),
    onSurface: Color(0xFFF3F5F9),
  );
  final nextExtensions = Map<Object, ThemeExtension<dynamic>>.of(
    base.extensions,
  )..[VibeGlassTheme] = cinema;
  return base.copyWith(
    brightness: Brightness.dark,
    colorScheme: darkScheme,
    scaffoldBackgroundColor: kColorCanvas,
    canvasColor: const Color(0xFF1A1D24),
    cardColor: const Color(0xFF232630),
    dividerColor: const Color.fromRGBO(255, 255, 255, 0.10),
    extensions: nextExtensions.values,
  );
}

/// Ref-counted [ValueNotifier] for remote session cover backdrops (`I08a`).
///
/// External overlays (such as `VibeGlassLoadingCard` mounted in a global
/// `SmartDialog` Overlay) may unmount one or more frames *after* the owning
/// [VibeIosRemotePage] has been disposed. Calling [disposeWhenUnobserved]
/// suppresses further writes and disposes immediately when no listeners remain,
/// or deterministically the instant the last listener calls [removeListener] —
/// eliminating `ValueNotifier was used after being disposed` exceptions.
class VibeDeferredCoverNotifier extends ValueNotifier<Uint8List?> {
  VibeDeferredCoverNotifier([super.value]);

  bool _disposeRequested = false;
  bool _isDisposed = false;

  bool get isDisposed => _isDisposed;
  bool get isDisposePending => _disposeRequested && !_isDisposed;

  @override
  set value(Uint8List? newValue) {
    if (_disposeRequested || _isDisposed) return;
    super.value = newValue;
  }

  void disposeWhenUnobserved() {
    if (_isDisposed) return;
    _disposeRequested = true;
    if (!hasListeners) {
      _isDisposed = true;
      super.dispose();
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    if (_isDisposed) return;
    super.removeListener(listener);
    if (_disposeRequested && !hasListeners && !_isDisposed) {
      _isDisposed = true;
      super.dispose();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _disposeRequested = true;
    _isDisposed = true;
    super.dispose();
  }
}

/// Forces all descendants inside the remote viewport to inherit the locked
/// darkroom theme (`Brightness.dark` + `VibeGlassTheme.dark`), isolating remote
/// overlays from iOS Light Mode.
class VibeIosDarkroomShellScope extends StatelessWidget {
  const VibeIosDarkroomShellScope({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: buildVibeIosDarkroomTheme(Theme.of(context)),
      child: child,
    );
  }
}

/// Minimal `44pt` darkroom accessory strip pinned above the iOS soft keyboard
/// until `IOS-12` mounts the full dual-mode `VibeIosKeyboardDock`, giving
/// iPhone users an explicit `>= 44×44pt` dismiss button.
class VibeIosSoftKeyboardDismissBar extends StatelessWidget {
  const VibeIosSoftKeyboardDismissBar({
    super.key,
    required this.onDismiss,
  });

  final VoidCallback onDismiss;

  static const Key barKey = Key('vibe_ios_soft_kb_dismiss_bar');
  static const Key dismissButtonKey = Key('vibe_ios_soft_kb_dismiss_btn');

  @override
  Widget build(BuildContext context) {
    final l10n = VibeL10n.of(context);
    final viewPadding = MediaQuery.paddingOf(context);
    return Container(
      key: barKey,
      width: double.infinity,
      padding: EdgeInsets.only(
        left: viewPadding.left + 14,
        right: viewPadding.right + 4,
      ),
      decoration: const BoxDecoration(
        color: Color(0xFF1A1D24),
        border: Border(
          top: BorderSide(color: Color(0xFF2B303C), width: 0.5),
          bottom: BorderSide(color: Color(0xFF2B303C), width: 0.5),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.keyboard_rounded,
            size: 16,
            color: Color(0xFFFFFFFF),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.iosBottomKeyboard,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFFF3F5F9),
              ),
            ),
          ),
          Tooltip(
            message: l10n.iosDismissKeyboardTooltip,
            child: Semantics(
              button: true,
              label: l10n.iosDismissKeyboardTooltip,
              child: GestureDetector(
                key: dismissButtonKey,
                behavior: HitTestBehavior.opaque,
                onTap: onDismiss,
                child: const SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: Color(0xFFF3F5F9),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// macOS desktop hotkey shortcuts dispatched from the bottom bar, three-finger
/// swipe, and action sheet (`IOS-11` / `IOS-19`).
enum VibeIosBottomHotkeyAction {
  spacePrev,
  spaceNext,
  missionControl,
  showDesktop,
}

/// Resolves the macOS Space-switch action for a 3-finger horizontal swipe on
/// the remote canvas (`IOS-19`).
///
/// Mirrors native macOS trackpad Space switching:
/// - Natural scroll ON (default): swipe left -> Next Space (`Ctrl+Right`),
///   swipe right -> Previous Space (`Ctrl+Left`).
/// - Natural scroll OFF: swipe left -> Previous Space (`Ctrl+Left`),
///   swipe right -> Next Space (`Ctrl+Right`).
VibeIosBottomHotkeyAction resolveVibeIosThreeFingerSpaceAction({
  required bool isSwipeLeft,
  required bool naturalScroll,
}) {
  final goNext = naturalScroll ? isSwipeLeft : !isSwipeLeft;
  return goNext
      ? VibeIosBottomHotkeyAction.spaceNext
      : VibeIosBottomHotkeyAction.spacePrev;
}

/// Dispatches `Ctrl+Left` / `Ctrl+Right` (Spaces), `Ctrl+Up` (Mission Control),
/// or `Cmd+F3` (Show Desktop) while enforcing `viewOnly` and remote keyboard
/// permission checks.
bool dispatchVibeIosBottomHotkey({
  required VibeIosBottomHotkeyAction action,
  required bool viewOnly,
  required bool keyboardPermissionAllowed,
  required Future<void> Function({
    required String name,
    required bool ctrl,
    required bool command,
  }) sendKey,
  required VoidCallback onDenied,
}) {
  if (viewOnly || !keyboardPermissionAllowed) {
    onDenied();
    return false;
  }
  switch (action) {
    case VibeIosBottomHotkeyAction.spacePrev:
      unawaited(sendKey(name: 'VK_LEFT', ctrl: true, command: false));
      return true;
    case VibeIosBottomHotkeyAction.spaceNext:
      unawaited(sendKey(name: 'VK_RIGHT', ctrl: true, command: false));
      return true;
    case VibeIosBottomHotkeyAction.missionControl:
      unawaited(sendKey(name: 'VK_UP', ctrl: true, command: false));
      return true;
    case VibeIosBottomHotkeyAction.showDesktop:
      unawaited(sendKey(name: 'VK_F3', ctrl: false, command: true));
      return true;
  }
}

/// Primary iOS / iPadOS remote desktop viewport (`P08` / `P12` Darkroom).
///
/// Upholds the P0 Host-Faithful Display invariant (zero automatic calls to
/// `sessionChangeResolution`), preserves IOS-4 zero-copy `CAMetalLayer`
/// underlay hole-punching and IOS-8 PiP background render pausing 100%, and
/// mounts the locked darkroom chrome: top-left 4-bar signal badge, floating
/// mouse buttons + continuous vertical scroll rail, and fixed 4-slot bottom
/// action bar (all zero per-frame blur over remote video).
class VibeIosRemotePage extends StatefulWidget {
  const VibeIosRemotePage({
    super.key,
    required this.id,
    this.loginMethod = '',
    this.password,
    this.isSharedPassword,
    this.forceRelay,
    this.takeoverActiveSession = false,
    this.bottomSlot,
  });

  final String id;
  final String loginMethod;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;
  final bool takeoverActiveSession;

  /// Reserved bottom overlay slot for IOS-6 (Voice/Prompt direct bar & custom
  /// dev combos bar).
  final Widget? bottomSlot;

  @override
  State<VibeIosRemotePage> createState() => _VibeIosRemotePageState();
}

class _VibeIosRemotePageState extends State<VibeIosRemotePage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  MethodChannel get _iosHostChannel => VibeMobileHostChannel.hostChannel;
  EventChannel get _iosEventsChannel => VibeMobileHostChannel.eventsChannel;

  final _uniqueKey = UniqueKey();
  final _blockableOverlayState = BlockableOverlayState();
  final _keyboardVisibilityController = KeyboardVisibilityController();
  late final StreamSubscription<bool> _keyboardSubscription;
  final FocusNode _mobileFocusNode = FocusNode();
  final FocusNode _physicalFocusNode = FocusNode();

  // IOS-12: Unified Dual-Mode Keyboard Dock (Direct-Cursor IME + 2-Page Mac
  // Virtual Keyboard + Configurable Quick Shortcut System).
  late final VibeIosDirectImeController _directImeController;
  late final VibeIosVirtualMacKeyboardController _virtualKeyboardController;
  bool _keyboardDockOpen = false;
  VibeIosKeyboardDockTab _keyboardDockTab = VibeIosKeyboardDockTab.ime;
  bool _shortcutStripInKb = true;
  bool _shortcutStripPinned = false;
  List<VibeIosQuickAction> _quickActions = const <VibeIosQuickAction>[];

  Timer? _softKbTimer;
  Timer? _iosKeyboardWorkaroundTimer;
  Orientation? _currentOrientation;

  // IOS-4 native CAMetalLayer underlay viewport & layout sync.
  final GlobalKey _canvasViewportKey = GlobalKey();
  Worker? _iosDisplayWorker;
  Worker? _iosOutputPtrWorker;
  Worker? _iosReconnectWorker;
  Worker? _iosFirstImageWaitWorker;
  Worker? _androidDialogWorker;
  bool _iosMetalSyncScheduled = false;

  // IOS-5 native network/wake EventChannel stream.
  StreamSubscription<dynamic>? _iosEventsSubscription;

  // IOS-8 system Picture-in-Picture controller & lifecycle tracker.
  late final VibeIosPipStateController _pipController;
  late final VibeIosClipboardCoordinator _clipboardCoordinator;
  AppLifecycleState _appLifecycleState = AppLifecycleState.resumed;
  bool _wasPipActiveDuringBackground = false;
  OverlayEntry? _clipboardDeniedBannerEntry;
  Timer? _clipboardDeniedBannerTimer;

  // Manual resolution restore tracker (only populated on explicit manual
  // resolution changes; never triggered automatically on connect/rotate).
  final Map<int, Resolution> _originalResolutionsByDisplay = {};

  // Virtual display creation auto-switch state.
  Set<String>? _pendingAutoSwitchPrevVirtualKeys;
  Timer? _pendingAutoSwitchTimer;

  // UI overlay state (zero BackdropFilter).
  bool _bottomBarLandscapeCollapsed = false;
  bool _controlCenterOpen = false;
  bool _diagnosticsOpen = false;
  bool _shortcutManagerOpen = false;
  bool _longPromptSheetOpen = false;
  bool _exitConfirmInFlight = false;
  VibeIosPromptDeliveryMode _promptDeliveryMode =
      VibeIosPromptDeliveryMode.directInput;

  // IOS-6 / IOS-11 / IOS-17: External peripherals, touch scroll & viewport snap.
  VibeIosExternalPeripheralState _externalPeripherals =
      VibeIosExternalPeripheralState.none;
  final VibeIosSmoothScrollAccumulator _touchScrollAccumulator =
      VibeIosSmoothScrollAccumulator();
  final VibeIosDirectDragGuard _directDragGuard = VibeIosDirectDragGuard();
  final VibeIosRemoteInputResetCoordinator _inputResetCoordinator =
      VibeIosRemoteInputResetCoordinator();
  bool _isDirectDragActive = false;
  Offset? _lastDirectDragLocalPos;
  bool _isSingleFingerTrackpadMoving = false;
  late final VibeIosEdgeCrawlController _edgeCrawlController;
  Timer? _touchScrollMomentumTimer;
  int _touchScrollMomentumLastUs = 0;
  int _lastScrollReceiveWallUs = 0;
  double _nonMacScrollIntegral = 0.0;

  late final AnimationController _viewportSnapController;
  double _snapFromScale = 1.0;
  double _snapFromX = 0.0;
  double _snapFromY = 0.0;
  double _snapToScale = 1.0;
  double _snapToX = 0.0;
  double _snapToY = 0.0;

  // IOS-6 / IOS-16: Bottom-panel (keyboard dock & portrait action sheet)
  // flush-docking & anti-occlusion canvas pan state.
  final GlobalKey _keyboardDockPanelKey = GlobalKey();
  final GlobalKey _actionSheetPanelKey = GlobalKey();
  double? _preKeyboardCanvasY;
  double? _preKeyboardCanvasScale;
  double _lastAppliedKeyboardInset = 0.0;
  double _pendingKeyboardOcclusionFallback = 0.0;
  _VibeIosBottomOcclusionSource _lastAppliedOcclusionSource =
      _VibeIosBottomOcclusionSource.none;
  bool _keyboardOcclusionSyncScheduled = false;
  bool _forceKeyboardOcclusionSync = false;
  bool _applyingBottomOcclusion = false;
  ViewStyle? _lastOcclusionViewStyle;
  double? _lastOcclusionDisplayScale;
  double? _lastOcclusionDevicePixelRatio;

  // Sub-route & handoff lifecycle guards (P1-1 & P2-1).
  bool _handedOffToFileTransfer = false;
  bool _obscuredBySubRoute = false;
  late final SessionID _ownedSessionId;

  // IOS-7: Isolated port-forward tunnel controller (dedicated SessionID).
  VibePortForwardTunnelController? _portForwardController;

  // Drives reactive rebuilds inside `BlockableOverlay`'s `OverlayEntry`
  // because Flutter's `Overlay` only reads `initialEntries` once in `initState`.
  final ValueNotifier<int> _uiRevision = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    if (!mounted) return;
    super.setState(fn);
    _uiRevision.value++;
  }

  // Control Center & Phase 2B Darkroom preferences + live session options.
  VibeIosTouchMode _touchMode = VibeIosTouchMode.trackpad;
  bool _showMouseButtons = true;
  double _pointerSensitivity = kVibeIosDefaultPointerSensitivity;
  VibeIosCursorSizePreset _cursorSizePreset = VibeIosCursorSizePreset.medium;
  bool _naturalScroll = true;
  bool _showSignalBadge = true;
  VibeIosOrientationLock _orientationLock = VibeIosOrientationLock.auto;
  VibeQualityPreset _qualityPreset = VibeQualityPreset.balanced;
  int _maxBitrateMbps = kVibeDefaultBitrateMbps;
  VibeTargetFps _targetFps = VibeTargetFps.fps60;
  VibeRetinaCaptureMode _retinaCaptureMode = VibeRetinaCaptureMode.auto;
  String _viewStyle = kRemoteViewStyleAdaptive;
  bool _clipboardSyncEnabled = true;
  bool _autoClipboardSyncEnabled = true;
  bool _remoteMuted = false;
  bool _lockAfterDisconnect = false;

  // AND-3: Android Pointer Capture, PC Keyboard Ctrl<->Cmd swap & Foldable Tabletop posture.
  bool _androidPointerCaptureEnabled = true;
  bool _androidPcKeyboardSwapEnabled = false;
  bool _portForwardSheetOpen = false;
  bool? _lastPointerCaptureRequested;
  VibeAndroidPostureState _androidPosture = VibeAndroidPostureState.flat;
  VibeAndroidTabletopPanelMode _tabletopPanelMode =
      VibeAndroidTabletopPanelMode.trackpad;

  // P2P Diagnostics bridge & polling state.
  final VibeP2pDiagnosticsBridge _diagBridge =
      const BindVibeP2pDiagnosticsBridge();
  VibeP2pDiagnosticsSnapshot _diagSnapshot = VibeP2pDiagnosticsSnapshot.empty;
  Timer? _diagPollTimer;
  bool _isManualRetryingP2p = false;
  final VibeDeferredCoverNotifier _vibeCachedCoverNotifier =
      VibeDeferredCoverNotifier(null);

  Future<void> _loadCachedCoverForSession() async {
    Uint8List? coverBytes;
    try {
      coverBytes =
          await VibeDeviceCoverStore.readCachedCoverBytesFromDisk(widget.id);
    } catch (_) {
      coverBytes = null;
    }
    if (!mounted) return;
    _vibeCachedCoverNotifier.value = coverBytes;
  }

  InputModel get inputModel => gFFI.inputModel;
  SessionID get sessionId => gFFI.sessionId;

  @override
  void initState() {
    super.initState();
    initSharedStates(widget.id);
    gFFI.chatModel.voiceCallStatus.value = VoiceCallStatus.notStarted;
    gFFI.dialogManager.loadMobileActionsOverlayVisible();

    _touchMode = VibeIosTouchModePreference.load();
    _showMouseButtons = VibeIosRemoteV2Preferences.loadShowMouseButtons();
    _pointerSensitivity = VibeIosRemoteV2Preferences.loadPointerSensitivity();
    _cursorSizePreset = VibeIosRemoteV2Preferences.loadCursorSize();
    _naturalScroll = VibeIosRemoteV2Preferences.loadNaturalScroll();
    _showSignalBadge = VibeIosRemoteV2Preferences.loadShowSignalBadge();
    _keyboardDockTab = VibeIosKeyboardDockTab.parse(
      VibeIosRemoteV2Preferences.loadKeyboardTab(),
    );
    _shortcutStripInKb = VibeIosRemoteV2Preferences.loadShortcutStripInKb();
    _shortcutStripPinned = VibeIosRemoteV2Preferences.loadShortcutStripPinned();
    _autoClipboardSyncEnabled =
        VibeIosRemoteV2Preferences.loadAutoClipboardSync();
    _quickActions = VibeIosQuickActionsPreference.load(l10n: VibeL10n.current);
    _directImeController = VibeIosDirectImeController(
      onSendKey: _handleDirectImeSendKey,
      onSendString: _handleDirectImeSendString,
      isInputAllowed: () =>
          inputModel.keyboardInputAllowed &&
          !gFFI.ffiModel.viewOnly &&
          gFFI.ffiModel.permissions['keyboard'] != false,
    );
    _virtualKeyboardController = VibeIosVirtualMacKeyboardController(
      onModifierHoldChange: _handleVirtualModifierHoldChange,
      isInputAllowed: () =>
          !gFFI.ffiModel.viewOnly &&
          gFFI.ffiModel.permissions['keyboard'] != false,
    );

    _ownedSessionId = gFFI.sessionId;
    _edgeCrawlController = VibeIosEdgeCrawlController(
      queryCrawlVelocity: _queryDragEdgeCrawlVelocity,
      onCrawlStep: _handleDragEdgeCrawlStep,
    );
    _viewportSnapController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    )..addListener(_onViewportSnapTick);
    _pipController = VibeIosPipStateController()..addListener(_onPipStateChanged);
    gFFI.iosPipSoftFrameCallback = _pipController.onSoftRgbaFrame;
    _clipboardCoordinator = VibeIosClipboardCoordinator(
      bridge: const MethodChannelVibeIosClipboardBridge(),
      sendUpstreamClipboard: (jsonPayload) => bind.sessionSetCommon(
        sessionId: _ownedSessionId,
        key: 'vibe-ios-send-clipboard',
        value: jsonPayload,
      ),
      isSessionReady: () =>
          mounted &&
          !_handedOffToFileTransfer &&
          !gFFI.ffiModel.waitForFirstImage.value &&
          !gFFI.ffiModel.vibeReconnectState.value.active,
      isClipboardSyncEnabled: () => _clipboardSyncEnabled,
      isAutoClipboardSyncEnabled: () => _autoClipboardSyncEnabled,
      isViewOnly: () => gFFI.ffiModel.viewOnly,
      isClipboardPermissionAllowed: () =>
          gFFI.ffiModel.permissions['clipboard'] != false,
      isKeyboardPermissionAllowed: () =>
          gFFI.ffiModel.permissions['keyboard'] != false,
      onAutoSyncOutcome: _handleAutoClipboardSyncOutcome,
    );
    gFFI.iosDownlinkClipboardCallback = _handleIosDownlinkClipboard;
    unawaited(
      _pipController.initialize(
        handleId: gFFI.iosRenderTexture.activeOutputPtr.value,
        sessionActive: false,
      ),
    );

    gFFI.ffiModel.updateEventListener(sessionId, widget.id);
    gFFI.start(
      widget.id,
      loginMethod: widget.loginMethod,
      password: widget.password,
      isSharedPassword: widget.isSharedPassword,
      forceRelay: widget.forceRelay,
      takeoverActiveSession: widget.takeoverActiveSession,
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      if (!mounted || gFFI.ffiModel.isVibeAutoReconnectBlocked) return;
      gFFI.dialogManager.showLoading(
        translate('Connecting...'),
        onCancel: closeConnection,
        coverBytesListenable: _vibeCachedCoverNotifier,
      );
      unawaited(_loadCachedCoverForSession());
    });

    WakelockManager.enable(_uniqueKey);
    _physicalFocusNode.requestFocus();
    HardwareKeyboard.instance.addHandler(_handleLocalKeyEvent);
    gFFI.inputModel.listenToMouse(true);
    gFFI.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    _keyboardSubscription =
        _keyboardVisibilityController.onChange.listen(_onSoftKeyboardChanged);
    gFFI.chatModel
        .changeCurrentKey(MessageKey(widget.id, ChatModel.clientModeID));
    _blockableOverlayState.applyFfi(gFFI);

    gFFI.imageModel.addCallbackOnFirstImage((String peerId) {
      gFFI.recordingModel
          .updateStatus(bind.sessionGetIsRecording(sessionId: gFFI.sessionId));
      if (gFFI.recordingModel.start) {
        showToast(translate('Automatically record outgoing sessions'));
      }
      if (mounted) {
        registerSessionShortcutActions(gFFI);
        unawaited(
          _refreshSessionOptions().then((_) {
            if (!mounted) return;
            unawaited(_clipboardCoordinator.onSessionReady());
          }),
        );
        _syncTouchModeToFfiModel();
        _syncAndroidPipAspectRatio();
        unawaited(
          _pipController.syncSessionActiveHandle(
            gFFI.iosRenderTexture.activeOutputPtr.value,
            sessionActive: true,
          ),
        );
      }
    });

    WidgetsBinding.instance.addObserver(this);
    inputModel.keyboardInputAllowed = true;

    gFFI.canvasModel.addListener(_onIosCanvasModelChanged);
    gFFI.ffiModel.addListener(_onFfiModelChanged);
    _iosDisplayWorker = ever(CurrentDisplayState.find(widget.id), (int d) {
      _edgeCrawlController.stop();
      _cancelViewportSnapAnimation();
      _inputResetCoordinator.resetTouchGestureRegion();
      gFFI.iosRenderTexture.updateCurrentDisplay(d);
      _syncAndroidPipAspectRatio();
      _scheduleIosMetalCanvasSync();
    });
    _iosOutputPtrWorker =
        ever(gFFI.iosRenderTexture.activeOutputPtr, (int ptr) {
      if (!mounted) return;
      unawaited(
        _pipController.syncSessionActiveHandle(
          ptr,
          sessionActive: !gFFI.ffiModel.waitForFirstImage.value,
        ),
      );
    });
    _iosReconnectWorker = ever(
      gFFI.ffiModel.vibeReconnectState,
      (state) {
        _syncAndroidPointerCapture();
        if (state.active) {
          _virtualKeyboardController.clearModifiers();
          _resetRemoteInputForLifecycleOrReconnect(sendUp: true);
          _clipboardCoordinator.onSessionReconnecting();
        } else if (mounted && !gFFI.ffiModel.waitForFirstImage.value) {
          // Defer one frame so `handlePeerInfo` finishes flipping
          // `waitForFirstImage.value = true` synchronously right after
          // `resetReconnectOnConnected()`; if a fresh video stream is still
          // pending, `callbacksOnFirstImage` will invoke `onSessionReady()`.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted ||
                gFFI.ffiModel.vibeReconnectState.value.active ||
                gFFI.ffiModel.waitForFirstImage.value) {
              return;
            }
            unawaited(
              _refreshSessionOptions().then((_) {
                if (!mounted) return;
                unawaited(_clipboardCoordinator.onSessionReady());
              }),
            );
          });
        }
      },
    );
    _iosFirstImageWaitWorker = ever(
      gFFI.ffiModel.waitForFirstImage,
      (bool waiting) {
        if (waiting) {
          _clipboardCoordinator.onSessionReconnecting();
        }
        _syncAndroidPointerCapture();
      },
    );
    if (isAndroid) {
      _androidDialogWorker = ever(
        gFFI.dialogManager.hasOpenDialogs,
        (_) => _syncAndroidPointerCapture(),
      );
    }

    _subscribeIosNativeEvents();
    unawaited(_queryInitialExternalPeripherals());
    if (isAndroid) {
      _loadAndroidControlPreferences();
      unawaited(VibeMobileHostChannel.setClientSessionActive(true));
      unawaited(VibeMobileHostChannel.setGestureExclusionZones(enabled: true));
      unawaited(_queryInitialAndroidPosture());
    }
  }

  @override
  Future<void> dispose() async {
    _resetRemoteInputForLifecycleOrReconnect(sendUp: !_handedOffToFileTransfer);
    _edgeCrawlController.dispose();
    _iosEventsSubscription?.cancel();
    _iosEventsSubscription = null;
    _diagPollTimer?.cancel();
    _diagPollTimer = null;
    _pendingAutoSwitchTimer?.cancel();
    _pendingAutoSwitchTimer = null;
    _softKbTimer?.cancel();
    _softKbTimer = null;
    _iosKeyboardWorkaroundTimer?.cancel();
    _iosKeyboardWorkaroundTimer = null;
    _portForwardController?.dispose();
    _portForwardController = null;

    gFFI.canvasModel.removeListener(_onIosCanvasModelChanged);
    gFFI.ffiModel.removeListener(_onFfiModelChanged);
    _iosDisplayWorker?.dispose();
    _iosDisplayWorker = null;
    _iosOutputPtrWorker?.dispose();
    _iosOutputPtrWorker = null;
    _iosReconnectWorker?.dispose();
    _iosReconnectWorker = null;
    _iosFirstImageWaitWorker?.dispose();
    _iosFirstImageWaitWorker = null;
    _androidDialogWorker?.dispose();
    _androidDialogWorker = null;
    _pipController.removeListener(_onPipStateChanged);

    HardwareKeyboard.instance.removeHandler(_handleLocalKeyEvent);
    WidgetsBinding.instance.removeObserver(this);

    final hadLiveHeldMods =
        _virtualKeyboardController.liveHeldModifiers.isNotEmpty;
    final releaseModsFuture = _virtualKeyboardController.clearModifiersAndWait();

    final handedOff = _handedOffToFileTransfer;
    _dismissClipboardDeniedBanner();
    _clipboardCoordinator.dispose();
    if (gFFI.iosDownlinkClipboardCallback == _handleIosDownlinkClipboard) {
      gFFI.iosDownlinkClipboardCallback = null;
    }
    if (!handedOff) {
      gFFI.iosPipSoftFrameCallback = null;
      gFFI.setIosBackgroundRenderPaused(false);
      unawaited(_pipController.stopPip(teardown: true));
      if (isAndroid) {
        // Synchronously release PointerCapture, gesture exclusions, and ROLE_CLIENT_SESSION
        // before any await so rapid reconnect / route replacement preserves FIFO ordering.
        unawaited(VibeMobileHostChannel.setPointerCapture(false));
        unawaited(VibeMobileHostChannel.setGestureExclusionZones(enabled: false));
        unawaited(VibeMobileHostChannel.setClientSessionActive(false));
      }
      unawaited(gFFI.iosRenderTexture.hideAll());
      // Synchronously dispatch teardown before any awaits so backgrounding
      // during pop cannot leak an active session; when virtual modifiers were
      // held remotely, await their key-up delivery strictly before closing.
      if (hadLiveHeldMods) {
        unawaited(
          releaseModsFuture.whenComplete(
            () => bind.sessionClose(sessionId: _ownedSessionId),
          ),
        );
      } else {
        unawaited(bind.sessionClose(sessionId: _ownedSessionId));
      }
    }
    _viewportSnapController.dispose();
    _pipController.dispose();
    super.dispose();

    _mobileFocusNode.dispose();
    _physicalFocusNode.dispose();
    _directImeController.dispose();
    _virtualKeyboardController.dispose();
    _inputResetCoordinator.dispose();
    _uiRevision.dispose();
    WakelockManager.disable(_uniqueKey);
    await _keyboardSubscription.cancel();

    if (handedOff) {
      // Desktop session teardown already completed before pushReplacement into
      // FileManagerPage; never touch the global `gFFI` singleton now owned by
      // FileManagerPage. Defer cover notifier disposal until any remaining
      // overlay listener unmounts.
      _vibeCachedCoverNotifier.disposeWhenUnobserved();
      return;
    }

    gFFI.dialogManager.hideMobileActionsOverlay(store: false);
    gFFI.inputModel.listenToMouse(false);
    gFFI.imageModel.disposeImage();
    gFFI.cursorModel.disposeImages();
    inputModel.keyboardInputAllowed = true;
    await gFFI.close();
    gFFI.dialogManager.dismissAll();
    _vibeCachedCoverNotifier.disposeWhenUnobserved();
    await SystemChrome.setPreferredOrientations(const []);
    await SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: SystemUiOverlay.values,
    );
    removeSharedStates(widget.id);
    gFFI.chatModel.onVoiceCallClosed('End connection');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appLifecycleState = state;
    if (shouldResetVibeIosInputForLifecycle(state)) {
      _virtualKeyboardController.clearModifiers();
      unawaited(_clipboardCoordinator.onAppLifecycleChanged(state));
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden) {
        _wasPipActiveDuringBackground = _pipController.snapshot.isActive;
        _syncIosBackgroundRenderPause();
        _stopDiagnosticsPolling();
      }
      _resetRemoteInputForLifecycleOrReconnect(sendUp: true);
      _iosMetalSyncScheduled = false;
      _syncAndroidPointerCapture();
    } else if (state == AppLifecycleState.resumed) {
      gFFI.setIosBackgroundRenderPaused(false);
      if (_diagnosticsOpen) {
        _startDiagnosticsPolling();
      }
      unawaited(
        _clipboardCoordinator.onAppLifecycleChanged(AppLifecycleState.resumed),
      );
      _scheduleIosMetalCanvasSync();
      _syncAndroidPointerCapture();
      if (gFFI.ffiModel.vibeReconnectState.value.active) {
        unawaited(
          bind.mainSetCommon(key: 'vibe-network-changed', value: 'wake'),
        );
        gFFI.ffiModel.onSystemWakeOrNetworkChanged('wake');
      }
    }
  }

  void _onPipStateChanged() {
    if (!mounted) return;
    if (_appLifecycleState != AppLifecycleState.resumed &&
        _pipController.snapshot.isActive) {
      _wasPipActiveDuringBackground = true;
    }
    _syncIosBackgroundRenderPause();
    _scheduleIosMetalCanvasSync();
    setState(() {});
  }

  void _syncIosBackgroundRenderPause() {
    final shouldPause = shouldPauseVibeIosFlutterRendering(
      isIOSHost: isIOS,
      lifecycleState: _appLifecycleState,
      isPipActive: _pipController.snapshot.isActive,
    );
    gFFI.setIosBackgroundRenderPaused(shouldPause);
  }

  void _subscribeIosNativeEvents() {
    try {
      _iosEventsSubscription =
          _iosEventsChannel.receiveBroadcastStream().listen(
        (dynamic event) {
          if (!mounted || event is! Map) return;
          final type = event['type']?.toString() ?? '';
          if (type == 'clipboardFocusReady') {
            if (_appLifecycleState == AppLifecycleState.resumed) {
              if (!_clipboardCoordinator.isAppForegroundActive) {
                unawaited(
                  _clipboardCoordinator.onAppLifecycleChanged(
                    AppLifecycleState.resumed,
                  ),
                );
              } else {
                // Multi-Window / Split-Screen / Freeform / DeX (Multi-Resume) or
                // Notification Shade dismissal: AppLifecycleState stayed `resumed`
                // while Android suppressed OnPrimaryClipChangedListener during the
                // unfocused period -> forward the post-focus zero-prompt peek.
                _clipboardCoordinator.onForegroundClipboardChanged(
                  VibeIosClipboardPeek.fromMap(event),
                );
              }
            }
            return;
          }
          if (type == 'clipboardChanged') {
            _clipboardCoordinator.onForegroundClipboardChanged(
              VibeIosClipboardPeek.fromMap(event),
            );
            return;
          }
          if (type == 'inputPeripheralsChanged') {
            _applyExternalPeripheralState(
              VibeIosExternalPeripheralState.fromMap(event),
            );
            return;
          }
          if (type == 'capturedPointer') {
            final captured = VibeAndroidCapturedPointerEvent.fromMap(event);
            if (captured != null) {
              _handleAndroidCapturedPointer(captured);
            }
            return;
          }
          if (type == 'postureChanged') {
            final nextPosture = VibeAndroidPostureState.fromMap(event);
            if (nextPosture != _androidPosture) {
              setState(() => _androidPosture = nextPosture);
            }
            return;
          }
          if (type == 'pipStateChanged') {
            final pipState = _pipController.handleNativeEvent(event);
            if (pipState == null) return;
            final l10n = VibeL10n.current;
            switch (pipState) {
              case 'active':
                _closeAllDrawers();
                _syncAndroidPointerCapture();
                showToast(
                  l10n.iosPipActiveToast,
                  tone: VibeToastTone.success,
                );
                break;
              case 'restored':
                _appLifecycleState = AppLifecycleState.resumed;
                _wasPipActiveDuringBackground = true;
                gFFI.setIosBackgroundRenderPaused(false);
                unawaited(
                  _clipboardCoordinator.onAppLifecycleChanged(
                    AppLifecycleState.resumed,
                  ),
                );
                unawaited(
                  SystemChrome.setEnabledSystemUIMode(
                    SystemUiMode.manual,
                    overlays: const [],
                  ),
                );
                _scheduleIosMetalCanvasSync();
                _syncAndroidPointerCapture();
                _physicalFocusNode.requestFocus();
                showToast(
                  l10n.iosPipRestoredToast,
                  tone: VibeToastTone.success,
                );
                break;
              case 'stopped':
                _syncIosBackgroundRenderPause();
                _syncAndroidPointerCapture();
                if (_appLifecycleState == AppLifecycleState.resumed) {
                  _scheduleIosMetalCanvasSync();
                }
                break;
              case 'dismissed':
                _syncAndroidPointerCapture();
                showToast(l10n.androidPipDismissedToast);
                unawaited(_handleExitRemote(skipConfirm: true));
                break;
              case 'failed':
                final reason = event['reason']?.toString() ?? '';
                if (reason == 'unsupported') {
                  showToast(
                    l10n.iosPipUnsupportedToast,
                    tone: VibeToastTone.error,
                  );
                } else if (reason == 'not_ready') {
                  showToast(
                    l10n.iosPipNotReadyToast,
                    tone: VibeToastTone.error,
                  );
                } else {
                  showToast(
                    l10n.iosPipFailedToast,
                    tone: VibeToastTone.error,
                  );
                }
                break;
            }
            return;
          }
          if (type != 'networkPathChanged') return;
          final reasonRaw = event['reason']?.toString().trim() ?? '';
          final reason = reasonRaw == 'wake' ? 'wake' : 'network';
          final satisfied = event['satisfied'] == true;
          final bgDurationRaw = event['backgroundDurationMs'];
          final bgDurationMs = bgDurationRaw is int
              ? bgDurationRaw
              : (bgDurationRaw is num
                  ? bgDurationRaw.toInt()
                  : int.tryParse(bgDurationRaw?.toString() ?? '') ?? 0);
          final pipKeptAlive =
              _pipController.snapshot.isActive || _wasPipActiveDuringBackground;
          if (reason == 'wake') {
            _wasPipActiveDuringBackground = false;
          }
          if (shouldTriggerVibeIosWakeOrNetworkReconnect(
            reason: reason,
            satisfied: satisfied,
            reconnectAlreadyActive:
                gFFI.ffiModel.vibeReconnectState.value.active,
            isPipActive: pipKeptAlive,
            backgroundDurationMs: bgDurationMs,
          )) {
            unawaited(
              bind.mainSetCommon(key: 'vibe-network-changed', value: reason),
            );
            gFFI.ffiModel.onSystemWakeOrNetworkChanged(reason);
          }
        },
        onError: (_) {},
      );
    } catch (_) {
      // Headless tests have no native EventChannel plugin registered.
    }
  }

  Future<void> _queryInitialExternalPeripherals() async {
    try {
      final method = VibeMobileHostChannel.resolveMethodName(
        'getInputPeripherals',
        android: isAndroid,
      );
      final raw = await _iosHostChannel.invokeMethod<dynamic>(method);
      if (!mounted || raw is! Map) return;
      _applyExternalPeripheralState(
        VibeIosExternalPeripheralState.fromMap(raw),
      );
    } catch (_) {
      // Headless tests have no native plugin registered.
    }
  }

  void _applyExternalPeripheralState(VibeIosExternalPeripheralState next) {
    if (!mounted || next == _externalPeripherals) return;
    final prev = _externalPeripherals;
    if (next.hasExternalMouse) {
      _edgeCrawlController.stop();
    }
    if (next.hasExternalMouse && !inputModel.isPhysicalMouse.value) {
      inputModel.isPhysicalMouse.value = true;
    } else if (prev.hasExternalMouse &&
        !next.hasExternalMouse &&
        inputModel.isPhysicalMouse.value) {
      inputModel.isPhysicalMouse.value = false;
    }
    setState(() {
      _externalPeripherals = next;
    });
    _syncAndroidPointerCapture();
  }

  void _loadAndroidControlPreferences() {
    try {
      final rawCapture =
          bind.mainGetLocalOption(key: kOptionVibeAndroidPointerCapture);
      _androidPointerCaptureEnabled = rawCapture != 'N';
    } catch (_) {
      _androidPointerCaptureEnabled = true;
    }
    try {
      final rawSwap =
          bind.mainGetLocalOption(key: kOptionVibeAndroidPcKeyboardSwap);
      _androidPcKeyboardSwapEnabled = rawSwap == 'Y';
    } catch (_) {
      _androidPcKeyboardSwapEnabled = false;
    }
    inputModel.androidPcKeyboardSwap = _androidPcKeyboardSwapEnabled;
  }

  Future<void> _queryInitialAndroidPosture() async {
    final map = await VibeMobileHostChannel.getPosture();
    if (!mounted || map.isEmpty) return;
    final next = VibeAndroidPostureState.fromMap(map);
    if (next != _androidPosture) {
      setState(() => _androidPosture = next);
    }
  }

  void _syncAndroidPointerCapture({bool force = false}) {
    if (!isAndroid || !mounted) return;
    final wantCapture = shouldEnableAndroidPointerCapture(
      pointerCaptureEnabled: _androidPointerCaptureEnabled,
      hasExternalMouse: _externalPeripherals.hasExternalMouse,
      lifecycleState: _appLifecycleState,
      isPipActive: _pipController.snapshot.isActive,
      isWaitingForFirstImage: gFFI.ffiModel.waitForFirstImage.value,
      hasOverlayDialog: gFFI.dialogManager.hasOpenDialogs.value,
      controlCenterOpen: _controlCenterOpen,
      diagnosticsOpen: _diagnosticsOpen,
      shortcutManagerOpen: _shortcutManagerOpen,
      longPromptSheetOpen: _longPromptSheetOpen,
      portForwardSheetOpen: _portForwardSheetOpen,
      exitConfirmInFlight: _exitConfirmInFlight,
      keyboardDockOpen: _keyboardDockOpen,
      obscuredBySubRoute: _obscuredBySubRoute,
      isReconnecting: gFFI.ffiModel.vibeReconnectState.value.active,
      viewOnly: gFFI.ffiModel.viewOnly,
    );
    if (!force && wantCapture == _lastPointerCaptureRequested) return;
    _lastPointerCaptureRequested = wantCapture;
    unawaited(VibeMobileHostChannel.setPointerCapture(wantCapture));
  }

  void _syncAndroidPipAspectRatio() {
    if (!isAndroid || !mounted) return;
    final pi = gFFI.ffiModel.pi;
    final displays = pi.displays;
    final idx = CurrentDisplayState.find(widget.id).value;
    if (idx >= 0 && idx < displays.length) {
      final d = displays[idx];
      if (d.width > 0 && d.height > 0) {
        unawaited(
          VibeMobileHostChannel.updatePipAspectRatio(
            width: d.width,
            height: d.height,
          ),
        );
      }
    }
  }

  void _handleAndroidCapturedPointer(VibeAndroidCapturedPointerEvent event) {
    if (gFFI.ffiModel.viewOnly) return;
    switch (event.kind) {
      case VibeAndroidCapturedPointerKind.move:
        if (inputModel.relativeMouseMode.value &&
            inputModel.isRelativeMouseModeSupported) {
          unawaited(
            inputModel.sendMobileRelativeMouseMove(
              event.dx * _pointerSensitivity,
              event.dy * _pointerSensitivity,
            ),
          );
        } else {
          _handleRelativeCursorMoveWithEdgePush(
            Offset(
              event.dx * _pointerSensitivity,
              event.dy * _pointerSensitivity,
            ),
            isDragActive: event.buttons != 0,
          );
        }
        break;
      case VibeAndroidCapturedPointerKind.down:
        final btn = _parseCapturedMouseButton(event.buttonName);
        if (btn != null) {
          unawaited(inputModel.sendMouse('down', btn));
        }
        break;
      case VibeAndroidCapturedPointerKind.up:
        final btn = _parseCapturedMouseButton(event.buttonName);
        if (btn != null) {
          unawaited(inputModel.sendMouse('up', btn));
        }
        break;
      case VibeAndroidCapturedPointerKind.scroll:
        final wheel = computeAndroidCapturedWheelDelta(
          scrollX: event.scrollX,
          scrollY: event.scrollY,
          naturalScroll: _naturalScroll,
        );
        if (wheel.x != 0 || wheel.y != 0) {
          unawaited(
            bind.sessionSendMouse(
              sessionId: sessionId,
              msg: jsonEncode(
                inputModel.modify(<String, dynamic>{
                  'id': inputModel.id,
                  'type': 'wheel',
                  if (wheel.x != 0) 'x': '${wheel.x}',
                  if (wheel.y != 0) 'y': '${wheel.y}',
                }),
              ),
            ),
          );
        }
        break;
    }
  }

  MouseButtons? _parseCapturedMouseButton(String? name) => switch (name) {
        'left' => MouseButtons.left,
        'right' => MouseButtons.right,
        'wheel' => MouseButtons.wheel,
        'back' => MouseButtons.back,
        'forward' => MouseButtons.forward,
        _ => null,
      };

  void _handleToggleAndroidPointerCapture(bool enabled) {
    setState(() => _androidPointerCaptureEnabled = enabled);
    unawaited(
      bind.mainSetLocalOption(
        key: kOptionVibeAndroidPointerCapture,
        value: enabled ? 'Y' : 'N',
      ),
    );
    _syncAndroidPointerCapture();
  }

  void _handleToggleAndroidPcKeyboardSwap(bool enabled) {
    setState(() => _androidPcKeyboardSwapEnabled = enabled);
    inputModel.setAndroidPcKeyboardSwap(enabled);
    unawaited(
      bind.mainSetLocalOption(
        key: kOptionVibeAndroidPcKeyboardSwap,
        value: enabled ? 'Y' : 'N',
      ),
    );
  }

  String? _externalPeripheralBadgeText(VibeStrings l10n) {
    if (!_externalPeripherals.hasAnyPeripheral) return null;
    if (_externalPeripherals.hasExternalMouse) {
      return l10n.iosExternalInputBadge;
    }
    return l10n.iosExternalKeyboardOnlyBadge;
  }

  void _onFfiModelChanged() {
    if (!mounted) return;
    _checkPendingVirtualDisplayAutoSwitch();
  }

  void _checkPendingVirtualDisplayAutoSwitch() {
    final prevKeys = _pendingAutoSwitchPrevVirtualKeys;
    if (prevKeys == null) return;
    final pi = gFFI.ffiModel.pi;
    final displays = pi.displays.toList(growable: false);
    final virtualDisplays = parseMacosVirtualDisplays(pi.platformAdditions);
    final newIdx = findNewlyAddedVirtualDisplayIndex(
      displays: displays,
      virtualDisplays: virtualDisplays,
      previousVirtualKeys: prevKeys,
    );
    if (newIdx != null) {
      _pendingAutoSwitchTimer?.cancel();
      _pendingAutoSwitchTimer = null;
      _pendingAutoSwitchPrevVirtualKeys = null;
      if (newIdx != pi.currentDisplay) {
        openMonitorInTheSameTab(newIdx, gFFI, pi, updateCursorPos: false);
      }
    }
  }

  void _syncTouchModeToFfiModel() {
    final wantDirectTouch = _touchMode == VibeIosTouchMode.direct;
    if (!gFFI.ffiModel.isPeerAndroid &&
        gFFI.ffiModel.touchMode != wantDirectTouch) {
      gFFI.ffiModel.toggleTouchMode();
    }
  }

  Future<void> _refreshSessionOptions() async {
    final bridge = BindVibeQualitySessionBridge(sessionId);
    try {
      final quality = await loadVibeQualitySettings(bridge: bridge);
      if (!mounted) return;
      _qualityPreset = quality.preset;
      _maxBitrateMbps = quality.maxBitrateMbps;
      _retinaCaptureMode = quality.retinaCaptureMode;
      _targetFps = quality.targetFps;
    } catch (_) {}

    try {
      final rawViewStyle =
          await bind.sessionGetViewStyle(sessionId: sessionId);
      _viewStyle = (rawViewStyle == null || rawViewStyle.isEmpty)
          ? kRemoteViewStyleAdaptive
          : rawViewStyle;
    } catch (_) {
      _viewStyle = kRemoteViewStyleAdaptive;
    }
    try {
      final disabled = bind.sessionGetToggleOptionSync(
        sessionId: sessionId,
        arg: 'disable-clipboard',
      );
      _clipboardSyncEnabled = !disabled;
    } catch (_) {
      _clipboardSyncEnabled = true;
    }
    try {
      _remoteMuted = bind.sessionGetToggleOptionSync(
        sessionId: sessionId,
        arg: 'disable-audio',
      );
    } catch (_) {
      _remoteMuted = false;
    }
    try {
      _lockAfterDisconnect = bind.sessionGetToggleOptionSync(
        sessionId: sessionId,
        arg: 'lock-after-session-end',
      );
    } catch (_) {
      _lockAfterDisconnect = false;
    }

    if (mounted) {
      setState(() {});
    }
  }

  // -------------------------------------------------------------------------
  // IOS-4 Native CAMetalLayer Underlay Sync (preserved 100%)
  // -------------------------------------------------------------------------

  bool _computeUseIosNativeMetalCanvas() {
    if (!(isIOS || isAndroid) || _obscuredBySubRoute || _handedOffToFileTransfer) {
      return false;
    }
    final iosTex = gFFI.iosRenderTexture;
    final optionEnabled = iosTex.optionEnabled.value;
    final isGpuActive = iosTex.isGpuTextureActive.value;
    final hasReadyHandle = iosTex.activeOutputPtr.value != 0;
    final isPeerInfoSet = gFFI.ffiModel.pi.isSet.value;
    final isWaitingForFirstImage = gFFI.ffiModel.waitForFirstImage.value;
    final isDisconnectOverlayActive =
        gFFI.ffiModel.vibeReconnectState.value.active;
    final isSoftFallbackActive = iosTex.isSoftFallbackActive.value;
    return shouldUseVibeIosNativeMetalCanvas(
      isIOSHost: isIOS,
      isAndroidHost: isAndroid,
      optionEnabled: optionEnabled,
      gpuTextureSupported: iosTex.isGpuTextureSupported,
      isGpuTextureActive: isGpuActive,
      hasReadyMetalHandle: hasReadyHandle,
      isPeerInfoSet: isPeerInfoSet,
      isWaitingForFirstImage: isWaitingForFirstImage,
      isDisconnectOverlayActive: isDisconnectOverlayActive,
      isSoftFallbackActive: isSoftFallbackActive,
    );
  }

  double? _currentActiveDisplayScale() {
    final pi = gFFI.ffiModel.pi;
    if (pi.currentDisplay == kAllDisplayValue) return null;
    return pi.tryGetDisplayIfNotAllDisplay()?.scale;
  }

  void _recordBottomOcclusionGeometrySnapshot() {
    final canvas = gFFI.canvasModel;
    _lastOcclusionViewStyle = canvas.viewStyle;
    _lastOcclusionDisplayScale = _currentActiveDisplayScale();
    _lastOcclusionDevicePixelRatio = canvas.devicePixelRatio;
  }

  void _clearBottomOcclusionGeometrySnapshot() {
    _lastOcclusionViewStyle = null;
    _lastOcclusionDisplayScale = null;
    _lastOcclusionDevicePixelRatio = null;
  }

  void _onIosCanvasModelChanged() {
    if (!mounted) return;
    if (!_applyingBottomOcclusion &&
        _currentBottomOcclusionSource(MediaQuery.maybeSizeOf(context)) !=
            _VibeIosBottomOcclusionSource.none) {
      final canvas = gFFI.canvasModel;
      final currentDisplayScale = _currentActiveDisplayScale();
      if (shouldResyncVibeIosBottomOcclusionForGeometryChange(
        previousViewStyle: _lastOcclusionViewStyle,
        previousDisplayScale: _lastOcclusionDisplayScale,
        previousDevicePixelRatio: _lastOcclusionDevicePixelRatio,
        currentViewStyle: canvas.viewStyle,
        currentDisplayScale: currentDisplayScale,
        currentDevicePixelRatio: canvas.devicePixelRatio,
      )) {
        _recordBottomOcclusionGeometrySnapshot();
        _resetBottomOcclusionBaselineAndResync();
      }
    }
    if (!(isIOS || isAndroid)) return;
    _scheduleIosMetalCanvasSync();
  }

  void _scheduleIosMetalCanvasSync() {
    if (!mounted || !(isIOS || isAndroid)) return;
    if (_iosMetalSyncScheduled) return;
    _iosMetalSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _iosMetalSyncScheduled = false;
      _syncIosMetalCanvasNow();
    });
  }

  void _syncIosMetalCanvasNow() {
    if (!mounted || !(isIOS || isAndroid)) return;
    final useNativeMetal = _computeUseIosNativeMetalCanvas();
    if (!useNativeMetal) {
      unawaited(gFFI.iosRenderTexture.hideAll());
      return;
    }
    final displays = gFFI.ffiModel.pi.getCurDisplays();
    if (displays.isEmpty) {
      unawaited(gFFI.iosRenderTexture.hideAll());
      return;
    }
    final renderObj = _canvasViewportKey.currentContext?.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) {
      return;
    }
    final origin = renderObj.localToGlobal(Offset.zero);
    final size = renderObj.size;
    final c = gFFI.canvasModel;
    final display = displays.first;
    var renderScale = c.scale;
    if (gFFI.ffiModel.isPeerLinux && display.scale > 0) {
      renderScale = renderScale / display.scale;
    }
    final dpr =
        MediaQuery.maybeDevicePixelRatioOf(context) ?? c.devicePixelRatio;
    final layout = computeVibeIosMetalCanvasLayout(
      visible: true,
      viewportX: origin.dx,
      viewportY: origin.dy,
      viewportWidth: size.width,
      viewportHeight: size.height,
      displayWidth: display.width.toDouble(),
      displayHeight: display.height.toDouble(),
      canvasX: c.x,
      canvasY: c.y,
      renderScale: renderScale,
      adjustY: c.getAdjustY(),
      devicePixelRatio: dpr,
    );
    if (!layout.visible) {
      unawaited(gFFI.iosRenderTexture.hideAll());
      return;
    }
    unawaited(gFFI.iosRenderTexture.syncLayout(layout));
  }

  // -------------------------------------------------------------------------
  // Unified Dual-Mode Keyboard Dock, Direct IME & Quick Shortcuts (IOS-12)
  // -------------------------------------------------------------------------

  bool _handleLocalKeyEvent(KeyEvent event) {
    if (_shortcutManagerOpen || _longPromptSheetOpen) {
      return false;
    }
    return handleMobileLocalKeyEvent(
      event,
      remoteFocused: _physicalFocusNode.hasPrimaryFocus,
      inputModel: inputModel,
    );
  }

  void _onSoftKeyboardChanged(bool visible) {
    if (!visible) {
      if (_keyboardDockOpen && _keyboardDockTab == VibeIosKeyboardDockTab.ime) {
        // Keep the dock open during transient iOS IME switches (e.g. Apple <->
        // Sogou) so users can continue typing, switch to Mac Keyboard, or tap ×.
        if (mounted) setState(() {});
        return;
      }
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      _iosKeyboardWorkaroundTimer?.cancel();
      _iosKeyboardWorkaroundTimer = Timer(const Duration(milliseconds: 100), () {
        if (!mounted ||
            gFFI.chatModel.inputNode.hasFocus ||
            _shortcutManagerOpen ||
            _longPromptSheetOpen ||
            _keyboardDockOpen) {
          return;
        }
        _physicalFocusNode.unfocus();
        _iosKeyboardWorkaroundTimer = Timer(const Duration(milliseconds: 50), () {
          if (!mounted ||
              gFFI.chatModel.inputNode.hasFocus ||
              _shortcutManagerOpen ||
              _longPromptSheetOpen ||
              _keyboardDockOpen) {
            return;
          }
          _physicalFocusNode.requestFocus();
        });
      });
    } else {
      _iosKeyboardWorkaroundTimer?.cancel();
      _iosKeyboardWorkaroundTimer = null;
      if (!_shortcutManagerOpen &&
          !_longPromptSheetOpen &&
          _keyboardDockOpen &&
          _keyboardDockTab == VibeIosKeyboardDockTab.ime) {
        _softKbTimer?.cancel();
        _softKbTimer = Timer(kMobileDelaySoftKeyboardFocus, () {
          if (!mounted ||
              _shortcutManagerOpen ||
              _longPromptSheetOpen ||
              !_keyboardDockOpen ||
              _keyboardDockTab != VibeIosKeyboardDockTab.ime) {
            return;
          }
          SystemChrome.setEnabledSystemUIMode(
            SystemUiMode.manual,
            overlays: SystemUiOverlay.values,
          );
          if (!_mobileFocusNode.hasFocus) {
            _mobileFocusNode.requestFocus();
          }
        });
      }
    }
    if (mounted) setState(() {});
  }

  _VibeIosBottomOcclusionSource _currentBottomOcclusionSource(
    Size? mediaSize,
  ) {
    if (_keyboardDockOpen) {
      return _VibeIosBottomOcclusionSource.keyboardDock;
    }
    if (_controlCenterOpen &&
        mediaSize != null &&
        !VibeIosActionSheet.useSideDrawerLayout(mediaSize)) {
      return _VibeIosBottomOcclusionSource.portraitActionSheet;
    }
    return _VibeIosBottomOcclusionSource.none;
  }

  double _resolveEffectiveBottomOcclusion(double fallbackOcclusion) {
    final source = _currentBottomOcclusionSource(MediaQuery.maybeSizeOf(context));
    final GlobalKey activePanelKey;
    switch (source) {
      case _VibeIosBottomOcclusionSource.none:
        return 0.0;
      case _VibeIosBottomOcclusionSource.keyboardDock:
        activePanelKey = _keyboardDockPanelKey;
        break;
      case _VibeIosBottomOcclusionSource.portraitActionSheet:
        activePanelKey = _actionSheetPanelKey;
        break;
    }

    final viewportObj = _canvasViewportKey.currentContext?.findRenderObject();
    final panelObj = activePanelKey.currentContext?.findRenderObject();
    if (viewportObj is RenderBox &&
        viewportObj.hasSize &&
        panelObj is RenderBox &&
        panelObj.hasSize) {
      final viewportBottomGlobalY =
          viewportObj.localToGlobal(Offset.zero).dy + viewportObj.size.height;
      final panelTopGlobalY = panelObj.localToGlobal(Offset.zero).dy;
      final measured = viewportBottomGlobalY - panelTopGlobalY;
      if (measured.isFinite && measured > 0) {
        return measured.clamp(0.0, viewportObj.size.height).toDouble();
      }
    }
    return fallbackOcclusion;
  }

  void _resetBottomOcclusionBaselineAndResync() {
    _preKeyboardCanvasY = null;
    _preKeyboardCanvasScale = null;
    _scheduleSoftKeyboardOcclusionSync(
      _pendingKeyboardOcclusionFallback,
      force: true,
    );
  }

  void _scheduleSoftKeyboardOcclusionSync(
    double fallbackOcclusionBottom, {
    bool force = false,
  }) {
    if (!mounted) return;
    _pendingKeyboardOcclusionFallback = fallbackOcclusionBottom;
    final source = _currentBottomOcclusionSource(MediaQuery.maybeSizeOf(context));
    final sourceChanged = source != _lastAppliedOcclusionSource;
    if (force || sourceChanged) {
      _forceKeyboardOcclusionSync = true;
    }
    if (!_forceKeyboardOcclusionSync &&
        (fallbackOcclusionBottom - _lastAppliedKeyboardInset).abs() < 0.5 &&
        (fallbackOcclusionBottom <= 0 || _preKeyboardCanvasY != null)) {
      return;
    }
    if (_keyboardOcclusionSyncScheduled) return;
    _keyboardOcclusionSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _keyboardOcclusionSyncScheduled = false;
      final forced = _forceKeyboardOcclusionSync;
      _forceKeyboardOcclusionSync = false;
      if (!mounted) return;
      _applySoftKeyboardOcclusion(
        _resolveEffectiveBottomOcclusion(_pendingKeyboardOcclusionFallback),
        force: forced,
      );
    });
  }

  void _applySoftKeyboardOcclusion(
    double occlusionBottom, {
    bool force = false,
  }) {
    final source = _currentBottomOcclusionSource(MediaQuery.maybeSizeOf(context));
    if (!force &&
        source == _lastAppliedOcclusionSource &&
        (occlusionBottom - _lastAppliedKeyboardInset).abs() < 0.5 &&
        (occlusionBottom <= 0 || _preKeyboardCanvasY != null)) {
      return;
    }
    _lastAppliedOcclusionSource =
        occlusionBottom <= 0 ? _VibeIosBottomOcclusionSource.none : source;
    _lastAppliedKeyboardInset = occlusionBottom;
    final canvas = gFFI.canvasModel;
    final renderObj = _canvasViewportKey.currentContext?.findRenderObject();
    final viewportHeight = (renderObj is RenderBox && renderObj.hasSize)
        ? renderObj.size.height
        : (MediaQuery.maybeSizeOf(context)?.height ?? 0.0);
    final rect = gFFI.ffiModel.rect;
    final displayOriginY = rect?.top ?? 0.0;
    final displayHeight = rect?.height ?? viewportHeight;
    final scaledContentHeight = displayHeight * canvas.scale;

    if (occlusionBottom <= 0) {
      _cancelViewportSnapAnimation();
      _clearBottomOcclusionGeometrySnapshot();
      final savedY = _preKeyboardCanvasY;
      final savedScale = _preKeyboardCanvasScale;
      _preKeyboardCanvasY = null;
      _preKeyboardCanvasScale = null;
      if (savedY != null) {
        final restoreY = computeVibeIosBottomOcclusionRestoreY(
          viewportHeight: viewportHeight,
          currentCanvasY: canvas.y,
          currentScale: canvas.scale,
          scaledContentHeight: scaledContentHeight,
          savedBaseCanvasY: savedY,
          savedBaseScale: savedScale,
        );
        final restoreDelta = restoreY - canvas.y;
        if (restoreDelta.abs() > 0.5) {
          _applyingBottomOcclusion = true;
          try {
            canvas.panY(restoreDelta);
          } finally {
            _applyingBottomOcclusion = false;
          }
          _syncIosMetalCanvasNow();
        }
      }
      return;
    }

    if (_preKeyboardCanvasY == null) {
      _preKeyboardCanvasY = canvas.y;
      _preKeyboardCanvasScale = canvas.scale;
    }
    _recordBottomOcclusionGeometrySnapshot();
    if (viewportHeight <= 0) return;

    final cursorOffset = gFFI.cursorModel.offset;
    final cursorScreenY =
        (cursorOffset.dy - displayOriginY) * canvas.scale +
            canvas.y +
            canvas.getAdjustY();
    final effectiveBaseY = (_preKeyboardCanvasScale != null &&
            (canvas.scale - _preKeyboardCanvasScale!).abs() <= 0.005)
        ? _preKeyboardCanvasY
        : null;

    final plan = computeVibeIosSoftKeyboardCanvasShift(
      viewportHeight: viewportHeight,
      keyboardInsetBottom: occlusionBottom,
      promptBarHeight: 0.0,
      topBarHeight: 0.0,
      cursorScreenY: cursorScreenY,
      currentCanvasY: canvas.y,
      scaledContentHeight: scaledContentHeight,
      baseCanvasY: effectiveBaseY,
    );
    if (plan.deltaY.abs() > 0.5) {
      _cancelViewportSnapAnimation();
      _applyingBottomOcclusion = true;
      try {
        canvas.panY(plan.deltaY);
      } finally {
        _applyingBottomOcclusion = false;
      }
      _syncIosMetalCanvasNow();
    }
  }

  void _handleDirectImeSendKey(String keyName) {
    if (gFFI.ffiModel.viewOnly ||
        gFFI.ffiModel.permissions['keyboard'] == false) {
      return;
    }
    inputModel.inputKey(keyName);
  }

  void _handleDirectImeSendString(String text) {
    if (text.isEmpty ||
        gFFI.ffiModel.viewOnly ||
        gFFI.ffiModel.permissions['keyboard'] == false) {
      return;
    }
    unawaited(
      bind.sessionInputString(sessionId: _ownedSessionId, value: text),
    );
  }

  Future<void> _handleVirtualModifierHoldChange(
    VibeIosVirtualModifier modifier,
    bool down,
  ) {
    if (down) {
      final ffiModel = gFFI.ffiModel;
      if (ffiModel.viewOnly || ffiModel.permissions['keyboard'] == false) {
        return Future<void>.value();
      }
    }
    return bind.sessionInputKey(
      sessionId: _ownedSessionId,
      name: modifier.keyName,
      down: down,
      press: false,
      alt: false,
      ctrl: false,
      shift: false,
      command: false,
    );
  }

  void _handleVirtualKeyboardSendKey({
    required String name,
    required bool ctrl,
    required bool shift,
    required bool alt,
    required bool command,
  }) {
    final ffiModel = gFFI.ffiModel;
    if (ffiModel.viewOnly || ffiModel.permissions['keyboard'] == false) {
      showToast(
        VibeL10n.current.iosPromptViewOnlyToast,
        tone: VibeToastTone.error,
      );
      return;
    }
    if (isVibeIosPasteCombo(
      keyCode: name,
      ctrl: ctrl,
      shift: shift,
      alt: alt,
      command: command,
    )) {
      final effective =
          _virtualKeyboardController.filterOutLiveHeldModifiers(
        ctrl: ctrl,
        shift: shift,
        alt: alt,
        command: command,
      );
      unawaited(
        _handleSmartPaste(
          sendCmdV: () => bind.sessionInputKey(
            sessionId: _ownedSessionId,
            name: 'v',
            down: false,
            press: true,
            alt: effective.alt,
            ctrl: effective.ctrl,
            shift: effective.shift,
            command: effective.command,
          ),
        ),
      );
      return;
    }
    unawaited(
      bind.sessionInputKey(
        sessionId: _ownedSessionId,
        name: name,
        down: false,
        press: true,
        alt: alt,
        ctrl: ctrl,
        shift: shift,
        command: command,
      ),
    );
  }

  void _handleVirtualKeyboardSendString(String text) {
    final ffiModel = gFFI.ffiModel;
    if (text.isEmpty) return;
    if (ffiModel.viewOnly || ffiModel.permissions['keyboard'] == false) {
      showToast(
        VibeL10n.current.iosPromptViewOnlyToast,
        tone: VibeToastTone.error,
      );
      return;
    }
    unawaited(
      bind.sessionInputString(sessionId: _ownedSessionId, value: text),
    );
  }

  void _activateImeFocus() {
    inputModel.keyboardInputAllowed = true;
    _directImeController.reset();
    _softKbTimer?.cancel();
    _softKbTimer = Timer(kMobileDelaySoftKeyboardFocus, () {
      if (!mounted ||
          !_keyboardDockOpen ||
          _keyboardDockTab != VibeIosKeyboardDockTab.ime ||
          _shortcutManagerOpen ||
          _longPromptSheetOpen) {
        return;
      }
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: SystemUiOverlay.values,
      );
      _mobileFocusNode.requestFocus();
    });
  }

  void _openKeyboardDock() {
    _stopDiagnosticsPolling();
    _virtualKeyboardController.clearModifiers();
    setState(() {
      _controlCenterOpen = false;
      _diagnosticsOpen = false;
      _shortcutManagerOpen = false;
      _longPromptSheetOpen = false;
      _keyboardDockOpen = true;
    });
    if (_keyboardDockTab == VibeIosKeyboardDockTab.ime) {
      _activateImeFocus();
    } else {
      _softKbTimer?.cancel();
      _mobileFocusNode.unfocus();
    }
    _syncAndroidPointerCapture();
  }

  void _handleSwitchKeyboardDockTab(VibeIosKeyboardDockTab tab) {
    if (tab == _keyboardDockTab) {
      if (tab == VibeIosKeyboardDockTab.ime && !_mobileFocusNode.hasFocus) {
        _activateImeFocus();
      }
      return;
    }
    _virtualKeyboardController.clearModifiers();
    setState(() => _keyboardDockTab = tab);
    unawaited(VibeIosRemoteV2Preferences.saveKeyboardTab(tab.wireValue));
    if (tab == VibeIosKeyboardDockTab.ime) {
      _activateImeFocus();
    } else {
      _softKbTimer?.cancel();
      _mobileFocusNode.unfocus();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
    }
  }

  void _closeKeyboardDock() {
    _softKbTimer?.cancel();
    _softKbTimer = null;
    _virtualKeyboardController.clearModifiers();
    _mobileFocusNode.unfocus();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
    if (_keyboardDockOpen && mounted) {
      setState(() => _keyboardDockOpen = false);
    }
    _applySoftKeyboardOcclusion(0.0);
    if (mounted &&
        !_shortcutManagerOpen &&
        !_longPromptSheetOpen &&
        !gFFI.chatModel.inputNode.hasFocus) {
      _physicalFocusNode.requestFocus();
    }
    _syncAndroidPointerCapture();
  }

  Future<void> _handleTriggerQuickAction(VibeIosQuickAction action) async {
    final l10n = VibeL10n.current;
    final ffiModel = gFFI.ffiModel;
    if (isVibeIosPasteQuickAction(action)) {
      await _handleSmartPaste(sendCmdV: _sendRemoteCmdV);
      return;
    }
    await dispatchVibeIosQuickAction(
      action: action,
      viewOnly: ffiModel.viewOnly,
      keyboardPermissionAllowed: ffiModel.permissions['keyboard'] != false,
      sendKey: ({
        required String name,
        required bool ctrl,
        required bool shift,
        required bool alt,
        required bool command,
      }) {
        final effective =
            _virtualKeyboardController.filterOutLiveHeldModifiers(
          ctrl: ctrl,
          shift: shift,
          alt: alt,
          command: command,
        );
        return bind.sessionInputKey(
          sessionId: _ownedSessionId,
          name: name,
          down: false,
          press: true,
          alt: effective.alt,
          ctrl: effective.ctrl,
          shift: effective.shift,
          command: effective.command,
        );
      },
      sendString: (text) =>
          bind.sessionInputString(sessionId: _ownedSessionId, value: text),
      onDenied: () => showToast(
        l10n.iosPromptViewOnlyToast,
        tone: VibeToastTone.error,
      ),
    );
  }

  Future<void> _handleQuickActionsChanged(
    List<VibeIosQuickAction> next,
  ) async {
    setState(() => _quickActions = next);
    await VibeIosQuickActionsPreference.save(next);
  }

  void _handleTogglePinShortcutStrip() {
    final next = !_shortcutStripPinned;
    setState(() => _shortcutStripPinned = next);
    unawaited(VibeIosRemoteV2Preferences.saveShortcutStripPinned(next));
    final l10n = VibeL10n.current;
    showToast(
      next ? l10n.iosShortcutPinnedToast : l10n.iosShortcutUnpinnedToast,
      tone: VibeToastTone.success,
    );
  }

  // -------------------------------------------------------------------------
  // Display, Virtual Display & Manual Resolution Handlers
  // -------------------------------------------------------------------------

  void _handleCreateVirtualDisplay(VibeVirtualDisplayPreset preset) {
    final pi = gFFI.ffiModel.pi;
    final existing = parseMacosVirtualDisplays(pi.platformAdditions);
    _pendingAutoSwitchTimer?.cancel();
    _pendingAutoSwitchPrevVirtualKeys = collectVirtualDisplayKeys(existing);
    _pendingAutoSwitchTimer = Timer(const Duration(seconds: 5), () {
      _pendingAutoSwitchPrevVirtualKeys = null;
      _pendingAutoSwitchTimer = null;
    });

    unawaited(
      bind.sessionSetCommon(
        sessionId: sessionId,
        key: kSessionCommonCreateVirtualDisplay,
        value: encodeCreateVirtualDisplayPayload(
          width: preset.width,
          height: preset.height,
          hidpi: preset.hidpi,
        ),
      ),
    );
    showToast(VibeL10n.current.displayVirtualCreatingToast);
  }

  void _handleRemoveVirtualDisplay(int slot) {
    final pi = gFFI.ffiModel.pi;
    final displays = pi.displays.toList(growable: false);
    final virtualDisplays = parseMacosVirtualDisplays(pi.platformAdditions);
    final fallback = pickFallbackDisplayAfterVirtualRemove(
      removingSlot: slot,
      currentDisplay: pi.currentDisplay,
      displays: displays,
      virtualDisplays: virtualDisplays,
    );
    if (fallback != null && fallback != pi.currentDisplay) {
      openMonitorInTheSameTab(fallback, gFFI, pi, updateCursorPos: false);
    }
    unawaited(
      bind.sessionToggleVirtualDisplay(
        sessionId: sessionId,
        index: slot,
        on: false,
      ),
    );
    showToast(VibeL10n.current.displayVirtualRemovingToast);
  }

  void _handleRemoveAllVirtualDisplays() {
    final pi = gFFI.ffiModel.pi;
    final displays = pi.displays.toList(growable: false);
    final virtualDisplays = parseMacosVirtualDisplays(pi.platformAdditions);
    final fallback = pickFallbackDisplayAfterVirtualRemove(
      removingSlot: null,
      currentDisplay: pi.currentDisplay,
      displays: displays,
      virtualDisplays: virtualDisplays,
      removeAll: true,
    );
    if (fallback != null && fallback != pi.currentDisplay) {
      openMonitorInTheSameTab(fallback, gFFI, pi, updateCursorPos: false);
    }
    unawaited(
      bind.sessionToggleVirtualDisplay(
        sessionId: sessionId,
        index: kAllVirtualDisplay,
        on: false,
      ),
    );
    showToast(VibeL10n.current.displayVirtualRemovingToast);
  }

  void _handleSelectResolution(Resolution target) {
    final pi = gFFI.ffiModel.pi;
    if (pi.currentDisplay == kAllDisplayValue || pi.currentDisplay < 0) return;
    final displays = pi.displays.toList(growable: false);
    if (pi.currentDisplay < displays.length) {
      final activeDisplay = displays[pi.currentDisplay];
      final virtualDisplays = parseMacosVirtualDisplays(pi.platformAdditions);
      final isVirtual =
          findVirtualDisplayForDisplay(activeDisplay, virtualDisplays) != null;
      final recorded = resolveDisplayOriginalResolution(
            activeDisplay: activeDisplay,
            isVirtualDisplay: isVirtual,
          ) ??
          logicalResolutionOfDisplay(activeDisplay);
      _originalResolutionsByDisplay.putIfAbsent(
        pi.currentDisplay,
        () => recorded,
      );
    }
    unawaited(
      bind.sessionChangeResolution(
        sessionId: sessionId,
        display: pi.currentDisplay,
        width: target.width,
        height: target.height,
      ),
    );
  }

  void _handleSelectDisplay(int index) {
    final pi = gFFI.ffiModel.pi;
    if (index < 0 || index >= pi.displays.length) return;
    if (index == pi.currentDisplay) return;
    _cancelViewportSnapAnimation();
    openMonitorInTheSameTab(index, gFFI, pi, updateCursorPos: false);
  }

  Future<void> _handleSelectViewStyle(String style) async {
    _cancelViewportSnapAnimation();
    final normalized = style == kRemoteViewStyleOriginal
        ? kRemoteViewStyleOriginal
        : kRemoteViewStyleAdaptive;
    setState(() => _viewStyle = normalized);
    try {
      await bind.sessionSetViewStyle(
        sessionId: sessionId,
        value: normalized,
      );
      await gFFI.canvasModel.updateViewStyle();
      if (!mounted) return;
      _resetBottomOcclusionBaselineAndResync();
      _scheduleIosMetalCanvasSync();
    } catch (_) {}
  }

  void _handleResetZoom() {
    if (gFFI.canvasModel.locked) return;
    _cancelViewportSnapAnimation();
    gFFI.canvasModel.reset();
    _resetBottomOcclusionBaselineAndResync();
    _syncIosMetalCanvasNow();
    showToast(VibeL10n.current.iosTouchZoomResetToast);
  }

  Future<void> _handleToggleViewOnly() async {
    final next = !gFFI.ffiModel.viewOnly;
    try {
      await bind.sessionToggleOption(
        sessionId: sessionId,
        value: kOptionToggleViewOnly,
      );
      gFFI.ffiModel.setViewOnly(widget.id, next);
      if (next) {
        _resetRemoteInputForLifecycleOrReconnect(sendUp: true);
      }
      if (mounted) setState(() {});
      _syncAndroidPointerCapture();
      final l10n = VibeL10n.current;
      showToast(
        next ? l10n.iosActionViewOnlyToastOn : l10n.iosActionViewOnlyToastOff,
        tone: VibeToastTone.success,
      );
    } catch (_) {}
  }

  Future<void> _handleCycleOrientationLock() async {
    final next = switch (_orientationLock) {
      VibeIosOrientationLock.auto => VibeIosOrientationLock.landscape,
      VibeIosOrientationLock.landscape => VibeIosOrientationLock.portrait,
      VibeIosOrientationLock.portrait => VibeIosOrientationLock.auto,
    };
    await _handleSelectOrientationLock(next);
  }

  void _handlePointerSensitivityChanged(double v) {
    final clamped = v.clamp(0.5, 2.0);
    setState(() => _pointerSensitivity = clamped);
    unawaited(VibeIosRemoteV2Preferences.savePointerSensitivity(clamped));
  }

  void _handleSelectCursorSize(VibeIosCursorSizePreset preset) {
    if (_cursorSizePreset == preset) return;
    setState(() => _cursorSizePreset = preset);
    unawaited(VibeIosRemoteV2Preferences.saveCursorSize(preset));
  }

  void _handleToggleNaturalScroll(bool v) {
    setState(() => _naturalScroll = v);
    unawaited(VibeIosRemoteV2Preferences.saveNaturalScroll(v));
  }

  void _handleToggleShortcutStripInKb(bool v) {
    setState(() => _shortcutStripInKb = v);
    unawaited(VibeIosRemoteV2Preferences.saveShortcutStripInKb(v));
  }

  void _openLongPromptSheet() {
    _closeKeyboardDock();
    _stopDiagnosticsPolling();
    setState(() {
      _controlCenterOpen = false;
      _diagnosticsOpen = false;
      _shortcutManagerOpen = false;
      _longPromptSheetOpen = true;
    });
    _syncAndroidPointerCapture();
  }

  Future<bool> _handleSendLongPrompt(
    String text, {
    required bool pressEnter,
  }) async {
    final l10n = VibeL10n.current;
    final ffiModel = gFFI.ffiModel;
    final result = await sendVibeIosPrompt(
      text: text,
      pressEnter: pressEnter,
      mode: _promptDeliveryMode,
      viewOnly: ffiModel.viewOnly,
      keyboardPermissionAllowed: ffiModel.permissions['keyboard'] != false,
      clipboardSyncEnabled: _clipboardSyncEnabled,
      clipboardPermissionAllowed: ffiModel.permissions['clipboard'] != false,
      sendDirectText: (value) =>
          bind.sessionInputString(sessionId: _ownedSessionId, value: value),
      sendClipboardText: (value) => bind.sessionSetCommon(
        sessionId: _ownedSessionId,
        key: 'vibe-ios-send-clipboard',
        value: jsonEncode(<String, dynamic>{'format': 'text', 'text': value}),
      ),
      sendCmdV: () => bind.sessionInputKey(
        sessionId: _ownedSessionId,
        name: 'v',
        down: false,
        press: true,
        alt: false,
        ctrl: false,
        shift: false,
        command: true,
      ),
      sendReturnKey: () => bind.sessionInputKey(
        sessionId: _ownedSessionId,
        name: 'VK_RETURN',
        down: false,
        press: true,
        alt: false,
        ctrl: false,
        shift: false,
        command: false,
      ),
    );
    switch (result) {
      case VibeIosPromptDeliveryResult.sentDirect:
        showToast(l10n.iosPromptSentToast, tone: VibeToastTone.success);
        return true;
      case VibeIosPromptDeliveryResult.sentDirectWithEnter:
        showToast(l10n.iosPromptSentEnterToast, tone: VibeToastTone.success);
        return true;
      case VibeIosPromptDeliveryResult.sentClipboard:
        showToast(
          l10n.iosPromptSentViaClipboardToast,
          tone: VibeToastTone.success,
        );
        return true;
      case VibeIosPromptDeliveryResult.empty:
        showToast(l10n.iosPromptEmptyToast);
        return false;
      case VibeIosPromptDeliveryResult.viewOnlyOrDenied:
        showToast(l10n.iosPromptViewOnlyToast, tone: VibeToastTone.error);
        return false;
      case VibeIosPromptDeliveryResult.clipboardTooLarge:
      case VibeIosPromptDeliveryResult.failed:
        showToast(l10n.iosPromptFailedToast, tone: VibeToastTone.error);
        return false;
    }
  }

  Future<void> _handleExitRemote({bool skipConfirm = false}) async {
    if (_exitConfirmInFlight) return;
    final needsConfirm = !skipConfirm &&
        shouldConfirmVibeIosRemoteExit(
          isPeerInfoSet: gFFI.ffiModel.pi.isSet.value,
          isWaitingForFirstImage: gFFI.ffiModel.waitForFirstImage.value,
          isReconnecting: gFFI.ffiModel.vibeReconnectState.value.active,
        );
    if (needsConfirm) {
      _exitConfirmInFlight = true;
      _syncAndroidPointerCapture();
      bool? confirmed;
      try {
        final l10n = VibeL10n.current;
        confirmed = await showGeneralDialog<bool>(
          context: context,
          barrierDismissible: true,
          barrierLabel: l10n.iosExitRemoteConfirmTitle,
          barrierColor: const Color.fromRGBO(0, 0, 0, 0.62),
          transitionDuration: const Duration(milliseconds: 140),
          pageBuilder: (ctx, animation, secondaryAnimation) =>
              VibeIosDarkroomShellScope(
            child: VibeGlassConfirmDialog(
              title: l10n.iosExitRemoteConfirmTitle,
              message: l10n.iosExitRemoteConfirmBody,
              icon: Icons.power_settings_new_rounded,
              tone: VibeGlassBadgeTone.coral,
              cancelLabel: l10n.commonCancel,
              confirmLabel: l10n.iosExitRemoteBtn,
              confirmVariant: VibeGlassButtonVariant.danger,
              confirmKey: const ValueKey('vibe-ios-exit-remote-confirm-ok'),
              onCancel: () => Navigator.of(ctx).pop(false),
              onConfirm: () => Navigator.of(ctx).pop(true),
            ),
          ),
        );
      } finally {
        _exitConfirmInFlight = false;
        _syncAndroidPointerCapture();
      }
      if (confirmed != true || !mounted) {
        return;
      }
    }
    if (!mounted) return;
    await executeConfirmedClientClose(gFFI);
  }

  // -------------------------------------------------------------------------
  // Control Center Action Handlers
  // -------------------------------------------------------------------------

  void _openControlCenter() {
    _closeKeyboardDock();
    _stopDiagnosticsPolling();
    unawaited(_refreshSessionOptions());
    setState(() {
      _diagnosticsOpen = false;
      _shortcutManagerOpen = false;
      _longPromptSheetOpen = false;
      _controlCenterOpen = true;
    });
    _syncAndroidPointerCapture();
  }

  void _openDiagnostics() {
    _closeKeyboardDock();
    setState(() {
      _controlCenterOpen = false;
      _shortcutManagerOpen = false;
      _longPromptSheetOpen = false;
      _diagnosticsOpen = true;
    });
    _startDiagnosticsPolling();
    _syncAndroidPointerCapture();
  }

  void _openShortcutManager() {
    _closeKeyboardDock();
    _stopDiagnosticsPolling();
    setState(() {
      _controlCenterOpen = false;
      _diagnosticsOpen = false;
      _longPromptSheetOpen = false;
      _shortcutManagerOpen = true;
    });
    _syncAndroidPointerCapture();
  }

  void _closeAllDrawers() {
    _stopDiagnosticsPolling();
    if (_keyboardDockOpen) {
      _closeKeyboardDock();
    } else {
      _virtualKeyboardController.clearModifiers();
    }
    setState(() {
      _controlCenterOpen = false;
      _diagnosticsOpen = false;
      _shortcutManagerOpen = false;
      _longPromptSheetOpen = false;
    });
    if (!gFFI.chatModel.inputNode.hasFocus) {
      _physicalFocusNode.requestFocus();
    }
    _syncAndroidPointerCapture();
  }

  void _handleToggleActionsSheet() {
    if (_controlCenterOpen) {
      _closeAllDrawers();
    } else {
      _openControlCenter();
    }
  }

  bool _handleBottomHotkey(
    VibeIosBottomHotkeyAction action, {
    bool useGestureHaptic = false,
  }) {
    final l10n = VibeL10n.current;
    final ffiModel = gFFI.ffiModel;
    final sent = dispatchVibeIosBottomHotkey(
      action: action,
      viewOnly: ffiModel.viewOnly,
      keyboardPermissionAllowed: ffiModel.permissions['keyboard'] != false,
      sendKey: ({
        required String name,
        required bool ctrl,
        required bool command,
      }) =>
          bind.sessionInputKey(
        sessionId: _ownedSessionId,
        name: name,
        down: false,
        press: true,
        alt: false,
        ctrl: ctrl,
        shift: false,
        command: command,
      ),
      onDenied: () => showToast(
        l10n.iosPromptViewOnlyToast,
        tone: VibeToastTone.error,
      ),
    );
    if (sent) {
      unawaited(
        useGestureHaptic
            ? HapticFeedback.lightImpact()
            : HapticFeedback.selectionClick(),
      );
    }
    return sent;
  }

  // -------------------------------------------------------------------------
  // IOS-6 / IOS-17: Touch Gestures, Viewport Snap, Smooth 2D Scroll & Haptics
  // -------------------------------------------------------------------------

  void _cancelViewportSnapAnimation() {
    if (_viewportSnapController.isAnimating) {
      _viewportSnapController.stop();
    }
  }

  void _onViewportSnapTick() {
    if (!mounted) return;
    final t = Curves.easeOutCubic.transform(_viewportSnapController.value);
    final nextX = _snapFromX + (_snapToX - _snapFromX) * t;
    final nextY = _snapFromY + (_snapToY - _snapFromY) * t;
    final nextScale = _snapFromScale + (_snapToScale - _snapFromScale) * t;
    gFFI.canvasModel.update(nextX, nextY, nextScale);
    _syncIosMetalCanvasNow();
  }

  void _resetRemoteInputForLifecycleOrReconnect({required bool sendUp}) {
    _edgeCrawlController.stop();
    _cancelViewportSnapAnimation();
    _inputResetCoordinator.resetForLifecycleOrReconnect(
      sendUp: sendUp,
      endResidualScroll: (emitEnd) => _endActiveTouchScroll(
        emitEnd: emitEnd,
        allowMomentum: false,
      ),
      releaseResidualDrags: (emitUp) =>
          _releaseActiveTouchDrags(sendUp: emitUp),
    );
  }

  void _releaseActiveTouchDrags({required bool sendUp}) {
    _edgeCrawlController.stop();
    _isDirectDragActive = false;
    _lastDirectDragLocalPos = null;
    _isSingleFingerTrackpadMoving = false;
    _inputResetCoordinator.releaseResidualLeftButtons(
      sendUp: sendUp,
      sendLeftUp: () => unawaited(inputModel.sendMouse('up', MouseButtons.left)),
    );
    if (sendUp) {
      unawaited(
        _directDragGuard.end(
          sendLeftUp: () => inputModel.sendMouse('up', MouseButtons.left),
        ),
      );
    } else {
      _directDragGuard.resetWithoutSending();
    }
  }

  bool get _isPinnedShortcutStripVisible =>
      _shortcutStripPinned &&
      !_keyboardDockOpen &&
      !_controlCenterOpen &&
      !_diagnosticsOpen &&
      !_shortcutManagerOpen &&
      !_longPromptSheetOpen &&
      widget.bottomSlot == null;

  bool get _isTrackpadDragActive =>
      _inputResetCoordinator.isTouchLeftDragDown ||
      (_inputResetCoordinator.isFloatingLeftButtonDown &&
          _isSingleFingerTrackpadMoving);

  bool get _isAnyEdgeCrawlDragActive =>
      _isTrackpadDragActive ||
      (_isDirectDragActive && _lastDirectDragLocalPos != null);

  double _resolveActiveBottomInset({
    required double viewportHeight,
    required bool includeBottomPanel,
  }) {
    final mediaSize =
        MediaQuery.maybeSizeOf(context) ?? Size(0.0, viewportHeight);
    final mediaPadding =
        MediaQuery.maybePaddingOf(context) ?? EdgeInsets.zero;
    final reservedBottomHeight =
        VibeIosBottomActionBar.computeReservedBottomHeight(
      viewportSize: mediaSize,
      viewPadding: mediaPadding,
      landscapeCollapsed: _bottomBarLandscapeCollapsed,
    );
    final panelOcclusion = includeBottomPanel &&
            _currentBottomOcclusionSource(mediaSize) !=
                _VibeIosBottomOcclusionSource.none
        ? _resolveEffectiveBottomOcclusion(_pendingKeyboardOcclusionFallback)
        : 0.0;
    final isLandscapeBarCollapsed =
        resolveVibeIosBottomBarLayoutMode(mediaSize) ==
                VibeIosBottomBarLayoutMode.phoneLandscape &&
            _bottomBarLandscapeCollapsed;
    return computeVibeIosEffectiveBottomInset(
      viewportHeight: viewportHeight,
      bottomPanelOcclusionHeight: panelOcclusion,
      reservedBottomBarHeight: reservedBottomHeight,
      isLandscapeBarCollapsed: isLandscapeBarCollapsed,
      showPinnedShortcutStrip: _isPinnedShortcutStripVisible,
      pinnedShortcutStripHeight: VibeIosQuickShortcutStrip.kInteractiveHeight,
    );
  }

  void _handleRelativeCursorMoveWithEdgePush(
    Offset deltaScreen, {
    required bool isDragActive,
  }) {
    if (!mounted || gFFI.ffiModel.viewOnly || !gFFI.hasActiveVideoFrame) {
      return;
    }
    final canvas = gFFI.canvasModel;
    final rect = gFFI.ffiModel.rect;
    if (rect == null || canvas.scale <= 0.0 || !canvas.scale.isFinite) {
      return;
    }
    final viewportSize = _resolveActiveCanvasViewportSize();
    if (viewportSize.width <= 0.0 || viewportSize.height <= 0.0) {
      return;
    }
    final activeBottomInset = _resolveActiveBottomInset(
      viewportHeight: viewportSize.height,
      includeBottomPanel: true,
    );
    final adjustY = canvas.getAdjustY();
    final cursor = gFFI.cursorModel;
    final result = computeVibeIosEdgePushPan(
      deltaScreen: deltaScreen,
      cursorRemoteX: cursor.offset.dx,
      cursorRemoteY: cursor.offset.dy,
      displayOriginX: rect.left,
      displayOriginY: rect.top,
      displayWidth: rect.width,
      displayHeight: rect.height,
      canvasX: canvas.x,
      canvasY: canvas.y,
      canvasScale: canvas.scale,
      adjustY: adjustY,
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
      activeBottomInset: activeBottomInset,
      canvasLocked: canvas.locked,
      isDragActive: isDragActive,
    );

    if (result.panDelta != Offset.zero) {
      canvas.isMobileCanvasChanged = true;
      canvas.update(
        canvas.x + result.panDelta.dx,
        canvas.y + result.panDelta.dy,
        canvas.scale,
      );
      _syncIosMetalCanvasNow();
    }

    _commitClampedRemoteCursor(
      rect: rect,
      rawRemoteX: result.nextRemote.dx,
      rawRemoteY: result.nextRemote.dy,
      preferredScreenX: result.nextCursorScreen.dx,
      preferredScreenY: result.nextCursorScreen.dy,
      adjustY: adjustY,
    );
  }

  void _commitClampedRemoteCursor({
    required Rect rect,
    required double rawRemoteX,
    required double rawRemoteY,
    required double preferredScreenX,
    required double preferredScreenY,
    required double adjustY,
  }) {
    final canvas = gFFI.canvasModel;
    final clampedPoint = InputModel.getPointInRemoteRect(
      false,
      gFFI.ffiModel.pi.platform,
      kPointerEventKindMouse,
      kMouseEventTypeDefault,
      rawRemoteX,
      rawRemoteY,
      rect,
    );
    final maxRemoteX = rect.left +
        math.max(
          0.0,
          rect.width -
              (gFFI.ffiModel.pi.platform == kPeerPlatformWindows ? 0.0 : 1.0),
        );
    final maxRemoteY = rect.top +
        math.max(
          0.0,
          rect.height -
              (gFFI.ffiModel.pi.platform == kPeerPlatformWindows ? 0.0 : 1.0),
        );
    final remoteX = clampedPoint != null
        ? clampedPoint.x
        : rawRemoteX.clamp(rect.left, maxRemoteX).toDouble();
    final remoteY = clampedPoint != null
        ? clampedPoint.y
        : rawRemoteY.clamp(rect.top, maxRemoteY).toDouble();

    final finalScreenX = (remoteX - rawRemoteX).abs() <= 1e-9
        ? preferredScreenX
        : (remoteX - rect.left) * canvas.scale + canvas.x;
    final finalScreenY = (remoteY - rawRemoteY).abs() <= 1e-9
        ? preferredScreenY
        : (remoteY - rect.top) * canvas.scale + canvas.y + adjustY;
    gFFI.cursorModel.moveLocal(finalScreenX, finalScreenY, adjust: adjustY);
    unawaited(
      inputModel.moveMouse(remoteX.roundToDouble(), remoteY.roundToDouble()),
    );
  }

  void _syncDirectDragCursor(Offset localPos) {
    if (!mounted || gFFI.ffiModel.viewOnly || !gFFI.hasActiveVideoFrame) {
      return;
    }
    final canvas = gFFI.canvasModel;
    final rect = gFFI.ffiModel.rect;
    if (rect == null || canvas.scale <= 0.0 || !canvas.scale.isFinite) {
      return;
    }
    final viewportSize = _resolveActiveCanvasViewportSize();
    if (viewportSize.width <= 0.0 || viewportSize.height <= 0.0) {
      return;
    }
    final activeBottomInset = _resolveActiveBottomInset(
      viewportHeight: viewportSize.height,
      includeBottomPanel: true,
    );
    final adjustY = canvas.getAdjustY();
    final target = resolveVibeIosDirectDragTarget(
      localPos: localPos,
      displayOriginX: rect.left,
      displayOriginY: rect.top,
      displayWidth: rect.width,
      displayHeight: rect.height,
      canvasX: canvas.x,
      canvasY: canvas.y,
      canvasScale: canvas.scale,
      adjustY: adjustY,
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
      activeBottomInset: activeBottomInset,
    );
    if (target == null) return;
    _commitClampedRemoteCursor(
      rect: rect,
      rawRemoteX: target.remote.dx,
      rawRemoteY: target.remote.dy,
      preferredScreenX: target.clampedScreen.dx,
      preferredScreenY: target.clampedScreen.dy,
      adjustY: adjustY,
    );
  }

  Offset _queryDragEdgeCrawlVelocity() {
    if (!mounted ||
        gFFI.ffiModel.viewOnly ||
        !gFFI.hasActiveVideoFrame ||
        !_isAnyEdgeCrawlDragActive ||
        gFFI.canvasModel.locked) {
      return Offset.zero;
    }
    final canvas = gFFI.canvasModel;
    final rect = gFFI.ffiModel.rect;
    if (rect == null || canvas.scale <= 0.0 || !canvas.scale.isFinite) {
      return Offset.zero;
    }
    final viewportSize = _resolveActiveCanvasViewportSize();
    if (viewportSize.width <= 0.0 || viewportSize.height <= 0.0) {
      return Offset.zero;
    }
    final activeBottomInset = _resolveActiveBottomInset(
      viewportHeight: viewportSize.height,
      includeBottomPanel: true,
    );
    final adjustY = canvas.getAdjustY();
    final Offset cursorScreen;
    if (_isDirectDragActive && _lastDirectDragLocalPos != null) {
      cursorScreen = _lastDirectDragLocalPos!;
    } else {
      final offset = gFFI.cursorModel.offset;
      cursorScreen = Offset(
        (offset.dx - rect.left) * canvas.scale + canvas.x,
        (offset.dy - rect.top) * canvas.scale + canvas.y + adjustY,
      );
    }
    return computeVibeIosEdgeCrawlVelocity(
      isDragActive: true,
      canvasLocked: canvas.locked,
      cursorScreen: cursorScreen,
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
      activeBottomInset: activeBottomInset,
      canvasX: canvas.x,
      canvasY: canvas.y,
      adjustY: adjustY,
      scaledWidth: rect.width * canvas.scale,
      scaledHeight: rect.height * canvas.scale,
      canvasScale: canvas.scale,
    );
  }

  void _handleDragEdgeCrawlStep(Offset deltaScreen) {
    if (!mounted ||
        gFFI.ffiModel.viewOnly ||
        !gFFI.hasActiveVideoFrame ||
        gFFI.canvasModel.locked) {
      _edgeCrawlController.stop();
      return;
    }
    if (_isDirectDragActive && _lastDirectDragLocalPos != null) {
      final canvas = gFFI.canvasModel;
      final rect = gFFI.ffiModel.rect;
      if (rect == null || canvas.scale <= 0.0 || !canvas.scale.isFinite) {
        _edgeCrawlController.stop();
        return;
      }
      final viewportSize = _resolveActiveCanvasViewportSize();
      final activeBottomInset = _resolveActiveBottomInset(
        viewportHeight: viewportSize.height,
        includeBottomPanel: true,
      );
      final vBottom = math.max(40.0, viewportSize.height - activeBottomInset);
      final adjustY = canvas.getAdjustY();
      final scaledW = rect.width * canvas.scale;
      final scaledH = rect.height * canvas.scale;
      final remLeft = math.max(0.0, -canvas.x);
      final remRight = math.max(0.0, (canvas.x + scaledW) - viewportSize.width);
      final remTop = math.max(0.0, -(canvas.y + adjustY));
      final remBottom =
          math.max(0.0, (canvas.y + adjustY + scaledH) - vBottom);

      final panX = deltaScreen.dx > 0.0
          ? -math.min(deltaScreen.dx, remRight)
          : (deltaScreen.dx < 0.0 ? math.min(-deltaScreen.dx, remLeft) : 0.0);
      final panY = deltaScreen.dy > 0.0
          ? -math.min(deltaScreen.dy, remBottom)
          : (deltaScreen.dy < 0.0 ? math.min(-deltaScreen.dy, remTop) : 0.0);

      if (panX != 0.0 || panY != 0.0) {
        canvas.isMobileCanvasChanged = true;
        canvas.update(canvas.x + panX, canvas.y + panY, canvas.scale);
        _syncIosMetalCanvasNow();
        _syncDirectDragCursor(_lastDirectDragLocalPos!);
      } else {
        _edgeCrawlController.stop();
      }
      return;
    }
    if (_isTrackpadDragActive) {
      _handleRelativeCursorMoveWithEdgePush(deltaScreen, isDragActive: true);
      return;
    }
    _edgeCrawlController.stop();
  }

  Size _resolveActiveCanvasViewportSize() {
    final renderObj = _canvasViewportKey.currentContext?.findRenderObject();
    if (renderObj is RenderBox && renderObj.hasSize) {
      return renderObj.size;
    }
    return gFFI.canvasModel.getSize();
  }

  void _handlePinchEnd() {
    if (!mounted || gFFI.canvasModel.locked) return;
    final canvas = gFFI.canvasModel;
    final viewportSize = _resolveActiveCanvasViewportSize();
    final displayWidth = canvas.getDisplayWidth().toDouble();
    final displayHeight = canvas.getDisplayHeight().toDouble();
    final bounds = resolveVibeMobileScaleBounds(
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
      frameWidth: displayWidth,
      frameHeight: displayHeight,
    );
    final activeOcclusion = _currentBottomOcclusionSource(
              MediaQuery.maybeSizeOf(context),
            ) !=
            _VibeIosBottomOcclusionSource.none
        ? _resolveEffectiveBottomOcclusion(_pendingKeyboardOcclusionFallback)
        : 0.0;
    final persistentBottomInset = _resolveActiveBottomInset(
      viewportHeight: viewportSize.height,
      includeBottomPanel: false,
    );
    final plan = computeVibeIosViewportSnapTarget(
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
      displayWidth: displayWidth,
      displayHeight: displayHeight,
      currentScale: canvas.scale,
      currentX: canvas.x,
      currentY: canvas.y,
      minScale: bounds.minScale,
      maxScale: bounds.maxScale,
      bottomOcclusionHeight: activeOcclusion,
      persistentBottomInset: persistentBottomInset,
      baseCanvasY: _preKeyboardCanvasY,
      baseCanvasScale: _preKeyboardCanvasScale,
    );
    if (plan.shouldTriggerHaptic) {
      unawaited(HapticFeedback.mediumImpact());
    }
    if (!plan.needsSnap) return;
    _cancelViewportSnapAnimation();
    _snapFromScale = canvas.scale;
    _snapFromX = canvas.x;
    _snapFromY = canvas.y;
    _snapToScale = plan.targetScale;
    _snapToX = plan.targetX;
    _snapToY = plan.targetY;
    _viewportSnapController.forward(from: 0.0);
  }

  void _cancelTouchScrollMomentum({bool emitEnd = true}) {
    _touchScrollMomentumTimer?.cancel();
    _touchScrollMomentumTimer = null;
    if (_touchScrollAccumulator.cancelMomentum() && emitEnd) {
      unawaited(
        bind.sessionSendMouse(
          sessionId: _ownedSessionId,
          msg: buildVibeIosTrackpadScrollMessage(
            x: 0,
            y: 0,
            phase: 'momentum_end',
            naturalScroll: _naturalScroll,
          ),
        ),
      );
    }
  }

  void _scheduleTouchScrollMomentum(Offset velocity) {
    if (!mounted ||
        gFFI.ffiModel.viewOnly ||
        _appLifecycleState != AppLifecycleState.resumed ||
        velocity.distance <
            VibeIosSmoothScrollAccumulator.kMomentumStopSpeedPxPerSec) {
      _cancelTouchScrollMomentum(emitEnd: mounted);
      return;
    }
    _touchScrollMomentumTimer = Timer(const Duration(milliseconds: 8), () {
      if (!mounted ||
          gFFI.ffiModel.viewOnly ||
          _appLifecycleState != AppLifecycleState.resumed) {
        _cancelTouchScrollMomentum(emitEnd: mounted);
        return;
      }
      final nowUs = DateTime.now().microsecondsSinceEpoch;
      final dtSec = _touchScrollMomentumLastUs <= 0
          ? 0.008
          : (nowUs - _touchScrollMomentumLastUs) / 1000000.0;
      _touchScrollMomentumLastUs = nowUs;

      final res = _touchScrollAccumulator.stepMacMomentum(velocity, dtSec);
      if (res.phase != null) {
        unawaited(
          bind.sessionSendMouse(
            sessionId: _ownedSessionId,
            msg: buildVibeIosTrackpadScrollMessage(
              x: res.x,
              y: res.y,
              phase: res.phase,
              naturalScroll: _naturalScroll,
            ),
          ),
        );
      }
      if (res.finished) {
        _touchScrollMomentumTimer = null;
        if (res.emitMomentumEnd) {
          unawaited(
            bind.sessionSendMouse(
              sessionId: _ownedSessionId,
              msg: buildVibeIosTrackpadScrollMessage(
                x: 0,
                y: 0,
                phase: 'momentum_end',
                naturalScroll: _naturalScroll,
              ),
            ),
          );
        }
        return;
      }
      _scheduleTouchScrollMomentum(res.nextVelocity);
    });
  }

  void _handleTwoFingerScrollStart() {
    _cancelTouchScrollMomentum(emitEnd: true);
    _touchScrollAccumulator.resetGesture();
    _lastScrollReceiveWallUs = 0;
    _nonMacScrollIntegral = 0.0;
  }

  void _handleTwoFingerScrollUpdate(Offset delta, int timestampUs) {
    final adjustedDelta = _naturalScroll
        ? delta
        : Offset(-delta.dx, -delta.dy);
    _dispatchContinuousScroll(
      adjustedDelta,
      timestampUs,
      applyAxisLock: true,
    );
  }

  void _handleScrollRailUpdate(double signedDy, int timestampUs) {
    _dispatchContinuousScroll(
      Offset(0, signedDy),
      timestampUs,
      applyAxisLock: false,
    );
  }

  void _dispatchContinuousScroll(
    Offset delta,
    int timestampUs, {
    required bool applyAxisLock,
  }) {
    if (gFFI.ffiModel.viewOnly) return;
    _lastScrollReceiveWallUs = DateTime.now().microsecondsSinceEpoch;
    if (gFFI.ffiModel.pi.platform == kPeerPlatformMacOS) {
      final scroll = _touchScrollAccumulator.consumeMacTrackpadScroll(
        delta,
        timestampUs: timestampUs,
        canvasScale: gFFI.canvasModel.scale,
        applyAxisLock: applyAxisLock,
      );
      if (scroll != null) {
        unawaited(
          bind.sessionSendMouse(
            sessionId: _ownedSessionId,
            msg: buildVibeIosTrackpadScrollMessage(
              x: scroll.x,
              y: scroll.y,
              phase: scroll.phase,
              naturalScroll: _naturalScroll,
            ),
          ),
        );
      }
      return;
    }
    _nonMacScrollIntegral += delta.dy / 8.0;
    final steps = _nonMacScrollIntegral.truncate();
    if (steps != 0) {
      _nonMacScrollIntegral -= steps;
      unawaited(inputModel.scroll(steps));
    }
  }

  void _handleScrollRailStep(double stepDy) {
    if (gFFI.ffiModel.viewOnly) return;
    if (gFFI.ffiModel.pi.platform == kPeerPlatformMacOS) {
      final viewportFactor =
          computeVibeIosScrollViewportBoost(gFFI.canvasModel.scale) / 1.25;
      final boostedStep = (stepDy * viewportFactor)
          .clamp(-kVibeIosScrollMaxStepPx, kVibeIosScrollMaxStepPx)
          .round();
      unawaited(
        bind.sessionSendMouse(
          sessionId: _ownedSessionId,
          msg: buildVibeIosTrackpadScrollMessage(
            x: 0,
            y: boostedStep,
            naturalScroll: _naturalScroll,
          ),
        ),
      );
      return;
    }
    final steps = (stepDy / 12.0).round();
    if (steps != 0) {
      unawaited(inputModel.scroll(steps));
    }
  }

  void _endActiveTouchScroll({
    required bool emitEnd,
    required bool allowMomentum,
  }) {
    if (gFFI.ffiModel.pi.platform != kPeerPlatformMacOS) {
      _nonMacScrollIntegral = 0.0;
      _touchScrollAccumulator.resetGesture();
      _lastScrollReceiveWallUs = 0;
      _cancelTouchScrollMomentum(emitEnd: false);
      return;
    }

    final scrollBegan = _touchScrollAccumulator.scrollBegan;
    Offset releaseVelocity = Offset.zero;
    if (allowMomentum &&
        mounted &&
        !gFFI.ffiModel.viewOnly &&
        _appLifecycleState == AppLifecycleState.resumed) {
      int? releaseTimestampUs;
      if (_lastScrollReceiveWallUs > 0 &&
          _touchScrollAccumulator.lastUpdateUs > 0) {
        final elapsedUs = math.max(
          0,
          DateTime.now().microsecondsSinceEpoch - _lastScrollReceiveWallUs,
        );
        releaseTimestampUs = _touchScrollAccumulator.lastUpdateUs + elapsedUs;
      }
      releaseVelocity = _touchScrollAccumulator.computeReleaseVelocity(
        releaseTimestampUs: releaseTimestampUs,
      );
    }

    _touchScrollAccumulator.resetGesture();
    _lastScrollReceiveWallUs = 0;

    if (scrollBegan && emitEnd) {
      unawaited(
        bind.sessionSendMouse(
          sessionId: _ownedSessionId,
          msg: buildVibeIosTrackpadScrollMessage(
            x: 0,
            y: 0,
            phase: 'ended',
            naturalScroll: _naturalScroll,
          ),
        ),
      );
    }

    if (!mounted ||
        !shouldStartVibeIosScrollMomentum(
          allowMomentum: allowMomentum,
          isViewOnly: gFFI.ffiModel.viewOnly,
          lifecycleState: _appLifecycleState,
          releaseVelocity: releaseVelocity,
        )) {
      _cancelTouchScrollMomentum(emitEnd: emitEnd);
      return;
    }

    _touchScrollAccumulator.resetMomentum();
    _touchScrollMomentumLastUs = DateTime.now().microsecondsSinceEpoch;
    _scheduleTouchScrollMomentum(releaseVelocity);
  }

  void _handleTwoFingerScrollEnd() {
    _endActiveTouchScroll(emitEnd: true, allowMomentum: true);
  }

  void _handleTwoFingerScrollCancel() {
    _endActiveTouchScroll(emitEnd: true, allowMomentum: false);
  }

  VibeIosTouchCallbacks _buildTouchCallbacks() {
    return VibeIosTouchCallbacks(
      onTouchDown: () {
        _cancelViewportSnapAnimation();
        _cancelTouchScrollMomentum(emitEnd: true);
      },
      onTouchSequenceEnd: () {
        _isSingleFingerTrackpadMoving = false;
        _edgeCrawlController.stop();
      },
      onRelativeCursorMove: (delta, localPos) {
        _isSingleFingerTrackpadMoving = true;
        final dragActive = _isTrackpadDragActive;
        _handleRelativeCursorMoveWithEdgePush(
          delta,
          isDragActive: dragActive,
        );
        if (dragActive) {
          _edgeCrawlController.update();
        } else {
          _edgeCrawlController.stop();
        }
      },
      onLeftClick: () => unawaited(
        _virtualKeyboardController.runWithOneShotModifiers(
          () => inputModel.tap(MouseButtons.left),
        ),
      ),
      onLeftDoubleClick: () => unawaited(inputModel.tap(MouseButtons.left)),
      onLeftDragStart: () => _inputResetCoordinator.handleTouchLeftDragStart(
        () => unawaited(inputModel.sendMouse('down', MouseButtons.left)),
      ),
      onLeftDragEnd: () => _inputResetCoordinator.handleTouchLeftDragEnd(
        onStopEdgeCrawl: _edgeCrawlController.stop,
        sendLeftUp: () =>
            unawaited(inputModel.sendMouse('up', MouseButtons.left)),
      ),
      onLongPressDragHaptic: () => unawaited(HapticFeedback.mediumImpact()),
      onRightClick: () => unawaited(
        _virtualKeyboardController.runWithOneShotModifiers(
          () => inputModel.tap(MouseButtons.right),
        ),
      ),
      onDirectTap: (localPos) async {
        final moved = await gFFI.cursorModel.move(localPos.dx, localPos.dy);
        if (moved) {
          await _virtualKeyboardController.runWithOneShotModifiers(
            () => inputModel.tap(MouseButtons.left),
          );
        }
      },
      onDirectDoubleTap: (localPos) async {
        final moved = await gFFI.cursorModel.move(localPos.dx, localPos.dy);
        if (moved) {
          await inputModel.tap(MouseButtons.left);
        }
      },
      onDirectRightClick: (localPos) async {
        final moved = await gFFI.cursorModel.move(localPos.dx, localPos.dy);
        if (moved) {
          await _virtualKeyboardController.runWithOneShotModifiers(
            () => inputModel.tap(MouseButtons.right),
          );
        }
      },
      onDirectDragStart: (localPos) {
        _isDirectDragActive = true;
        _lastDirectDragLocalPos = localPos;
        unawaited(
          _directDragGuard.start(
            moveCursor: () async {
              final moved =
                  await gFFI.cursorModel.move(localPos.dx, localPos.dy);
              if (!moved && mounted) {
                _isDirectDragActive = false;
                _lastDirectDragLocalPos = null;
                _edgeCrawlController.stop();
              }
              return moved;
            },
            sendLeftDown: () => inputModel.sendMouse('down', MouseButtons.left),
          ),
        );
      },
      onDirectDragUpdate: (localPos) {
        if (!_isDirectDragActive) return;
        _lastDirectDragLocalPos = localPos;
        _syncDirectDragCursor(localPos);
        _edgeCrawlController.update();
      },
      onDirectDragEnd: () {
        _edgeCrawlController.stop();
        _isDirectDragActive = false;
        _lastDirectDragLocalPos = null;
        unawaited(
          _directDragGuard.end(
            sendLeftUp: () => inputModel.sendMouse('up', MouseButtons.left),
          ),
        );
      },
      onTwoFingerScrollLockHaptic: () =>
          unawaited(HapticFeedback.mediumImpact()),
      onTwoFingerScrollStart: () {
        _edgeCrawlController.stop();
        _handleTwoFingerScrollStart();
      },
      onTwoFingerScrollUpdate: _handleTwoFingerScrollUpdate,
      onTwoFingerScrollEnd: _handleTwoFingerScrollEnd,
      onTwoFingerScrollCancel: _handleTwoFingerScrollCancel,
      onPinchZoom: (scaleRatio, focalPoint, focalDelta) {
        _edgeCrawlController.stop();
        if (gFFI.canvasModel.locked) return;
        _cancelViewportSnapAnimation();
        final canvas = gFFI.canvasModel;
        final viewportSize = _resolveActiveCanvasViewportSize();
        final bounds = resolveVibeMobileScaleBounds(
          viewportWidth: viewportSize.width,
          viewportHeight: viewportSize.height,
          frameWidth: canvas.getDisplayWidth().toDouble(),
          frameHeight: canvas.getDisplayHeight().toDouble(),
        );
        final targetScale = computeVibeIosRubberBandPinchScale(
          currentScale: canvas.scale,
          scaleRatio: scaleRatio,
          minScale: bounds.minScale,
          minOvershootScale: bounds.minOvershootScale,
          maxScale: bounds.maxScale,
        );
        canvas.updateMobilePinch(
          targetScale: targetScale,
          focalPoint: focalPoint,
          panDelta: focalDelta,
          minOvershootScale: bounds.minOvershootScale,
          maxScale: bounds.maxScale,
        );
        _syncIosMetalCanvasNow();
      },
      onPinchEnd: _handlePinchEnd,
      onResetZoom: () {
        _edgeCrawlController.stop();
        if (gFFI.canvasModel.locked) return;
        _cancelViewportSnapAnimation();
        gFFI.canvasModel.reset();
        _resetBottomOcclusionBaselineAndResync();
        _syncIosMetalCanvasNow();
        showToast(VibeL10n.current.iosTouchZoomResetToast);
      },
      onThreeFingerSwipe: (isSwipeUp) {
        setState(() => _bottomBarLandscapeCollapsed = !isSwipeUp);
      },
      onThreeFingerHorizontalSwipe: (isSwipeLeft) {
        _handleBottomHotkey(
          resolveVibeIosThreeFingerSpaceAction(
            isSwipeLeft: isSwipeLeft,
            naturalScroll: _naturalScroll,
          ),
          useGestureHaptic: true,
        );
      },
    );
  }

  Future<void> _handleSelectTouchMode(VibeIosTouchMode mode) async {
    _edgeCrawlController.stop();
    setState(() => _touchMode = mode);
    await VibeIosTouchModePreference.save(mode);
    try {
      await bind.mainSetLocalOption(
        key: kOptionTouchMode,
        value: mode == VibeIosTouchMode.direct ? 'Y' : 'N',
      );
    } catch (_) {}
    _syncTouchModeToFfiModel();
  }

  Future<void> _handleSelectOrientationLock(
    VibeIosOrientationLock lock,
  ) async {
    setState(() => _orientationLock = lock);
    final orientations = switch (lock) {
      VibeIosOrientationLock.auto => const <DeviceOrientation>[],
      VibeIosOrientationLock.landscape => const <DeviceOrientation>[
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ],
      VibeIosOrientationLock.portrait => const <DeviceOrientation>[
          DeviceOrientation.portraitUp,
        ],
    };
    await SystemChrome.setPreferredOrientations(orientations);
  }

  Future<void> _handleSelectQualityPreset(VibeQualityPreset preset) async {
    final bridge = BindVibeQualitySessionBridge(sessionId);
    setState(() {
      _qualityPreset = preset;
      _maxBitrateMbps = preset.defaultBitrateMbps;
      _targetFps = VibeTargetFps.fromPreset(preset);
    });
    try {
      final appliedBitrate = await applyVibeQualityPreset(
        bridge: bridge,
        preset: preset,
      );
      if (mounted) {
        setState(() => _maxBitrateMbps = appliedBitrate);
      }
    } catch (_) {}
  }

  Future<void> _handleBitrateChanged(int mbps) async {
    final clamped = clampVibeBitrateMbps(mbps);
    setState(() => _maxBitrateMbps = clamped);
    try {
      await applyVibeMaxBitrateMbps(
        bridge: BindVibeQualitySessionBridge(sessionId),
        maxBitrateMbps: clamped,
      );
    } catch (_) {}
  }

  Future<void> _handleSelectTargetFps(VibeTargetFps fps) async {
    setState(() => _targetFps = fps);
    try {
      final raised = await applyVibeTargetFps(
        bridge: BindVibeQualitySessionBridge(sessionId),
        targetFps: fps,
        currentMaxBitrateMbps: _maxBitrateMbps,
      );
      if (mounted && raised != null) {
        setState(() => _maxBitrateMbps = raised);
      }
    } catch (_) {}
  }

  Future<void> _handleSelectRetinaMode(VibeRetinaCaptureMode mode) async {
    setState(() => _retinaCaptureMode = mode);
    try {
      await applyVibeRetinaCaptureMode(
        bridge: BindVibeQualitySessionBridge(sessionId),
        mode: mode,
      );
    } catch (_) {}
  }

  Future<void> _handleToggleClipboardSync(bool enabled) async {
    setState(() => _clipboardSyncEnabled = enabled);
    try {
      await bind.sessionToggleOption(
        sessionId: sessionId,
        value: 'disable-clipboard',
      );
    } catch (_) {}
  }

  void _handleToggleAutoClipboardSync(bool enabled) {
    setState(() => _autoClipboardSyncEnabled = enabled);
    unawaited(VibeIosRemoteV2Preferences.saveAutoClipboardSync(enabled));
  }

  void _handleOpenAppSettings() {
    unawaited(VibeIosHostBridge.openAppSettings());
  }

  void _handleIosDownlinkClipboard(Map<String, dynamic> event) {
    unawaited(_clipboardCoordinator.handleDownlinkClipboard(event));
  }

  void _handleAutoClipboardSyncOutcome(VibeIosClipboardSyncOutcome outcome) {
    if (!mounted) return;
    if (outcome.didSync) {
      showToast(
        VibeL10n.current.iosCcAutoClipboardSyncedToast,
        tone: VibeToastTone.success,
      );
    }
  }

  Future<void> _sendRemoteCmdV() {
    final effective = _virtualKeyboardController.filterOutLiveHeldModifiers(
      ctrl: false,
      shift: false,
      alt: false,
      command: true,
    );
    return bind.sessionInputKey(
      sessionId: _ownedSessionId,
      name: 'v',
      down: false,
      press: true,
      alt: effective.alt,
      ctrl: effective.ctrl,
      shift: effective.shift,
      command: effective.command,
    );
  }

  Future<void> _handleSmartPaste({
    required Future<void> Function() sendCmdV,
  }) async {
    final l10n = VibeL10n.current;
    final outcome = await _clipboardCoordinator.handleSmartPaste(
      sendCmdV: sendCmdV,
    );
    if (!mounted) return;
    switch (outcome) {
      case VibeIosSmartPasteOutcome.sentDirect:
        break;
      case VibeIosSmartPasteOutcome.syncedTextAndSent:
      case VibeIosSmartPasteOutcome.syncedPngAndSent:
        showToast(
          l10n.iosCcAutoClipboardSyncedToast,
          tone: VibeToastTone.success,
        );
        break;
      case VibeIosSmartPasteOutcome.deniedAndSentExisting:
        _showClipboardDeniedNotice(l10n.iosCcClipboardDeniedHintToast);
        break;
      case VibeIosSmartPasteOutcome.tooLargePng:
        showToast(
          l10n.iosCcClipboardImageTooLargeToast,
          tone: VibeToastTone.error,
        );
        break;
      case VibeIosSmartPasteOutcome.tooLargeText:
        showToast(
          l10n.iosCcClipboardTextTooLargeToast,
          tone: VibeToastTone.error,
        );
        break;
      case VibeIosSmartPasteOutcome.blockedByPermission:
        showToast(
          l10n.iosPromptViewOnlyToast,
          tone: VibeToastTone.error,
        );
        break;
      case VibeIosSmartPasteOutcome.failed:
        showToast(
          l10n.iosCcPasteToRemoteFailedToast,
          tone: VibeToastTone.error,
        );
        break;
    }
  }

  bool get _canSendUpstreamClipboard {
    final ffiModel = gFFI.ffiModel;
    return canSendVibeIosUpstreamClipboard(
      clipboardSyncEnabled: _clipboardSyncEnabled,
      viewOnly: ffiModel.viewOnly,
      clipboardPermissionAllowed: ffiModel.permissions['clipboard'] != false,
      keyboardPermissionAllowed: ffiModel.permissions['keyboard'] != false,
    );
  }

  Future<void> _handlePasteToRemote() async {
    final l10n = VibeL10n.current;
    _closeAllDrawers();
    final outcome = await _clipboardCoordinator.manualPasteToRemote(
      sendCmdV: _sendRemoteCmdV,
    );
    if (!mounted) return;
    switch (outcome.kind) {
      case VibeIosClipboardSyncOutcomeKind.syncedText:
      case VibeIosClipboardSyncOutcomeKind.syncedPng:
        showToast(
          l10n.iosCcPasteToRemotePastedToast,
          tone: VibeToastTone.success,
        );
        break;
      case VibeIosClipboardSyncOutcomeKind.empty:
      case VibeIosClipboardSyncOutcomeKind.skippedEmpty:
        showToast(l10n.iosCcPasteToRemoteEmptyToast);
        break;
      case VibeIosClipboardSyncOutcomeKind.denied:
        _showClipboardDeniedNotice(l10n.iosCcClipboardDeniedToast);
        break;
      case VibeIosClipboardSyncOutcomeKind.tooLargePng:
        showToast(
          l10n.iosCcClipboardImageTooLargeToast,
          tone: VibeToastTone.error,
        );
        break;
      case VibeIosClipboardSyncOutcomeKind.tooLargeText:
        showToast(
          l10n.iosCcClipboardTextTooLargeToast,
          tone: VibeToastTone.error,
        );
        break;
      default:
        showToast(
          l10n.iosCcPasteToRemoteFailedToast,
          tone: VibeToastTone.error,
        );
        break;
    }
  }

  Future<void> _handleSyncClipboardOnly() async {
    final l10n = VibeL10n.current;
    final outcome = await _clipboardCoordinator.manualSyncOnly();
    if (!mounted) return;
    switch (outcome.kind) {
      case VibeIosClipboardSyncOutcomeKind.syncedText:
        showToast(
          l10n.iosCcPasteToRemoteSentTextToast,
          tone: VibeToastTone.success,
        );
        break;
      case VibeIosClipboardSyncOutcomeKind.syncedPng:
        showToast(
          l10n.iosCcPasteToRemoteSentImageToast,
          tone: VibeToastTone.success,
        );
        break;
      case VibeIosClipboardSyncOutcomeKind.empty:
      case VibeIosClipboardSyncOutcomeKind.skippedEmpty:
        showToast(l10n.iosCcPasteToRemoteEmptyToast);
        break;
      case VibeIosClipboardSyncOutcomeKind.denied:
        _showClipboardDeniedNotice(l10n.iosCcClipboardDeniedToast);
        break;
      case VibeIosClipboardSyncOutcomeKind.tooLargePng:
        showToast(
          l10n.iosCcClipboardImageTooLargeToast,
          tone: VibeToastTone.error,
        );
        break;
      case VibeIosClipboardSyncOutcomeKind.tooLargeText:
        showToast(
          l10n.iosCcClipboardTextTooLargeToast,
          tone: VibeToastTone.error,
        );
        break;
      default:
        showToast(
          l10n.iosCcPasteToRemoteFailedToast,
          tone: VibeToastTone.error,
        );
        break;
    }
  }

  void _dismissClipboardDeniedBanner() {
    _clipboardDeniedBannerTimer?.cancel();
    _clipboardDeniedBannerTimer = null;
    final existing = _clipboardDeniedBannerEntry;
    _clipboardDeniedBannerEntry = null;
    if (existing != null && existing.mounted) {
      existing.remove();
    }
  }

  /// Displays a compact, interactive darkroom notice (zero `BackdropFilter`)
  /// when iOS paste permission is denied, with a direct `Open iOS Settings`
  /// button so the user can switch "Paste from Other Apps" to "Allow".
  void _showClipboardDeniedNotice(String message) {
    _dismissClipboardDeniedBanner();
    final overlayState = Overlay.maybeOf(context) ?? globalKey.currentState?.overlay;
    if (overlayState == null) {
      showToast(message, tone: VibeToastTone.error);
      return;
    }
    final l10n = VibeL10n.current;
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (ctx) => SafeArea(
        child: Align(
          alignment: const Alignment(0.0, 0.72),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Material(
              color: Colors.transparent,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 420),
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                decoration: BoxDecoration(
                  color: VibeIosActionSheet.kSurfaceOpaque,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: VibeIosActionSheet.kAmberColor.withAlpha(140),
                    width: 0.9,
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color.fromRGBO(0, 0, 0, 0.42),
                      blurRadius: 18,
                      offset: Offset(0, 8),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.lock_outline_rounded,
                      size: 18,
                      color: VibeIosActionSheet.kAmberColor,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: VibeIosActionSheet.kTextPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Material(
                      color: VibeIosActionSheet.kAccentColor.withAlpha(36),
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        onTap: () {
                          _dismissClipboardDeniedBanner();
                          _handleOpenAppSettings();
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Center(
                              child: Text(
                                l10n.iosCcClipboardOpenSettingsBtn,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: VibeIosActionSheet.kAccentColor,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    _clipboardDeniedBannerEntry = entry;
    overlayState.insert(entry);
    _clipboardDeniedBannerTimer = Timer(
      const Duration(milliseconds: 4500),
      _dismissClipboardDeniedBanner,
    );
  }

  void _handleTogglePrivacyMode(bool targetOn) {
    final ffiModel = gFFI.ffiModel;
    final pi = ffiModel.pi;
    final privacyModeState = PrivacyModeState.find(widget.id);
    final hasPerm = ffiModel.permissions['privacy_mode'] != false;
    if (ffiModel.viewOnly) return;
    if (targetOn && !hasPerm) return;
    if (!hasPerm && privacyModeState.isEmpty) return;

    final privacyModeImpls =
        pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl]
            as List<dynamic>?;
    if (privacyModeImpls == null) {
      togglePrivacyModeTime = DateTime.now();
      ffiModel.recordManualPrivacyToggleIntent(targetOn);
      unawaited(
        bind.sessionToggleOption(sessionId: sessionId, value: 'privacy-mode'),
      );
      return;
    }
    if (privacyModeImpls.isEmpty) return;

    final String implKey;
    if (!targetOn && privacyModeState.isNotEmpty) {
      implKey = privacyModeState.value;
    } else {
      implKey = (privacyModeImpls.first as List<dynamic>)[0] as String;
    }
    togglePrivacyModeTime = DateTime.now();
    ffiModel.recordManualPrivacyToggleIntent(targetOn);
    unawaited(
      bind.sessionTogglePrivacyMode(
        sessionId: sessionId,
        implKey: implKey,
        on: targetOn,
      ),
    );
  }

  Future<void> _handleToggleRemoteMuted(bool muted) async {
    setState(() => _remoteMuted = muted);
    try {
      await bind.sessionToggleOption(
        sessionId: sessionId,
        value: 'disable-audio',
      );
    } catch (_) {}
  }

  Future<void> _handleToggleLockAfterDisconnect(bool enabled) async {
    setState(() => _lockAfterDisconnect = enabled);
    try {
      await bind.sessionToggleOption(
        sessionId: sessionId,
        value: 'lock-after-session-end',
      );
    } catch (_) {}
  }

  void _handleLockScreenNow() {
    unawaited(bind.sessionLockScreen(sessionId: sessionId));
    showToast(
      VibeL10n.current.iosCcLockScreenNowToast,
      tone: VibeToastTone.success,
    );
  }

  Future<void> _handleTapPip() async {
    final l10n = VibeL10n.current;
    final snap = _pipController.snapshot;
    if (!snap.supported) {
      showToast(l10n.iosPipUnsupportedToast, tone: VibeToastTone.error);
      return;
    }
    if (snap.isActive || snap.isStarting) {
      await _pipController.stopPip(teardown: false);
      return;
    }
    if (gFFI.ffiModel.waitForFirstImage.value &&
        gFFI.iosRenderTexture.activeOutputPtr.value == 0 &&
        gFFI.imageModel.image == null) {
      showToast(l10n.iosPipNotReadyToast, tone: VibeToastTone.error);
      return;
    }
    _closeAllDrawers();
    final res = await _pipController.startPip(
      handleId: gFFI.iosRenderTexture.activeOutputPtr.value,
    );
    if (!res.ok && mounted) {
      final reason = res.reason ?? '';
      if (reason == 'unsupported') {
        showToast(l10n.iosPipUnsupportedToast, tone: VibeToastTone.error);
      } else if (reason == 'not_ready') {
        showToast(l10n.iosPipNotReadyToast, tone: VibeToastTone.error);
      } else {
        showToast(l10n.iosPipFailedToast, tone: VibeToastTone.error);
      }
    }
  }

  Future<void> _handleTogglePipAutoStart(bool enabled) async {
    final l10n = VibeL10n.current;
    final ok = await _pipController.setAutoStart(
      enabled,
      handleId: gFFI.iosRenderTexture.activeOutputPtr.value,
      sessionActive: !gFFI.ffiModel.waitForFirstImage.value,
    );
    if (!mounted) return;
    if (!ok) {
      showToast(l10n.iosPipUnsupportedToast, tone: VibeToastTone.error);
      return;
    }
    showToast(
      enabled
          ? l10n.iosPipAutoStartEnabledToast
          : l10n.iosPipAutoStartDisabledToast,
      tone: VibeToastTone.success,
    );
  }

  VibePortForwardTunnelController _ensurePortForwardController() {
    final existing = _portForwardController;
    if (existing != null && !existing.isDisposed) {
      return existing;
    }
    final created = VibePortForwardTunnelController(
      peerId: widget.id,
      forceRelay: widget.forceRelay ?? false,
      password: widget.password ?? '',
      isSharedPassword: widget.isSharedPassword ?? false,
      connTokenProvider: () =>
          bind.sessionGetConnToken(sessionId: _ownedSessionId),
      loginMethodProvider: _resolveSessionLoginMethod,
      loginMethod: widget.loginMethod,
      urlLauncher: VibeIosHostBridge.openInAppSafari,
    );
    _portForwardController = created;
    return created;
  }

  void _handleOpenPortForward() {
    if (_portForwardSheetOpen) return;
    _portForwardSheetOpen = true;
    _closeAllDrawers();
    _syncAndroidPointerCapture();
    final deviceTitle = gFFI.ffiModel.pi.hostname.isNotEmpty
        ? gFFI.ffiModel.pi.hostname
        : widget.id;
    final controller = _ensurePortForwardController();
    unawaited(() async {
      try {
        await showVibeIosPortForwardSheet(
          context: context,
          controller: controller,
          deviceTitle: deviceTitle,
        );
      } finally {
        _portForwardSheetOpen = false;
        _syncAndroidPointerCapture();
      }
    }());
  }

  String _resolveSessionLoginMethod() {
    try {
      final sessionLoginMethod = bind.sessionGetCommonSync(
        sessionId: sessionId,
        key: 'login_method',
        param: '',
      );
      if (sessionLoginMethod != null && sessionLoginMethod.isNotEmpty) {
        return sessionLoginMethod;
      }
    } catch (_) {}
    return widget.loginMethod;
  }

  Future<void> _handleOpenFileTransfer() async {
    if (_handedOffToFileTransfer) return;
    _closeKeyboardDock();
    _closeAllDrawers();
    _handedOffToFileTransfer = true;
    final resolvedLoginMethod = _resolveSessionLoginMethod();
    final forceRelay = widget.forceRelay ?? false;
    final peerId = widget.id;

    // Detach listeners immediately so the exiting desktop page cannot react to
    // FileManagerPage taking over the global `gFFI` singleton during transition.
    _portForwardController?.dispose();
    _portForwardController = null;
    _resetRemoteInputForLifecycleOrReconnect(sendUp: true);
    _iosEventsSubscription?.cancel();
    _iosEventsSubscription = null;
    gFFI.canvasModel.removeListener(_onIosCanvasModelChanged);
    gFFI.ffiModel.removeListener(_onFfiModelChanged);
    _iosDisplayWorker?.dispose();
    _iosDisplayWorker = null;
    _iosOutputPtrWorker?.dispose();
    _iosOutputPtrWorker = null;
    _iosReconnectWorker?.dispose();
    _iosReconnectWorker = null;
    _iosFirstImageWaitWorker?.dispose();
    _iosFirstImageWaitWorker = null;
    _androidDialogWorker?.dispose();
    _androidDialogWorker = null;
    _pipController.removeListener(_onPipStateChanged);
    gFFI.iosPipSoftFrameCallback = null;
    _dismissClipboardDeniedBanner();
    _clipboardCoordinator.dispose();
    if (gFFI.iosDownlinkClipboardCallback == _handleIosDownlinkClipboard) {
      gFFI.iosDownlinkClipboardCallback = null;
    }
    gFFI.setIosBackgroundRenderPaused(false);
    await _pipController.stopPip(teardown: true);
    await _virtualKeyboardController.clearModifiersAndWait();

    // Complete desktop session teardown synchronously before pushReplacement so
    // delayed `dispose()` never clobbers FileManagerPage's active session.
    await gFFI.iosRenderTexture.hideAll();
    gFFI.dialogManager.hideMobileActionsOverlay(store: false);
    gFFI.inputModel.listenToMouse(false);
    gFFI.imageModel.disposeImage();
    gFFI.cursorModel.disposeImages();
    inputModel.keyboardInputAllowed = true;
    if (isAndroid) {
      unawaited(VibeMobileHostChannel.setPointerCapture(false));
      unawaited(VibeMobileHostChannel.setGestureExclusionZones(enabled: false));
      unawaited(VibeMobileHostChannel.setClientSessionActive(false));
    }
    await bind.sessionClose(sessionId: _ownedSessionId);
    await gFFI.close(closeSession: false);
    gFFI.dialogManager.dismissAll();
    removeSharedStates(widget.id);
    gFFI.chatModel.onVoiceCallClosed('End connection');
    await SystemChrome.setPreferredOrientations(const []);
    await SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: SystemUiOverlay.values,
    );
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => FileManagerPage(
          id: peerId,
          loginMethod: resolvedLoginMethod,
          password: widget.password,
          isSharedPassword: widget.isSharedPassword,
          forceRelay: forceRelay,
        ),
      ),
    );
  }

  Future<void> _handleOpenTerminal() async {
    if (_obscuredBySubRoute || _handedOffToFileTransfer) return;
    // Mark obscured BEFORE `_closeAllDrawers()` so Android PointerCapture never
    // briefly re-engages while transitioning into TerminalPage.
    setState(() => _obscuredBySubRoute = true);
    _closeAllDrawers();
    _syncAndroidPointerCapture();
    final connToken = bind.sessionGetConnToken(sessionId: _ownedSessionId);
    final resolvedLoginMethod = _resolveSessionLoginMethod();
    final forceRelay = widget.forceRelay ?? false;
    final navigator = Navigator.of(context);
    await gFFI.iosRenderTexture.hideAll();
    if (!mounted) return;
    try {
      await pushVibeIosNestedSubRoute<void>(
        navigator,
        (onClose) => TerminalPage(
          id: widget.id,
          loginMethod: resolvedLoginMethod,
          password: widget.password,
          isSharedPassword: widget.isSharedPassword,
          forceRelay: forceRelay,
          connToken: connToken,
          onClose: onClose,
        ),
      );
    } finally {
      if (mounted && !_handedOffToFileTransfer) {
        unawaited(
          SystemChrome.setEnabledSystemUIMode(
            SystemUiMode.manual,
            overlays: const [],
          ),
        );
        setState(() => _obscuredBySubRoute = false);
        _scheduleIosMetalCanvasSync();
        _syncAndroidPointerCapture();
      }
    }
  }

  // -------------------------------------------------------------------------
  // P2P Diagnostics Polling & Actions
  // -------------------------------------------------------------------------

  void _startDiagnosticsPolling() {
    _diagPollTimer?.cancel();
    unawaited(_fetchDiagnosticsOnce());
    _diagPollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_fetchDiagnosticsOnce()),
    );
  }

  void _stopDiagnosticsPolling() {
    _diagPollTimer?.cancel();
    _diagPollTimer = null;
  }

  Future<void> _fetchDiagnosticsOnce() async {
    try {
      final raw = await _diagBridge.fetchSnapshotJson(widget.id);
      if (!mounted) return;
      final parsed = VibeP2pDiagnosticsSnapshot.fromJsonOrEmpty(raw);
      setState(() => _diagSnapshot = parsed);
    } catch (_) {}
  }

  Future<void> _handleManualRetryP2p() async {
    if (_isManualRetryingP2p) return;
    setState(() => _isManualRetryingP2p = true);
    try {
      await _diagBridge.triggerManualRetry(widget.id);
      showToast(VibeL10n.current.p2pDiagRetryTriggeredToast);
      await _fetchDiagnosticsOnce();
    } finally {
      if (mounted) setState(() => _isManualRetryingP2p = false);
    }
  }

  Future<void> _handleToggleTempForceRelay(bool enabled) async {
    await applyVibeTempForceRelayToggle(
      bridge: _diagBridge,
      peerId: widget.id,
      sessionId: sessionId,
      enabled: enabled,
      currentlyDirect: gFFI.ffiModel.direct,
    );
    showToast(
      enabled
          ? VibeL10n.current.p2pDiagTempForceRelayEnabledToast
          : VibeL10n.current.p2pDiagTempForceRelayDisabledToast,
    );
    await _fetchDiagnosticsOnce();
  }

  Future<void> _handleQuickSwitchRelay() async {
    await applyVibeTempForceRelayToggle(
      bridge: _diagBridge,
      peerId: widget.id,
      sessionId: sessionId,
      enabled: true,
      currentlyDirect: gFFI.ffiModel.direct,
      forceReconnect: true,
    );
    await _fetchDiagnosticsOnce();
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  bool get _showCursorPaint =>
      !gFFI.ffiModel.isPeerAndroid &&
      !gFFI.canvasModel.cursorEmbedded &&
      !gFFI.inputModel.relativeMouseMode.value;

  bool _isCanvasZoomedNow() {
    final canvas = gFFI.canvasModel;
    final pi = gFFI.ffiModel.pi;
    final isAllDisplay = pi.currentDisplay == kAllDisplayValue;
    final activeDisplayScale =
        !isAllDisplay ? pi.tryGetDisplayIfNotAllDisplay()?.scale : null;
    final baseScale = resolveVibeIosBaseCanvasScale(
      viewStyleName: canvas.viewStyle.style,
      viewStyleScale: canvas.viewStyle.scale,
      ignoreDpi: kIgnoreDpi,
      devicePixelRatio: canvas.devicePixelRatio,
      isPeerMacOS: pi.platform == kPeerPlatformMacOS,
      activeDisplayScale: activeDisplayScale,
      isAllDisplay: isAllDisplay,
    );
    return isVibeIosCanvasZoomed(
      currentScale: canvas.scale,
      baseScale: baseScale,
    );
  }

  Widget _buildRawPointerAndKeyBody(BuildContext ctx, Widget child) {
    final ffiModel = Provider.of<FfiModel>(ctx);
    return RawPointerMouseRegion(
      cursor: ffiModel.keyboard ? SystemMouseCursors.none : MouseCursor.defer,
      inputModel: inputModel,
      onPointerDown: (_) {
        _cancelViewportSnapAnimation();
        _cancelTouchScrollMomentum(emitEnd: true);
        handleVibeIosCanvasPointerDownFocus(
          comboEditorOpen: _shortcutManagerOpen ||
              _longPromptSheetOpen ||
              (_keyboardDockOpen &&
                  _keyboardDockTab == VibeIosKeyboardDockTab.ime),
          promptFieldFocused: false,
          physicalFocusNode: _physicalFocusNode,
          mobileFocusNode: _mobileFocusNode,
          chatInputNode: gFFI.chatModel.inputNode,
        );
      },
      child: gFFI.ffiModel.pi.isSet.isTrue
          ? RawKeyFocusScope(
              focusNode: _physicalFocusNode,
              inputModel: inputModel,
              child: child,
            )
          : child,
    );
  }

  Widget _buildCanvasStack({
    required bool useNativeMetal,
    required VibeIosEffectiveInputMode effectiveInputMode,
  }) {
    final paints = <Widget>[
      useNativeMetal
          ? const SizedBox.expand()
          : ImagePaint(ffiModel: gFFI.ffiModel),
    ];
    if (_showCursorPaint) {
      paints.add(
        VibeIosCursorPaint(
          id: widget.id,
          sizePreset: _cursorSizePreset,
          isPeripheralPassthrough: effectiveInputMode ==
              VibeIosEffectiveInputMode.peripheralPassthrough,
        ),
      );
    }
    return Container(
      color: useNativeMetal ? Colors.transparent : kColorCanvas,
      child: Stack(children: paints),
    );
  }

  Widget _buildExternalPeripheralMicroBadge(String badgeText) {
    return Container(
      key: const Key('vibe_ios_external_peripheral_badge'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(20, 22, 27, 0.86),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: const Color.fromRGBO(16, 185, 129, 0.45),
          width: 0.75,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.keyboard_rounded,
            size: 13,
            color: Color(0xFF10B981),
          ),
          const SizedBox(width: 4),
          Text(
            badgeText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: Color(0xFF10B981),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOverlayContent(BuildContext overlayContext) {
    final keyboardInset = MediaQuery.viewInsetsOf(overlayContext).bottom;
    final mediaSize = MediaQuery.sizeOf(overlayContext);
    final mediaPadding = MediaQuery.paddingOf(overlayContext);
    final reservedBottomHeight =
        VibeIosBottomActionBar.computeReservedBottomHeight(
      viewportSize: mediaSize,
      viewPadding: mediaPadding,
      landscapeCollapsed: _bottomBarLandscapeCollapsed,
    );
    final bottomPanelOcclusionFallback =
        computeVibeIosBottomPanelFallbackOcclusionHeight(
      keyboardDockOpen: _keyboardDockOpen,
      keyboardDockTab: _keyboardDockTab,
      showShortcutStrip: _shortcutStripInKb,
      systemKeyboardInsetBottom: keyboardInset,
      actionSheetOpen: _controlCenterOpen,
      reservedBottomHeight: reservedBottomHeight,
      viewportSize: mediaSize,
      viewPadding: mediaPadding,
    );
    _scheduleSoftKeyboardOcclusionSync(bottomPanelOcclusionFallback);

    final l10n = VibeL10n.of(overlayContext);
    final externalBadgeText = _externalPeripheralBadgeText(l10n);
    final isKeyboardOpen = _keyboardDockOpen;
    final showPinnedShortcutStrip = _shortcutStripPinned &&
        !isKeyboardOpen &&
        !_controlCenterOpen &&
        !_diagnosticsOpen &&
        !_shortcutManagerOpen &&
        !_longPromptSheetOpen &&
        widget.bottomSlot == null;

    return Obx(() {
      final useNativeMetal = _computeUseIosNativeMetalCanvas();
      _scheduleIosMetalCanvasSync();
      final effectiveInputMode = resolveVibeIosEffectiveInputMode(
        preferredTouchMode: _touchMode,
        peripherals: _externalPeripherals,
        isPhysicalMouseActive: inputModel.isPhysicalMouse.value,
      );
      final reconnectState = gFFI.ffiModel.vibeReconnectState.value;
      final isReconnecting = reconnectState.active;
      final reconnectBottomInset = computeVibeIosReconnectBottomInset(
        viewportHeight: mediaSize.height,
        reservedBottomHeight: reservedBottomHeight,
        bottomPanelOcclusionHeight: bottomPanelOcclusionFallback,
        showPinnedShortcutStrip: showPinnedShortcutStrip,
      );
      final showFloatingMouse = shouldShowVibeIosFloatingMouseOverlay(
        effectiveMode: effectiveInputMode,
        showMouseButtons: _showMouseButtons,
        isKeyboardOpen: isKeyboardOpen,
        isActionSheetOpen: _controlCenterOpen,
        isDiagnosticsOpen: _diagnosticsOpen,
        isVirtualDisplaySheetOpen: false,
        isComboEditorOpen: _shortcutManagerOpen || _longPromptSheetOpen,
        isViewOnly: gFFI.ffiModel.viewOnly,
        isReconnecting: isReconnecting,
      );
      final isAndroidPipPureCanvas =
          isAndroid && _pipController.snapshot.isActive;
      final isAndroidTabletop =
          isAndroid && !isAndroidPipPureCanvas && _androidPosture.isTabletopActive;

      final remoteViewport = _buildRawPointerAndKeyBody(
        overlayContext,
        OrientationBuilder(
          builder: (ctx, orientation) {
            if (_currentOrientation != orientation) {
              _currentOrientation = orientation;
              _edgeCrawlController.stop();
              _cancelViewportSnapAnimation();
              Timer(const Duration(milliseconds: 200), () async {
                if (!mounted) return;
                await gFFI.canvasModel.updateViewStyle();
                if (!mounted) return;
                _resetBottomOcclusionBaselineAndResync();
                _scheduleIosMetalCanvasSync();
              });
            }
            _scheduleIosMetalCanvasSync();
            return VibeIosCanvasSafeAreaFrame(
              viewportKey: _canvasViewportKey,
              useNativeMetal: useNativeMetal,
              child: VibeIosTouchGestureRegion(
                effectiveMode: effectiveInputMode,
                baseSensitivity: _pointerSensitivity,
                isViewOnly: gFFI.ffiModel.viewOnly,
                isCanvasZoomed: _isCanvasZoomedNow,
                shouldIgnoreTouch: inputModel.shouldIgnoreTouchTap,
                resetListenable: _inputResetCoordinator.touchResetSignal,
                callbacks: _buildTouchCallbacks(),
                child: _buildCanvasStack(
                  useNativeMetal: useNativeMetal,
                  effectiveInputMode: effectiveInputMode,
                ),
              ),
            );
          },
        ),
      );

      // Android PiP mode renders ONLY the remote canvas with zero Flutter Chrome.
      if (isAndroidPipPureCanvas) {
        return Stack(
          fit: StackFit.expand,
          children: [remoteViewport],
        );
      }

      Widget buildReconnectOverlay(double bottomInset) => Positioned(
            top: 0,
            left: 0,
            right: 0,
            bottom: bottomInset,
            child: ColoredBox(
              color: const Color.fromRGBO(0, 0, 0, 0.45),
              child: ValueListenableBuilder<Uint8List?>(
                valueListenable: _vibeCachedCoverNotifier,
                builder: (_, coverBytes, __) => VibeIosReconnectCapsule(
                  state: reconnectState,
                  coverBytes: coverBytes,
                  onRetryNow: () => gFFI.ffiModel.reconnect(
                    gFFI.dialogManager,
                    sessionId,
                    reconnectState.forceRelay,
                    silent: true,
                  ),
                  onSwitchRelay: () => gFFI.ffiModel.requestVibeSwitchToRelay(
                    gFFI.dialogManager,
                    sessionId,
                  ),
                  onClose: () => unawaited(
                    _handleExitRemote(skipConfirm: true),
                  ),
                ),
              ),
            ),
          );

      Widget buildModalSheetsOverlay() => Positioned.fill(
            child: Stack(
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _closeAllDrawers,
                  child: const ColoredBox(
                    color: Color.fromRGBO(2, 6, 23, 0.48),
                  ),
                ),
                if (_diagnosticsOpen) _buildDiagnosticsOverlay(),
                if (_shortcutManagerOpen)
                  VibeIosQuickShortcutManagerSheet(
                    actions: _quickActions,
                    onActionsChanged: (next) =>
                        unawaited(_handleQuickActionsChanged(next)),
                    onTestSend: _handleTriggerQuickAction,
                    onClose: _closeAllDrawers,
                    onToast: (msg) =>
                        showToast(msg, tone: VibeToastTone.success),
                  ),
                if (_longPromptSheetOpen)
                  VibeIosLongPromptSheet(
                    deliveryMode: _promptDeliveryMode,
                    onSelectDeliveryMode: (mode) =>
                        setState(() => _promptDeliveryMode = mode),
                    onSendPrompt: _handleSendLongPrompt,
                    onClose: _closeAllDrawers,
                  ),
              ],
            ),
          );

      // Android Foldable Tabletop Mode: upper half = remote desktop, lower half = trackpad/keyboard,
      // wrapped in VibeAndroidTabletopLayout so reconnect cards & modal overlays (e.g. diagnostics)
      // render and dismiss cleanly above the split.
      if (isAndroidTabletop) {
        final topHeight = _androidPosture.hingeTop.clamp(
          160.0,
          (mediaSize.height - 180.0).clamp(160.0, mediaSize.height),
        );
        return VibeAndroidTabletopLayout(
          topHeight: topHeight,
          hingeHeight: _androidPosture.hingeHeight,
          upperChild: Stack(
            fit: StackFit.expand,
            children: [
              remoteViewport,
              if (isReconnecting) buildReconnectOverlay(0.0),
              if (_showSignalBadge)
                Positioned(
                  top: mediaPadding.top + 8,
                  left: mediaPadding.left + 12,
                  child: VibeIosSignalBadge(
                    qualityMonitorModel: gFFI.qualityMonitorModel,
                    isReconnecting: isReconnecting,
                    onTap: _openDiagnostics,
                  ),
                ),
            ],
          ),
          lowerChild: VibeAndroidTabletopDock(
            mode: _tabletopPanelMode,
            isViewOnly: gFFI.ffiModel.viewOnly,
            onSelectMode: (mode) => setState(() => _tabletopPanelMode = mode),
            virtualController: _virtualKeyboardController,
            onVirtualSendKey: _handleVirtualKeyboardSendKey,
            onVirtualSendString: _handleVirtualKeyboardSendString,
            onTrackpadDelta: (delta) => _handleRelativeCursorMoveWithEdgePush(
              delta * _pointerSensitivity,
              isDragActive: false,
            ),
            onTrackpadLeftClick: () {
              if (gFFI.ffiModel.viewOnly) return;
              unawaited(inputModel.tap(MouseButtons.left));
            },
            onTrackpadRightClick: () {
              if (gFFI.ffiModel.viewOnly) return;
              unawaited(inputModel.tap(MouseButtons.right));
            },
          ),
          overlays: [
            if (_diagnosticsOpen ||
                _shortcutManagerOpen ||
                _longPromptSheetOpen)
              buildModalSheetsOverlay(),
          ],
        );
      }

      return Stack(
        fit: StackFit.expand,
        children: [
          // 1. Remote video canvas & dual touch region (scoped inside
          // RawPointerMouseRegion + RawKeyFocusScope so overlay UI bars and
          // TextFields never leak mouse/keyboard events to the remote Mac).
          remoteViewport,

          // 2. Centered Liquid Glass reconnect card (matching initial connect
          // VibeGlassLoadingCard style) placed below the top-left signal badge
          // so link diagnostics stay 1-tap reachable while reconnecting.
          if (isReconnecting) buildReconnectOverlay(reconnectBottomInset),

          // 3. Top-left darkroom 4-bar link signal badge (tap -> diagnostics)
          if (_showSignalBadge)
            Positioned(
              top: mediaPadding.top + 8,
              left: mediaPadding.left + 12,
              child: VibeIosSignalBadge(
                qualityMonitorModel: gFFI.qualityMonitorModel,
                isReconnecting: isReconnecting,
                onTap: _openDiagnostics,
              ),
            ),

          // 4. Top-right external peripheral passthrough micro-badge
          if (_externalPeripherals.hasAnyPeripheral &&
              externalBadgeText != null)
            Positioned(
              top: mediaPadding.top + 8,
              right: mediaPadding.right + 12,
              child: _buildExternalPeripheralMicroBadge(externalBadgeText),
            ),

          // 5. Floating left/right/middle mouse buttons & vertical scroll rail
          Positioned.fill(
            child: VibeIosFloatingMouseOverlay(
              visible: showFloatingMouse,
              reservedBottomHeight: reservedBottomHeight,
              bottomExtraOffset: showPinnedShortcutStrip
                  ? VibeIosQuickShortcutStrip.kPinnedFloatingMouseOffset
                  : 0.0,
              naturalScroll: _naturalScroll,
              resetListenable: _inputResetCoordinator.floatingMouseResetSignal,
              onLeftDown: () => _inputResetCoordinator.handleFloatingLeftDown(
                () => unawaited(inputModel.sendMouse('down', MouseButtons.left)),
              ),
              onLeftUp: () => _inputResetCoordinator.handleFloatingLeftUp(
                onStopEdgeCrawl: _edgeCrawlController.stop,
                sendLeftUp: () =>
                    unawaited(inputModel.sendMouse('up', MouseButtons.left)),
              ),
              onRightDown: () =>
                  unawaited(inputModel.sendMouse('down', MouseButtons.right)),
              onRightUp: () =>
                  unawaited(inputModel.sendMouse('up', MouseButtons.right)),
              onMiddleDown: () =>
                  unawaited(inputModel.sendMouse('down', MouseButtons.wheel)),
              onMiddleUp: () =>
                  unawaited(inputModel.sendMouse('up', MouseButtons.wheel)),
              onScrollStart: _handleTwoFingerScrollStart,
              onScrollUpdate: _handleScrollRailUpdate,
              onScrollEnd: _handleTwoFingerScrollEnd,
              onScrollCancel: _handleTwoFingerScrollCancel,
              onScrollStep: _handleScrollRailStep,
            ),
          ),

          // 6. Optional backward-compatible custom bottom slot or pinned quick
          // shortcut strip above the 4-slot action bar.
          if (widget.bottomSlot != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: keyboardInset > 0 ? keyboardInset : reservedBottomHeight,
              child: widget.bottomSlot!,
            )
          else if (showPinnedShortcutStrip)
            Positioned(
              left: 0,
              right: 0,
              bottom: reservedBottomHeight,
              child: VibeIosQuickShortcutStrip(
                mode: VibeIosQuickShortcutStripMode.pinned,
                actions: _quickActions,
                isPinned: true,
                onTriggerAction: (a) => unawaited(_handleTriggerQuickAction(a)),
                onTapManage: _openShortcutManager,
                onTogglePin: _handleTogglePinShortcutStrip,
              ),
            ),

          // 7. Unified Darkroom Action Sheet (`P09` & `P12`) above the pinned
          // 4-slot bottom bar so the 4-slot bar stays visible with Actions active.
          if (_controlCenterOpen)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              bottom: reservedBottomHeight,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _closeAllDrawers,
                      child: const ColoredBox(
                        color: Color.fromRGBO(2, 6, 23, 0.38),
                      ),
                    ),
                  ),
                  NotificationListener<SizeChangedLayoutNotification>(
                    onNotification: (_) {
                      _scheduleSoftKeyboardOcclusionSync(
                        _pendingKeyboardOcclusionFallback,
                        force: true,
                      );
                      return false;
                    },
                    child: _buildControlCenterOverlay(overlayContext),
                  ),
                ],
              ),
            ),

          // 8. Unified dual-mode Keyboard Dock OR Fixed 4-slot bottom bar
          if (isKeyboardOpen)
            Positioned(
              left: 0,
              right: 0,
              bottom: _keyboardDockTab == VibeIosKeyboardDockTab.ime
                  ? keyboardInset
                  : 0.0,
              child: NotificationListener<SizeChangedLayoutNotification>(
                onNotification: (_) {
                  _scheduleSoftKeyboardOcclusionSync(
                    _pendingKeyboardOcclusionFallback,
                    force: true,
                  );
                  return false;
                },
                child: SizeChangedLayoutNotifier(
                  key: _keyboardDockPanelKey,
                  child: VibeIosKeyboardDock(
                    activeTab: _keyboardDockTab,
                    onSelectTab: _handleSwitchKeyboardDockTab,
                    onClose: _closeKeyboardDock,
                    imeController: _directImeController,
                    imeFocusNode: _mobileFocusNode,
                    virtualController: _virtualKeyboardController,
                    onVirtualSendKey: _handleVirtualKeyboardSendKey,
                    onVirtualSendString: _handleVirtualKeyboardSendString,
                    showShortcutStrip: _shortcutStripInKb,
                    quickActions: _quickActions,
                    shortcutStripPinned: _shortcutStripPinned,
                    onTriggerQuickAction: (a) =>
                        unawaited(_handleTriggerQuickAction(a)),
                    onTapManageShortcuts: _openShortcutManager,
                    onTogglePinShortcuts: _handleTogglePinShortcutStrip,
                    systemKeyboardInsetBottom: keyboardInset,
                  ),
                ),
              ),
            )
          else
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: VibeIosBottomActionBar(
                onTapSpacePrev: () => _handleBottomHotkey(
                  VibeIosBottomHotkeyAction.spacePrev,
                ),
                onTapSpaceNext: () => _handleBottomHotkey(
                  VibeIosBottomHotkeyAction.spaceNext,
                ),
                onTapMissionControl: () => _handleBottomHotkey(
                  VibeIosBottomHotkeyAction.missionControl,
                ),
                onTapKeyboard: _openKeyboardDock,
                onTapActions: _handleToggleActionsSheet,
                keyboardActive: false,
                actionsActive: _controlCenterOpen,
                landscapeCollapsed: _bottomBarLandscapeCollapsed,
                onToggleLandscapeCollapsed: () => setState(
                  () => _bottomBarLandscapeCollapsed =
                      !_bottomBarLandscapeCollapsed,
                ),
              ),
            ),

          // 9. Full-screen modal sheets (diagnostics, shortcuts,
          // on-demand voice/long prompt drawer)
          if (_diagnosticsOpen ||
              _shortcutManagerOpen ||
              _longPromptSheetOpen)
            buildModalSheetsOverlay(),
        ],
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return VibeIosDarkroomShellScope(
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            unawaited(_handleExitRemote());
          }
        },
        child: Obx(() {
          final useNativeMetal = _computeUseIosNativeMetalCanvas();
          _scheduleIosMetalCanvasSync();
          return Scaffold(
            resizeToAvoidBottomInset: false,
            backgroundColor: useNativeMetal ? Colors.transparent : kColorCanvas,
            body: BlockableOverlay(
              state: _blockableOverlayState,
              underlying: ValueListenableBuilder<int>(
                valueListenable: _uiRevision,
                builder: (overlayContext, _, __) =>
                    _buildOverlayContent(overlayContext),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildControlCenterOverlay(BuildContext ctx) {
    return ListenableBuilder(
      listenable: gFFI.ffiModel,
      builder: (context, _) => Obx(() {
        final l10n = VibeL10n.of(context);
        final pi = gFFI.ffiModel.pi;
        final displays = pi.displays.toList(growable: false);
        final curIdx = CurrentDisplayState.find(widget.id).value;
        final activeDisplay =
            (curIdx >= 0 && curIdx < displays.length) ? displays[curIdx] : null;
        final currentLogical = activeDisplay != null
            ? logicalResolutionOfDisplay(activeDisplay)
            : null;
        final currentResLabel = currentLogical != null
            ? formatResolutionLabel(currentLogical.width, currentLogical.height)
            : '';
        final virtualDisplays = parseMacosVirtualDisplays(pi.platformAdditions);
        final virtualMaxCount =
            parseMacosVirtualDisplayMaxCount(pi.platformAdditions);
        final isVirtual = activeDisplay != null &&
            findVirtualDisplayForDisplay(activeDisplay, virtualDisplays) != null;

        final viewportSize = MediaQuery.sizeOf(ctx);
        final originalRes = resolveDisplayOriginalResolution(
          activeDisplay: activeDisplay,
          isVirtualDisplay: isVirtual,
          fallbackOriginal: _originalResolutionsByDisplay[curIdx],
        );
        final virtualBestFit = isVirtual
            ? pickBestFitMobileHiDpiResolution(
                viewportLogicalSize: viewportSize,
                availableResolutions: pi.resolutions,
                isVirtualDisplay: true,
              )
            : null;
        final manualResolutions = buildVibeIosManualResolutions(
          availableResolutions: pi.resolutions,
          currentResolution: currentLogical,
          originalResolution: originalRes,
          isVirtualDisplay: isVirtual,
          virtualBestFit: virtualBestFit,
        );
        final localVirtualFit = pickBestFitMobileHiDpiResolution(
          viewportLogicalSize: viewportSize,
          availableResolutions: const [],
          isVirtualDisplay: true,
        );
        final virtualPresets = buildMacosVirtualDisplayPresets(localVirtualFit);
        final canCreateVirtualDisplay = pi.platformAdditions[
                kPlatformAdditionsSupportVirtualDisplay] ==
            true &&
            gFFI.ffiModel.keyboard &&
            !gFFI.ffiModel.viewOnly;

        final primaryIdx = resolvePrimaryDisplayIndex(displays);
        final displayItems = <VibeIosActionDisplayItem>[
          for (var i = 0; i < displays.length; i++)
            VibeIosActionDisplayItem(
              index: i,
              label: formatDisplayTabLabel(
                i,
                isPrimary: i == primaryIdx,
                l10n: l10n,
              ),
              resolutionLabel: () {
                final lr = logicalResolutionOfDisplay(displays[i]);
                return formatResolutionLabel(lr.width, lr.height);
              }(),
              isPrimary: i == primaryIdx,
              isVirtual: findVirtualDisplayForDisplay(
                    displays[i],
                    virtualDisplays,
                  ) !=
                  null,
              isSelected: i == curIdx,
            ),
        ];

        final isRetinaSupported = isRemoteMacOsRetinaSupported(
          isPeerMacOS: pi.platform == kPeerPlatformMacOS,
          platformAdditions: pi.platformAdditions,
        );
        final privacyMode = PrivacyModeState.find(widget.id).value;
        final privacyAvailable =
            gFFI.ffiModel.permissions['privacy_mode'] != false &&
                !gFFI.ffiModel.viewOnly;

        return VibeIosActionSheet(
          panelKey: _actionSheetPanelKey,
          onClose: _closeAllDrawers,
          qualityMonitorModel: gFFI.qualityMonitorModel,
          onExitRemote: () => unawaited(_handleExitRemote()),
          orientationLock: _orientationLock,
          onCycleOrientationLock: () =>
              unawaited(_handleCycleOrientationLock()),
          remoteMuted: _remoteMuted,
          onToggleRemoteMuted: (v) => unawaited(_handleToggleRemoteMuted(v)),
          viewOnly: gFFI.ffiModel.viewOnly,
          onToggleViewOnly: () => unawaited(_handleToggleViewOnly()),
          pipSupported: _pipController.snapshot.supported,
          pipActive: _pipController.snapshot.isActive,
          onTapPip: () => unawaited(_handleTapPip()),
          shortcutStripPinned: _shortcutStripPinned,
          onToggleShortcutStripPinned: _handleTogglePinShortcutStrip,
          onTapShowDesktop: () {
            final sent = _handleBottomHotkey(
              VibeIosBottomHotkeyAction.showDesktop,
            );
            if (sent) {
              _closeAllDrawers();
            }
          },
          canCreateVirtualDisplay: canCreateVirtualDisplay,
          touchMode: _touchMode,
          onSelectTouchMode: (m) => unawaited(_handleSelectTouchMode(m)),
          showMouseButtons: _showMouseButtons,
          onToggleShowMouseButtons: (visible) {
            setState(() => _showMouseButtons = visible);
            unawaited(VibeIosRemoteV2Preferences.saveShowMouseButtons(visible));
          },
          pointerSensitivity: _pointerSensitivity,
          onPointerSensitivityChanged: _handlePointerSensitivityChanged,
          cursorSize: _cursorSizePreset,
          onSelectCursorSize: _handleSelectCursorSize,
          qualityPreset: _qualityPreset,
          onSelectQualityPreset: (p) => unawaited(_handleSelectQualityPreset(p)),
          maxBitrateMbps: _maxBitrateMbps,
          onBitrateChanged: (v) => unawaited(_handleBitrateChanged(v)),
          targetFps: _targetFps,
          onSelectTargetFps: (f) => unawaited(_handleSelectTargetFps(f)),
          isRetinaSupported: isRetinaSupported,
          retinaCaptureMode: _retinaCaptureMode,
          onSelectRetinaCaptureMode: (m) => unawaited(_handleSelectRetinaMode(m)),
          currentDisplayNumber: curIdx >= 0 ? curIdx + 1 : 1,
          currentResolutionLabel: currentResLabel,
          displays: displayItems,
          onSelectDisplay: _handleSelectDisplay,
          virtualDisplayPresets: virtualPresets,
          virtualDisplays: virtualDisplays,
          virtualDisplayMaxCount: virtualMaxCount,
          onCreateVirtualDisplay: _handleCreateVirtualDisplay,
          onRemoveVirtualDisplaySlot: _handleRemoveVirtualDisplay,
          onRemoveAllVirtualDisplays: _handleRemoveAllVirtualDisplays,
          viewStyle: _viewStyle,
          onSelectViewStyle: (style) =>
              unawaited(_handleSelectViewStyle(style)),
          onResetZoom: _handleResetZoom,
          quickResolutions: manualResolutions,
          bestFitResolution: virtualBestFit,
          originalResolution: originalRes,
          onSelectResolution: _handleSelectResolution,
          onRestoreOriginalResolution: originalRes != null
              ? () => _handleSelectResolution(originalRes)
              : null,
          clipboardSyncEnabled: _clipboardSyncEnabled,
          onToggleClipboardSync: (v) => unawaited(_handleToggleClipboardSync(v)),
          autoClipboardSyncEnabled: _autoClipboardSyncEnabled,
          onToggleAutoClipboardSync: _handleToggleAutoClipboardSync,
          onPasteToRemote: () => unawaited(_handlePasteToRemote()),
          onSyncClipboardOnly: () => unawaited(_handleSyncClipboardOnly()),
          onOpenAppSettings: _handleOpenAppSettings,
          pasteToRemoteEnabled: _canSendUpstreamClipboard,
          externalPeripherals: _externalPeripherals,
          naturalScroll: _naturalScroll,
          onToggleNaturalScroll: _handleToggleNaturalScroll,
          privacyModeActive: privacyMode.isNotEmpty,
          privacyModeAvailable: privacyAvailable,
          onTogglePrivacyMode: _handleTogglePrivacyMode,
          lockAfterDisconnect: _lockAfterDisconnect,
          onToggleLockAfterDisconnect: (v) =>
              unawaited(_handleToggleLockAfterDisconnect(v)),
          onLockScreenNow: _handleLockScreenNow,
          onOpenPortForward: _handleOpenPortForward,
          onOpenFileTransfer: () => unawaited(_handleOpenFileTransfer()),
          onOpenTerminal: () => unawaited(_handleOpenTerminal()),
          onOpenShortcutManager: _openShortcutManager,
          onOpenLongPromptDrawer: _openLongPromptSheet,
          onOpenDiagnostics: _openDiagnostics,
          pipAutoStart: _pipController.snapshot.autoStart,
          onTogglePipAutoStart: (v) => unawaited(_handleTogglePipAutoStart(v)),
          showSignalBadge: _showSignalBadge,
          onToggleShowSignalBadge: (visible) {
            setState(() => _showSignalBadge = visible);
            unawaited(VibeIosRemoteV2Preferences.saveShowSignalBadge(visible));
          },
          shortcutStripInKb: _shortcutStripInKb,
          onToggleShortcutStripInKb: _handleToggleShortcutStripInKb,
          androidPointerCaptureEnabled: _androidPointerCaptureEnabled,
          onToggleAndroidPointerCapture: _handleToggleAndroidPointerCapture,
          androidPcKeyboardSwapEnabled: _androidPcKeyboardSwapEnabled,
          onToggleAndroidPcKeyboardSwap: _handleToggleAndroidPcKeyboardSwap,
        );
      }),
    );
  }

  Widget _buildDiagnosticsOverlay() {
    return Obx(() {
      final useMetal = _computeUseIosNativeMetalCanvas();
      final isGpuActive = gFFI.iosRenderTexture.isGpuTextureActive.value;
      return VibeIosDiagnosticsSheet(
        snapshot: _diagSnapshot,
        qualityMonitorModel: gFFI.qualityMonitorModel,
        currentlyDirect: gFFI.ffiModel.direct,
        isRetrying: _isManualRetryingP2p,
        isNativeMetalActive: useMetal,
        isGpuTextureActive: isGpuActive,
        onClose: _closeAllDrawers,
        onManualRetry: _handleManualRetryP2p,
        onToggleTempForceRelay: _handleToggleTempForceRelay,
        onQuickSwitchRelay: _handleQuickSwitchRelay,
      );
    });
  }
}

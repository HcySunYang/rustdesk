import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/common/widgets/overlay.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart'
    show allowDisplaySwitchInPrivacyMode, togglePrivacyModeTime;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/pages/file_manager_page.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart'
    show CursorPaint, ImagePaint, handleMobileLocalKeyEvent, initText;
import 'package:flutter_hbb/mobile/pages/terminal_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_control_center_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_diagnostics_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_prompt_bar.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_reconnect_capsule.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_top_bar.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/ios_render_texture.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/shortcut_model.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

/// Upstream iOS clipboard payload limits aligned byte-for-byte with Rust Core
/// `src/ui_session_interface.rs::build_ios_upstream_clipboard_message`.
const int kVibeIosClipboardMaxTextBytes = 4 * 1024 * 1024;
const int kVibeIosClipboardMaxPngBytes = 12 * 1024 * 1024;
const int kVibeIosClipboardMaxPngBase64Bytes = 16 * 1024 * 1024;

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

/// Primary iOS / iPadOS remote desktop viewport (`P03` / `P04` / `P06` / `P07b`
/// Light & Dark).
///
/// Preserves the IOS-4 zero-copy `CAMetalLayer` underlay hole-punching and
/// layout synchronization 100%, adds `NWPathMonitor` + foreground wake fast
/// recovery via `EventChannel("viberemote/ios_events")`, mobile-friendly HiDPI
/// auto-matching, multi-display + remote Mac `CGVirtualDisplay` management,
/// the 5-group Star-Core Control Center, P2P Diagnostics drawer, and
/// non-blocking reconnect capsule (all zero per-frame blur over remote video).
class VibeIosRemotePage extends StatefulWidget {
  const VibeIosRemotePage({
    super.key,
    required this.id,
    this.loginMethod = '',
    this.password,
    this.isSharedPassword,
    this.forceRelay,
    this.bottomSlot,
  });

  final String id;
  final String loginMethod;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;

  /// Reserved bottom overlay slot for IOS-6 (Voice/Prompt direct bar & custom
  /// dev combos bar).
  final Widget? bottomSlot;

  @override
  State<VibeIosRemotePage> createState() => _VibeIosRemotePageState();
}

class _VibeIosRemotePageState extends State<VibeIosRemotePage>
    with WidgetsBindingObserver {
  static const MethodChannel _iosHostChannel =
      MethodChannel('viberemote/ios_host');
  static const EventChannel _iosEventsChannel =
      EventChannel('viberemote/ios_events');

  final _uniqueKey = UniqueKey();
  final _blockableOverlayState = BlockableOverlayState();
  final _keyboardVisibilityController = KeyboardVisibilityController();
  late final StreamSubscription<bool> _keyboardSubscription;
  final FocusNode _mobileFocusNode = FocusNode();
  final FocusNode _physicalFocusNode = FocusNode();
  final TextEditingController _textController =
      TextEditingController(text: initText);

  Timer? _softKbTimer;
  Timer? _iosKeyboardWorkaroundTimer;
  bool _showEdit = false;
  String _value = '';
  Orientation? _currentOrientation;

  // IOS-4 native CAMetalLayer underlay viewport & layout sync.
  final GlobalKey _canvasViewportKey = GlobalKey();
  Worker? _iosDisplayWorker;
  bool _iosMetalSyncScheduled = false;

  // IOS-5 native network/wake EventChannel stream.
  StreamSubscription<dynamic>? _iosEventsSubscription;

  // IOS-5 mobile HiDPI auto-matcher & original resolution tracker.
  final VibeIosAutoHiDpiMatcher _hiDpiMatcher = VibeIosAutoHiDpiMatcher();
  final Map<int, Resolution> _originalResolutionsByDisplay = {};
  int _trackedPeerInfoEpoch = 0;

  // Virtual display creation auto-switch state.
  Set<String>? _pendingAutoSwitchPrevVirtualKeys;
  Timer? _pendingAutoSwitchTimer;

  // UI overlay state (zero BackdropFilter).
  bool _topBarCollapsed = false;
  bool _controlCenterOpen = false;
  bool _diagnosticsOpen = false;
  bool _virtualDisplaySheetOpen = false;
  bool _comboEditorOpen = false;

  // IOS-6: External peripherals, Prompt bar, Custom dev combos & touch scroll.
  VibeIosExternalPeripheralState _externalPeripherals =
      VibeIosExternalPeripheralState.none;
  List<VibeIosDevCombo> _customCombos = const <VibeIosDevCombo>[];
  bool _promptBarCollapsed = false;
  bool _promptFieldFocused = false;
  VibeIosPromptDeliveryMode _promptDeliveryMode =
      VibeIosPromptDeliveryMode.directInput;
  final VibeIosSmoothScrollAccumulator _touchScrollAccumulator =
      VibeIosSmoothScrollAccumulator();
  final VibeIosDirectDragGuard _directDragGuard = VibeIosDirectDragGuard();
  Timer? _touchScrollMomentumTimer;
  int _touchScrollMomentumLastUs = 0;
  double _nonMacScrollIntegral = 0.0;

  // IOS-6: Soft-keyboard anti-occlusion canvas pan state.
  double? _preKeyboardCanvasY;
  double _lastAppliedKeyboardInset = 0.0;
  bool _keyboardOcclusionSyncScheduled = false;

  // Sub-route & handoff lifecycle guards (P1-1 & P2-1).
  bool _handedOffToFileTransfer = false;
  bool _obscuredBySubRoute = false;
  late final SessionID _ownedSessionId;

  // Drives reactive rebuilds inside `BlockableOverlay`'s `OverlayEntry`
  // because Flutter's `Overlay` only reads `initialEntries` once in `initState`.
  final ValueNotifier<int> _uiRevision = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    if (!mounted) return;
    super.setState(fn);
    _uiRevision.value++;
  }

  // Control Center preferences & live session options.
  VibeIosTouchMode _touchMode = VibeIosTouchMode.trackpad;
  bool _autoHiDpiEnabled = true;
  VibeIosOrientationLock _orientationLock = VibeIosOrientationLock.auto;
  VibeQualityPreset _qualityPreset = VibeQualityPreset.balanced;
  int _maxBitrateMbps = kVibeDefaultBitrateMbps;
  VibeTargetFps _targetFps = VibeTargetFps.fps60;
  VibeRetinaCaptureMode _retinaCaptureMode = VibeRetinaCaptureMode.auto;
  bool _hudVisible = true;
  bool _nativeMetalEnabled = true;
  String _metalScalingFilter = 'bicubic';
  int _metalCasPercent = 0;
  Timer? _casLiveThrottleTimer;
  bool _clipboardSyncEnabled = true;
  bool _remoteMuted = false;
  bool _lockAfterDisconnect = false;

  // P2P Diagnostics bridge & polling state.
  final VibeP2pDiagnosticsBridge _diagBridge =
      const BindVibeP2pDiagnosticsBridge();
  VibeP2pDiagnosticsSnapshot _diagSnapshot = VibeP2pDiagnosticsSnapshot.empty;
  Timer? _diagPollTimer;
  bool _isManualRetryingP2p = false;
  bool _isProbingBackupRelay = false;

  InputModel get inputModel => gFFI.inputModel;
  SessionID get sessionId => gFFI.sessionId;

  @override
  void initState() {
    super.initState();
    initSharedStates(widget.id);
    gFFI.chatModel.voiceCallStatus.value = VoiceCallStatus.notStarted;
    gFFI.dialogManager.loadMobileActionsOverlayVisible();

    _touchMode = VibeIosTouchModePreference.load();
    _autoHiDpiEnabled = VibeIosAutoHiDpiPreference.load();
    _customCombos = VibeIosCustomCombosPreference.load();
    _nativeMetalEnabled = isVibeIosNativeMetalCanvasOptionEnabled();
    _metalScalingFilter = parseVibeIosMetalScalingFilter(
      _safeLocalOption(kOptionVibeIosMetalScalingFilter),
    );
    _metalCasPercent = (parseVibeIosMetalCasStrength(
              _safeLocalOption(kOptionVibeIosMetalCasStrength),
            ) *
            100)
        .round()
        .clamp(0, 50);

    _ownedSessionId = gFFI.sessionId;
    gFFI.ffiModel.updateEventListener(sessionId, widget.id);
    gFFI.start(
      widget.id,
      loginMethod: widget.loginMethod,
      password: widget.password,
      isSharedPassword: widget.isSharedPassword,
      forceRelay: widget.forceRelay,
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      gFFI.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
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
        _refreshSessionOptions();
        _syncTouchModeToFfiModel();
        _tryAutoMatchMobileHiDpi();
      }
    });

    WidgetsBinding.instance.addObserver(this);
    inputModel.keyboardInputAllowed = true;

    gFFI.canvasModel.addListener(_onIosCanvasModelChanged);
    gFFI.ffiModel.addListener(_onFfiModelChanged);
    _iosDisplayWorker = ever(CurrentDisplayState.find(widget.id), (int d) {
      gFFI.iosRenderTexture.updateCurrentDisplay(d);
      _scheduleIosMetalCanvasSync();
    });

    _subscribeIosNativeEvents();
    unawaited(_queryInitialExternalPeripherals());
  }

  @override
  Future<void> dispose() async {
    _directDragGuard.resetWithoutSending();
    _cancelTouchScrollMomentum(emitEnd: false);
    _iosEventsSubscription?.cancel();
    _iosEventsSubscription = null;
    _diagPollTimer?.cancel();
    _diagPollTimer = null;
    _casLiveThrottleTimer?.cancel();
    _casLiveThrottleTimer = null;
    _pendingAutoSwitchTimer?.cancel();
    _pendingAutoSwitchTimer = null;
    _softKbTimer?.cancel();
    _softKbTimer = null;
    _iosKeyboardWorkaroundTimer?.cancel();
    _iosKeyboardWorkaroundTimer = null;

    gFFI.canvasModel.removeListener(_onIosCanvasModelChanged);
    gFFI.ffiModel.removeListener(_onFfiModelChanged);
    _iosDisplayWorker?.dispose();
    _iosDisplayWorker = null;

    HardwareKeyboard.instance.removeHandler(_handleLocalKeyEvent);
    WidgetsBinding.instance.removeObserver(this);

    final handedOff = _handedOffToFileTransfer;
    if (!handedOff) {
      unawaited(gFFI.iosRenderTexture.hideAll());
      // Synchronously dispatch teardown before any awaits so backgrounding
      // during pop cannot leak an active session.
      unawaited(bind.sessionClose(sessionId: _ownedSessionId));
    }
    super.dispose();

    _mobileFocusNode.dispose();
    _physicalFocusNode.dispose();
    _textController.dispose();
    _uiRevision.dispose();
    WakelockManager.disable(_uniqueKey);
    await _keyboardSubscription.cancel();

    if (handedOff) {
      // Desktop session teardown already completed before pushReplacement into
      // FileManagerPage; never touch the global `gFFI` singleton now owned by
      // FileManagerPage.
      return;
    }

    gFFI.dialogManager.hideMobileActionsOverlay(store: false);
    gFFI.inputModel.listenToMouse(false);
    gFFI.imageModel.disposeImage();
    gFFI.cursorModel.disposeImages();
    await gFFI.invokeMethod('enable_soft_keyboard', true);
    inputModel.keyboardInputAllowed = true;
    await gFFI.close();
    gFFI.dialogManager.dismissAll();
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
    if (state == AppLifecycleState.resumed) {
      gFFI.invokeMethod('try_sync_clipboard');
      _scheduleIosMetalCanvasSync();
      if (gFFI.ffiModel.vibeReconnectState.value.active) {
        unawaited(
          bind.mainSetCommon(key: 'vibe-network-changed', value: 'wake'),
        );
        gFFI.ffiModel.onSystemWakeOrNetworkChanged('wake');
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _iosMetalSyncScheduled = false;
    }
  }

  static String _safeLocalOption(String key) {
    try {
      return bind.mainGetLocalOption(key: key);
    } catch (_) {
      return '';
    }
  }

  void _subscribeIosNativeEvents() {
    try {
      _iosEventsSubscription =
          _iosEventsChannel.receiveBroadcastStream().listen(
        (dynamic event) {
          if (!mounted || event is! Map) return;
          final type = event['type']?.toString() ?? '';
          if (type == 'inputPeripheralsChanged') {
            _applyExternalPeripheralState(
              VibeIosExternalPeripheralState.fromMap(event),
            );
            return;
          }
          if (type != 'networkPathChanged') return;
          final reasonRaw = event['reason']?.toString().trim() ?? '';
          final reason = reasonRaw == 'wake' ? 'wake' : 'network';
          final satisfied = event['satisfied'] == true;
          if (reason == 'wake' || satisfied) {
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
      final raw = await _iosHostChannel
          .invokeMethod<dynamic>('vibeIosGetInputPeripherals');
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
    final autoCollapseNow = !prev.shouldAutoCollapseVirtualBar &&
        next.shouldAutoCollapseVirtualBar;
    if (next.hasExternalMouse && !inputModel.isPhysicalMouse.value) {
      inputModel.isPhysicalMouse.value = true;
    } else if (prev.hasExternalMouse &&
        !next.hasExternalMouse &&
        inputModel.isPhysicalMouse.value) {
      inputModel.isPhysicalMouse.value = false;
    }
    setState(() {
      _externalPeripherals = next;
      if (autoCollapseNow) {
        _promptBarCollapsed = true;
      }
    });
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
    _tryAutoMatchMobileHiDpi();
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

  void _tryAutoMatchMobileHiDpi() {
    if (!mounted) return;
    final ffiModel = gFFI.ffiModel;
    final pi = ffiModel.pi;
    if (!pi.isSet.value) return;

    final epoch = ffiModel.peerInfoEpoch;
    if (epoch > 0 && epoch != _trackedPeerInfoEpoch) {
      _trackedPeerInfoEpoch = epoch;
      _originalResolutionsByDisplay.clear();
    }
    _hiDpiMatcher.syncPeerInfoEpoch(epoch);

    final displays = pi.displays.toList(growable: false);
    final curDisplay = pi.currentDisplay;
    if (curDisplay < 0 || curDisplay >= displays.length) return;

    _originalResolutionsByDisplay.putIfAbsent(
      curDisplay,
      () => logicalResolutionOfDisplay(displays[curDisplay]),
    );

    final canChange = pi.resolutions.isNotEmpty && !ffiModel.viewOnly;
    final virtualDisplays = parseMacosVirtualDisplays(pi.platformAdditions);
    final isVirtual = findVirtualDisplayForDisplay(
          displays[curDisplay],
          virtualDisplays,
        ) !=
        null;

    final viewportSize = MediaQuery.maybeSizeOf(context) ?? Size.zero;
    final target = _hiDpiMatcher.takeResolutionToApply(
      enabled: _autoHiDpiEnabled,
      isIOSHost: isIOS,
      canChangeResolution: canChange,
      currentDisplay: curDisplay,
      displays: displays,
      resolutions: pi.resolutions,
      viewportLogicalSize: viewportSize,
      platformAdditions: pi.platformAdditions,
      isVirtualDisplay: isVirtual,
    );
    if (target != null) {
      unawaited(
        bind.sessionChangeResolution(
          sessionId: sessionId,
          display: curDisplay,
          width: target.width,
          height: target.height,
        ),
      );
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
      _hudVisible = bridge.getShowQualityMonitorSync();
    } catch (_) {
      _hudVisible = gFFI.qualityMonitorModel.show;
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

    _nativeMetalEnabled = isVibeIosNativeMetalCanvasOptionEnabled();
    _metalScalingFilter = parseVibeIosMetalScalingFilter(
      _safeLocalOption(kOptionVibeIosMetalScalingFilter),
    );
    _metalCasPercent = (parseVibeIosMetalCasStrength(
              _safeLocalOption(kOptionVibeIosMetalCasStrength),
            ) *
            100)
        .round()
        .clamp(0, 50);

    if (mounted) {
      setState(() {});
    }
  }

  // -------------------------------------------------------------------------
  // IOS-4 Native CAMetalLayer Underlay Sync (preserved 100%)
  // -------------------------------------------------------------------------

  bool _computeUseIosNativeMetalCanvas() {
    if (!isIOS || _obscuredBySubRoute || _handedOffToFileTransfer) {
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

  void _onIosCanvasModelChanged() {
    if (!mounted || !isIOS) return;
    _scheduleIosMetalCanvasSync();
  }

  void _scheduleIosMetalCanvasSync() {
    if (!mounted || !isIOS) return;
    if (_iosMetalSyncScheduled) return;
    _iosMetalSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _iosMetalSyncScheduled = false;
      _syncIosMetalCanvasNow();
    });
  }

  void _syncIosMetalCanvasNow() {
    if (!mounted || !isIOS) return;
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
  // Soft Keyboard & Local Key Handling
  // -------------------------------------------------------------------------

  bool _handleLocalKeyEvent(KeyEvent event) {
    if (_promptFieldFocused || _comboEditorOpen) {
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
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      if (gFFI.chatModel.chatWindowOverlayEntry == null &&
          gFFI.ffiModel.pi.version.isNotEmpty) {
        gFFI.invokeMethod('enable_soft_keyboard', false);
      }
      _iosKeyboardWorkaroundTimer?.cancel();
      _iosKeyboardWorkaroundTimer = Timer(const Duration(milliseconds: 100), () {
        if (!mounted ||
            gFFI.chatModel.inputNode.hasFocus ||
            _promptFieldFocused ||
            _comboEditorOpen) {
          return;
        }
        _physicalFocusNode.unfocus();
        _iosKeyboardWorkaroundTimer = Timer(const Duration(milliseconds: 50), () {
          if (!mounted ||
              gFFI.chatModel.inputNode.hasFocus ||
              _promptFieldFocused ||
              _comboEditorOpen) {
            return;
          }
          _physicalFocusNode.requestFocus();
        });
      });
    } else {
      _iosKeyboardWorkaroundTimer?.cancel();
      _iosKeyboardWorkaroundTimer = null;
      if (!_promptFieldFocused && !_comboEditorOpen) {
        _softKbTimer?.cancel();
        _softKbTimer = Timer(kMobileDelaySoftKeyboardFocus, () {
          if (!mounted || _promptFieldFocused || _comboEditorOpen) return;
          SystemChrome.setEnabledSystemUIMode(
            SystemUiMode.manual,
            overlays: SystemUiOverlay.values,
          );
          _mobileFocusNode.requestFocus();
        });
      }
    }
    if (mounted) setState(() {});
  }

  void _onPromptInputFocusChanged(bool focused) {
    if (_promptFieldFocused == focused) return;
    _promptFieldFocused = focused;
    if (!focused && mounted && !_comboEditorOpen) {
      if (!gFFI.chatModel.inputNode.hasFocus) {
        _physicalFocusNode.requestFocus();
      }
    }
    if (mounted) setState(() {});
  }

  void _scheduleSoftKeyboardOcclusionSync(double keyboardInsetBottom) {
    if (!mounted) return;
    if ((keyboardInsetBottom - _lastAppliedKeyboardInset).abs() < 0.5 &&
        (keyboardInsetBottom <= 0 || _preKeyboardCanvasY != null)) {
      return;
    }
    if (_keyboardOcclusionSyncScheduled) return;
    _keyboardOcclusionSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _keyboardOcclusionSyncScheduled = false;
      if (!mounted) return;
      _applySoftKeyboardOcclusion(keyboardInsetBottom);
    });
  }

  void _applySoftKeyboardOcclusion(double keyboardInsetBottom) {
    _lastAppliedKeyboardInset = keyboardInsetBottom;
    final canvas = gFFI.canvasModel;
    if (keyboardInsetBottom <= 0) {
      final savedY = _preKeyboardCanvasY;
      _preKeyboardCanvasY = null;
      if (savedY != null) {
        final restoreDelta = savedY - canvas.y;
        if (restoreDelta.abs() > 0.5) {
          canvas.panY(restoreDelta);
          _scheduleIosMetalCanvasSync();
        }
      }
      return;
    }

    _preKeyboardCanvasY ??= canvas.y;
    final renderObj = _canvasViewportKey.currentContext?.findRenderObject();
    final viewportHeight = (renderObj is RenderBox && renderObj.hasSize)
        ? renderObj.size.height
        : (MediaQuery.maybeSizeOf(context)?.height ?? 0.0);
    if (viewportHeight <= 0) return;

    final rect = gFFI.ffiModel.rect;
    final displayOriginY = rect?.top ?? 0.0;
    final displayHeight = rect?.height ?? viewportHeight;
    final cursorOffset = gFFI.cursorModel.offset;
    final cursorScreenY =
        (cursorOffset.dy - displayOriginY) * canvas.scale +
            canvas.y +
            canvas.getAdjustY();
    final topBarHeight = _topBarCollapsed ? 0.0 : 48.0;
    final promptBarHeight = _promptBarCollapsed ? 48.0 : 60.0;

    final plan = computeVibeIosSoftKeyboardCanvasShift(
      viewportHeight: viewportHeight,
      keyboardInsetBottom: keyboardInsetBottom,
      promptBarHeight: promptBarHeight,
      topBarHeight: topBarHeight,
      cursorScreenY: cursorScreenY,
      currentCanvasY: canvas.y,
      scaledContentHeight: displayHeight * canvas.scale,
    );
    if (plan.deltaY.abs() > 0.5) {
      canvas.panY(plan.deltaY);
      _scheduleIosMetalCanvasSync();
    }
  }

  void _handleIosSoftKeyboardInput(String newValue) {
    if (!inputModel.keyboardInputAllowed) return;
    final oldValue = _value;
    _value = newValue;
    var i = newValue.length - 1;
    for (; i >= 0 && newValue[i] != '1'; --i) {}
    var j = oldValue.length - 1;
    for (; j >= 0 && oldValue[j] != '1'; --j) {}
    if (i < j) j = i;
    final subNewValue = newValue.substring(j + 1);
    final subOldValue = oldValue.substring(j + 1);

    var common = 0;
    for (;
        common < subOldValue.length &&
            common < subNewValue.length &&
            subNewValue[common] == subOldValue[common];
        ++common) {}

    var newStr = '';
    if (subNewValue.length > common) {
      newStr = subNewValue.substring(common);
    }

    if (_textController.value.isComposingRangeValid) {
      final composingLength = _textController.value.composing.end -
          _textController.value.composing.start;
      if (composingLength > newStr.length) {
        _value = oldValue;
        return;
      }
    }

    for (var k = 0; k < subOldValue.length - common; ++k) {
      inputModel.inputKey('VK_BACK');
    }

    if (newStr.length > 1) {
      bind.sessionInputString(sessionId: sessionId, value: newStr);
    } else if (newStr.isNotEmpty) {
      var ch = newStr;
      if (ch == '\n') {
        ch = 'VK_RETURN';
      } else if (ch == ' ') {
        ch = 'VK_SPACE';
      }
      inputModel.inputKey(ch);
    }
  }

  void _openSoftKeyboard() {
    setState(() {
      _controlCenterOpen = false;
      _diagnosticsOpen = false;
      _virtualDisplaySheetOpen = false;
    });
    inputModel.keyboardInputAllowed = true;
    gFFI.invokeMethod('enable_soft_keyboard', true);
    _value = initText;
    _textController.text = _value;
    setState(() => _showEdit = false);
    _softKbTimer?.cancel();
    _softKbTimer = Timer(kMobileDelaySoftKeyboard, () {
      if (!mounted) return;
      setState(() => _showEdit = true);
      _softKbTimer?.cancel();
      _softKbTimer = Timer(kMobileDelaySoftKeyboardFocus, () {
        if (!mounted) return;
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: SystemUiOverlay.values,
        );
        _mobileFocusNode.requestFocus();
      });
    });
  }

  // -------------------------------------------------------------------------
  // Display, Virtual Display & HiDPI Handlers
  // -------------------------------------------------------------------------

  void _handleSwitchDisplay(int displayIndex) {
    final pi = gFFI.ffiModel.pi;
    final privacyMode = PrivacyModeState.find(widget.id).value;
    if (privacyMode.isNotEmpty &&
        !allowDisplaySwitchInPrivacyMode(pi, privacyMode)) {
      return;
    }
    if (displayIndex == pi.currentDisplay) return;
    openMonitorInTheSameTab(displayIndex, gFFI, pi, updateCursorPos: false);
  }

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
    setState(() => _virtualDisplaySheetOpen = false);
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
    setState(() => _virtualDisplaySheetOpen = false);
    showToast(VibeL10n.current.displayVirtualRemovingToast);
  }

  void _handleSelectResolution(Resolution target) {
    final pi = gFFI.ffiModel.pi;
    if (pi.currentDisplay == kAllDisplayValue || pi.currentDisplay < 0) return;
    final displays = pi.displays.toList(growable: false);
    if (pi.currentDisplay < displays.length) {
      _originalResolutionsByDisplay.putIfAbsent(
        pi.currentDisplay,
        () => logicalResolutionOfDisplay(displays[pi.currentDisplay]),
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

  // -------------------------------------------------------------------------
  // Control Center Action Handlers
  // -------------------------------------------------------------------------

  void _openControlCenter() {
    _stopDiagnosticsPolling();
    unawaited(_refreshSessionOptions());
    setState(() {
      _diagnosticsOpen = false;
      _virtualDisplaySheetOpen = false;
      _comboEditorOpen = false;
      _controlCenterOpen = true;
    });
  }

  void _openDiagnostics() {
    setState(() {
      _controlCenterOpen = false;
      _virtualDisplaySheetOpen = false;
      _comboEditorOpen = false;
      _diagnosticsOpen = true;
    });
    _startDiagnosticsPolling();
  }

  void _openComboEditor() {
    _stopDiagnosticsPolling();
    setState(() {
      _controlCenterOpen = false;
      _diagnosticsOpen = false;
      _virtualDisplaySheetOpen = false;
      _comboEditorOpen = true;
    });
  }

  void _closeAllDrawers() {
    _stopDiagnosticsPolling();
    setState(() {
      _controlCenterOpen = false;
      _diagnosticsOpen = false;
      _virtualDisplaySheetOpen = false;
      _comboEditorOpen = false;
    });
    if (!_promptFieldFocused && !gFFI.chatModel.inputNode.hasFocus) {
      _physicalFocusNode.requestFocus();
    }
  }

  // -------------------------------------------------------------------------
  // IOS-6: Touch Gestures, Continuous Pixel Scroll, Prompt Direct & Combos
  // -------------------------------------------------------------------------

  void _cancelTouchScrollMomentum({bool emitEnd = true}) {
    _touchScrollMomentumTimer?.cancel();
    _touchScrollMomentumTimer = null;
    if (_touchScrollAccumulator.cancelMomentum() && emitEnd) {
      unawaited(
        bind.sessionSendMouse(
          sessionId: _ownedSessionId,
          msg:
              '{"type": "trackpad", "x": "0", "y": "0", "phase": "momentum_end"}',
        ),
      );
    }
  }

  void _scheduleTouchScrollMomentum(Offset velocity) {
    if (!mounted ||
        velocity.distance <
            VibeIosSmoothScrollAccumulator.kMomentumStopSpeedPxPerSec) {
      _cancelTouchScrollMomentum(emitEnd: true);
      return;
    }
    _touchScrollMomentumTimer = Timer(const Duration(milliseconds: 8), () {
      if (!mounted) {
        _cancelTouchScrollMomentum(emitEnd: false);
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
            msg:
                '{"type": "trackpad", "x": "${res.x}", "y": "${res.y}", "phase": "${res.phase}"}',
          ),
        );
      }
      if (res.finished) {
        _touchScrollMomentumTimer = null;
        if (res.emitMomentumEnd) {
          unawaited(
            bind.sessionSendMouse(
              sessionId: _ownedSessionId,
              msg:
                  '{"type": "trackpad", "x": "0", "y": "0", "phase": "momentum_end"}',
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
    _nonMacScrollIntegral = 0.0;
  }

  void _handleTwoFingerScrollUpdate(Offset delta, int timestampUs) {
    if (gFFI.ffiModel.viewOnly) return;
    if (gFFI.ffiModel.pi.platform == kPeerPlatformMacOS) {
      final scroll = _touchScrollAccumulator.consumeMacTrackpadScroll(
        delta,
        timestampUs: timestampUs,
      );
      if (scroll != null) {
        unawaited(
          bind.sessionSendMouse(
            sessionId: _ownedSessionId,
            msg:
                '{"type": "trackpad", "x": "${scroll.x}", "y": "${scroll.y}", "phase": "${scroll.phase}"}',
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

  void _handleTwoFingerScrollEnd() {
    if (gFFI.ffiModel.pi.platform != kPeerPlatformMacOS) {
      _nonMacScrollIntegral = 0.0;
      return;
    }
    final scrollBegan = _touchScrollAccumulator.scrollBegan;
    final releaseVelocity = _touchScrollAccumulator.velocityPxPerSec;
    _touchScrollAccumulator.resetGesture();
    if (scrollBegan) {
      unawaited(
        bind.sessionSendMouse(
          sessionId: _ownedSessionId,
          msg: '{"type": "trackpad", "x": "0", "y": "0", "phase": "ended"}',
        ),
      );
    }
    if (releaseVelocity.distance >
        VibeIosSmoothScrollAccumulator.kMomentumStartSpeedPxPerSec) {
      _touchScrollAccumulator.resetMomentum();
      _touchScrollMomentumLastUs = DateTime.now().microsecondsSinceEpoch;
      _scheduleTouchScrollMomentum(releaseVelocity);
    }
  }

  VibeIosTouchCallbacks _buildTouchCallbacks() {
    return VibeIosTouchCallbacks(
      onRelativeCursorMove: (delta, localPos) {
        unawaited(gFFI.cursorModel.updatePan(delta, localPos, false));
      },
      onLeftClick: () => unawaited(inputModel.tap(MouseButtons.left)),
      onLeftDoubleClick: () => unawaited(inputModel.tap(MouseButtons.left)),
      onLeftDragStart: () =>
          unawaited(inputModel.sendMouse('down', MouseButtons.left)),
      onLeftDragEnd: () =>
          unawaited(inputModel.sendMouse('up', MouseButtons.left)),
      onRightClick: () => unawaited(inputModel.tap(MouseButtons.right)),
      onDirectTap: (localPos) async {
        final moved = await gFFI.cursorModel.move(localPos.dx, localPos.dy);
        if (moved) {
          await inputModel.tap(MouseButtons.left);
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
          await inputModel.tap(MouseButtons.right);
        }
      },
      onDirectDragStart: (localPos) {
        unawaited(
          _directDragGuard.start(
            moveCursor: () => gFFI.cursorModel.move(localPos.dx, localPos.dy),
            sendLeftDown: () => inputModel.sendMouse('down', MouseButtons.left),
          ),
        );
      },
      onDirectDragUpdate: (localPos) {
        unawaited(gFFI.cursorModel.move(localPos.dx, localPos.dy));
      },
      onDirectDragEnd: () {
        unawaited(
          _directDragGuard.end(
            sendLeftUp: () => inputModel.sendMouse('up', MouseButtons.left),
          ),
        );
      },
      onTwoFingerScrollStart: _handleTwoFingerScrollStart,
      onTwoFingerScrollUpdate: _handleTwoFingerScrollUpdate,
      onTwoFingerScrollEnd: _handleTwoFingerScrollEnd,
      onPinchZoom: (scaleRatio, focalPoint, focalDelta) {
        if (gFFI.canvasModel.locked) return;
        gFFI.canvasModel.updateScale(scaleRatio, focalPoint);
        gFFI.canvasModel.panX(focalDelta.dx);
        gFFI.canvasModel.panY(focalDelta.dy);
      },
      onResetZoom: () {
        if (gFFI.canvasModel.locked) return;
        gFFI.canvasModel.reset();
        showToast(VibeL10n.current.iosTouchZoomResetToast);
      },
      onThreeFingerSwipe: (isSwipeUp) {
        setState(() => _promptBarCollapsed = !isSwipeUp);
      },
    );
  }

  Future<bool> _handleSendPrompt(String text, {required bool pressEnter}) async {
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
      sendDirectText: (v) =>
          bind.sessionInputString(sessionId: _ownedSessionId, value: v),
      sendClipboardText: (v) => bind.sessionSetCommon(
        sessionId: _ownedSessionId,
        key: 'vibe-ios-send-clipboard',
        value: jsonEncode(<String, dynamic>{'format': 'text', 'text': v}),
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

  void _handleTriggerDevCombo(VibeIosDevCombo combo) {
    final l10n = VibeL10n.current;
    final ffiModel = gFFI.ffiModel;
    if (ffiModel.viewOnly || ffiModel.permissions['keyboard'] == false) {
      showToast(l10n.iosPromptViewOnlyToast, tone: VibeToastTone.error);
      return;
    }
    unawaited(
      bind.sessionInputKey(
        sessionId: _ownedSessionId,
        name: combo.keyCode,
        down: false,
        press: true,
        alt: combo.hasAlt,
        ctrl: combo.hasCtrl,
        shift: combo.hasShift,
        command: combo.hasCommand,
      ),
    );
  }

  Future<void> _handleCustomCombosChanged(List<VibeIosDevCombo> next) async {
    setState(() => _customCombos = next);
    await VibeIosCustomCombosPreference.save(next);
  }

  Future<void> _handleSelectTouchMode(VibeIosTouchMode mode) async {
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

  Future<void> _handleToggleAutoHiDpi(bool enabled) async {
    setState(() => _autoHiDpiEnabled = enabled);
    await VibeIosAutoHiDpiPreference.save(enabled);
    if (enabled) {
      _hiDpiMatcher.reset();
      _tryAutoMatchMobileHiDpi();
    }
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

  Future<void> _handleToggleHudVisible(bool visible) async {
    setState(() => _hudVisible = visible);
    try {
      final current =
          BindVibeQualitySessionBridge(sessionId).getShowQualityMonitorSync();
      if (current != visible) {
        await BindVibeQualitySessionBridge(sessionId)
            .toggleShowQualityMonitor();
      }
      gFFI.qualityMonitorModel.setShow(visible);
    } catch (_) {}
  }

  Future<void> _handleToggleNativeMetal(bool enabled) async {
    setState(() => _nativeMetalEnabled = enabled);
    try {
      await bind.mainSetLocalOption(
        key: kOptionVibeIosNativeMetalCanvas,
        value: enabled ? 'Y' : 'N',
      );
      gFFI.iosRenderTexture.refreshOption();
      final rawCustomFps = await bind.sessionGetPeerOption(
        sessionId: sessionId,
        name: kOptionCustomFps,
      );
      final parsedFps = int.tryParse(rawCustomFps.trim());
      if (parsedFps != null && parsedFps > 60) {
        await bind.sessionSetCustomFps(sessionId: sessionId, fps: parsedFps);
      }
      _scheduleIosMetalCanvasSync();
    } catch (_) {
      if (mounted) {
        setState(() {
          _nativeMetalEnabled = isVibeIosNativeMetalCanvasOptionEnabled();
        });
      }
    }
  }

  Future<void> _handleSelectMetalScalingFilter(String filter) async {
    final normalized = parseVibeIosMetalScalingFilter(filter);
    setState(() => _metalScalingFilter = normalized);
    try {
      await bind.mainSetLocalOption(
        key: kOptionVibeIosMetalScalingFilter,
        value: normalized,
      );
      await gFFI.iosRenderTexture.syncShaderOptionsFromLocalConfig();
    } catch (_) {}
  }

  void _handleCasPercentChanged(int pct) {
    final clamped = pct.clamp(0, 50);
    setState(() => _metalCasPercent = clamped);
    _casLiveThrottleTimer?.cancel();
    _casLiveThrottleTimer = Timer(const Duration(milliseconds: 60), () async {
      try {
        await bind.mainSetLocalOption(
          key: kOptionVibeIosMetalCasStrength,
          value: '$clamped',
        );
        await gFFI.iosRenderTexture.syncShaderOptionsFromLocalConfig();
      } catch (_) {}
    });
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
    final ffiModel = gFFI.ffiModel;
    final clipboardPerm = ffiModel.permissions['clipboard'] != false;
    final keyboardPerm = ffiModel.permissions['keyboard'] != false;
    if (!canSendVibeIosUpstreamClipboard(
      clipboardSyncEnabled: _clipboardSyncEnabled,
      viewOnly: ffiModel.viewOnly,
      clipboardPermissionAllowed: clipboardPerm,
      keyboardPermissionAllowed: keyboardPerm,
    )) {
      showToast(l10n.iosCcPasteToRemoteFailedToast, tone: VibeToastTone.error);
      return;
    }
    try {
      Map<String, dynamic>? payload;
      try {
        final raw = await _iosHostChannel
            .invokeMethod<dynamic>('vibeIosReadClipboard');
        if (raw is Map) {
          payload = raw.map((k, v) => MapEntry(k.toString(), v));
        }
      } on MissingPluginException {
        payload = null;
      }

      if (payload == null) {
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        final text = data?.text ?? '';
        if (text.isNotEmpty) {
          payload = <String, dynamic>{'format': 'text', 'text': text};
        }
      }

      final preflight = validateVibeIosClipboardPayload(
        clipboardSyncEnabled: _clipboardSyncEnabled,
        viewOnly: ffiModel.viewOnly,
        clipboardPermissionAllowed: clipboardPerm,
        keyboardPermissionAllowed: keyboardPerm,
        payload: payload,
      );
      switch (preflight) {
        case VibeIosClipboardPreflightStatus.empty:
          showToast(l10n.iosCcPasteToRemoteEmptyToast);
          return;
        case VibeIosClipboardPreflightStatus.disabledOrDenied:
        case VibeIosClipboardPreflightStatus.tooLarge:
        case VibeIosClipboardPreflightStatus.invalidFormat:
          showToast(
            l10n.iosCcPasteToRemoteFailedToast,
            tone: VibeToastTone.error,
          );
          return;
        case VibeIosClipboardPreflightStatus.ok:
          break;
      }

      final format = payload!['format']?.toString() ?? '';
      if (format == 'text') {
        final text = payload['text']?.toString() ?? '';
        await bind.sessionSetCommon(
          sessionId: _ownedSessionId,
          key: 'vibe-ios-send-clipboard',
          value: jsonEncode(<String, dynamic>{'format': 'text', 'text': text}),
        );
        showToast(
          l10n.iosCcPasteToRemoteSentTextToast,
          tone: VibeToastTone.success,
        );
      } else if (format == 'png') {
        final b64 = (payload['base64']?.toString() ?? '').trim();
        await bind.sessionSetCommon(
          sessionId: _ownedSessionId,
          key: 'vibe-ios-send-clipboard',
          value: jsonEncode(<String, dynamic>{'format': 'png', 'base64': b64}),
        );
        showToast(
          l10n.iosCcPasteToRemoteSentImageToast,
          tone: VibeToastTone.success,
        );
      }
    } catch (_) {
      showToast(l10n.iosCcPasteToRemoteFailedToast, tone: VibeToastTone.error);
    }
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

  void _handleTapPip() {
    showToast(VibeL10n.current.iosRemotePipComingSoonToast);
  }

  void _handleOpenPortForward() {
    _closeAllDrawers();
    final l10n = VibeL10n.of(context);
    final deviceTitle = gFFI.ffiModel.pi.hostname.isNotEmpty
        ? gFFI.ffiModel.pi.hostname
        : widget.id;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    unawaited(
      showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: l10n.iosPortForwardNoticeTitle,
        barrierColor: Colors.black.withAlpha(isDark ? 150 : 75),
        transitionDuration: const Duration(milliseconds: 160),
        pageBuilder: (ctx, _, __) {
          final glass = VibeGlassTheme.of(ctx);
          final dlgL10n = VibeL10n.of(ctx);
          return VibeGlassDialogShell(
            contentBoxConstraints: const BoxConstraints(maxWidth: 380),
            onCancel: () => Navigator.of(ctx).pop(),
            onSubmit: () => Navigator.of(ctx).pop(),
            title: Text(
              dlgL10n.iosPortForwardNoticeTitle,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
            content: Text(
              dlgL10n.iosPortForwardNoticeBody(deviceTitle),
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: glass.textSecondary,
              ),
            ),
            actions: [
              VibeGlassDialogButton(
                label: dlgL10n.iosPortForwardNoticeAction,
                variant: VibeGlassButtonVariant.primary,
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ],
          );
        },
      ),
    );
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
    _closeAllDrawers();
    _handedOffToFileTransfer = true;
    final resolvedLoginMethod = _resolveSessionLoginMethod();
    final forceRelay = widget.forceRelay ?? false;
    final peerId = widget.id;

    // Detach listeners immediately so the exiting desktop page cannot react to
    // FileManagerPage taking over the global `gFFI` singleton during transition.
    _directDragGuard.resetWithoutSending();
    _cancelTouchScrollMomentum(emitEnd: false);
    _iosEventsSubscription?.cancel();
    _iosEventsSubscription = null;
    gFFI.canvasModel.removeListener(_onIosCanvasModelChanged);
    gFFI.ffiModel.removeListener(_onFfiModelChanged);
    _iosDisplayWorker?.dispose();
    _iosDisplayWorker = null;

    // Complete desktop session teardown synchronously before pushReplacement so
    // delayed `dispose()` never clobbers FileManagerPage's active session.
    await gFFI.iosRenderTexture.hideAll();
    gFFI.dialogManager.hideMobileActionsOverlay(store: false);
    gFFI.inputModel.listenToMouse(false);
    gFFI.imageModel.disposeImage();
    gFFI.cursorModel.disposeImages();
    await gFFI.invokeMethod('enable_soft_keyboard', true);
    inputModel.keyboardInputAllowed = true;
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
    _closeAllDrawers();
    final connToken = bind.sessionGetConnToken(sessionId: _ownedSessionId);
    final resolvedLoginMethod = _resolveSessionLoginMethod();
    final forceRelay = widget.forceRelay ?? false;
    final navigator = Navigator.of(context);
    setState(() => _obscuredBySubRoute = true);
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

  Future<void> _handleProbeBackupRelay({bool force = true}) async {
    if (_isProbingBackupRelay) return;
    setState(() => _isProbingBackupRelay = true);
    try {
      await _diagBridge.triggerBackupRelayProbe(force: force);
      await _fetchDiagnosticsOnce();
    } finally {
      if (mounted) setState(() => _isProbingBackupRelay = false);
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
      onPointerDown: (_) => handleVibeIosCanvasPointerDownFocus(
        comboEditorOpen: _comboEditorOpen,
        promptFieldFocused: _promptFieldFocused,
        physicalFocusNode: _physicalFocusNode,
        mobileFocusNode: _mobileFocusNode,
        chatInputNode: gFFI.chatModel.inputNode,
      ),
      child: gFFI.ffiModel.pi.isSet.isTrue
          ? RawKeyFocusScope(
              focusNode: _physicalFocusNode,
              inputModel: inputModel,
              child: child,
            )
          : child,
    );
  }

  Widget _buildCanvasStack({required bool useNativeMetal}) {
    final paints = <Widget>[
      useNativeMetal
          ? const SizedBox.expand()
          : ImagePaint(ffiModel: gFFI.ffiModel),
      SizedBox(
        width: 0,
        height: 0,
        child: !_showEdit
            ? const SizedBox.shrink()
            : TextFormField(
                textInputAction: TextInputAction.newline,
                autocorrect: false,
                autofocus: true,
                focusNode: _mobileFocusNode,
                maxLines: null,
                controller: _textController,
                keyboardType: TextInputType.multiline,
                onChanged: _handleIosSoftKeyboardInput,
              ),
      ),
    ];
    if (_showCursorPaint) {
      paints.add(CursorPaint(widget.id));
    }
    return Container(
      color: useNativeMetal ? Colors.transparent : kColorCanvas,
      child: Stack(children: paints),
    );
  }

  Widget _buildOverlayContent(BuildContext overlayContext) {
    final keyboardInset = MediaQuery.viewInsetsOf(overlayContext).bottom;
    _scheduleSoftKeyboardOcclusionSync(keyboardInset);
    final l10n = VibeL10n.of(overlayContext);
    final externalBadgeText = _externalPeripheralBadgeText(l10n);

    return Obx(() {
      final useNativeMetal = _computeUseIosNativeMetalCanvas();
      _scheduleIosMetalCanvasSync();
      final effectiveInputMode = resolveVibeIosEffectiveInputMode(
        preferredTouchMode: _touchMode,
        peripherals: _externalPeripherals,
        isPhysicalMouseActive: inputModel.isPhysicalMouse.value,
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          // 1. Remote video canvas & dual touch region (scoped inside
          // RawPointerMouseRegion + RawKeyFocusScope so overlay UI bars and
          // TextFields never leak mouse/keyboard events to the remote Mac).
          _buildRawPointerAndKeyBody(
            overlayContext,
            OrientationBuilder(
              builder: (ctx, orientation) {
                if (_currentOrientation != orientation) {
                  _currentOrientation = orientation;
                  Timer(const Duration(milliseconds: 200), () {
                    if (!mounted) return;
                    gFFI.canvasModel.updateViewStyle();
                    _scheduleIosMetalCanvasSync();
                  });
                }
                _scheduleIosMetalCanvasSync();
                return VibeIosCanvasSafeAreaFrame(
                  viewportKey: _canvasViewportKey,
                  useNativeMetal: useNativeMetal,
                  child: VibeIosTouchGestureRegion(
                    effectiveMode: effectiveInputMode,
                    isViewOnly: gFFI.ffiModel.viewOnly,
                    isCanvasZoomed: _isCanvasZoomedNow,
                    shouldIgnoreTouch: inputModel.shouldIgnoreTouchTap,
                    callbacks: _buildTouchCallbacks(),
                    child: _buildCanvasStack(useNativeMetal: useNativeMetal),
                  ),
                );
              },
            ),
          ),

            // 2. Top multi-display + virtual screen + mini HUD bar
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ListenableBuilder(
                listenable: gFFI.ffiModel,
                builder: (context, _) => Obx(() {
                  final pi = gFFI.ffiModel.pi;
                  if (!pi.isSet.value || pi.displays.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  final displays = pi.displays.toList(growable: false);
                  final currentDisplay =
                      CurrentDisplayState.find(widget.id).value;
                  final privacyMode = PrivacyModeState.find(widget.id).value;
                  final canSwitch = privacyMode.isEmpty ||
                      allowDisplaySwitchInPrivacyMode(
                        pi,
                        privacyMode,
                      );
                  final supportVirtual = pi.platformAdditions[
                          kPlatformAdditionsSupportVirtualDisplay] ==
                      true;
                  final virtualDisplays = parseMacosVirtualDisplays(
                    pi.platformAdditions,
                  );
                  return VibeIosTopBar(
                    displays: displays,
                    currentDisplay: currentDisplay,
                    qualityMonitorModel: gFFI.qualityMonitorModel,
                    collapsed: _topBarCollapsed,
                    virtualDisplays: virtualDisplays,
                    supportVirtualDisplay: supportVirtual,
                    canSwitchDisplay: canSwitch,
                    showHud: _hudVisible,
                    diagnosticsOpen: _diagnosticsOpen,
                    externalPeripheralBadgeText: externalBadgeText,
                    onBack: () => clientClose(sessionId, gFFI),
                    onSelectDisplay: _handleSwitchDisplay,
                    onTapVirtualDisplayManager: () {
                      _stopDiagnosticsPolling();
                      setState(() {
                        _controlCenterOpen = false;
                        _diagnosticsOpen = false;
                        _comboEditorOpen = false;
                        _virtualDisplaySheetOpen = true;
                      });
                    },
                    onRemoveVirtualDisplay: _handleRemoveVirtualDisplay,
                    onTapHud: _openDiagnostics,
                    onTapPip: _handleTapPip,
                    onTapControlCenter: _openControlCenter,
                    onToggleCollapsed: () => setState(
                      () => _topBarCollapsed = !_topBarCollapsed,
                    ),
                  );
                }),
              ),
            ),

            // 3. Non-blocking reconnect capsule (below top bar)
            Positioned(
              top: _topBarCollapsed ? 48 : 54,
              left: 0,
              right: 0,
              child: Obx(() {
                final reconnectState = gFFI.ffiModel.vibeReconnectState.value;
                if (!reconnectState.active) {
                  return const SizedBox.shrink();
                }
                return VibeIosReconnectCapsule(
                  state: reconnectState,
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
                  onClose: () => clientClose(sessionId, gFFI),
                );
              }),
            ),

            // 4. Bottom collapsible Vibe Coding Prompt & Dev Combos bar
            Positioned(
              left: 0,
              right: 0,
              bottom: keyboardInset,
              child: widget.bottomSlot ??
                  VibeIosPromptBar(
                    collapsed: _promptBarCollapsed,
                    onToggleCollapsed: () => setState(
                      () => _promptBarCollapsed = !_promptBarCollapsed,
                    ),
                    deliveryMode: _promptDeliveryMode,
                    onToggleDeliveryMode: () => setState(() {
                      _promptDeliveryMode = _promptDeliveryMode ==
                              VibeIosPromptDeliveryMode.directInput
                          ? VibeIosPromptDeliveryMode.clipboardPaste
                          : VibeIosPromptDeliveryMode.directInput;
                    }),
                    customCombos: _customCombos,
                    externalKeyboardBadgeText: (_topBarCollapsed ||
                            MediaQuery.sizeOf(overlayContext).width <
                                VibeIosTopBar.kExternalBadgeMinWidth)
                        ? externalBadgeText
                        : null,
                    onInputFocusChanged: _onPromptInputFocusChanged,
                    onSendPrompt: _handleSendPrompt,
                    onTriggerCombo: _handleTriggerDevCombo,
                    onOpenComboEditor: _openComboEditor,
                  ),
            ),

            // 5. Edge-snapping Star-Core floating orb
            if (!_controlCenterOpen &&
                !_diagnosticsOpen &&
                !_virtualDisplaySheetOpen &&
                !_comboEditorOpen)
              VibeIosFloatingOrb(
                onTap: _openControlCenter,
              ),

            // 6. Active modal overlay sheet / iPad right drawer
            if (_controlCenterOpen ||
                _diagnosticsOpen ||
                _virtualDisplaySheetOpen ||
                _comboEditorOpen)
              Positioned.fill(
                child: Stack(
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _closeAllDrawers,
                      child: const ColoredBox(
                        color: Color.fromRGBO(2, 6, 23, 0.36),
                      ),
                    ),
                    if (_controlCenterOpen)
                      _buildControlCenterOverlay(overlayContext),
                    if (_diagnosticsOpen) _buildDiagnosticsOverlay(),
                    if (_virtualDisplaySheetOpen)
                      _buildVirtualDisplaySheetOverlay(overlayContext),
                    if (_comboEditorOpen)
                      VibeIosComboEditorSheet(
                        customCombos: _customCombos,
                        onCombosChanged: (next) =>
                            unawaited(_handleCustomCombosChanged(next)),
                        onClose: _closeAllDrawers,
                        onToast: (msg) =>
                            showToast(msg, tone: VibeToastTone.success),
                      ),
                  ],
                ),
              ),
        ],
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          clientClose(sessionId, gFFI);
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
    );
  }

  Widget _buildControlCenterOverlay(BuildContext ctx) {
    return ListenableBuilder(
      listenable: gFFI.ffiModel,
      builder: (context, _) => Obx(() {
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
        final isVirtual = activeDisplay != null &&
            findVirtualDisplayForDisplay(activeDisplay, virtualDisplays) != null;

        final viewportSize = MediaQuery.sizeOf(ctx);
        final bestFit = pickBestFitMobileHiDpiResolution(
          viewportLogicalSize: viewportSize,
          availableResolutions: pi.resolutions,
          isVirtualDisplay: isVirtual,
        );
        final quickPresets = buildVibeIosQuickResolutionPresets(
          viewportLogicalSize: viewportSize,
          availableResolutions: pi.resolutions,
          isVirtualDisplay: isVirtual,
        );
        final originalRes = _originalResolutionsByDisplay[curIdx];

        final isRetinaSupported = isRemoteMacOsRetinaSupported(
          isPeerMacOS: pi.platform == kPeerPlatformMacOS,
          platformAdditions: pi.platformAdditions,
        );
        final privacyMode = PrivacyModeState.find(widget.id).value;
        final privacyAvailable =
            gFFI.ffiModel.permissions['privacy_mode'] != false &&
                !gFFI.ffiModel.viewOnly;

        return VibeIosControlCenterSheet(
          onClose: _closeAllDrawers,
          qualityMonitorModel: gFFI.qualityMonitorModel,
          touchMode: _touchMode,
          onSelectTouchMode: (m) => unawaited(_handleSelectTouchMode(m)),
          autoHiDpiEnabled: _autoHiDpiEnabled,
          onToggleAutoHiDpi: (v) => unawaited(_handleToggleAutoHiDpi(v)),
          currentResolutionLabel: currentResLabel,
          quickResolutions: quickPresets,
          bestFitResolution: bestFit,
          originalResolution: originalRes,
          onSelectResolution: _handleSelectResolution,
          onRestoreOriginalResolution: originalRes != null
              ? () => _handleSelectResolution(originalRes)
              : null,
          onTapPip: _handleTapPip,
          orientationLock: _orientationLock,
          onSelectOrientationLock: (lock) =>
              unawaited(_handleSelectOrientationLock(lock)),
          topBarVisible: !_topBarCollapsed,
          onToggleTopBarVisible: (visible) =>
              setState(() => _topBarCollapsed = !visible),
          qualityPreset: _qualityPreset,
          onSelectQualityPreset: (p) => unawaited(_handleSelectQualityPreset(p)),
          maxBitrateMbps: _maxBitrateMbps,
          onBitrateChanged: (v) => unawaited(_handleBitrateChanged(v)),
          targetFps: _targetFps,
          onSelectTargetFps: (f) => unawaited(_handleSelectTargetFps(f)),
          isRetinaSupported: isRetinaSupported,
          retinaCaptureMode: _retinaCaptureMode,
          onSelectRetinaCaptureMode: (m) => unawaited(_handleSelectRetinaMode(m)),
          hudVisible: _hudVisible,
          onToggleHudVisible: (v) => unawaited(_handleToggleHudVisible(v)),
          nativeMetalEnabled: _nativeMetalEnabled,
          onToggleNativeMetal: (v) => unawaited(_handleToggleNativeMetal(v)),
          metalScalingFilter: _metalScalingFilter,
          onSelectMetalScalingFilter: (f) =>
              unawaited(_handleSelectMetalScalingFilter(f)),
          metalCasPercent: _metalCasPercent,
          onMetalCasPercentChanged: _handleCasPercentChanged,
          clipboardSyncEnabled: _clipboardSyncEnabled,
          onToggleClipboardSync: (v) => unawaited(_handleToggleClipboardSync(v)),
          onPasteToRemote: () => unawaited(_handlePasteToRemote()),
          pasteToRemoteEnabled: _canSendUpstreamClipboard,
          onOpenSoftKeyboard: _openSoftKeyboard,
          externalPeripherals: _externalPeripherals,
          promptBarVisible: !_promptBarCollapsed,
          onTogglePromptBarVisible: (visible) =>
              setState(() => _promptBarCollapsed = !visible),
          onOpenComboEditor: _openComboEditor,
          privacyModeActive: privacyMode.isNotEmpty,
          privacyModeAvailable: privacyAvailable,
          onTogglePrivacyMode: _handleTogglePrivacyMode,
          remoteMuted: _remoteMuted,
          onToggleRemoteMuted: (v) => unawaited(_handleToggleRemoteMuted(v)),
          onLockScreenNow: _handleLockScreenNow,
          lockAfterDisconnect: _lockAfterDisconnect,
          onToggleLockAfterDisconnect: (v) =>
              unawaited(_handleToggleLockAfterDisconnect(v)),
          onOpenPortForward: _handleOpenPortForward,
          onOpenFileTransfer: () => unawaited(_handleOpenFileTransfer()),
          onOpenTerminal: () => unawaited(_handleOpenTerminal()),
          onOpenDiagnostics: _openDiagnostics,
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
        isProbingBackupRelay: _isProbingBackupRelay,
        isNativeMetalActive: useMetal,
        isGpuTextureActive: isGpuActive,
        onClose: _closeAllDrawers,
        onManualRetry: _handleManualRetryP2p,
        onProbeBackupRelay: _handleProbeBackupRelay,
        onToggleTempForceRelay: _handleToggleTempForceRelay,
        onQuickSwitchRelay: _handleQuickSwitchRelay,
      );
    });
  }

  Widget _buildVirtualDisplaySheetOverlay(BuildContext ctx) {
    return ListenableBuilder(
      listenable: gFFI.ffiModel,
      builder: (context, _) {
        final pi = gFFI.ffiModel.pi;
        final virtualDisplays = parseMacosVirtualDisplays(pi.platformAdditions);
        final maxCount = parseMacosVirtualDisplayMaxCount(pi.platformAdditions);
        final viewportSize = MediaQuery.sizeOf(ctx);
        final localFit = pickBestFitMobileHiDpiResolution(
          viewportLogicalSize: viewportSize,
          availableResolutions: const [],
          isVirtualDisplay: true,
        );
        final presets = buildMacosVirtualDisplayPresets(localFit);

        return Align(
          alignment: Alignment.bottomCenter,
          child: VibeIosVirtualDisplaySheet(
            presets: presets,
            virtualDisplays: virtualDisplays,
            maxCount: maxCount,
            onCreatePreset: _handleCreateVirtualDisplay,
            onRemoveSlot: _handleRemoveVirtualDisplay,
            onRemoveAll: _handleRemoveAllVirtualDisplays,
            onClose: _closeAllDrawers,
          ),
        );
      },
    );
  }
}

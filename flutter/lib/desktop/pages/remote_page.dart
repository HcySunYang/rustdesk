import 'dart:async';
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:flutter_hbb/models/state_model.dart';

import '../../consts.dart';
import '../../common/widgets/overlay.dart';
import '../../common/widgets/remote_input.dart';
import '../../common.dart';
import '../../common/widgets/dialog.dart';
import '../../common/widgets/toolbar.dart';
import '../../models/desktop_render_texture.dart';
import '../../models/model.dart';
import '../../models/input_model.dart';
import '../../models/platform_model.dart';
import '../../models/shortcut_model.dart';
import '../../common/shared_state.dart';
import '../../common/vibe_benchmark_recorder.dart';
import '../../common/vibe_canvas_drop_controller.dart';
import '../../common/vibe_control_center_state.dart';
import '../../common/vibe_device_cover_store.dart';
import '../../common/vibe_display_utils.dart';
import '../../common/vibe_glass/vibe_glass_dialogs.dart';
import '../../common/vibe_glass/vibe_glass_menu.dart';
import '../../common/vibe_l10n/vibe_l10n.dart';
import '../../common/vibe_p2p_diagnostics.dart';
import '../../common/vibe_port_forward_controller.dart';
import '../../common/vibe_quality.dart';
import '../../utils/image.dart';
import '../widgets/remote_toolbar.dart';
import '../widgets/vibe_canvas_drop_overlay.dart';
import '../widgets/vibe_control_center.dart';
import '../widgets/vibe_display_tab_bar.dart';
import '../widgets/vibe_p2p_diagnostics_card.dart';
import '../widgets/vibe_pip_overlay.dart';
import '../widgets/vibe_port_forward_popover.dart';
import '../widgets/vibe_reconnect_capsule.dart';
import '../widgets/kb_layout_type_chooser.dart';
import '../widgets/tabbar_widget.dart';
import 'macos_full_screen_focus_recovery.dart';

import 'package:flutter_hbb/native/custom_cursor.dart'
    if (dart.library.html) 'package:flutter_hbb/web/custom_cursor.dart';

final SimpleWrapper<bool> _firstEnterImage = SimpleWrapper(false);

// Used to skip session close if "move to new window" is clicked.
final Map<String, bool> closeSessionOnDispose = {};

class RemotePage extends StatefulWidget {
  RemotePage({
    Key? key,
    required this.id,
    required this.toolbarState,
    this.sessionId,
    this.tabWindowId,
    this.password,
    this.loginMethod = '',
    this.display,
    this.displays,
    this.tabController,
    this.switchUuid,
    this.forceRelay,
    this.isSharedPassword,
    this.takeoverActiveSession = false,
  }) : super(key: key) {
    initSharedStates(id);
  }

  final String id;
  final SessionID? sessionId;
  final int? tabWindowId;
  final int? display;
  final List<int>? displays;
  final String? password;
  final String loginMethod;
  final ToolbarState toolbarState;
  final String? switchUuid;
  final bool? forceRelay;
  final bool? isSharedPassword;
  final bool takeoverActiveSession;
  final SimpleWrapper<State<RemotePage>?> _lastState = SimpleWrapper(null);
  final DesktopTabController? tabController;

  FFI get ffi => (_lastState.value! as _RemotePageState)._ffi;

  void releaseMacOSInputForTabTransfer() {
    if (!isMacOS) return;
    // Release before removing the source tab. Its delayed disposal must not
    // disable a native keyboard hook already acquired by the destination page.
    (_lastState.value! as _RemotePageState)._releaseMacOSRemoteInput();
  }

  void onSystemWakeOrNetworkChanged(String reason) {
    final state = _lastState.value;
    if (state is _RemotePageState && state.mounted) {
      state._ffi.ffiModel.onSystemWakeOrNetworkChanged(reason);
    }
  }

  @override
  State<RemotePage> createState() {
    final state = _RemotePageState(id);
    _lastState.value = state;
    return state;
  }
}

class _RemotePageState extends State<RemotePage>
    with
        AutomaticKeepAliveClientMixin,
        MultiWindowListener,
        WidgetsBindingObserver,
        TickerProviderStateMixin {
  Timer? _timer;
  String keyboardMode = "legacy";
  bool _isWindowBlur = false;
  // Known macOS remote-input trade-offs (kept simple intentionally):
  // 1. Dialogs rely on FocusNode loss plus middleBlocked, not mirrored dialog
  //    state. Reproduce: activate remote input, open a dialog, then type.
  // 2. Delayed fullscreen recovery can race a local-control focus change; no
  //    owner state is added. Reproduce: focus the toolbar during a Space switch.
  // 3. Input-source switching releases native input without updating this
  //    page's cache. Reproduce: switch sources, then type before and after
  //    clicking the remote image; the click reasserts input.
  // These latches compensate for out-of-order macOS focus events. Treat them
  // as coupled when changing a transition or _syncMacOSKeyboardGrab().
  AppLifecycleState? _macOSLifecycleState;
  bool _macOSLocalFocusLost = false;
  bool _macOSInputActive = false;
  bool _macOSInputSuppressed = false;
  bool _macOSGrabAutoRepairAttempted = false;
  final VibeInputPauseGate _macOSInputPauseGate = VibeInputPauseGate();
  final _macOSFullScreenFocusRecovery = MacOSFullScreenFocusRecovery();
  Timer? _macOSFullScreenRetryTimer;
  bool _macOSExplicitFocusRequestPending = false;
  StreamSubscription<DesktopTabState>? _tabStateSubscription;
  late final VibePipController _vibePipController;
  Worker? _vibePipModeWorker;
  Worker? _vibeFullscreenWorker;
  Worker? _vibeFullscreenAutoHideWorker;
  final Rx<VibeOrbState> _vibeOrbState = const VibeOrbState().obs;
  final Rx<VibeHotkeyConfig> _vibeHotkeyConfig = VibeHotkeyConfig.defaults.obs;
  final RxBool _vibeControlCenterExpanded = false.obs;
  final DateTime _vibeSessionStartedAt = DateTime.now();
  final ValueNotifier<Uint8List?> _vibeCachedCoverNotifier =
      ValueNotifier<Uint8List?>(null);
  final RxBool _vibeDiagnosticsOpen = false.obs;
  final RxBool _vibeDiagnosticsDevBenchmark = false.obs;
  final Rx<VibeP2pDiagnosticsSnapshot> _vibeDiagnosticsSnapshot =
      VibeP2pDiagnosticsSnapshot.empty.obs;
  final RxBool _vibeDiagnosticsRetrying = false.obs;
  final RxBool _vibeQosBannerVisible = false.obs;
  final RxBool _vibeQosBannerDismissed = false.obs;
  final RxBool _vibeBackupRelayConfigured = false.obs;
  Timer? _vibeDiagnosticsTimer;
  Timer? _vibeBackupProbeRefreshTimer;
  bool _vibeAutoFallbackTriggeredForEpisode = false;
  final VibeP2pDiagnosticsBridge _vibeDiagnosticsBridge =
      const BindVibeP2pDiagnosticsBridge();
  final VibeBenchmarkRecorder _vibeBenchmarkRecorder = VibeBenchmarkRecorder();
  Worker? _vibeReconnectWorker;
  final RxBool _vibeInputEscaped = false.obs;
  final RxInt _vibeActivePortForwardCount = 0.obs;
  final RxBool _vibeDropHovering = false.obs;
  final VibeAutoHiDpiMatcher _autoHiDpiMatcher = VibeAutoHiDpiMatcher();
  VibePortForwardTunnelController? _vibePortForwardController;
  VibeCanvasDropController? _vibeCanvasDropController;
  bool _vibeHotkeyRecording = false;
  bool _vibeHardwareKeyRegistered = false;
  final Object _vibeMetalHoleToken = Object();
  final GlobalKey _vibeCanvasViewportKey = GlobalKey();
  final RxBool _vibeMetalHoleActive = false.obs;
  final RxBool _vibeIsSelectedTab = true.obs;
  bool _vibeMetalSyncScheduled = false;
  int _vibeLastMetalDisplay = -1;
  final _cursorOverImage = false.obs;
  late RxBool _showRemoteCursor;
  late RxBool _zoomCursor;
  late RxBool _remoteCursorMoved;
  late RxBool _keyboardEnabled;
  final _uniqueKey = UniqueKey();

  var _blockableOverlayState = BlockableOverlayState();
  StreamSubscription<bool>? _macOSMiddleBlockedSubscription;

  final FocusNode _rawKeyFocusNode = FocusNode(debugLabel: "rawkeyFocusNode");

  // Debounce timer for pointer lock center updates during window events.
  // Uses kDefaultPointerLockCenterThrottleMs from consts.dart for the duration.
  Timer? _pointerLockCenterDebounceTimer;

  // We need `_instanceIdOnEnterOrLeaveImage4Toolbar` together with `_onEnterOrLeaveImage4Toolbar`
  // to identify the toolbar instance and its callback function.
  int? _instanceIdOnEnterOrLeaveImage4Toolbar;
  Function(bool)? _onEnterOrLeaveImage4Toolbar;

  late FFI _ffi;
  Worker? _waylandKeyboardModeWorker;
  bool _waylandKeyboardModeNormalized = false;
  bool _waylandKeyboardModeNormalizing = false;

  SessionID get sessionId => _ffi.sessionId;

  _RemotePageState(String id) {
    _initStates(id);
  }

  void _initStates(String id) {
    _zoomCursor = PeerBoolOption.find(id, kOptionZoomCursor);
    _showRemoteCursor = ShowRemoteCursorState.find(id);
    _keyboardEnabled = KeyboardEnabledState.find(id);
    _remoteCursorMoved = RemoteCursorMovedState.find(id);
  }

  @override
  void initState() {
    super.initState();
    _ffi = FFI(widget.sessionId);
    _vibePipController = VibePipController.windowInstance;
    _vibePipController.addListener(_onVibePipControllerChanged);
    _vibePipModeWorker =
        ever<bool>(stateGlobal.vibePipMode, _syncVibePipPauseState);
    if (isMacOS) {
      stateGlobal.setVibeFullscreenAutoHideTopBar(
        VibeFullscreenAutoHideTopBarPreference.load(),
      );
      _vibeFullscreenWorker = ever<bool>(
        stateGlobal.fullscreen,
        (_) => _onVibeTopBarLayoutModeChanged(),
      );
      _vibeFullscreenAutoHideWorker = ever<bool>(
        stateGlobal.vibeFullscreenAutoHideTopBar,
        (_) => _onVibeTopBarLayoutModeChanged(),
      );
      // SchedulerBinding.instance.lifecycleState is null in the first connection in a new window.
      _macOSLifecycleState = SchedulerBinding.instance.lifecycleState;
      WidgetsBinding.instance.addObserver(this);
      _vibeIsSelectedTab.value = _isSelectedTab;
      _tabStateSubscription =
          widget.tabController?.state.listen(_onMacOSTabStateChanged);
      _vibeOrbState.value = VibeOrbState.load();
      _vibeHotkeyConfig.value = VibeHotkeyConfig.load();
      if (stateGlobal.vibePipMode.isTrue || _vibePipController.isActive) {
        _macOSInputPauseGate.pause(kVibePauseReasonPipMode);
      }
      HardwareKeyboard.instance.addHandler(_handleVibeHardwareKeyEvent);
      _vibeHardwareKeyRegistered = true;
    }
    Get.put<FFI>(_ffi, tag: widget.id);
    _ffi.imageModel.addCallbackOnFirstImage((String peerId) {
      _ffi.canvasModel.activateLocalCursor();
      showKBLayoutTypeChooserIfNeeded(
          _ffi.ffiModel.pi.platform, _ffi.dialogManager);
      _ffi.recordingModel
          .updateStatus(bind.sessionGetIsRecording(sessionId: _ffi.sessionId));
      // Seed shortcut action callbacks once the session is ready, so that
      // global keyboard shortcuts work even if the user never opens the
      // toolbar menu. The returned list is intentionally discarded — the
      // side effect of registering callbacks (inside toolbarControls) is
      // what we want here.
      if (mounted) {
        toolbarControls(context, widget.id, _ffi);
        registerSessionShortcutActions(_ffi,
            tabController: widget.tabController,
            toolbarState: widget.toolbarState);
        registerToolbarShortcuts(context, widget.id, _ffi);
        _registerVibeShortcutActions();
        if (_useVibeMacOSChrome &&
            !_macOSGrabAutoRepairAttempted &&
            VibeSystemShortcutPassthrough.load()) {
          _macOSGrabAutoRepairAttempted = true;
          unawaited(_ensureMacOSGrabInputSource());
        }
      }
    });
    _ffi.canvasModel.initializeEdgeScrollFallback(this);
    _ffi.start(
      widget.id,
      password: widget.password,
      loginMethod: widget.loginMethod,
      isSharedPassword: widget.isSharedPassword,
      switchUuid: widget.switchUuid,
      forceRelay: widget.forceRelay,
      tabWindowId: widget.tabWindowId,
      display: widget.display,
      displays: widget.displays,
      takeoverActiveSession: widget.takeoverActiveSession,
    );
    _registerVibeShortcutActions();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      if (!mounted || _ffi.ffiModel.isVibeAutoReconnectBlocked) return;
      _ffi.dialogManager.showLoading(
        translate('Connecting...'),
        onCancel: closeConnection,
        coverBytesListenable: _vibeCachedCoverNotifier,
      );
      unawaited(_loadCachedCoverForSession());
    });
    WakelockManager.enable(_uniqueKey);

    _ffi.ffiModel.updateEventListener(sessionId, widget.id);
    _ffi.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    if (_useVibeMacOSChrome) {
      _ffi.qualityMonitorModel.onQosDegraded = _onVibeQosDegraded;
      _ffi.qualityMonitorModel.addListener(_onVibeQualityMonitorChanged);
      _ffi.ffiModel.addListener(_onVibeFfiModelChanged);
      _ffi.canvasModel.addListener(_scheduleVibeMetalCanvasSync);
      _ffi.canvasModel.scrollHorizontal.addListener(_scheduleVibeMetalCanvasSync);
      _ffi.canvasModel.scrollVertical.addListener(_scheduleVibeMetalCanvasSync);
      _vibeBenchmarkRecorder.addListener(_syncVibeDiagnosticsPolling);
      _vibeReconnectWorker = ever(
        _ffi.ffiModel.vibeReconnectState,
        (reconnect) {
          if (reconnect.active && _vibeBenchmarkRecorder.isRecording) {
            _vibeBenchmarkRecorder.cancel();
          }
        },
      );
      if (_ffi.ffiModel.pi.isSet.value) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _onVibeFfiModelChanged();
        });
      }
    }
    _ffi.dialogManager.loadMobileActionsOverlayVisible();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Session option should be set after models.dart/FFI.start
      _showRemoteCursor.value = bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'show-remote-cursor');
      _zoomCursor.value = bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: kOptionZoomCursor);
    });
    DesktopMultiWindow.addListener(this);
    // if (!_isCustomCursorInited) {
    //   customCursorController.registerNeedUpdateCursorCallback(
    //       (String? lastKey, String? currentKey) async {
    //     if (_firstEnterImage.value) {
    //       _firstEnterImage.value = false;
    //       return true;
    //     }
    //     return lastKey == null || lastKey != currentKey;
    //   });
    //   _isCustomCursorInited = true;
    // }

    _blockableOverlayState.applyFfi(_ffi);
    _bindMacOSMiddleBlockedListener();
    // Call onSelected in post frame callback, since we cannot guarantee that the callback will not call setState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.tabController?.onSelected?.call(widget.id);
    });

    // Register callback to cancel debounce timer when relative mouse mode is disabled
    _ffi.inputModel.onRelativeMouseModeDisabled =
        _cancelPointerLockCenterDebounceTimer;

    _waylandKeyboardModeWorker = ever(_ffi.ffiModel.pi.isSet, (bool isSet) {
      if (isSet) {
        unawaited(_normalizeWaylandKeyboardModeIfNeeded());
      }
    });
    if (_ffi.ffiModel.pi.isSet.value) {
      unawaited(_normalizeWaylandKeyboardModeIfNeeded());
    }
  }

  Future<void> _normalizeWaylandKeyboardModeIfNeeded() async {
    if (!mounted ||
        _waylandKeyboardModeNormalized ||
        _waylandKeyboardModeNormalizing) {
      return;
    }
    _waylandKeyboardModeNormalizing = true;
    try {
      final pi = _ffi.ffiModel.pi;
      if (pi.platform != kPeerPlatformLinux || !pi.isWayland) return;
      final mapSupported = bind.sessionIsKeyboardModeSupported(
          sessionId: sessionId, mode: kKeyMapMode);
      if (!mapSupported) return;
      final current = await bind.sessionGetKeyboardMode(sessionId: sessionId);
      if (!mounted) return;
      if (current == kKeyMapMode) {
        _waylandKeyboardModeNormalized = true;
        return;
      }
      await bind.sessionSetKeyboardMode(
          sessionId: sessionId, value: kKeyMapMode);
      if (!mounted) return;
      await _ffi.inputModel.updateKeyboardMode();
      if (!mounted) return;
      _waylandKeyboardModeNormalized = true;
    } catch (e, st) {
      debugPrint('Failed to normalize Wayland keyboard mode: $e');
      debugPrintStack(stackTrace: st);
    } finally {
      _waylandKeyboardModeNormalizing = false;
    }
  }

  /// Cancel the pointer lock center debounce timer
  void _cancelPointerLockCenterDebounceTimer() {
    _pointerLockCenterDebounceTimer?.cancel();
    _pointerLockCenterDebounceTimer = null;
  }

  bool get _isSelectedTab {
    final controller = widget.tabController;
    if (controller == null) return true;
    final tabState = controller.state.value;
    final selected = tabState.selected;
    return selected >= 0 &&
        selected < tabState.tabs.length &&
        tabState.tabs[selected].key == widget.id;
  }

  // Every Windows requestFocus() must pass this, or a blocking dialog or an
  // inactive tab could hand remote input to this page.
  bool get _windowsCanFocusRemoteInput =>
      _isSelectedTab && _blockableOverlayState.middleBlocked.isFalse;

  bool get _isMacOSKeyboardContextActive {
    return stateGlobal.isFocused.value && !_isWindowBlur && _isSelectedTab;
  }

  bool get _useVibeMacOSChrome =>
      isMacOS && _ffi.connType == ConnType.defaultConn;

  void _onVibeFfiModelChanged() {
    if (!mounted || !_useVibeMacOSChrome) {
      return;
    }
    final ffiModel = _ffi.ffiModel;
    _autoHiDpiMatcher.syncPeerInfoEpoch(ffiModel.peerInfoEpoch);
    if (_autoHiDpiMatcher.attempted) {
      return;
    }
    final pi = ffiModel.pi;
    if (!pi.isSet.value) return;
    final enabled = VibeAutoMatchHiDpi.load();
    if (!enabled) return;

    final flutterView = View.maybeOf(context);
    final displaySize = flutterView?.display.size;
    final dpr = flutterView?.display.devicePixelRatio ??
        MediaQuery.maybeDevicePixelRatioOf(context) ??
        1.0;
    String? mainDisplayJson;
    if (displaySize == null || displaySize.isEmpty) {
      try {
        mainDisplayJson = bind.mainGetMainDisplay();
      } catch (_) {
        mainDisplayJson = null;
      }
    }
    final localLogical = resolveLocalLogicalResolution(
      displayPhysicalSize: displaySize,
      devicePixelRatio: dpr,
      mainDisplayJson: mainDisplayJson,
      isMacOSHost: isMacOS,
    );

    final target = _autoHiDpiMatcher.takeResolutionToApply(
      enabled: enabled,
      isMacOSHost: pi.platform == kPeerPlatformMacOS,
      canChangeResolution:
          ffiModel.keyboard && pi.currentDisplay != kAllDisplayValue,
      currentDisplay: pi.currentDisplay,
      displays: pi.displays,
      resolutions: pi.resolutions,
      localLogical: localLogical,
      platformAdditions: pi.platformAdditions,
      isVirtualDisplay: ffiModel.isVirtualDisplayResolution,
    );
    if (target != null) {
      unawaited(
        bind.sessionChangeResolution(
          sessionId: sessionId,
          display: pi.currentDisplay,
          width: target.width,
          height: target.height,
        ),
      );
    }
  }

  void _setMacOSInputPaused(String reason, bool paused) {
    if (!isMacOS) return;
    if (paused) {
      _macOSInputPauseGate.pause(reason);
      _syncMacOSKeyboardGrab();
    } else {
      final resumedAll = _macOSInputPauseGate.resume(reason);
      if (resumedAll && _isMacOSKeyboardContextActive) {
        _macOSLocalFocusLost = false;
        _syncMacOSKeyboardGrab(reassert: true, allowInactiveLifecycle: true);
      } else {
        _syncMacOSKeyboardGrab();
      }
    }
  }

  void _cancelMacOSFullScreenRecovery() {
    _macOSFullScreenRetryTimer?.cancel();
    _macOSFullScreenRetryTimer = null;
    _macOSFullScreenFocusRecovery.cancel();
  }

  void _registerVibeShortcutActions() {
    if (!_useVibeMacOSChrome) return;
    _ffi.shortcutModel.register(
      kShortcutActionToggleToolbar,
      _toggleVibeControlCenter,
    );
    _ffi.shortcutModel.register(
      kVibeShortcutActionToggleOrb,
      _toggleVibeControlCenter,
    );
    _ffi.shortcutModel.register(
      kVibeShortcutActionTogglePip,
      () => unawaited(_toggleVibePipMode()),
    );
    _ffi.shortcutModel.register(
      kVibeShortcutActionEscapeGrab,
      _triggerVibeEscapeGrab,
    );
    _ffi.shortcutModel.register(
      kVibeShortcutActionOpenFileTransfer,
      () => unawaited(_openVibeCompanionTool(isFileTransfer: true)),
    );
    _ffi.shortcutModel.register(
      kShortcutActionToggleQualityMonitor,
      () => unawaited(_toggleVibeHud()),
    );
  }

  VibePortForwardTunnelController _ensureVibePortForwardController() {
    final existing = _vibePortForwardController;
    if (existing != null && !existing.isDisposed) {
      return existing;
    }
    final created = VibePortForwardTunnelController(
      peerId: widget.id,
      forceRelay: widget.forceRelay ?? false,
      password: widget.password ?? '',
      isSharedPassword: widget.isSharedPassword ?? false,
      connTokenProvider: () {
        try {
          return bind.sessionGetConnToken(sessionId: _ffi.sessionId);
        } catch (_) {
          return null;
        }
      },
      loginMethodProvider: () {
        try {
          return bind.sessionGetCommonSync(
                sessionId: _ffi.sessionId,
                key: 'login_method',
                param: '',
              ) ??
              '';
        } catch (_) {
          return '';
        }
      },
      loginMethod: widget.loginMethod,
    );
    created.addListener(_onVibePortForwardChanged);
    _vibePortForwardController = created;
    return created;
  }

  void _onVibePortForwardChanged() {
    if (!mounted) return;
    _vibeActivePortForwardCount.value =
        _vibePortForwardController?.activeCount ?? 0;
  }

  VibeCanvasDropController _ensureVibeCanvasDropController() {
    final existing = _vibeCanvasDropController;
    if (existing != null && !existing.isDisposed) {
      return existing;
    }
    final created = VibeCanvasDropController(
      peerId: widget.id,
      forceRelay: widget.forceRelay ?? false,
      password: widget.password ?? '',
      isSharedPassword: widget.isSharedPassword ?? false,
      connTokenProvider: () {
        try {
          return bind.sessionGetConnToken(sessionId: _ffi.sessionId);
        } catch (_) {
          return null;
        }
      },
      loginMethodProvider: () {
        try {
          return bind.sessionGetCommonSync(
                sessionId: _ffi.sessionId,
                key: 'login_method',
                param: '',
              ) ??
              '';
        } catch (_) {
          return '';
        }
      },
      loginMethod: widget.loginMethod,
      remoteIsWindowsHint: _ffi.ffiModel.isPeerWindows,
      onBatchCompleted: (uploadedCount, targetSubdir) {
        if (!mounted) return;
        showToast(
          VibeL10n.current.canvasDropCompletedTitle(uploadedCount, targetSubdir),
          tone: VibeToastTone.success,
        );
      },
      onErrorToast: (message) {
        if (!mounted) return;
        showToast(message, tone: VibeToastTone.error);
      },
    );
    _vibeCanvasDropController = created;
    if (mounted) {
      setState(() {});
    }
    return created;
  }

  String _resolveVibeDropTargetSubdir() {
    final existing = _vibeCanvasDropController;
    if (existing != null) return existing.targetSubdir;
    try {
      return sanitizeVibeDropTargetSubdir(
        bind.getLocalFlutterOption(k: kOptionVibeDropTargetSubdir),
      );
    } catch (_) {
      return kVibeDefaultDropTargetSubdir;
    }
  }

  void _handleVibeCanvasDrop(DropDoneDetails details) {
    _vibeDropHovering.value = false;
    if (!mounted ||
        !_useVibeMacOSChrome ||
        !_isSelectedTab ||
        stateGlobal.vibePipMode.isTrue) {
      return;
    }
    if (_ffi.ffiModel.pi.isSet.isFalse) {
      showToast(
        VibeL10n.current.canvasDropNotReadyBlocked,
        tone: VibeToastTone.warning,
      );
      return;
    }
    if (_ffi.ffiModel.viewOnly) {
      showToast(
        VibeL10n.current.canvasDropViewOnlyBlocked,
        tone: VibeToastTone.warning,
      );
      return;
    }
    if (_ffi.ffiModel.permissions['file'] == false) {
      showToast(
        VibeL10n.current.canvasDropPermissionBlocked,
        tone: VibeToastTone.warning,
      );
      return;
    }
    final paths = details.files
        .map((file) => file.path)
        .where((p) => p.trim().isNotEmpty)
        .toList(growable: false);
    if (paths.isEmpty) return;
    final controller = _ensureVibeCanvasDropController();
    unawaited(controller.enqueueLocalPaths(paths));
  }

  Future<void> _openVibePortForwardPopover() async {
    if (!mounted || !_useVibeMacOSChrome) return;
    final controller = _ensureVibePortForwardController();
    await showVibePortForwardPopover(
      context: context,
      controller: controller,
      onPauseGrabChanged: (paused) =>
          _setMacOSInputPaused(kVibePauseReasonPortForward, paused),
      onOpenStandaloneWindow: () =>
          unawaited(_openVibeCompanionTool(isTcpTunneling: true)),
    );
  }

  Future<void> _openVibeCompanionTool({
    bool isFileTransfer = false,
    bool isTerminal = false,
    bool isTcpTunneling = false,
  }) async {
    if (!mounted || !_useVibeMacOSChrome) return;
    if (_vibeControlCenterExpanded.value) {
      _setVibeControlCenterExpanded(false);
    }
    try {
      final connToken = bind.sessionGetConnToken(sessionId: _ffi.sessionId);
      final sessionLoginMethod = bind.sessionGetCommonSync(
        sessionId: _ffi.sessionId,
        key: 'login_method',
        param: '',
      );
      final resolvedLoginMethod =
          (sessionLoginMethod != null && sessionLoginMethod.isNotEmpty)
              ? sessionLoginMethod
              : widget.loginMethod;
      await connect(
        context,
        widget.id,
        isFileTransfer: isFileTransfer,
        isTerminal: isTerminal,
        isTcpTunneling: isTcpTunneling,
        forceRelay: widget.forceRelay ?? false,
        connToken: connToken,
        loginMethod: resolvedLoginMethod,
      );
    } catch (e) {
      debugPrint('Failed to launch VibeRemote companion tool: $e');
    }
  }

  Future<void> _toggleVibeHud() async {
    if (!mounted || !_useVibeMacOSChrome) return;
    try {
      await bind.sessionToggleOption(
        sessionId: _ffi.sessionId,
        value: 'show-quality-monitor',
      );
      await _ffi.qualityMonitorModel.checkShowQualityMonitor(_ffi.sessionId);
    } catch (e) {
      debugPrint('Failed to toggle VibeRemote HUD: $e');
    }
  }

  void _triggerVibeEscapeGrab() {
    if (!mounted || !_useVibeMacOSChrome) return;
    _vibeInputEscaped.value = true;
    _cancelMacOSFullScreenRecovery();
    _macOSLocalFocusLost = true;
    _setMacOSInputPaused(kVibePauseReasonEscape, true);
    _rawKeyFocusNode.unfocus();
    if (stateGlobal.fullscreen.isTrue) {
      stateGlobal.setFullscreen(false);
    }
    showToast(VibeL10n.current.remoteEscapeGrabToast);
  }

  void _resumeVibeEscapedInput() {
    if (!mounted || !isMacOS) return;
    if (_macOSInputPauseGate.contains(kVibePauseReasonEscape)) {
      _vibeInputEscaped.value = false;
      _setMacOSInputPaused(kVibePauseReasonEscape, false);
    }
  }

  void _onVibePipControllerChanged() {
    if (!mounted) return;
    final active =
        _vibePipController.isActive || stateGlobal.vibePipMode.isTrue;
    if (active != _macOSInputPauseGate.contains(kVibePauseReasonPipMode)) {
      _syncVibePipPauseState(active);
    }
    _scheduleVibeMetalCanvasSync();
  }

  void _syncVibePipPauseState(bool active) {
    if (!mounted) return;
    if (active) {
      if (_vibeControlCenterExpanded.value) {
        _vibeControlCenterExpanded.value = false;
        _macOSInputPauseGate.resume(kVibePauseReasonControlCenter);
      }
      if (_vibeDiagnosticsOpen.value) {
        _setVibeDiagnosticsOpen(false);
      }
      _setMacOSInputPaused(kVibePauseReasonPipMode, true);
    } else {
      _setMacOSInputPaused(kVibePauseReasonPipMode, false);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _ffi.canvasModel.updateViewStyle();
      }
    });
  }

  double? _currentDisplayAspectRatio() {
    final pi = _ffi.ffiModel.pi;
    final idx = pi.currentDisplay;
    if (idx >= 0 && idx < pi.displays.length) {
      final d = pi.displays[idx];
      if (d.width > 0 && d.height > 0) {
        return d.width / d.height;
      }
    }
    return null;
  }

  Future<void> _toggleVibePipMode() async {
    if (!mounted ||
        !_useVibeMacOSChrome ||
        _vibeHotkeyRecording ||
        _vibePipController.isTransitioning) {
      return;
    }
    _refreshVibeHotkeyConfig();
    if (_vibeControlCenterExpanded.value) {
      _setVibeControlCenterExpanded(false);
    }
    await _vibePipController.toggle(aspectRatio: _currentDisplayAspectRatio());
  }

  void _setVibeControlCenterExpanded(bool expanded) {
    if (expanded) {
      _refreshVibeHotkeyConfig();
      if (_vibeDiagnosticsOpen.value) {
        _setVibeDiagnosticsOpen(false);
      }
      unawaited(_refreshVibeDiagnosticsSnapshot());
    }
    if (_vibeControlCenterExpanded.value == expanded) return;
    _vibeControlCenterExpanded.value = expanded;
    if (expanded && _vibeOrbState.value.hidden) {
      final nextOrb = _vibeOrbState.value.copyWith(hidden: false);
      _vibeOrbState.value = nextOrb;
      unawaited(VibeOrbState.save(nextOrb));
    }
    _setMacOSInputPaused(kVibePauseReasonControlCenter, expanded);
  }

  void _syncVibeDiagnosticsPolling() {
    if (!mounted) return;
    final shouldPoll =
        _vibeDiagnosticsOpen.value || _vibeBenchmarkRecorder.isRecording;
    if (shouldPoll) {
      _vibeDiagnosticsTimer ??= Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_refreshVibeDiagnosticsSnapshot()),
      );
    } else {
      _vibeDiagnosticsTimer?.cancel();
      _vibeDiagnosticsTimer = null;
    }
  }

  void _setVibeDiagnosticsOpen(bool open, {bool optionKeyPressed = false}) {
    if (open && _vibeControlCenterExpanded.value) {
      _setVibeControlCenterExpanded(false);
    }
    if (_vibeDiagnosticsOpen.value == open) return;
    _vibeDiagnosticsDevBenchmark.value = open
        ? shouldShowVibeDeveloperBenchmark(optionKeyPressed: optionKeyPressed)
        : false;
    _vibeDiagnosticsOpen.value = open;
    _setMacOSInputPaused(kVibePauseReasonDiagnostics, open);
    _vibeBackupProbeRefreshTimer?.cancel();
    _vibeBackupProbeRefreshTimer = null;
    if (open) {
      unawaited(_triggerVibeBackupRelayProbe(force: false));
      unawaited(_refreshVibeDiagnosticsSnapshot());
      _vibeBackupProbeRefreshTimer = Timer(
        const Duration(milliseconds: 350),
        () => unawaited(_refreshVibeDiagnosticsSnapshot()),
      );
    }
    _syncVibeDiagnosticsPolling();
  }

  Future<void> _triggerVibeBackupRelayProbe({bool force = false}) async {
    if (!mounted) return;
    try {
      await _vibeDiagnosticsBridge.triggerBackupRelayProbe(force: force);
    } catch (e) {
      debugPrint('Failed to trigger backup relay probe: $e');
    }
  }

  bool? _isVibeCurrentlyDirectRoute() => resolveIsDirectRoute(
        transportLabel:
            _ffi.qualityMonitorModel.hudTransportLabel(VibeL10n.current),
        currentlyDirect: _ffi.ffiModel.direct,
      );

  Future<void> _refreshVibeDiagnosticsSnapshot() async {
    if (!mounted) return;
    try {
      final raw = await _vibeDiagnosticsBridge.fetchSnapshotJson(widget.id);
      if (!mounted) return;
      final parsed = VibeP2pDiagnosticsSnapshot.tryParseJson(raw);
      if (parsed != null) {
        _vibeDiagnosticsSnapshot.value = parsed;
        _vibeBackupRelayConfigured.value = parsed.backupRelayConfigured;
      }
    } catch (e) {
      debugPrint('Failed to fetch P2P diagnostics snapshot: $e');
    }
  }

  Future<void> _handleVibeManualRetryP2p() async {
    if (!mounted || _vibeDiagnosticsRetrying.value) return;
    _vibeDiagnosticsRetrying.value = true;
    try {
      await _vibeDiagnosticsBridge.triggerManualRetry(widget.id);
      if (mounted) {
        showToast(VibeL10n.current.p2pDiagRetryTriggeredToast);
      }
      await _refreshVibeDiagnosticsSnapshot();
    } catch (e) {
      debugPrint('Failed to trigger manual P2P retry: $e');
    } finally {
      if (mounted) {
        _vibeDiagnosticsRetrying.value = false;
      }
    }
  }

  Future<void> _handleVibeToggleTempForceRelay(bool enabled) async {
    if (!mounted) return;
    if (_vibeDiagnosticsSnapshot.value.policyRelay ||
        widget.forceRelay == true) {
      return;
    }
    try {
      await applyVibeTempForceRelayToggle(
        bridge: _vibeDiagnosticsBridge,
        peerId: widget.id,
        sessionId: _ffi.sessionId,
        enabled: enabled,
        currentlyDirect: _isVibeCurrentlyDirectRoute(),
      );
      if (!mounted) return;
      _vibeDiagnosticsSnapshot.value = _vibeDiagnosticsSnapshot.value.copyWith(
        tempForceRelay: enabled,
      );
      if (enabled) {
        _vibeQosBannerVisible.value = false;
      }
      showToast(
        enabled
            ? VibeL10n.current.p2pDiagTempForceRelayEnabledToast
            : VibeL10n.current.p2pDiagTempForceRelayDisabledToast,
      );
      await _refreshVibeDiagnosticsSnapshot();
    } catch (e) {
      debugPrint('Failed to toggle temporary force relay: $e');
    }
  }

  Future<void> _switchToRelayFromQos({bool automatic = false}) async {
    if (!mounted) return;
    try {
      final snap = _vibeDiagnosticsSnapshot.value;
      final backupConfigured =
          _vibeBackupRelayConfigured.value || snap.backupRelayConfigured;
      final alreadyOnBackup =
          snap.activeRelayMode.trim().toLowerCase() == 'backup' ||
              _ffi.qualityMonitorModel.activeRelayMode.trim().toLowerCase() ==
                  'backup';
      await applyVibeTempForceRelayToggle(
        bridge: _vibeDiagnosticsBridge,
        peerId: widget.id,
        sessionId: _ffi.sessionId,
        enabled: true,
        currentlyDirect: _isVibeCurrentlyDirectRoute(),
        forceReconnect: backupConfigured && !alreadyOnBackup,
      );
      if (!mounted) return;
      _vibeQosBannerVisible.value = false;
      _vibeDiagnosticsSnapshot.value = _vibeDiagnosticsSnapshot.value.copyWith(
        tempForceRelay: true,
      );
      showToast(
        automatic
            ? VibeL10n.current.p2pQosAutoSwitchedBackupToast
            : VibeL10n.current.p2pDiagTempForceRelayEnabledToast,
        tone: automatic ? VibeToastTone.warning : VibeToastTone.neutral,
      );
      await _refreshVibeDiagnosticsSnapshot();
    } catch (e) {
      debugPrint('Failed to switch to relay from QoS alert: $e');
    }
  }

  void _handleVibeStartBenchmark() {
    _vibeBenchmarkRecorder.start(
      qualityMonitorModel: _ffi.qualityMonitorModel,
      snapshotProvider: () => _vibeDiagnosticsSnapshot.value,
      transportLabelProvider: () =>
          _ffi.qualityMonitorModel.hudTransportLabel(VibeL10n.current),
    );
  }

  void _onVibeQualityMonitorChanged() {
    if (!mounted) return;
    if (!_ffi.qualityMonitorModel.qosDegraded ||
        _isVibeCurrentlyDirectRoute() != true) {
      _vibeQosBannerVisible.value = false;
      _vibeQosBannerDismissed.value = false;
      _vibeAutoFallbackTriggeredForEpisode = false;
    }
  }

  void _onVibeQosDegraded(String? reason) {
    if (!mounted || !_useVibeMacOSChrome) return;
    if (_isVibeCurrentlyDirectRoute() != true) return;
    _vibeQosBannerDismissed.value = false;
    _vibeQosBannerVisible.value = true;
    unawaited(_handleVibeQosDegradedProtection());
  }

  Future<void> _handleVibeQosDegradedProtection() async {
    final backupConfigured =
        await _vibeDiagnosticsBridge.hasBackupRelayConfigured();
    if (!mounted) return;
    _vibeBackupRelayConfigured.value = backupConfigured;
    final autoRelay = _vibeDiagnosticsBridge.isAutoRelayOnQosEnabled();
    if (!backupConfigured ||
        !autoRelay ||
        _vibeAutoFallbackTriggeredForEpisode ||
        _isVibeCurrentlyDirectRoute() != true) {
      return;
    }
    await _refreshVibeDiagnosticsSnapshot();
    if (!mounted) return;
    final snapshot = _vibeDiagnosticsSnapshot.value;
    if (snapshot.qosSwitchCooldownMs > 0 ||
        _vibeAutoFallbackTriggeredForEpisode ||
        _isVibeCurrentlyDirectRoute() != true) {
      return;
    }
    _vibeAutoFallbackTriggeredForEpisode = true;
    await _switchToRelayFromQos(automatic: true);
  }

  void _updateVibeOrbState(VibeOrbState next) {
    if (_vibeOrbState.value == next) return;
    _vibeOrbState.value = next;
    unawaited(VibeOrbState.save(next));
  }

  void _toggleVibeControlCenter() {
    if (!mounted) return;
    final nextExpanded = resolveVibeControlCenterToggleTarget(
      currentExpanded: _vibeControlCenterExpanded.value,
      useVibeMacOSChrome: _useVibeMacOSChrome,
      hotkeyRecording: _vibeHotkeyRecording,
      pipActive: _vibePipController.isActive || stateGlobal.vibePipMode.isTrue,
    );
    if (nextExpanded == null) return;
    _setVibeControlCenterExpanded(nextExpanded);
  }

  void _recallVibeOrb() {
    if (!_useVibeMacOSChrome) return;
    if (_vibeOrbState.value.hidden) {
      _updateVibeOrbState(_vibeOrbState.value.copyWith(hidden: false));
    }
  }

  void _refreshVibeHotkeyConfig() {
    if (!isMacOS || !mounted) return;
    final latest = VibeHotkeyConfig.load();
    if (latest != _vibeHotkeyConfig.value) {
      _vibeHotkeyConfig.value = latest;
    }
  }

  void _updateVibeHotkeyConfig(VibeHotkeyConfig next) {
    if (next.validate() != null) return;
    _vibeHotkeyConfig.value = next;
    unawaited(VibeHotkeyConfig.save(next));
  }

  void _setVibeHotkeyRecording(bool recording) {
    _vibeHotkeyRecording = recording;
    _setMacOSInputPaused(kVibePauseReasonHotkeyEditor, recording);
  }

  bool _handleVibeHardwareKeyEvent(KeyEvent event) {
    if (!mounted || !_useVibeMacOSChrome) return false;
    if (_vibeHotkeyRecording) return false;
    if (!_isSelectedTab) return false;
    // Yield to Rust `src/keyboard/shortcuts.rs` whenever active macOS input
    // routes keystrokes through Rust (`rdev::grab` on Input source 1, or
    // `sessionHandleFlutterKeyEvent` on non-view-only Input source 2) so a
    // chord never double-triggers both Rust and Flutter handlers.
    if (VibeHotkeyConfig.shouldYieldToRust(
      macOSInputActive: _macOSInputActive,
      isInputSourceFlutter: isInputSourceFlutter,
      isViewOnly: _ffi.ffiModel.viewOnly,
    )) {
      return false;
    }
    if (_isWindowBlur && !_vibePipController.isActive) return false;
    if (event is! KeyDownEvent) return false;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_vibeDiagnosticsOpen.value) {
        _setVibeDiagnosticsOpen(false);
        return true;
      }
      if (_vibeControlCenterExpanded.value) {
        _setVibeControlCenterExpanded(false);
        return true;
      }
    }

    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext != null &&
        (focusContext.widget is EditableText ||
            focusContext.findAncestorWidgetOfExactType<EditableText>() !=
                null)) {
      return false;
    }

    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    final matched = _vibeHotkeyConfig.value.matchEvent(
      event,
      pressedKeys: pressed,
      allowToggleOrb: !_vibePipController.isActive,
      allowEscapeGrab: _macOSInputActive || stateGlobal.fullscreen.isTrue,
      allowSwitchDisplay: true,
    );
    if (matched == null) return false;

    switch (matched) {
      case VibeHotkeyAction.escapeGrab:
        _triggerVibeEscapeGrab();
        return true;
      case VibeHotkeyAction.toggleOrb:
        _toggleVibeControlCenter();
        return true;
      case VibeHotkeyAction.togglePip:
        unawaited(_toggleVibePipMode());
        return true;
      case VibeHotkeyAction.switchDisplayPrev:
        _ffi.shortcutModel.onTriggered(kShortcutActionSwitchDisplayPrev);
        return true;
      case VibeHotkeyAction.switchDisplayNext:
        _ffi.shortcutModel.onTriggered(kShortcutActionSwitchDisplayNext);
        return true;
      case VibeHotkeyAction.openFileTransfer:
        unawaited(_openVibeCompanionTool(isFileTransfer: true));
        return true;
      case VibeHotkeyAction.toggleHud:
        unawaited(_toggleVibeHud());
        return true;
    }
  }

  void _onMacOSTabStateChanged(DesktopTabState _) {
    final selected = _isSelectedTab;
    if (_vibeIsSelectedTab.value != selected) {
      _vibeIsSelectedTab.value = selected;
    }
    if (!selected) {
      _syncVibeMetalCanvasNow(forceHide: true);
      if (_vibeDropHovering.value) {
        _vibeDropHovering.value = false;
      }
      if (_vibeControlCenterExpanded.value) {
        _setVibeControlCenterExpanded(false);
      }
      if (_vibeDiagnosticsOpen.value) {
        _setVibeDiagnosticsOpen(false);
      }
      _cancelMacOSFullScreenRecovery();
      _syncMacOSKeyboardGrab();
      return;
    }
    // Tab listeners run synchronously. Defer the selected page so the previous
    // page releases first; a late leave from it can disable the new session.
    scheduleMicrotask(() {
      if (mounted) {
        _refreshVibeHotkeyConfig();
        _syncMacOSKeyboardGrab(reassert: true);
        _ffi.textureModel.refreshNativeMetalCanvasOption();
        unawaited(
          _ffi.textureModel.syncMetalCanvasShaderOptionsFromLocalConfig(),
        );
        _scheduleVibeMetalCanvasSync();
      }
    });
  }

  void _releaseMacOSRemoteInput() {
    _cancelMacOSFullScreenRecovery();
    _macOSExplicitFocusRequestPending = false;
    _macOSInputSuppressed = true;
    _macOSLocalFocusLost = true;
    _ffi.inputModel.enterOrLeave(false);
    _macOSInputActive = false;
    _rawKeyFocusNode.unfocus();
  }

  void _onMacOSFocusChange() {
    // requestFocus() notifies later; only a recorded explicit request may clear
    // the local-focus-loss latch.
    if (_rawKeyFocusNode.hasPrimaryFocus) {
      final explicitRequest = _macOSExplicitFocusRequestPending;
      _macOSExplicitFocusRequestPending = false;
      if (explicitRequest && _isMacOSKeyboardContextActive) {
        _macOSLocalFocusLost = false;
      }
      _syncMacOSKeyboardGrab(allowInactiveLifecycle: explicitRequest);
    } else {
      if (_macOSInputActive) {
        _ffi.inputModel.enterOrLeave(false);
        _macOSInputActive = false;
      }
      if (_isMacOSKeyboardContextActive) {
        _macOSLocalFocusLost = true;
      }
    }
  }

  Future<void> _ensureMacOSGrabInputSource() async {
    if (!mounted || !_useVibeMacOSChrome) return;
    var hasInputMonitoring = false;
    try {
      hasInputMonitoring = bind.mainIsCanInputMonitoring(prompt: false);
    } catch (_) {
      hasInputMonitoring = false;
    }
    try {
      stateGlobal.getInputSource(force: true);
    } catch (_) {}
    if (!hasInputMonitoring || !isInputSourceFlutter) return;
    try {
      await bind.mainSetInputSource(
        sessionId: _ffi.sessionId,
        value: kVibeInputSourceGrab,
      );
      stateGlobal.getInputSource(force: true);
    } catch (e) {
      debugPrint('Failed to switch to $kVibeInputSourceGrab: $e');
      return;
    }
    if (!mounted) return;
    _syncMacOSKeyboardGrab(forceSyncNative: true);
  }

  void _bindMacOSMiddleBlockedListener() {
    if (!isMacOS) return;
    _macOSMiddleBlockedSubscription?.cancel();
    _macOSMiddleBlockedSubscription =
        _blockableOverlayState.middleBlocked.listen((blocked) {
      if (!mounted || blocked) return;
      if (!_macOSInputSuppressed &&
          !_macOSInputPauseGate.isPaused &&
          _isMacOSKeyboardContextActive &&
          _cursorOverImage.value) {
        _macOSLocalFocusLost = false;
        _syncMacOSKeyboardGrab(
          reassert: true,
          allowInactiveLifecycle: true,
        );
      }
    });
  }

  // 1. Sync the keyboard grab state with the current context.
  // 2. Call enterOrLeave() to update the input state in the FFI layer.
  // 3. Request or unfocus the raw key focus node based on the current context.
  // Flutter focus and native input are separate; native input activates only
  // after the FocusNode has primary focus.
  void _syncMacOSKeyboardGrab({
    bool reassert = false,
    bool allowInactiveLifecycle = false,
    bool forceSyncNative = false,
  }) {
    if (!isMacOS) return;
    // A secondary engine may stay hidden while its window is visible, so
    // explicit pointer/fullscreen recovery must bypass the global lifecycle.
    final lifecycleAllowsInput = allowInactiveLifecycle ||
        _macOSLifecycleState == null ||
        _macOSLifecycleState == AppLifecycleState.resumed;
    // Input stays pointer-gated except for focused fullscreen recovery, which
    // compensates when macOS omits PointerEnter during a Space switch.
    final shouldFocus = lifecycleAllowsInput &&
        _isMacOSKeyboardContextActive &&
        !_macOSInputSuppressed &&
        !_macOSInputPauseGate.isPaused &&
        _blockableOverlayState.middleBlocked.isFalse &&
        _cursorOverImage.value &&
        !_macOSLocalFocusLost;
    final hasFocus = _rawKeyFocusNode.hasPrimaryFocus;
    final shouldActivateInput = shouldFocus && hasFocus;

    if (forceSyncNative ||
        shouldActivateInput != _macOSInputActive ||
        (shouldActivateInput && reassert)) {
      _ffi.inputModel.enterOrLeave(shouldActivateInput);
    }
    _macOSInputActive = shouldActivateInput;

    if (!shouldFocus) {
      _macOSExplicitFocusRequestPending = false;
      if (hasFocus) _rawKeyFocusNode.unfocus();
    } else if (!hasFocus) {
      _macOSExplicitFocusRequestPending = allowInactiveLifecycle;
      _rawKeyFocusNode.requestFocus();
    } else {
      _macOSExplicitFocusRequestPending = false;
    }
  }

  void _restoreMacOSKeyboardAfterFullScreen({
    required int generation,
    bool allowHiddenLifecycle = false,
  }) {
    if (!_macOSFullScreenFocusRecovery.isCurrent(generation)) {
      return;
    }
    if (_macOSInputPauseGate.isPaused ||
        _blockableOverlayState.middleBlocked.isTrue ||
        !_isSelectedTab) {
      _cancelMacOSFullScreenRecovery();
      return;
    }

    // Fullscreen Space transitions on macOS can deliver post-frame callbacks
    // before onWindowFocus / AppLifecycleState.resumed settle. Retry with a
    // strict bound instead of dropping recovery on frame 1.
    final hiddenBlocked =
        !allowHiddenLifecycle && _macOSLifecycleState == AppLifecycleState.hidden;
    final focusSettling = _isWindowBlur || !stateGlobal.isFocused.value;
    if (hiddenBlocked || focusSettling) {
      if (_macOSFullScreenFocusRecovery.retry(generation)) {
        _macOSFullScreenRetryTimer?.cancel();
        _macOSFullScreenRetryTimer = Timer(
          const Duration(milliseconds: 90),
          () {
            if (!mounted) return;
            _scheduleMacOSKeyboardAfterFullScreen(
              generation: generation,
              allowHiddenLifecycle: allowHiddenLifecycle,
            );
          },
        );
      }
      return;
    }

    final contextActive =
        stateGlobal.isFocused.value && !_isWindowBlur && _isSelectedTab;
    // macOS can focus a fullscreen Space without sending PointerEnter. Native
    // window focus is authoritative here; a later blur cancels this generation
    // before an off-screen window can restore input.
    final shouldInferPointerInside = !_cursorOverImage.value &&
        allowHiddenLifecycle &&
        stateGlobal.fullscreen.isTrue &&
        contextActive;
    final canRestore = contextActive &&
        _blockableOverlayState.middleBlocked.isFalse &&
        (_cursorOverImage.value || shouldInferPointerInside);
    if (!_macOSFullScreenFocusRecovery.consume(generation)) return;
    _macOSFullScreenRetryTimer?.cancel();
    _macOSFullScreenRetryTimer = null;
    if (!canRestore) {
      // Consuming recovery here requires a later pointer/window/tab event.
      return;
    }
    if (shouldInferPointerInside) {
      _cursorOverImage.value = true;
    }
    _macOSLocalFocusLost = false;
    stateGlobal.getInputSource(force: true);
    _syncMacOSKeyboardGrab(reassert: true, allowInactiveLifecycle: true);
  }

  void _scheduleMacOSKeyboardAfterFullScreen({
    required int generation,
    bool allowHiddenLifecycle = false,
  }) {
    // Fullscreen can deliver FocusNode loss after its callback; wait for frame
    // completion and then advance one event-loop turn before restoring.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Timer.run(() {
        if (mounted) {
          _restoreMacOSKeyboardAfterFullScreen(
            generation: generation,
            allowHiddenLifecycle: allowHiddenLifecycle,
          );
        }
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _queueMacOSKeyboardAfterFullScreen({
    bool allowHiddenLifecycle = false,
  }) {
    _macOSFullScreenRetryTimer?.cancel();
    _macOSFullScreenRetryTimer = null;
    final generation = _macOSFullScreenFocusRecovery.queue();
    if (_macOSLifecycleState == AppLifecycleState.paused ||
        _macOSLifecycleState == AppLifecycleState.detached) {
      _cancelMacOSFullScreenRecovery();
      return;
    }
    _scheduleMacOSKeyboardAfterFullScreen(
      generation: generation,
      allowHiddenLifecycle: allowHiddenLifecycle,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (!isMacOS || _macOSLifecycleState == state) return;
    _macOSLifecycleState = state;
    if (state == AppLifecycleState.resumed) {
      _syncMacOSKeyboardGrab(reassert: true);
    } else if (_macOSInputActive) {
      _ffi.inputModel.enterOrLeave(false);
      _macOSInputActive = false;
    }

    final generation = _macOSFullScreenFocusRecovery.pendingGeneration;
    if (generation == null) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.resumed) {
      _scheduleMacOSKeyboardAfterFullScreen(generation: generation);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _cancelMacOSFullScreenRecovery();
    }
  }

  @override
  void onWindowBlur() {
    super.onWindowBlur();
    // On windows, we use `focus` way to handle keyboard better.
    // Now on Linux, there's some rdev issues which will break the input.
    // We disable the `focus` way for Linux temporarily.
    if (isWindows || isMacOS) {
      _isWindowBlur = true;
    }
    if (isMacOS) {
      _cancelMacOSFullScreenRecovery();
      if (_macOSInputPauseGate.contains(kVibePauseReasonEscape)) {
        _vibeInputEscaped.value = false;
        _macOSInputPauseGate.resume(kVibePauseReasonEscape);
      }
      // A blur or Space switch may not emit PointerExit, so cursor state alone
      // cannot prevent the old remote surface from reclaiming the keyboard.
      _macOSLocalFocusLost = true;
    }
    if (isWindows) {
      // unfocus the primary-focus when the whole window is lost focus,
      // and let OS to handle events instead.
      _rawKeyFocusNode.unfocus();
    }
    stateGlobal.isFocused.value = false;
    _syncMacOSKeyboardGrab();

    // When window loses focus, temporarily release relative mouse mode constraints
    // to allow user to interact with other applications normally.
    // The cursor will be re-hidden and re-centered when window regains focus.
    if (_ffi.inputModel.relativeMouseMode.value) {
      _ffi.inputModel.onWindowBlur();
    }
  }

  @override
  void onWindowFocus() {
    super.onWindowFocus();
    // See [onWindowBlur].
    if (isWindows || isMacOS) {
      _isWindowBlur = false;
    }
    if (isMacOS) {
      stateGlobal.getInputSource(force: true);
      _refreshVibeHotkeyConfig();
      if (_useVibeMacOSChrome && _isSelectedTab) {
        _ffi.textureModel.refreshNativeMetalCanvasOption();
        unawaited(
          _ffi.textureModel.syncMetalCanvasShaderOptionsFromLocalConfig(),
        );
        _scheduleVibeMetalCanvasSync();
      }
    }
    stateGlobal.isFocused.value = true;
    if (!isWeb && _isSelectedTab) {
      bind.setCurSessionId(sessionId: _ffi.sessionId);
    }

    // Normal macOS windows wait for PointerEnter or PointerDown. A focused
    // fullscreen Space queues delayed recovery; if this window blurs again, the
    // pending recovery is cancelled before native input can reactivate.
    // Regression: switch directly between fullscreen remote Spaces without
    // moving or clicking; only the newly focused session may receive input.
    if (isMacOS &&
        stateGlobal.fullscreen.isTrue &&
        !_ffi.inputModel.relativeMouseMode.value) {
      // Native window focus is authoritative when a secondary engine retains a
      // stale hidden lifecycle state after its fullscreen Space becomes visible.
      _queueMacOSKeyboardAfterFullScreen(allowHiddenLifecycle: true);
    }

    // Refocus without PointerEnter: the cursor already hovers the image when
    // focus returns (Alt+Tab, taskbar), so enterView() never fires again.
    if (isWindows &&
        _cursorOverImage.value &&
        _windowsCanFocusRemoteInput &&
        !_rawKeyFocusNode.hasFocus) {
      _rawKeyFocusNode.requestFocus();
    }

    // Restore relative mouse mode constraints when window regains focus.
    if (_ffi.inputModel.relativeMouseMode.value) {
      if (isMacOS) {
        // Native relative mode retains pointer capture and does not emit
        // PointerEnter after window focus returns. Restore both latches unless
        // a local overlay still owns input.
        if (_blockableOverlayState.middleBlocked.isFalse) {
          _cursorOverImage.value = true;
          _macOSLocalFocusLost = false;
        }
      } else if (!isWindows || _windowsCanFocusRemoteInput) {
        _rawKeyFocusNode.requestFocus();
      }
      _ffi.inputModel.onWindowFocus();
    }
    _syncMacOSKeyboardGrab(reassert: true, allowInactiveLifecycle: true);
  }

  @override
  void onWindowRestore() {
    super.onWindowRestore();
    // On windows, we use `onWindowRestore` way to handle window restore from
    // a minimized state.
    if (isWindows) {
      _isWindowBlur = false;
    }
    WakelockManager.enable(_uniqueKey);
    // Update pointer lock center when window is restored
    _updatePointerLockCenterIfNeeded();
  }

  // When the window is unminimized, onWindowMaximize or onWindowRestore can be called when the old state was maximized or not.
  @override
  void onWindowMaximize() {
    super.onWindowMaximize();
    WakelockManager.enable(_uniqueKey);
    // Update pointer lock center when window is maximized
    _updatePointerLockCenterIfNeeded();
  }

  @override
  void onWindowResize() {
    super.onWindowResize();
    // Update pointer lock center when window is resized
    _updatePointerLockCenterIfNeeded();
    _scheduleVibeMetalCanvasSync();
  }

  @override
  void onWindowMove() {
    super.onWindowMove();
    // Update pointer lock center when window is moved
    _updatePointerLockCenterIfNeeded();
  }

  /// Update pointer lock center with debouncing to avoid excessive updates
  /// during rapid window move/resize events.
  void _updatePointerLockCenterIfNeeded() {
    if (!_ffi.inputModel.relativeMouseMode.value) return;

    // Cancel any pending update and schedule a new one (debounce pattern)
    _pointerLockCenterDebounceTimer?.cancel();
    _pointerLockCenterDebounceTimer = Timer(
      const Duration(milliseconds: kDefaultPointerLockCenterThrottleMs),
      () {
        if (!mounted) return;
        if (_ffi.inputModel.relativeMouseMode.value) {
          _ffi.inputModel.updatePointerLockCenter();
        }
      },
    );
  }

  @override
  void onWindowMinimize() {
    super.onWindowMinimize();
    WakelockManager.disable(_uniqueKey);
    if (isMacOS) {
      _cancelMacOSFullScreenRecovery();
      _isWindowBlur = true;
      _cursorOverImage.value = false;
      stateGlobal.isFocused.value = false;
      _syncMacOSKeyboardGrab();
    }
    // Release cursor constraints when minimized
    if (_ffi.inputModel.relativeMouseMode.value) {
      _ffi.inputModel.onWindowBlur();
    }
  }

  @override
  void onWindowEnterFullScreen() {
    super.onWindowEnterFullScreen();
    if (isMacOS) {
      stateGlobal.setFullscreen(true);
      _vibePipController.notifyFullScreenChanged(true);
      _queueMacOSKeyboardAfterFullScreen();
      _scheduleVibeMetalCanvasSync();
    }
  }

  @override
  void onWindowLeaveFullScreen() {
    super.onWindowLeaveFullScreen();
    if (isMacOS) {
      stateGlobal.setFullscreen(false);
      _vibePipController.notifyFullScreenChanged(false);
      if (!_vibePipController.isTransitioning &&
          !_vibePipController.isActive &&
          !_macOSInputPauseGate.contains(kVibePauseReasonEscape)) {
        _queueMacOSKeyboardAfterFullScreen();
      }
      _scheduleVibeMetalCanvasSync();
    }
  }

  @override
  Future<void> dispose() async {
    final closeSession = closeSessionOnDispose.remove(widget.id) ?? true;

    // https://github.com/flutter/flutter/issues/64935
    _vibeDiagnosticsTimer?.cancel();
    _vibeDiagnosticsTimer = null;
    _vibeBackupProbeRefreshTimer?.cancel();
    _vibeBackupProbeRefreshTimer = null;
    _vibeReconnectWorker?.dispose();
    _vibeReconnectWorker = null;
    _vibeBenchmarkRecorder.removeListener(_syncVibeDiagnosticsPolling);
    _vibeBenchmarkRecorder.dispose();
    _ffi.qualityMonitorModel.onQosDegraded = null;
    _ffi.qualityMonitorModel.removeListener(_onVibeQualityMonitorChanged);
    _ffi.ffiModel.removeListener(_onVibeFfiModelChanged);
    if (_useVibeMacOSChrome) {
      _ffi.canvasModel.removeListener(_scheduleVibeMetalCanvasSync);
      _ffi.canvasModel.scrollHorizontal
          .removeListener(_scheduleVibeMetalCanvasSync);
      _ffi.canvasModel.scrollVertical
          .removeListener(_scheduleVibeMetalCanvasSync);
      _vibeMetalHoleActive.value = false;
      vibeNativeMetalHoleCoordinator.setPageActive(_vibeMetalHoleToken, false);
    }
    final pfController = _vibePortForwardController;
    _vibePortForwardController = null;
    if (pfController != null) {
      pfController.removeListener(_onVibePortForwardChanged);
      pfController.dispose();
    }
    final dropController = _vibeCanvasDropController;
    _vibeCanvasDropController = null;
    dropController?.dispose();
    _vibePipModeWorker?.dispose();
    _vibePipModeWorker = null;
    _vibeFullscreenWorker?.dispose();
    _vibeFullscreenWorker = null;
    _vibeFullscreenAutoHideWorker?.dispose();
    _vibeFullscreenAutoHideWorker = null;
    _vibePipController.removeListener(_onVibePipControllerChanged);
    if (isMacOS) {
      _macOSMiddleBlockedSubscription?.cancel();
      _macOSMiddleBlockedSubscription = null;
      _cancelMacOSFullScreenRecovery();
      if (_vibeHardwareKeyRegistered) {
        HardwareKeyboard.instance.removeHandler(_handleVibeHardwareKeyEvent);
        _vibeHardwareKeyRegistered = false;
      }
      final hasOtherTabs = widget.tabController?.state.value.tabs
              .any((tab) => tab.key != widget.id) ??
          false;
      if (!hasOtherTabs &&
          (_vibePipController.isActive || stateGlobal.vibePipMode.isTrue)) {
        unawaited(_vibePipController.exit(
          restoreFullscreen: false,
          force: true,
        ));
      }
      _vibeInputEscaped.value = false;
      _macOSInputPauseGate.clear();
      // Tab moves release before transfer to avoid a late retained-session leave.
      if (closeSession) {
        _releaseMacOSRemoteInput();
      } else {
        _ffi.inputModel.waitLastFlingDone();
      }
      _tabStateSubscription?.cancel();
      WidgetsBinding.instance.removeObserver(this);
    }
    _vibeCachedCoverNotifier.dispose();
    super.dispose();
    debugPrint("REMOTE PAGE dispose session $sessionId ${widget.id}");

    // Defensive cleanup: ensure host system-key propagation is reset even if
    // MouseRegion.onExit never fired (e.g., tab closed while cursor inside).
    if (!isWeb) bind.hostStopSystemKeyPropagate(stopped: true);

    _pointerLockCenterDebounceTimer?.cancel();
    _pointerLockCenterDebounceTimer = null;
    _waylandKeyboardModeWorker?.dispose();
    // Clear callback reference to prevent memory leaks and stale references
    _ffi.inputModel.onRelativeMouseModeDisabled = null;
    // Relative mouse mode cleanup is centralized in FFI.close(closeSession: ...).
    _ffi.textureModel.onRemotePageDispose(closeSession);
    if (closeSession && !isMacOS) {
      // ensure we leave this session, this is a double check
      // enterOrLeave() is already called previously in _releaseMacOSRemoteInput() for macOS.
      _ffi.inputModel.enterOrLeave(false);
    }
    DesktopMultiWindow.removeListener(this);
    _ffi.dialogManager.hideMobileActionsOverlay();
    _ffi.imageModel.disposeImage();
    _ffi.cursorModel.disposeImages();
    _rawKeyFocusNode.dispose();
    if (closeSession) {
      clearWaylandKeyboardPromptSuppressedForConnection(sessionId.toString());
    }
    await _ffi.close(closeSession: closeSession);
    _timer?.cancel();
    _ffi.dialogManager.dismissAll();
    if (closeSession) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
          overlays: SystemUiOverlay.values);
    }
    WakelockManager.disable(_uniqueKey);
    await Get.delete<FFI>(tag: widget.id);
    removeSharedStates(widget.id);
  }

  Widget emptyOverlay() => BlockableOverlay(
        /// the Overlay key will be set with _blockableOverlayState in BlockableOverlay
        /// see override build() in [BlockableOverlay]
        state: _blockableOverlayState,
        underlying: Container(
          color: Colors.transparent,
        ),
      );

  bool get _showVibePipHeader => shouldShowVibePipHeader(
        isMacOSHost: isMacOS,
        connType: _ffi.connType,
        isPipMode: stateGlobal.vibePipMode.value,
      );

  bool get _showVibeDisplayTabBar => shouldShowVibeDisplayTabBar(
        isMacOSHost: isMacOS,
        connType: _ffi.connType,
        isPeerInfoSet: _ffi.ffiModel.pi.isSet.isTrue,
        isPipMode: stateGlobal.vibePipMode.value,
        isFullscreen: stateGlobal.fullscreen.value,
        autoHideInFullscreen: stateGlobal.vibeFullscreenAutoHideTopBar.value,
      );

  bool get _useFullscreenOverlayDisplayTabBar =>
      shouldUseFullscreenOverlayVibeDisplayTabBar(
        isMacOSHost: isMacOS,
        connType: _ffi.connType,
        isPeerInfoSet: _ffi.ffiModel.pi.isSet.isTrue,
        isPipMode: stateGlobal.vibePipMode.value,
        isFullscreen: stateGlobal.fullscreen.value,
        autoHideInFullscreen: stateGlobal.vibeFullscreenAutoHideTopBar.value,
      );

  void _onVibeTopBarLayoutModeChanged() {
    if (!mounted) return;
    unawaited(_ffi.canvasModel.updateViewStyle());
    _scheduleVibeMetalCanvasSync();
  }

  bool _computeNativeMetalHoleActive(int curDisplay) {
    if (!_useVibeMacOSChrome) {
      return false;
    }
    final isGpu = curDisplay >= 0
        ? _ffi.textureModel.getIsGpuTexture(curDisplay).value
        : false;
    final metalHandle = curDisplay >= 0
        ? _ffi.textureModel.getMetalCanvasOutputPtr(curDisplay).value
        : 0;
    return shouldUseVibeNativeMetalCanvas(
      isMacOSHost: isMacOS,
      isRemoteDesktopWindow: _useVibeMacOSChrome,
      optionEnabled: _ffi.textureModel.nativeMetalCanvasOptionEnabled.value,
      gpuTextureSupported: _ffi.textureModel.isGpuTextureSupported,
      currentDisplay: curDisplay,
      isGpuTextureActive: isGpu,
      hasReadyMetalHandle: metalHandle != 0,
      isSelectedTab: _vibeIsSelectedTab.value,
      isPeerInfoSet: _ffi.ffiModel.pi.isSet.value,
      isWaitingForFirstImage: _ffi.ffiModel.waitForFirstImage.value,
      isDisconnectOverlayActive: _ffi.ffiModel.vibeReconnectState.value.active,
    );
  }

  void _scheduleVibeMetalCanvasSync() {
    if (!mounted || !_useVibeMacOSChrome) {
      return;
    }
    if (_vibeMetalSyncScheduled) {
      return;
    }
    _vibeMetalSyncScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _vibeMetalSyncScheduled = false;
      _syncVibeMetalCanvasNow();
    });
  }

  void _syncVibeMetalCanvasNow({bool forceHide = false}) {
    if (!mounted || !_useVibeMacOSChrome) {
      return;
    }
    final curDisplay = CurrentDisplayState.find(widget.id).value;
    final active = !forceHide && _computeNativeMetalHoleActive(curDisplay);
    if (!active) {
      if (_vibeMetalHoleActive.value) {
        _vibeMetalHoleActive.value = false;
      }
      vibeNativeMetalHoleCoordinator.setPageActive(_vibeMetalHoleToken, false);
      _vibeLastMetalDisplay = -1;
      unawaited(_ffi.textureModel.hideAllMetalCanvases());
      return;
    }

    final c = _ffi.canvasModel;
    final ffiModel = _ffi.ffiModel;
    final displays = ffiModel.pi.getCurDisplays();
    if (displays.isEmpty) {
      if (_vibeMetalHoleActive.value) {
        _vibeMetalHoleActive.value = false;
      }
      vibeNativeMetalHoleCoordinator.setPageActive(_vibeMetalHoleToken, false);
      unawaited(_ffi.textureModel.hideAllMetalCanvases());
      return;
    }

    var viewportX = CanvasModel.leftToEdge;
    var viewportY = c.effectiveTopToEdge;
    var viewportWidth = c.size.width;
    var viewportHeight = c.size.height;
    final renderObj =
        _vibeCanvasViewportKey.currentContext?.findRenderObject();
    if (renderObj is RenderBox && renderObj.hasSize) {
      final origin = renderObj.localToGlobal(Offset.zero);
      if (origin.dx.isFinite && origin.dy.isFinite) {
        viewportX = origin.dx;
        viewportY = origin.dy;
      }
      if (renderObj.size.width.isFinite &&
          renderObj.size.height.isFinite &&
          renderObj.size.width >= 1.0 &&
          renderObj.size.height >= 1.0) {
        viewportWidth = renderObj.size.width;
        viewportHeight = renderObj.size.height;
      }
    }

    final display = displays.first;
    final sizeScale = ffiModel.isPeerLinux ? c.scale / display.scale : c.scale;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ??
        c.devicePixelRatio;
    final isScrollbarOverflow =
        c.imageOverflow.isTrue && c.scrollStyle != ScrollStyle.scrollauto;
    final scrollOffsetX =
        c.scrollHorizontal.hasClients ? c.scrollHorizontal.offset : 0.0;
    final scrollOffsetY =
        c.scrollVertical.hasClients ? c.scrollVertical.offset : 0.0;

    final layout = computeVibeMetalCanvasLayout(
      visible: true,
      viewportX: viewportX,
      viewportY: viewportY,
      viewportWidth: viewportWidth,
      viewportHeight: viewportHeight,
      displayWidth: display.width.toDouble(),
      displayHeight: display.height.toDouble(),
      renderScale: sizeScale,
      devicePixelRatio: dpr,
      isScrollbarOverflowMode: isScrollbarOverflow,
      canvasOffsetX: c.x,
      canvasOffsetY: c.y,
      scrollOffsetX: scrollOffsetX,
      scrollOffsetY: scrollOffsetY,
    );

    if (!layout.visible) {
      if (_vibeMetalHoleActive.value) {
        _vibeMetalHoleActive.value = false;
      }
      vibeNativeMetalHoleCoordinator.setPageActive(_vibeMetalHoleToken, false);
      unawaited(_ffi.textureModel.hideAllMetalCanvases());
      return;
    }

    if (_vibeLastMetalDisplay >= 0 && _vibeLastMetalDisplay != curDisplay) {
      unawaited(_ffi.textureModel.syncMetalCanvasLayout(
        display: _vibeLastMetalDisplay,
        layout: VibeMetalCanvasLayoutParams.hidden,
      ));
    }
    _vibeLastMetalDisplay = curDisplay;
    if (!_vibeMetalHoleActive.value) {
      _vibeMetalHoleActive.value = true;
    }
    vibeNativeMetalHoleCoordinator.setPageActive(_vibeMetalHoleToken, true);
    unawaited(_ffi.textureModel.syncMetalCanvasLayout(
      display: curDisplay,
      layout: layout,
    ));
  }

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

  Future<void> _handleVibeCopyDiagnosticsReport() async {
    await _refreshVibeDiagnosticsSnapshot();
    if (!mounted) return;
    final l10n = VibeL10n.current;
    final cur = CurrentDisplayState.find(widget.id).value;
    final isGpu = cur >= 0 ? _ffi.textureModel.getIsGpuTexture(cur).value : null;
    final report = formatVibeSanitizedDiagnosticReport(
      snapshot: _vibeDiagnosticsSnapshot.value,
      telemetry: _ffi.qualityMonitorModel.data,
      transportLabel: _ffi.qualityMonitorModel.hudTransportLabel(l10n),
      l10n: l10n,
      isNativeMetalActive: _vibeMetalHoleActive.value,
      isGpuTextureActive: isGpu,
    );
    await Clipboard.setData(ClipboardData(text: report));
    if (mounted) {
      showToast(
        l10n.p2pDiagReportCopiedToast,
        tone: VibeToastTone.success,
      );
    }
  }

  void _handleVibeTogglePrivacyFromTopBar() {
    final privacyModeState = PrivacyModeState.find(widget.id);
    final targetOn = privacyModeState.value.isEmpty;
    toggleVibePrivacyMode(
      id: widget.id,
      ffi: _ffi,
      targetOn: targetOn,
    );
  }

  void _showVibePeerContextMenu(Offset globalPosition) {
    if (!mounted || !_ffi.ffiModel.pi.isSet.isTrue) return;
    final pi = _ffi.ffiModel.pi;
    final perms = _ffi.ffiModel.permissions;
    final entries = <VibeGlassMenuEntry>[];

    if (perms['restart'] != false &&
        (pi.platform == kPeerPlatformLinux ||
            pi.platform == kPeerPlatformWindows ||
            pi.platform == kPeerPlatformMacOS)) {
      entries.add(VibeGlassMenuItem(
        label: translate('Restart remote device'),
        icon: Icons.restart_alt_rounded,
        onTap: () => showRestartRemoteDevice(
          pi,
          widget.id,
          sessionId,
          _ffi.dialogManager,
        ),
      ));
    }

    if (perms['keyboard'] != false && !_ffi.ffiModel.viewOnly) {
      entries.add(VibeGlassMenuItem(
        label: translate('Insert Lock'),
        icon: Icons.lock_outline_rounded,
        onTap: () => bind.sessionLockScreen(sessionId: sessionId),
      ));
    }

    if (entries.isNotEmpty) {
      entries.add(const VibeGlassMenuDivider());
    }

    entries.addAll([
      VibeGlassMenuItem(
        label: translate('Copy Fingerprint'),
        icon: Icons.fingerprint_rounded,
        trailingLabel: 'SHA-256',
        onTap: () => onCopyFingerprint(FingerprintState.find(widget.id).value),
      ),
      VibeGlassMenuItem(
        label: VibeL10n.current.ccMenuDisconnect,
        icon: Icons.close_rounded,
        danger: true,
        onTap: closeConnection,
      ),
    ]);

    showVibeGlassContextMenu(
      context: context,
      globalPosition: globalPosition,
      minWidth: 224,
      entries: entries,
    );
  }

  Widget _buildVibeDisplayTabBar({
    required VibeHotkeyConfig hotkeyConfig,
    required bool showOrbRecallButton,
    required bool inputEscaped,
    required bool diagnosticsOpen,
    bool isConnecting = false,
    bool isFullscreenOverlay = false,
    ValueChanged<bool>? onPopupMenuOpenChanged,
  }) {
    final inFullscreen = isFullscreenOverlay || stateGlobal.fullscreen.value;

    return VibeRemoteDisplayTabBar(
      id: widget.id,
      ffi: _ffi,
      isConnecting: isConnecting,
      showTrafficLightInset: isMacOS && !inFullscreen,
      enableWindowDrag: isMacOS && !inFullscreen,
      showOrbRecallButton: showOrbRecallButton,
      orbShortcutHint: hotkeyConfig.toggleOrb.formatMacKeycaps(),
      onRecallOrb: _recallVibeOrb,
      controlCenterExpanded: _vibeControlCenterExpanded.value,
      onToggleControlCenter: () =>
          _setVibeControlCenterExpanded(!_vibeControlCenterExpanded.value),
      onTogglePrivacyMode: _handleVibeTogglePrivacyFromTopBar,
      onPeerTitleSecondaryTap: isConnecting ? null : _showVibePeerContextMenu,
      sessionStartedAt: _vibeSessionStartedAt,
      switchPrevShortcutHintOverride:
          hotkeyConfig.switchDisplayPrev?.formatMacKeycaps() ?? '',
      switchNextShortcutHintOverride:
          hotkeyConfig.switchDisplayNext?.formatMacKeycaps() ?? '',
      inputEscaped: inputEscaped,
      onResumeEscapedInput: _resumeVibeEscapedInput,
      onHudTap: () => _setVibeDiagnosticsOpen(
        !_vibeDiagnosticsOpen.value,
        optionKeyPressed: HardwareKeyboard.instance.isAltPressed,
      ),
      diagnosticsOpen: diagnosticsOpen,
      onPopupMenuOpenChanged: onPopupMenuOpenChanged,
    );
  }

  Widget buildBody(BuildContext context) {
    remoteToolbar(BuildContext context) => RemoteToolbar(
          id: widget.id,
          ffi: _ffi,
          state: widget.toolbarState,
          onEnterOrLeaveImageSetter: (id, func) {
            _instanceIdOnEnterOrLeaveImage4Toolbar = id;
            _onEnterOrLeaveImage4Toolbar = func;
          },
          onEnterOrLeaveImageCleaner: (id) {
            // If _instanceIdOnEnterOrLeaveImage4Toolbar != id
            // it means `_onEnterOrLeaveImage4Toolbar` is not set or it has been changed to another toolbar.
            if (_instanceIdOnEnterOrLeaveImage4Toolbar == id) {
              _instanceIdOnEnterOrLeaveImage4Toolbar = null;
              _onEnterOrLeaveImage4Toolbar = null;
            }
          },
          setRemoteState: setState,
        );

    bodyWidget() {
      final rawCanvasBody = RawKeyFocusScope(
          focusNode: _rawKeyFocusNode,
          onFocusChange: (bool imageFocused) {
            debugPrint(
                "onFocusChange(window active:${!_isWindowBlur}) $imageFocused");
            // See [onWindowBlur].
            if (isWindows) {
              if (_isWindowBlur) {
                imageFocused = false;
                Future.delayed(Duration.zero, () {
                  _rawKeyFocusNode.unfocus();
                });
              }
              if (imageFocused) {
                _ffi.inputModel.enterOrLeave(true);
              } else {
                _ffi.inputModel.enterOrLeave(false);
              }
            } else if (isMacOS) {
              _onMacOSFocusChange();
            }
          },
          inputModel: _ffi.inputModel,
          child: getBodyForDesktop(context));
      final remoteCanvasStack = Stack(
        children: [
          ClipRect(
              key: _vibeCanvasViewportKey,
              child: Obx(() => Container(
                  color: _useVibeMacOSChrome && _vibeMetalHoleActive.value
                      ? Colors.transparent
                      : kColorCanvas,
                  child: rawCanvasBody))),
          Positioned.fill(
            child: Stack(
              children: [
                _ffi.ffiModel.pi.isSet.isTrue &&
                        _ffi.ffiModel.waitForFirstImage.isTrue &&
                        !(_useVibeMacOSChrome &&
                            _ffi.ffiModel.vibeSilentReconnectInProgress)
                    ? emptyOverlay()
                    : () {
                        if (!_ffi.ffiModel.isPeerAndroid) {
                          return Offstage();
                        } else {
                          return Obx(() => Offstage(
                                offstage: _ffi.dialogManager
                                    .mobileActionsOverlayVisible.isFalse,
                                child: Overlay(initialEntries: [
                                  makeMobileActionsOverlayEntry(
                                    () => _ffi.dialogManager
                                        .setMobileActionsOverlayVisible(false),
                                    ffi: _ffi,
                                  )
                                ]),
                              ));
                        }
                      }(),
                // Use Overlay to enable rebuild every time on menu button click.
                // Hide toolbar when relative mouse mode is active to prevent
                // cursor from escaping to toolbar area.
                if (!_useVibeMacOSChrome)
                  Obx(() => _ffi.inputModel.relativeMouseMode.value
                      ? const Offstage()
                      : _ffi.ffiModel.pi.isSet.isTrue
                          ? Overlay(initialEntries: [
                              OverlayEntry(builder: remoteToolbar)
                            ])
                          : remoteToolbar(context)),
                if (_useVibeMacOSChrome)
                  Positioned.fill(
                    child: Obx(() {
                      final hotkeyConfig = _vibeHotkeyConfig.value;
                      if (stateGlobal.vibePipMode.isTrue) {
                        return VibePipCanvasOverlay(
                          restoreHotkeyHint:
                              hotkeyConfig.togglePip.formatMacKeycaps(),
                          onRestoreWindow: () =>
                              unawaited(_vibePipController.exit()),
                        );
                      }
                      if (_ffi.inputModel.relativeMouseMode.value ||
                          _ffi.ffiModel.pi.isSet.isFalse) {
                        return const SizedBox.shrink();
                      }
                      final controlCenterExpanded =
                          _vibeControlCenterExpanded.value;
                      // Only subscribe to 2s diagnostics polling while expanded.
                      final backupRelay = resolveVibeControlCenterBackupRelayState(
                        snapshot: controlCenterExpanded
                            ? _vibeDiagnosticsSnapshot.value
                            : VibeP2pDiagnosticsSnapshot.empty,
                        forceRelay: widget.forceRelay,
                      );
                      return VibeFloatingControlCenter(
                        id: widget.id,
                        ffi: _ffi,
                        orbState: _vibeOrbState.value,
                        hotkeyConfig: hotkeyConfig,
                        expanded: controlCenterExpanded,
                        onExpandedChanged: _setVibeControlCenterExpanded,
                        onOrbStateChanged: _updateVibeOrbState,
                        onHotkeyConfigChanged: _updateVibeHotkeyConfig,
                        onTogglePip: () => unawaited(_toggleVibePipMode()),
                        onHotkeyRecordingChanged: _setVibeHotkeyRecording,
                        onEnsureGrabInputSource: _ensureMacOSGrabInputSource,
                        onOpenPortForward: () =>
                            unawaited(_openVibePortForwardPopover()),
                        onOpenDiagnostics: () => _setVibeDiagnosticsOpen(true),
                        onCopyDiagnostics: () =>
                            unawaited(_handleVibeCopyDiagnosticsReport()),
                        onNativeMetalConfigChanged: _scheduleVibeMetalCanvasSync,
                        onDisconnect: closeConnection,
                        onSwitchNextDisplay: () => _ffi.shortcutModel
                            .onTriggered(kShortcutActionSwitchDisplayNext),
                        topOffset: resolveVibeCanvasOverlayTopOffset(
                          baseTop: 8,
                          useFullscreenTopBarOverlay:
                              _useFullscreenOverlayDisplayTabBar,
                        ),
                        backupRelayEnabled: backupRelay.enabled,
                        backupRelayAvailable: backupRelay.available,
                        onToggleBackupRelay: (enabled) =>
                            unawaited(_handleVibeToggleTempForceRelay(enabled)),
                        activePortForwardCount:
                            _vibeActivePortForwardCount.value,
                        forceRelay: widget.forceRelay,
                        loginMethod: widget.loginMethod,
                      );
                    }),
                  ),
                if (_useVibeMacOSChrome)
                  Positioned.fill(
                    child: Obx(() {
                      if (stateGlobal.vibePipMode.isTrue) {
                        return const SizedBox.shrink();
                      }
                      final showBanner = _vibeQosBannerVisible.value &&
                          !_vibeQosBannerDismissed.value &&
                          !_vibeDiagnosticsOpen.value;
                      final showDiag = _vibeDiagnosticsOpen.value;
                      if (!showBanner && !showDiag) {
                        return const SizedBox.shrink();
                      }
                      final overlayTop = resolveVibeCanvasOverlayTopOffset(
                        baseTop: 10,
                        useFullscreenTopBarOverlay:
                            _useFullscreenOverlayDisplayTabBar,
                      );
                      return Stack(
                        children: [
                          if (showBanner)
                            Positioned(
                              top: overlayTop,
                              left: 16,
                              right: 16,
                              child: Center(
                                child: VibeUdpQosAlertBanner(
                                  backupRelayConfigured:
                                      _vibeBackupRelayConfigured.value,
                                  reason:
                                      _ffi.qualityMonitorModel.qosDegradedReason,
                                  onSwitchToRelay: () =>
                                      unawaited(_switchToRelayFromQos()),
                                  onOpenDetails: () =>
                                      _setVibeDiagnosticsOpen(true),
                                  onDismiss: () {
                                    _vibeQosBannerDismissed.value = true;
                                  },
                                ),
                              ),
                            ),
                          if (showDiag) ...[
                            Positioned.fill(
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onTap: () => _setVibeDiagnosticsOpen(false),
                                child: const SizedBox.expand(),
                              ),
                            ),
                            Positioned(
                              top: overlayTop,
                              right: 12,
                              bottom: 10,
                              left: 12,
                              child: Align(
                                alignment: Alignment.topRight,
                                child: VibeP2pDiagnosticsCard(
                                  snapshot: _vibeDiagnosticsSnapshot.value,
                                  qualityMonitorModel: _ffi.qualityMonitorModel,
                                  currentlyDirect: _ffi.ffiModel.direct,
                                  showDeveloperBenchmark:
                                      _vibeDiagnosticsDevBenchmark.value,
                                  isNativeMetalActive:
                                      _vibeMetalHoleActive.value,
                                  isGpuTextureActive: () {
                                    final cur =
                                        CurrentDisplayState.find(widget.id)
                                            .value;
                                    if (cur < 0) return null;
                                    return _ffi.textureModel
                                        .getIsGpuTexture(cur)
                                        .value;
                                  }(),
                                  isRetrying: _vibeDiagnosticsRetrying.value,
                                  onClose: () => _setVibeDiagnosticsOpen(false),
                                  onManualRetry: _handleVibeManualRetryP2p,
                                  onToggleTempForceRelay:
                                      _handleVibeToggleTempForceRelay,
                                  onQuickSwitchRelay: _switchToRelayFromQos,
                                  benchmarkRecorder: _vibeBenchmarkRecorder,
                                  onStartBenchmark: _handleVibeStartBenchmark,
                                  onCopyBenchmarkReport: (card) async {
                                    await Clipboard.setData(
                                      ClipboardData(text: card),
                                    );
                                    if (mounted) {
                                      showToast(
                                        VibeL10n.current.benchmarkCopiedToast,
                                        tone: VibeToastTone.success,
                                      );
                                    }
                                  },
                                  onCopyReport: (report) async {
                                    await Clipboard.setData(
                                      ClipboardData(text: report),
                                    );
                                    if (mounted) {
                                      showToast(
                                        VibeL10n.current
                                            .p2pDiagReportCopiedToast,
                                        tone: VibeToastTone.success,
                                      );
                                    }
                                  },
                                ),
                              ),
                            ),
                          ],
                        ],
                      );
                    }),
                  ),
                if (_useVibeMacOSChrome)
                  Obx(() {
                    final reconnectState =
                        _ffi.ffiModel.vibeReconnectState.value;
                    if (!reconnectState.active) {
                      return const SizedBox.shrink();
                    }
                    final isDark =
                        Theme.of(context).brightness == Brightness.dark;
                    return Positioned.fill(
                      child: ColoredBox(
                        color: isDark ? Colors.black45 : Colors.black12,
                        child: ValueListenableBuilder<Uint8List?>(
                          valueListenable: _vibeCachedCoverNotifier,
                          builder: (_, coverBytes, __) => VibeReconnectCapsule(
                            state: reconnectState,
                            coverBytes: coverBytes,
                            onRetryNow: () => _ffi.ffiModel.reconnect(
                              _ffi.dialogManager,
                              sessionId,
                              reconnectState.forceRelay ||
                                  (widget.forceRelay ?? false),
                              silent: true,
                            ),
                            onSwitchRelay: () =>
                                _ffi.ffiModel.requestVibeSwitchToRelay(
                              _ffi.dialogManager,
                              sessionId,
                            ),
                            onClose: closeConnection,
                          ),
                        ),
                      ),
                    );
                  }),
                if (_useVibeMacOSChrome)
                  Obx(() {
                    if (stateGlobal.vibePipMode.isTrue ||
                        _vibeDropHovering.isFalse) {
                      return const SizedBox.shrink();
                    }
                    final targetSubdir = _resolveVibeDropTargetSubdir();
                    return Positioned.fill(
                      child: VibeCanvasDropOverlay(targetSubdir: targetSubdir),
                    );
                  }),
                if (_useVibeMacOSChrome && _vibeCanvasDropController != null)
                  Obx(() {
                    if (stateGlobal.vibePipMode.isTrue) {
                      return const SizedBox.shrink();
                    }
                    final controller = _vibeCanvasDropController!;
                    return Positioned(
                      right: 16,
                      bottom: 16,
                      child: AnimatedBuilder(
                        animation: controller,
                        builder: (context, _) {
                          final dropState = controller.state;
                          if (!dropState.isVisible) {
                            return const SizedBox.shrink();
                          }
                          return VibeCanvasUploadProgressPill(
                            state: dropState,
                            onCancelAll: () => unawaited(controller.cancelAll()),
                            onDismiss: controller.dismiss,
                            onOverwriteConflict: () =>
                                unawaited(controller.resolveConflictOverwrite()),
                            onSkipConflict: () =>
                                unawaited(controller.resolveConflictSkip()),
                            onCancelConflict: () =>
                                unawaited(controller.resolveConflictCancel()),
                          );
                        },
                      ),
                    );
                  }),
                _ffi.ffiModel.pi.isSet.isFalse ? emptyOverlay() : Offstage(),
              ],
            ),
          ),
        ],
      );
      if (!_useVibeMacOSChrome) {
        return remoteCanvasStack;
      }
      final dropEnabledCanvas = Obx(() {
        widget.tabController?.state.value;
        final canAcceptDrop = _isSelectedTab && stateGlobal.vibePipMode.isFalse;
        return VibeCanvasDropTarget(
          enabled: canAcceptDrop,
          onDragEntered: () {
            if (!_isSelectedTab || stateGlobal.vibePipMode.isTrue) return;
            _vibeDropHovering.value = true;
          },
          onDragExited: () {
            _vibeDropHovering.value = false;
          },
          onDragDone: _handleVibeCanvasDrop,
          child: remoteCanvasStack,
        );
      });
      // Keep top-bar transitions inside local Obx nodes under BlockableOverlay so
      // the outer Obx only subscribes to pi.isSet / waitForFirstImage and
      // never freezes inside Overlay.initialEntries or dismisses dialogs.
      return Stack(
        children: [
          Column(
            children: [
              Obx(() {
                if (_showVibePipHeader) {
                  return VibeRemotePipHeaderBar(
                    id: widget.id,
                    ffi: _ffi,
                    restoreHotkeyHint:
                        _vibeHotkeyConfig.value.togglePip.formatMacKeycaps(),
                    onRestoreWindow: () => unawaited(_vibePipController.exit()),
                  );
                }
                if (_showVibeDisplayTabBar) {
                  return _buildVibeDisplayTabBar(
                    hotkeyConfig: _vibeHotkeyConfig.value,
                    showOrbRecallButton: _vibeOrbState.value.hidden,
                    inputEscaped: _vibeInputEscaped.value,
                    diagnosticsOpen: _vibeDiagnosticsOpen.value,
                  );
                }
                if (_useVibeMacOSChrome &&
                    !stateGlobal.fullscreen.value &&
                    !stateGlobal.vibePipMode.value &&
                    _ffi.ffiModel.pi.isSet.isFalse) {
                  return _buildVibeDisplayTabBar(
                    hotkeyConfig: _vibeHotkeyConfig.value,
                    showOrbRecallButton: false,
                    inputEscaped: false,
                    diagnosticsOpen: false,
                    isConnecting: true,
                  );
                }
                return const SizedBox.shrink();
              }),
              Expanded(child: dropEnabledCanvas),
            ],
          ),
          // In macOS fullscreen 1:1 mode, keep the 38px display tab bar out of
          // the layout Column (0px inset -> exact 1:1 physical pixels) and
          // reveal it smoothly as a zero-BackdropFilter top-edge hover overlay.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Obx(() {
              if (!_useFullscreenOverlayDisplayTabBar) {
                return const SizedBox.shrink();
              }
              final hotkeyConfig = _vibeHotkeyConfig.value;
              final showOrbRecallButton = _vibeOrbState.value.hidden;
              final inputEscaped = _vibeInputEscaped.value;
              final diagnosticsOpen = _vibeDiagnosticsOpen.value;
              final controlCenterExpanded = _vibeControlCenterExpanded.value;
              return VibeFullscreenTopBarOverlay(
                inputEscaped: inputEscaped,
                diagnosticsOpen: diagnosticsOpen,
                controlCenterExpanded: controlCenterExpanded,
                barBuilder: (onPopupMenuOpenChanged) => _buildVibeDisplayTabBar(
                  hotkeyConfig: hotkeyConfig,
                  showOrbRecallButton: showOrbRecallButton,
                  inputEscaped: inputEscaped,
                  diagnosticsOpen: diagnosticsOpen,
                  isFullscreenOverlay: true,
                  onPopupMenuOpenChanged: onPopupMenuOpenChanged,
                ),
              );
            }),
          ),
        ],
      );
    }

    final scaffoldBody = Obx(() {
      final imageReady = _ffi.ffiModel.pi.isSet.isTrue &&
          _ffi.ffiModel.waitForFirstImage.isFalse;
      if (imageReady) {
        // If the privacy mode(disable physical displays) is switched,
        // we should not dismiss the dialog immediately.
        if (DateTime.now().difference(togglePrivacyModeTime) >
            const Duration(milliseconds: 3000)) {
          // `dismissAll()` is to ensure that the state is clean.
          // It's ok to call dismissAll() here.
          _ffi.dialogManager.dismissAll();
          // Recreate the block state to refresh the state.
          _blockableOverlayState = BlockableOverlayState();
          _blockableOverlayState.applyFfi(_ffi);
          _bindMacOSMiddleBlockedListener();
        }
        // Block the whole `bodyWidget()` when dialog shows.
        return BlockableOverlay(
          underlying: bodyWidget(),
          state: _blockableOverlayState,
        );
      } else {
        // `_blockableOverlayState` is not recreated here.
        // The toolbar's block state won't work properly when reconnecting, but that's okay.
        return bodyWidget();
      }
    });

    return Obx(() => Scaffold(
          backgroundColor: _useVibeMacOSChrome && _vibeMetalHoleActive.value
              ? Colors.transparent
              : Theme.of(context).colorScheme.background,
          body: scaffoldBody,
        ));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return WillPopScope(
        onWillPop: () async {
          clientClose(sessionId, _ffi);
          return false;
        },
        child: MultiProvider(providers: [
          ChangeNotifierProvider.value(value: _ffi.ffiModel),
          ChangeNotifierProvider.value(value: _ffi.imageModel),
          ChangeNotifierProvider.value(value: _ffi.cursorModel),
          ChangeNotifierProvider.value(value: _ffi.canvasModel),
          ChangeNotifierProvider.value(value: _ffi.recordingModel),
        ], child: buildBody(context)));
  }

  void enterView(PointerEnterEvent evt) {
    _ffi.canvasModel.rearmEdgeScroll();

    _cursorOverImage.value = true;
    _firstEnterImage.value = true;
    if (_onEnterOrLeaveImage4Toolbar != null) {
      try {
        _onEnterOrLeaveImage4Toolbar!(true);
      } catch (e) {
        //
      }
    }

    // See [onWindowBlur].
    if (isMacOS) {
      if (!_macOSInputPauseGate.isPaused) {
        _macOSLocalFocusLost = false;
        stateGlobal.getInputSource(force: true);
        _syncMacOSKeyboardGrab(reassert: true, allowInactiveLifecycle: true);
      }
    } else if (isWindows) {
      // Blur unfocuses this node and nothing restores it, so the keyboard stayed
      // dead until a click. Focus only while the window is really active, or a
      // background window would grab system keys. onFocusChange does enterOrLeave.
      if (!_isWindowBlur &&
          _windowsCanFocusRemoteInput &&
          !_rawKeyFocusNode.hasFocus) {
        _rawKeyFocusNode.requestFocus();
      }
    } else {
      if (!_rawKeyFocusNode.hasFocus) {
        _rawKeyFocusNode.requestFocus();
      }
      _ffi.inputModel.enterOrLeave(true);
    }
  }

  void leaveView(PointerExitEvent evt) {
    _ffi.canvasModel.disableEdgeScroll();

    if (_ffi.ffiModel.keyboard) {
      _ffi.inputModel.tryMoveEdgeOnExit(evt.position);
    }

    _cursorOverImage.value = false;
    _firstEnterImage.value = false;
    if (_onEnterOrLeaveImage4Toolbar != null) {
      try {
        _onEnterOrLeaveImage4Toolbar!(false);
      } catch (e) {
        //
      }
    }

    // See [onWindowBlur].
    if (isMacOS) {
      _syncMacOSKeyboardGrab();
    } else if (!isWindows) {
      _ffi.inputModel.enterOrLeave(false);
    }
  }

  Widget _buildRawTouchAndPointerRegion(
    Widget child,
    PointerEnterEventListener? onEnter,
    PointerExitEventListener? onExit,
  ) {
    return RawTouchGestureDetectorRegion(
      child: _buildRawPointerMouseRegion(child, onEnter, onExit),
      ffi: _ffi,
    );
  }

  Widget _buildRawPointerMouseRegion(
    Widget child,
    PointerEnterEventListener? onEnter,
    PointerExitEventListener? onExit,
  ) {
    return RawPointerMouseRegion(
      onEnter: onEnter,
      onExit: onExit,
      onPointerDown: (event) {
        // A double check for blur status on Windows and macOS.
        // Note: If there's an `onPointerDown` event is triggered, `_isWindowBlur` is expected being false.
        // Sometimes the system does not send the necessary focus event to flutter. We should manually
        // handle this inconsistent status by setting `_isWindowBlur` to false. So we can
        // ensure the grab-key thread is running when our users are clicking the remote canvas.
        if ((isWindows || isMacOS) && _isWindowBlur) {
          debugPrint(
              "Unexpected status: onPointerDown is triggered while the remote window is in blur status");
          _isWindowBlur = false;
        }
        if (isMacOS) {
          // Regions without matching enter/exit callbacks cannot safely own
          // keyboard state.
          if (onEnter == null || onExit == null) return;
          if (!stateGlobal.isFocused.value) {
            stateGlobal.isFocused.value = true;
          }
          _cursorOverImage.value = true;
          if (_macOSInputPauseGate.contains(kVibePauseReasonEscape)) {
            _resumeVibeEscapedInput();
          }
          if (!_macOSInputPauseGate.isPaused) {
            _macOSLocalFocusLost = false;
            stateGlobal.getInputSource(force: true);
            _syncMacOSKeyboardGrab(
                reassert: !isInputSourceFlutter, allowInactiveLifecycle: true);
          }
        } else if (!_rawKeyFocusNode.hasFocus) {
          _rawKeyFocusNode.requestFocus();
        }
      },
      inputModel: _ffi.inputModel,
      child: child,
    );
  }

  Widget getBodyForDesktop(BuildContext context) {
    var paints = <Widget>[
      MouseRegion(
        onEnter: (evt) {
          if (!isWeb) bind.hostStopSystemKeyPropagate(stopped: false);
        },
        onExit: (evt) {
          if (!isWeb) bind.hostStopSystemKeyPropagate(stopped: true);
        },
        child: _ViewStyleUpdater(
          canvasModel: _ffi.canvasModel,
          inputModel: _ffi.inputModel,
          onLayoutChanged: _useVibeMacOSChrome
              ? _scheduleVibeMetalCanvasSync
              : null,
          child: Builder(builder: (context) {
            final peerDisplay = CurrentDisplayState.find(widget.id);
            return Obx(() {
              if (_ffi.ffiModel.pi.isSet.isFalse) {
                if (_useVibeMacOSChrome && _vibeMetalHoleActive.value) {
                  _scheduleVibeMetalCanvasSync();
                }
                return Container(color: Colors.transparent);
              }
              return Obx(() {
                final curDisplay = peerDisplay.value;
                _ffi.textureModel.updateCurrentDisplay(curDisplay);
                final useNativeMetal = _computeNativeMetalHoleActive(curDisplay);
                if (_useVibeMacOSChrome &&
                    (useNativeMetal || _vibeMetalHoleActive.value)) {
                  _scheduleVibeMetalCanvasSync();
                }
                return ImagePaint(
                  id: widget.id,
                  zoomCursor: _zoomCursor,
                  cursorOverImage: _cursorOverImage,
                  keyboardEnabled: _keyboardEnabled,
                  remoteCursorMoved: _remoteCursorMoved,
                  useNativeMetalCanvas: useNativeMetal,
                  onMetalLayoutDirty: _useVibeMacOSChrome
                      ? _scheduleVibeMetalCanvasSync
                      : null,
                  listenerBuilder: (child) =>
                      _buildRawTouchAndPointerRegion(
                          child, enterView, leaveView),
                  ffi: _ffi,
                );
              });
            });
          }),
        ),
      )
    ];

    if (!_ffi.canvasModel.cursorEmbedded) {
      paints
          .add(Obx(() => _showRemoteCursor.isFalse || _remoteCursorMoved.isFalse
              ? Offstage()
              : CursorPaint(
                  id: widget.id,
                  zoomCursor: _zoomCursor,
                )));
    }
    if (_useVibeMacOSChrome) {
      paints.add(
        Positioned(
          top: 10,
          right: 10,
          child: Obx(() => (_showVibeDisplayTabBar ||
                  _useFullscreenOverlayDisplayTabBar ||
                  _showVibePipHeader)
              ? const SizedBox.shrink()
              : _buildRawTouchAndPointerRegion(
                  QualityMonitor(_ffi.qualityMonitorModel), null, null)),
        ),
      );
    } else {
      paints.add(
        Positioned(
          top: 10,
          right: 10,
          child: _buildRawTouchAndPointerRegion(
              QualityMonitor(_ffi.qualityMonitorModel), null, null),
        ),
      );
    }
    return Stack(
      children: paints,
    );
  }

  @override
  bool get wantKeepAlive => true;
}

/// Tracks view size and DPR to update CanvasModel.updateViewStyle()
/// and InputModel.updateImageWidgetSize() only when either changes.
/// This avoids scheduling post-frame callbacks on every LayoutBuilder rebuild.
class _ViewStyleUpdater extends StatefulWidget {
  final CanvasModel canvasModel;
  final InputModel inputModel;
  final VoidCallback? onLayoutChanged;
  final Widget child;

  const _ViewStyleUpdater({
    Key? key,
    required this.canvasModel,
    required this.inputModel,
    this.onLayoutChanged,
    required this.child,
  }) : super(key: key);

  @override
  State<_ViewStyleUpdater> createState() => _ViewStyleUpdaterState();
}

class _ViewStyleUpdaterState extends State<_ViewStyleUpdater> {
  Size? _lastSize;
  double? _lastDevicePixelRatio;
  bool _callbackScheduled = false;

  @override
  Widget build(BuildContext context) {
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final maxHeight = constraints.maxHeight;
        // Guard against infinite constraints (e.g., unconstrained ancestor).
        if (!maxWidth.isFinite || !maxHeight.isFinite) {
          return widget.child;
        }
        final newSize = Size(maxWidth, maxHeight);
        if (_lastSize != newSize || _lastDevicePixelRatio != devicePixelRatio) {
          _lastSize = newSize;
          _lastDevicePixelRatio = devicePixelRatio;
          // Schedule the update for after the current frame to avoid setState during build.
          // Use _callbackScheduled flag to prevent accumulating multiple callbacks
          // when size changes rapidly before any callback executes.
          if (!_callbackScheduled) {
            _callbackScheduled = true;
            SchedulerBinding.instance.addPostFrameCallback((_) {
              _callbackScheduled = false;
              final currentSize = _lastSize;
              if (mounted && currentSize != null) {
                widget.canvasModel.updateViewStyle();
                widget.inputModel.updateImageWidgetSize(currentSize);
                widget.onLayoutChanged?.call();
              }
            });
          }
        }
        return widget.child;
      },
    );
  }
}

class ImagePaint extends StatefulWidget {
  final FFI ffi;
  final String id;
  final RxBool zoomCursor;
  final RxBool cursorOverImage;
  final RxBool keyboardEnabled;
  final RxBool remoteCursorMoved;
  final bool useNativeMetalCanvas;
  final VoidCallback? onMetalLayoutDirty;
  final Widget Function(Widget)? listenerBuilder;

  ImagePaint(
      {Key? key,
      required this.ffi,
      required this.id,
      required this.zoomCursor,
      required this.cursorOverImage,
      required this.keyboardEnabled,
      required this.remoteCursorMoved,
      this.useNativeMetalCanvas = false,
      this.onMetalLayoutDirty,
      this.listenerBuilder})
      : super(key: key);

  @override
  State<StatefulWidget> createState() => _ImagePaintState();
}

/// Resolves the backup-relay switch state for the macOS Control Center from
/// the live P2P diagnostics snapshot and session-level `forceRelay` policy.
@visibleForTesting
({bool enabled, bool available}) resolveVibeControlCenterBackupRelayState({
  required VibeP2pDiagnosticsSnapshot snapshot,
  bool? forceRelay,
}) {
  final policyLocked = snapshot.policyRelay || (forceRelay == true);
  return (
    enabled: snapshot.tempForceRelay || policyLocked,
    available: !policyLocked,
  );
}

/// Resolves the next expanded state for the macOS cascading Control Center
/// when `⌃⌥G` (or toolbar toggle) is triggered. Returns `null` when suppressed
/// by platform chrome, hotkey recording, or Picture-in-Picture guards.
@visibleForTesting
bool? resolveVibeControlCenterToggleTarget({
  required bool currentExpanded,
  required bool useVibeMacOSChrome,
  required bool hotkeyRecording,
  required bool pipActive,
}) {
  if (!useVibeMacOSChrome || hotkeyRecording || pipActive) {
    return null;
  }
  return !currentExpanded;
}

/// Resolves the raster resize scale and macOS Retina `pHYs` backing scale for a
/// remote cursor shape given its desired [logicalScale] and host
/// [cursorPixelScale].
@visibleForTesting
({double rasterScale, double backingScale})
    resolveDesktopCursorRasterAndBacking({
  required double logicalScale,
  required double cursorPixelScale,
  required double devicePixelRatio,
  required bool isMacOSController,
}) {
  final effectivePixelScale =
      cursorPixelScale.isFinite && cursorPixelScale > 1.01
          ? cursorPixelScale
          : 1.0;
  if (isMacOSController &&
      effectivePixelScale > 1.01 &&
      devicePixelRatio > 1.01) {
    final backingScale = math.min(devicePixelRatio, effectivePixelScale);
    final rasterScale = (logicalScale * backingScale) / effectivePixelScale;
    return (rasterScale: rasterScale, backingScale: backingScale);
  }
  return (
    rasterScale: logicalScale / effectivePixelScale,
    backingScale: 1.0,
  );
}

class _ImagePaintState extends State<ImagePaint> {
  bool _lastRemoteCursorMoved = false;
  final _cursorDisplayScale = 1.0.obs;

  String get id => widget.id;
  RxBool get zoomCursor => widget.zoomCursor;
  RxBool get cursorOverImage => widget.cursorOverImage;
  RxBool get keyboardEnabled => widget.keyboardEnabled;
  RxBool get remoteCursorMoved => widget.remoteCursorMoved;
  Widget Function(Widget)? get listenerBuilder => widget.listenerBuilder;

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<ImageModel>(context);
    var c = Provider.of<CanvasModel>(context);
    final s = c.scale;
    // Read the live DPR while the canvas's post-frame update is pending.
    final dpr = MediaQuery.devicePixelRatioOf(context);

    bool isViewOriginal() => c.viewStyle.style == kRemoteViewStyleOriginal;

    Widget mouseRegion({required Widget child}) => Consumer<CursorModel>(
          child: child,
          builder: (cursorCtx, cursor, stableChild) => Obx(() {
            double getCursorScale() {
              if (isDesktop) {
                return _getDesktopCursorScale(c, dpr);
              } else {
                return zoomCursor.value || isViewOriginal() ? s : 1.0;
              }
            }

            return MouseRegion(
                cursor: cursorOverImage.isTrue
                    ? c.cursorEmbedded
                        ? SystemMouseCursors.none
                        // Hide cursor when relative mouse mode is active
                        : widget.ffi.inputModel.relativeMouseMode.value
                            ? SystemMouseCursors.none
                            : keyboardEnabled.isTrue
                                ? (() {
                                    if (remoteCursorMoved.isTrue) {
                                      _lastRemoteCursorMoved = true;
                                      return SystemMouseCursors.none;
                                    } else {
                                      if (_lastRemoteCursorMoved) {
                                        _lastRemoteCursorMoved = false;
                                        _firstEnterImage.value = true;
                                      }
                                      return _buildCustomCursor(
                                          cursor, getCursorScale(), dpr);
                                    }
                                  }())
                                : _buildDisabledCursor(
                                    cursor, getCursorScale())
                    : MouseCursor.defer,
                onHover: (evt) {},
                child: stableChild);
          }),
        );
    if (c.imageOverflow.isTrue && c.scrollStyle != ScrollStyle.scrollauto) {
      final paintWidth = c.getDisplayWidth() * s;
      final paintHeight = c.getDisplayHeight() * s;
      final paintSize = Size(paintWidth, paintHeight);
      final paintWidget =
          m.useTextureRender || widget.ffi.ffiModel.pi.forceTextureRender
              ? _BuildPaintTextureRender(
                  c, s, Offset.zero, paintSize, isViewOriginal())
              : _buildScrollbarNonTextureRender(m, paintSize, s);
      return NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            c.updateScrollPercent();
            widget.onMetalLayoutDirty?.call();
            return false;
          },
          child: mouseRegion(
            child: Obx(() => _buildCrossScrollbarFromLayout(
                  context,
                  _buildListener(paintWidget),
                  c.size,
                  paintSize,
                  c.scrollHorizontal,
                  c.scrollVertical,
                )),
          ));
    } else {
      if (c.size.width > 0 && c.size.height > 0) {
        final paintWidget =
            m.useTextureRender || widget.ffi.ffiModel.pi.forceTextureRender
                ? _BuildPaintTextureRender(
                    c,
                    s,
                    Offset(
                      isLinux ? c.x.toInt().toDouble() : c.x,
                      isLinux ? c.y.toInt().toDouble() : c.y,
                    ),
                    c.size,
                    isViewOriginal())
                : _buildScrollAutoNonTextureRender(m, c, s);
        return mouseRegion(child: _buildListener(paintWidget));
      } else {
        return Container();
      }
    }
  }

  /// Matches desktop cursors to the rendered image and native pixel units.
  ///
  /// Windows cursor pixels are physical; NSCursor/GdkCursor use logical pixels.
  /// Unzoomed Adaptive/Custom views preserve macOS cursors' point dimensions.
  double _getDesktopCursorScale(CanvasModel c, double dpr) {
    final peer = widget.ffi.ffiModel;
    if (!zoomCursor.value &&
        peer.pi.platform == kPeerPlatformMacOS &&
        (c.viewStyle.style == kRemoteViewStyleAdaptive ||
            c.viewStyle.style == kRemoteViewStyleCustom)) {
      return isWindows ? dpr : 1.0;
    }
    if (c.viewStyle.style == kRemoteViewStyleOriginal &&
        peer.pi.platform == kPeerPlatformMacOS &&
        !isWindows) {
      return _getCursorScaleForDisplay(c.scale);
    }
    if (peer.isPeerLinux && peer.pi.currentDisplay == kAllDisplayValue) {
      if (!zoomCursor.value || c.viewStyle.style == kRemoteViewStyleOriginal) {
        // Remove the host output's density without applying canvas zoom.
        final scale = 1.0 / _cursorDisplayScale.value;
        return isWindows ? scale : scale / dpr;
      }
      final scale = c.scale / _cursorDisplayScale.value;
      return isWindows ? scale * dpr : scale;
    }
    if (!zoomCursor.value || c.viewStyle.style == kRemoteViewStyleOriginal) {
      // Original and unzoomed views do not apply canvas zoom.
      final scale = _getCursorScaleForDisplay(1.0);
      return isWindows ? scale : scale / dpr;
    }
    final scale = _getCursorScaleForDisplay(c.scale);
    return isWindows ? scale * dpr : scale;
  }

  double _getCursorScaleForDisplay(double scale) {
    final peer = widget.ffi.ffiModel;
    // All Displays can mix densities; no single display scale applies.
    if (peer.pi.currentDisplay == kAllDisplayValue) return scale;
    final displays = peer.pi.getCurDisplays();
    if (displays.isEmpty) return scale;
    if (peer.pi.platform == kPeerPlatformMacOS) {
      // macOS sends NSImage.size in points (src/platform/macos.rs:640,682),
      // while HiDPI screen frames use backing pixels (libs/scrap/src/quartz/display.rs:37).
      return scale * displays.first.scale;
    }
    if (!peer.isPeerLinux) return scale;
    // Match rendering when a Wayland host
    // with multiple outputs reports a display scale > 1.
    // A single-output host keeps scale at 1.0 to preserve physical uinput
    // coordinates, even with OS scaling enabled. This counts host outputs,
    // not the selected displays.length.
    // See src/server/display_service.rs:650 (update_sync_displays) and
    // src/server/drm_capturer.rs:1523 (DRM's matching convention).
    return scale / displays.first.scale;
  }

  Widget _buildScrollbarNonTextureRender(
      ImageModel m, Size imageSize, double s) {
    double sizeScale = s;
    if (widget.ffi.ffiModel.isPeerLinux) {
      final displays = widget.ffi.ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty) {
        sizeScale = s / displays[0].scale;
      }
    }
    return CustomPaint(
      size: imageSize,
      painter: ImagePainter(image: m.image, x: 0, y: 0, scale: sizeScale),
    );
  }

  Widget _buildScrollAutoNonTextureRender(
      ImageModel m, CanvasModel c, double s) {
    double sizeScale = s;
    if (widget.ffi.ffiModel.isPeerLinux) {
      final displays = widget.ffi.ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty) {
        sizeScale = s / displays[0].scale;
      }
    }
    return CustomPaint(
      size: Size(c.size.width, c.size.height),
      painter: ImagePainter(
          image: m.image,
          x: c.x / sizeScale,
          y: c.y / sizeScale,
          scale: sizeScale),
    );
  }

  Widget _BuildPaintTextureRender(
      CanvasModel c, double s, Offset offset, Size size, bool isViewOriginal) {
    final ffiModel = c.parent.target!.ffiModel;
    final displays = ffiModel.pi.getCurDisplays();
    final children = <Widget>[];
    final rect = ffiModel.rect;
    if (rect == null) {
      return Container();
    }
    final isPeerLinux = ffiModel.isPeerLinux;
    final curDisplay = ffiModel.pi.currentDisplay;
    final renderNativeMetalSlot =
        isMacOS && widget.useNativeMetalCanvas && curDisplay != kAllDisplayValue;
    for (var i = 0; i < displays.length; i++) {
      final textureId = widget.ffi.textureModel
          .getTextureId(curDisplay == kAllDisplayValue ? i : curDisplay);
      if (true) {
        // both "textureId.value != -1" and "true" seems ok
        final sizeScale = isPeerLinux ? s / displays[i].scale : s;
        children.add(Positioned(
          left: (displays[i].x - rect.left) * s + offset.dx,
          top: (displays[i].y - rect.top) * s + offset.dy,
          width: displays[i].width * sizeScale,
          height: displays[i].height * sizeScale,
          child: _trackCursorDisplay(
            renderNativeMetalSlot
                // Transparent hit-testable placeholder punches a hole directly
                // to the underlay CAMetalLayer while keeping full pointer,
                // cursor, and keyboard focus delivery intact.
                ? const SizedBox.expand(
                    child: ColoredBox(color: Colors.transparent),
                  )
                : Obx(() {
                    final id = textureId.value;
                    if (isMacOS && id < 0) {
                      return const SizedBox.shrink();
                    }
                    final filterQuality = isMacOS
                        ? resolveVibeTextureFilterQuality(
                            isViewOriginal: isViewOriginal,
                            scale: sizeScale,
                            devicePixelRatio: c.devicePixelRatio,
                            isPipMode: stateGlobal.vibePipMode.value,
                          )
                        : (isViewOriginal
                            ? FilterQuality.none
                            : FilterQuality.low);
                    return Texture(
                      textureId: id,
                      filterQuality: filterQuality,
                    );
                  }),
            displays[i],
          ),
        ));
      }
    }
    return SizedBox(
      width: size.width,
      height: size.height,
      child: Stack(children: children),
    );
  }

  Widget _trackCursorDisplay(Widget child, Display display) {
    final peer = widget.ffi.ffiModel;
    if (!isDesktop ||
        !peer.isPeerLinux ||
        peer.pi.currentDisplay != kAllDisplayValue) {
      return child;
    }
    return MouseRegion(
      onEnter: (_) => _cursorDisplayScale.value = display.scale,
      onHover: (_) => _cursorDisplayScale.value = display.scale,
      child: child,
    );
  }

  MouseCursor _buildCustomCursor(
    CursorModel cursor,
    double logicalScale,
    double dpr,
  ) {
    final hasRemoteCache = cursor.cache != null;
    final cache = cursor.cache ?? preDefaultCursor.cache;
    final resolved = resolveDesktopCursorRasterAndBacking(
      logicalScale: logicalScale,
      cursorPixelScale:
          hasRemoteCache ? widget.ffi.ffiModel.pi.cursorPixelScale : 1.0,
      devicePixelRatio: dpr,
      isMacOSController: isMacOS,
    );
    return buildCursorOfCache(
      cursor,
      resolved.rasterScale,
      cache,
      backingScale: resolved.backingScale,
    );
  }

  MouseCursor _buildDisabledCursor(CursorModel cursor, double scale) {
    final cache = preForbiddenCursor.cache;
    return buildCursorOfCache(cursor, scale, cache);
  }

  Widget _buildCrossScrollbarFromLayout(
    BuildContext context,
    Widget child,
    Size layoutSize,
    Size size,
    ScrollController horizontal,
    ScrollController vertical,
  ) {
    var widget = child;
    if (layoutSize.width < size.width) {
      widget = ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: SingleChildScrollView(
          controller: horizontal,
          scrollDirection: Axis.horizontal,
          physics: cursorOverImage.isTrue
              ? const NeverScrollableScrollPhysics()
              : null,
          child: widget,
        ),
      );
    } else {
      widget = Row(
        children: [
          Container(
            width: ((layoutSize.width - size.width) ~/ 2).toDouble(),
          ),
          widget,
        ],
      );
    }
    if (layoutSize.height < size.height) {
      widget = ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: SingleChildScrollView(
          controller: vertical,
          physics: cursorOverImage.isTrue
              ? const NeverScrollableScrollPhysics()
              : null,
          child: widget,
        ),
      );
    } else {
      widget = Column(
        children: [
          Container(
            height: ((layoutSize.height - size.height) ~/ 2).toDouble(),
          ),
          widget,
        ],
      );
    }
    if (layoutSize.width < size.width) {
      widget = RawScrollbar(
        thickness: kScrollbarThickness,
        thumbColor: Colors.grey,
        controller: horizontal,
        thumbVisibility: false,
        trackVisibility: false,
        notificationPredicate: layoutSize.height < size.height
            ? (notification) => notification.depth == 1
            : defaultScrollNotificationPredicate,
        child: widget,
      );
    }
    if (layoutSize.height < size.height) {
      widget = RawScrollbar(
        thickness: kScrollbarThickness,
        thumbColor: Colors.grey,
        controller: vertical,
        thumbVisibility: false,
        trackVisibility: false,
        child: widget,
      );
    }

    return Container(
      child: widget,
      width: layoutSize.width,
      height: layoutSize.height,
    );
  }

  Widget _buildListener(Widget child) {
    if (listenerBuilder != null) {
      return listenerBuilder!(child);
    } else {
      return child;
    }
  }
}

class CursorPaint extends StatelessWidget {
  final String id;
  final RxBool zoomCursor;

  const CursorPaint({
    Key? key,
    required this.id,
    required this.zoomCursor,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<CursorModel>(context);
    final c = Provider.of<CanvasModel>(context);
    final peerPixelScale = m.image != null
        ? (c.parent.target?.ffiModel.pi.cursorPixelScale ?? 1.0)
        : 1.0;
    final pixelScale = peerPixelScale > 1.01 ? peerPixelScale : 1.0;
    double hotx = m.hotx / pixelScale;
    double hoty = m.hoty / pixelScale;
    if (m.image == null) {
      if (preDefaultCursor.image != null) {
        hotx = preDefaultCursor.image!.width / 2;
        hoty = preDefaultCursor.image!.height / 2;
      }
    }

    double cx = c.x;
    double cy = c.y;
    if (c.viewStyle.style == kRemoteViewStyleOriginal &&
        c.scrollStyle == ScrollStyle.scrollbar) {
      final rect = c.parent.target!.ffiModel.rect;
      if (rect == null) {
        // unreachable!
        debugPrint('unreachable! The displays rect is null.');
        return Container();
      }
      if (cx < 0) {
        final imageWidth = rect.width * c.scale;
        cx = -imageWidth * c.scrollX;
      }
      if (cy < 0) {
        final imageHeight = rect.height * c.scale;
        cy = -imageHeight * c.scrollY;
      }
    }

    double x = (m.x - hotx) * c.scale + cx;
    double y = (m.y - hoty) * c.scale + cy;
    double scale = 1.0;
    final isViewOriginal = c.viewStyle.style == kRemoteViewStyleOriginal;
    if (zoomCursor.value || isViewOriginal) {
      x = m.x - hotx + cx / c.scale;
      y = m.y - hoty + cy / c.scale;
      scale = c.scale;
    }

    return CustomPaint(
      painter: ImagePainter(
        image: m.image ?? preDefaultCursor.image,
        x: x * pixelScale,
        y: y * pixelScale,
        scale: scale / pixelScale,
      ),
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' hide Dialog;
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_takeover_dialogs.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_tailscale_controller.dart';
import 'package:flutter_hbb/common/vibe_tray_menu_state.dart';
import 'package:flutter_hbb/common/vibe_update_controller.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/desktop/pages/vibe_desk_sync_controller.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_kvm_controller.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_account_center_modal.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_auth_modal.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_contact_modal.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_kvm_setup_dialog.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_tailscale_security_dialogs.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_update_dialog.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

enum VibeHomeNavTab { devices, settings }

enum VibePermissionKind {
  screenRecording,
  accessibility,
  inputMonitoring,
}

enum VibeConnectAction {
  desktop,
  fileTransfer,
  terminal,
  portForward,
}

/// Immutable snapshot of the three macOS permissions checked on the Starport
/// Workbench sidebar.
class VibePermissionSnapshot {
  const VibePermissionSnapshot({
    required this.screenRecording,
    required this.accessibility,
    required this.inputMonitoring,
  });

  const VibePermissionSnapshot.none()
      : screenRecording = false,
        accessibility = false,
        inputMonitoring = false;

  final bool screenRecording;
  final bool accessibility;
  final bool inputMonitoring;

  int get readyCount =>
      (screenRecording ? 1 : 0) +
      (accessibility ? 1 : 0) +
      (inputMonitoring ? 1 : 0);

  bool get allReady => readyCount == 3;

  @override
  bool operator ==(Object other) {
    return other is VibePermissionSnapshot &&
        other.screenRecording == screenRecording &&
        other.accessibility == accessibility &&
        other.inputMonitoring == inputMonitoring;
  }

  @override
  int get hashCode =>
      Object.hash(screenRecording, accessibility, inputMonitoring);
}

typedef VibePermissionProbe = VibePermissionSnapshot Function();
typedef VibePermissionRequester = Future<void> Function(
    VibePermissionKind kind);

/// Re-registers the main window with [rustDeskWinManager] when woken directly
/// by native macOS AppKit (e.g. menu bar "Check for Updates…") so closing the
/// last remote session window cannot terminate a visible main window.
Future<void> ensureMainWindowRegisteredForNativeWake({
  RustDeskMultiWindowManager? winManager,
}) async {
  final manager = winManager ?? rustDeskWinManager;
  if (!manager.getActiveWindows().contains(kMainWindowId)) {
    await manager.registerActiveWindow(kMainWindowId);
  }
}

/// Live macOS Starport Workbench ("我的设备" + "本机设置" + 权限自检).
///
/// Mounted inside `DesktopHomePage` on macOS while keeping all main-window
/// IPC handlers, service state, deep links, and window listeners intact.
class VibeHomeWorkbench extends StatefulWidget {
  const VibeHomeWorkbench({
    super.key,
    this.permissionProbe,
    this.permissionRequester,
    this.updateController,
    this.kvmController,
    this.deskSyncController,
    this.tailscaleController,
    this.authService,
    this.passLinkCoordinator,
    this.devicesController,
    this.onNotice,
    this.onConnectExecutor,
    this.bindNativeMenuChannel = true,
    this.enableLiveRuntime = true,
  });

  /// Registered by the active macOS workbench so external callers of
  /// `DesktopTabPage.onAddSetting` / `DesktopSettingPage.switch2page` route
  /// smoothly into the unified Starport shell without spawning a legacy tabbar.
  static void Function(SettingsTabKey initialPage)? activeOpenSettingsHandler;

  /// Registered by the active macOS workbench so remote diagnostics or security
  /// dialogs can jump straight to Local Settings -> Tailscale Tunnel Reuse.
  static VoidCallback? activeOpenTailscaleSettingsHandler;

  final VibePermissionProbe? permissionProbe;
  final VibePermissionRequester? permissionRequester;
  final VibeUpdateController? updateController;
  final VibeKvmController? kvmController;
  final VibeDeskSyncController? deskSyncController;
  final VibeTailscaleController? tailscaleController;
  final VibeAuthService? authService;
  final VibePassLinkCoordinator? passLinkCoordinator;
  final VibeDevicesController? devicesController;
  final ValueChanged<String>? onNotice;
  final Future<void> Function(
    String peerId,
    VibeConnectAction action, {
    required bool takeoverActiveSession,
  })? onConnectExecutor;
  final bool bindNativeMenuChannel;
  final bool enableLiveRuntime;

  @override
  State<VibeHomeWorkbench> createState() => _VibeHomeWorkbenchState();
}

class _VibeHomeWorkbenchState extends State<VibeHomeWorkbench>
    with WidgetsBindingObserver {
  static const MethodChannel _macHostChannel = MethodChannel('viberemote/host');

  late final VibeAuthService _authService;
  late final VibePassLinkCoordinator _passLinkCoordinator;
  late final VibeDevicesController _devicesController;
  late final bool _ownsDevicesController;
  late final VibeUpdateController _updateController;
  late final bool _ownsUpdateController;
  late final VibeKvmController _kvmController;
  late final bool _ownsKvmController;
  late final VibeDeskSyncController _deskSyncController;
  late final bool _ownsDeskSyncController;
  late final VibeTailscaleController _tailscaleController;
  late final bool _ownsTailscaleController;
  final GlobalKey _deskSyncSectionKey = GlobalKey();
  final GlobalKey _tailscaleSectionKey = GlobalKey();
  late final RxBool _svcStopped;

  Timer? _statusTimer;
  Worker? _svcStoppedWorker;
  Worker? _svcStatusWorker;
  Worker? _userNameWorker;

  VibeHomeNavTab _activeNav = VibeHomeNavTab.devices;
  VibePermissionSnapshot _permissions = const VibePermissionSnapshot.none();
  String _gatewayHost = '';
  bool _apiServerConfigured = false;
  bool _hasWhitelist = false;
  bool _hasPermanentPassword = false;
  bool _pollingRuntime = false;
  bool _queryingPermanentPassword = false;
  bool _watchingInputMonitoring = false;
  bool _updateDialogOpen = false;
  bool _passDialogOpen = false;
  bool _kvmSetupDialogOpen = false;
  bool _kvmPasswordDialogOpen = false;
  String? _activeTofuDialogTraceId;
  bool _pkChangedDialogOpen = false;
  bool _boundNativeMenuChannel = false;
  SvcStatus _lastSvcStatus = SvcStatus.connecting;
  VibeTrayMenuSnapshot? _lastTraySnapshot;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _authService = widget.authService ?? VibeAuthService.instance;
    _passLinkCoordinator =
        widget.passLinkCoordinator ?? VibePassLinkCoordinator.instance;
    _svcStopped = Get.isRegistered<RxBool>(tag: 'stop-service')
        ? Get.find<RxBool>(tag: 'stop-service')
        : false.obs;
    _lastSvcStatus = stateGlobal.svcStatus.value;
    _permissions = _probePermissions();

    _ownsUpdateController = widget.updateController == null;
    _updateController = widget.updateController ?? VibeUpdateController();
    _updateController.addListener(_onUpdateChanged);
    if (widget.enableLiveRuntime) {
      unawaited(_updateController.initialize());
    }

    _ownsKvmController = widget.kvmController == null;
    _kvmController = widget.kvmController ??
        VibeKvmController(onDragFeedback: _handleKvmDragFeedback);
    _kvmController.addListener(_onKvmChanged);
    if (widget.enableLiveRuntime) {
      unawaited(_kvmController.initialize());
    }

    _ownsDeskSyncController = widget.deskSyncController == null;
    _deskSyncController = widget.deskSyncController ?? VibeDeskSyncController();
    if (widget.enableLiveRuntime) {
      unawaited(_deskSyncController.initialize());
    }

    _ownsTailscaleController = widget.tailscaleController == null;
    _tailscaleController =
        widget.tailscaleController ?? VibeTailscaleController();
    _tailscaleController.addListener(_onTailscaleChanged);
    if (widget.enableLiveRuntime) {
      unawaited(_tailscaleController.initialize());
    }

    _ownsDevicesController = widget.devicesController == null;
    _devicesController = widget.devicesController ??
        VibeDevicesController.live(
          onUnauthorized: _handleAuthExpired,
          onReleaseHint: (hint) => _updateController.onServerReleaseHint(
            version: hint.version,
            buildNumber: hint.buildNumber,
          ),
        );
    _devicesController.addListener(_onDevicesChanged);
    if (widget.enableLiveRuntime) {
      _devicesController.attachLiveRuntime();
      _devicesController.refresh();
    }

    if (isMacOS && !isWeb && widget.bindNativeMenuChannel) {
      _macHostChannel.setMethodCallHandler(_handleMacHostMethodCall);
      _boundNativeMenuChannel = true;
      if (widget.enableLiveRuntime) {
        unawaited(_drainPendingMacHostMethod());
        _syncNativeStatusBarMenu(force: true);
      }
    }

    _authService.addListener(_onAuthChanged);
    _passLinkCoordinator.addListener(_onPassLinkChanged);
    if (widget.enableLiveRuntime) {
      _refreshAuthState();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeShowPassActivationDialog();
    });

    if (widget.enableLiveRuntime) {
      gFFI.serverModel.addListener(_onServerModelChanged);

      _svcStoppedWorker = ever<bool>(_svcStopped, (_) {
        _syncNativeStatusBarMenu();
        if (mounted) setState(() {});
      });
      _svcStatusWorker = ever<SvcStatus>(stateGlobal.svcStatus, (next) {
        final becameReady =
            _lastSvcStatus != SvcStatus.ready && next == SvcStatus.ready;
        _lastSvcStatus = next;
        if (becameReady) {
          _refreshPermanentPasswordState();
        }
        _syncNativeStatusBarMenu();
        if (mounted) setState(() {});
      });
      _userNameWorker = ever<String>(gFFI.userModel.userName, (_) {
        if (mounted) setState(() {});
      });

      VibeHomeWorkbench.activeOpenSettingsHandler = _handleExternalOpenSettings;
      VibeHomeWorkbench.activeOpenTailscaleSettingsHandler =
          _openTailscaleSettings;

      _refreshPermanentPasswordState();
      _statusTimer = periodic_immediate(const Duration(seconds: 1), () async {
        await _pollRuntimeState();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_boundNativeMenuChannel) {
      _macHostChannel.setMethodCallHandler(null);
      _boundNativeMenuChannel = false;
    }
    if (VibeHomeWorkbench.activeOpenSettingsHandler ==
        _handleExternalOpenSettings) {
      VibeHomeWorkbench.activeOpenSettingsHandler = null;
    }
    if (VibeHomeWorkbench.activeOpenTailscaleSettingsHandler ==
        _openTailscaleSettings) {
      VibeHomeWorkbench.activeOpenTailscaleSettingsHandler = null;
    }
    _statusTimer?.cancel();
    _svcStoppedWorker?.dispose();
    _svcStatusWorker?.dispose();
    _userNameWorker?.dispose();
    if (widget.enableLiveRuntime) {
      gFFI.serverModel.removeListener(_onServerModelChanged);
    }
    _passLinkCoordinator.removeListener(_onPassLinkChanged);
    _authService.removeListener(_onAuthChanged);
    _updateController.removeListener(_onUpdateChanged);
    if (_ownsUpdateController) {
      _updateController.dispose();
    }
    _kvmController.removeListener(_onKvmChanged);
    if (_ownsKvmController) {
      _kvmController.dispose();
    }
    if (_ownsDeskSyncController) {
      _deskSyncController.dispose();
    }
    _tailscaleController.removeListener(_onTailscaleChanged);
    if (_ownsTailscaleController) {
      _tailscaleController.dispose();
    }
    _devicesController.removeListener(_onDevicesChanged);
    if (_ownsDevicesController) {
      _devicesController.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.enableLiveRuntime) {
      _syncNativeStatusBarMenu(localeOverride: context.vibeLocale);
      _kvmController.syncNativePresentation();
      _deskSyncController.syncNativePresentation();
    }
  }

  int get _activeIncomingSessionCount {
    final videoCount = stateGlobal.videoConnCount.value;
    final clientCount =
        gFFI.serverModel.clients.where((c) => !c.disconnected).length;
    return math.max(videoCount, clientCount);
  }

  void _syncNativeStatusBarMenu({
    bool force = false,
    VibeLocale? localeOverride,
  }) {
    if (!isMacOS || isWeb || !widget.bindNativeMenuChannel) return;
    final locale = localeOverride ?? VibeL10n.locale;
    final snapshot = VibeTrayMenuSnapshot.fromDevices(
      allowIncoming: !_svcStopped.value,
      svcStatus: stateGlobal.svcStatus.value,
      activeIncomingCount: _activeIncomingSessionCount,
      devices: _devicesController.devices,
      locale: locale,
    );
    if (!force && snapshot == _lastTraySnapshot) return;
    _lastTraySnapshot = snapshot;
    final payload = snapshot.toChannelPayload(VibeL10n.stringsFor(locale));
    unawaited(
      _macHostChannel
          .invokeMethod<dynamic>('vibeUpdateStatusBarMenu', payload)
          .catchError((_) => null),
    );
  }

  void _onUpdateChanged() {
    if (mounted) setState(() {});
  }

  void _onKvmChanged() {
    if (!mounted) return;
    if (_kvmController.state.needsPassword && !_kvmPasswordDialogOpen) {
      unawaited(_showKvmPasswordDialog());
    }
    setState(() {});
  }

  void _handleKvmDragFeedback(String message, {required bool isError}) {
    if (!mounted || message.trim().isEmpty) return;
    showToast(message);
  }

  Future<bool> _ensureKvmControllerPermissions() async {
    final latest = _probePermissions();
    if (latest != _permissions && mounted) {
      setState(() => _permissions = latest);
    }
    if (latest.accessibility && latest.inputMonitoring) {
      return true;
    }
    if (!mounted) return false;
    final granted = await showVibeKvmPermissionDialog(
      context,
      probePermissions: () => _probePermissions(),
      onRequestPermission: (kind) async {
        await _requestPermission(kind);
      },
    );
    if (!mounted) return false;
    final rechecked = _probePermissions();
    if (rechecked != _permissions) {
      setState(() => _permissions = rechecked);
    }
    return granted == true &&
        rechecked.accessibility &&
        rechecked.inputMonitoring;
  }

  Future<void> _handleKvmPrimaryAction(VibeDeviceItem device) async {
    final kvm = _kvmController.state;
    if (kvm.isRunningForPeer(device.id)) {
      switch (kvm.status) {
        case VibeKvmStatus.connecting:
          await _kvmController.stopSharing();
          return;
        case VibeKvmStatus.paused:
          await _kvmController.resumeSharing();
          return;
        case VibeKvmStatus.activeLocal:
        case VibeKvmStatus.activeRemote:
          await _kvmController.switchFocus();
          return;
        case VibeKvmStatus.idle:
        case VibeKvmStatus.error:
          break;
      }
    }

    final permitted = await _ensureKvmControllerPermissions();
    if (!permitted || !mounted) return;

    if (!_kvmController.hasSavedLayout(device.id)) {
      await _handleKvmConfigure(device);
      return;
    }

    await _kvmController.startSharing(
      peerId: device.id,
      peerName: device.displayTitle,
    );
  }

  Future<void> _handleKvmConfigure(VibeDeviceItem device) async {
    if (!mounted || _kvmSetupDialogOpen) return;
    _kvmSetupDialogOpen = true;
    try {
      final displays = await _kvmController.refreshLocalDisplays();
      if (!mounted) return;
      final isLive = _kvmController.state.isRunningForPeer(device.id);
      final result = await showVibeKvmSetupDialog(
        context,
        peerId: device.id,
        peerName: device.displayTitle,
        localDisplays: displays,
        remoteDisplays: _kvmController.remoteDisplaysForPeer(device.id),
        initialLayout: _kvmController.layoutForPeer(device.id),
        initialPreferThunderbolt: _kvmController.preferThunderboltBridge,
        initialDragDropEnabled: _kvmController.dragDropEnabled,
        isLiveSession: isLive,
        onRedetectDisplays: _kvmController.refreshLocalDisplays,
        onOpenDeskSyncSettings:
            _deskSyncController.isSupported ? _openDeskSyncSettings : null,
      );
      if (result == null || !mounted) return;

      await _kvmController.saveLayout(
        device.id,
        result.layout,
        preferThunderboltBridge: result.preferThunderboltBridge,
        dragDropEnabled: result.dragDropEnabled,
      );
      if (!mounted) return;

      if (result.startOrApplyLive && !isLive) {
        final permitted = await _ensureKvmControllerPermissions();
        if (!permitted || !mounted) return;
        await _kvmController.startSharing(
          peerId: device.id,
          peerName: device.displayTitle,
          layout: result.layout,
        );
      } else {
        showToast(
          isLive
              ? context.vibeL10n.kvmToastLayoutApplied
              : context.vibeL10n.kvmToastLayoutSaved,
        );
      }
    } finally {
      _kvmSetupDialogOpen = false;
    }
  }

  Future<void> _handleKvmConfigureActivePeer() async {
    final activeId = _kvmController.state.peerId;
    if (activeId.isEmpty || !mounted) return;
    final matched = _devicesController.devices.firstWhereOrNull(
      (d) => trimID(d.id) == trimID(activeId),
    );
    final device = matched ??
        VibeDeviceItem(
          id: activeId,
          alias: _kvmController.state.peerName,
          platform: kPeerPlatformMacOS,
          online: true,
        );
    await _handleKvmConfigure(device);
  }

  Future<void> _showKvmPasswordDialog() async {
    if (!mounted || _kvmPasswordDialogOpen) return;
    _kvmPasswordDialogOpen = true;
    final peerName = _kvmController.state.peerName.isNotEmpty
        ? _kvmController.state.peerName
        : _kvmController.state.peerId;
    final pwController = TextEditingController();
    var remember = true;
    try {
      final submitted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          final glass = VibeGlassTheme.of(ctx);
          final l10n = ctx.vibeL10n;
          return StatefulBuilder(
            builder: (ctx, setDialogState) {
              return Dialog(
                backgroundColor: Colors.transparent,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 400),
                  child: Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: glass.isDark
                          ? const Color.fromRGBO(28, 38, 60, 0.96)
                          : const Color.fromRGBO(255, 255, 255, 0.96),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: glass.isDark
                            ? glass.glassBorderInner
                            : glass.glassBorderOuter,
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          l10n.kvmPasswordDialogTitle(peerName),
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: glass.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          l10n.kvmPasswordDialogSubtitle,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: glass.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          controller: pwController,
                          obscureText: true,
                          autofocus: true,
                          decoration: InputDecoration(
                            hintText: l10n.kvmPasswordHint,
                          ),
                          onSubmitted: (_) {
                            if (pwController.text.isNotEmpty) {
                              Navigator.of(ctx).pop(true);
                            }
                          },
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Checkbox(
                              value: remember,
                              onChanged: (v) =>
                                  setDialogState(() => remember = v ?? true),
                            ),
                            Expanded(
                              child: Text(
                                l10n.kvmPasswordRemember,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: glass.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            VibeGlassDialogButton(
                              label: l10n.commonCancel,
                              variant: VibeGlassButtonVariant.secondary,
                              onPressed: () => Navigator.of(ctx).pop(false),
                            ),
                            const SizedBox(width: 8),
                            VibeGlassDialogButton(
                              label: l10n.kvmPasswordSubmit,
                              variant: VibeGlassButtonVariant.primary,
                              onPressed: () {
                                if (pwController.text.isEmpty) return;
                                Navigator.of(ctx).pop(true);
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      );
      if (submitted == true && pwController.text.isNotEmpty) {
        await _kvmController.submitPassword(
          pwController.text,
          remember: remember,
        );
      } else {
        await _kvmController.stopSharing();
      }
    } finally {
      pwController.dispose();
      _kvmPasswordDialogOpen = false;
    }
  }

  Future<void> _drainPendingMacHostMethod() async {
    await _updateController.initialize();
    if (!mounted) return;
    try {
      final pending = await _macHostChannel
          .invokeMethod<String>('vibeConsumePendingHostMethod');
      if (mounted && pending != null && pending.isNotEmpty) {
        await _dispatchMacHostMethod(pending);
      }
    } catch (_) {}
    if (!mounted) return;
    try {
      final rawEvents = await _macHostChannel
          .invokeMethod<List<dynamic>>('vibeConsumePendingHostEvents');
      if (!mounted || rawEvents == null) return;
      for (final item in rawEvents) {
        if (!mounted || item is! Map) continue;
        final method = item['method']?.toString() ?? '';
        if (method.isEmpty) continue;
        await _dispatchMacHostMethod(method, arguments: item['arguments']);
      }
    } catch (_) {}
  }

  Future<dynamic> _handleMacHostMethodCall(MethodCall call) async {
    await _dispatchMacHostMethod(call.method, arguments: call.arguments);
    return null;
  }

  VibeConnectAction _parseTrayConnectAction(String raw) {
    return switch (raw) {
      'fileTransfer' => VibeConnectAction.fileTransfer,
      'terminal' => VibeConnectAction.terminal,
      'portForward' => VibeConnectAction.portForward,
      _ => VibeConnectAction.desktop,
    };
  }

  Future<void> _dispatchMacHostMethod(
    String method, {
    dynamic arguments,
  }) async {
    if (method == 'vibeSystemWakeOrNetworkChanged') {
      final reason = (arguments is Map ? arguments['reason']?.toString() : null)
              ?.trim() ??
          'wake';
      final normalizedReason = reason.isEmpty ? 'wake' : reason;
      unawaited(_devicesController.refresh(quiet: true));
      unawaited(_pollRuntimeState());
      unawaited(
        rustDeskWinManager.broadcastWakeOrNetworkChanged(normalizedReason),
      );
      return;
    }
    if (method == 'vibeTrayConnect') {
      if (arguments is! Map) return;
      final id = arguments['id']?.toString().trim() ?? '';
      if (id.isEmpty || !mounted) return;
      final action = _parseTrayConnectAction(
        arguments['action']?.toString() ?? 'desktop',
      );
      // Native status-bar quick connect dispatches with `activateWindow: false`
      // while the main workbench may be hidden; never await a modal dialog in
      // an invisible main window — open the visible remote window directly and
      // let the P2P `vibe-remote-occupied` handshake present the takeover modal.
      await _handleConnect(id, action, skipCardPreCheck: true);
      return;
    }
    if (method == 'vibeTrayToggleIncoming') {
      if (arguments is! Map) return;
      final allowIncoming = arguments['allowIncoming'] == true;
      await _handleToggleService(
        allowIncoming,
        showWindowAfterAuth: false,
      );
      return;
    }
    if (method == 'vibeTrayOpenWorkbench') {
      await ensureMainWindowRegisteredForNativeWake();
      if (!mounted) return;
      if (_activeNav != VibeHomeNavTab.devices) {
        setState(() {
          _activeNav = VibeHomeNavTab.devices;
        });
      }
      return;
    }
    if (method == 'vibeKvmTrayAction') {
      if (arguments is! Map) return;
      final action = arguments['action']?.toString() ?? '';
      switch (action) {
        case 'switchFocus':
          await _kvmController.switchFocus();
          return;
        case 'pause':
          await _kvmController.pauseSharing();
          return;
        case 'resume':
          await _kvmController.resumeSharing();
          return;
        case 'stop':
          await _kvmController.stopSharing();
          return;
        case 'openSetup':
          await ensureMainWindowRegisteredForNativeWake();
          if (!mounted) return;
          if (_activeNav != VibeHomeNavTab.devices) {
            setState(() => _activeNav = VibeHomeNavTab.devices);
          }
          await _handleKvmConfigureActivePeer();
          return;
      }
      return;
    }
    if (method == 'vibeKvmDragCancel') {
      final dragId =
          (arguments is Map ? arguments['dragId']?.toString() : null) ?? '';
      await _kvmController.cancelDrag(dragId);
      return;
    }
    if (method == 'vibeDeskSyncHotkeyTriggered') {
      final slot =
          (arguments is Map ? arguments['slot']?.toString() : null) ?? '';
      if (slot.isNotEmpty) {
        await _deskSyncController.handleNativeHotkey(slot);
      }
      return;
    }
    if (method == 'vibeDeskSyncTrayAction') {
      if (arguments is! Map) return;
      final action = arguments['action']?.toString() ?? '';
      if (action == 'openSettings') {
        await ensureMainWindowRegisteredForNativeWake();
        if (!mounted) return;
        _openDeskSyncSettings();
        return;
      }
      final autoEndSecs =
          (arguments['autoEndSecs'] as num?)?.toInt() ?? 0;
      await _deskSyncController.handleNativeMenuAction(
        action,
        autoEndSecs: autoEndSecs,
      );
      return;
    }
    if (method == 'vibeOpenSettings') {
      await ensureMainWindowRegisteredForNativeWake();
      if (!mounted) return;
      _handleExternalOpenSettings(SettingsTabKey.general);
      return;
    }
    if (method != 'vibeTriggerCheckUpdate' &&
        method != 'vibeOpenUpdateDialog') {
      return;
    }
    await _updateController.initialize();
    if (!mounted) return;
    await ensureMainWindowRegisteredForNativeWake();
    if (!mounted) return;
    if (method == 'vibeTriggerCheckUpdate') {
      unawaited(_handleManualCheckUpdate());
    } else if (method == 'vibeOpenUpdateDialog') {
      final phase = _updateController.state.effectivePhase;
      if (phase == VibeUpdatePhase.idle || phase == VibeUpdatePhase.error) {
        unawaited(_handleManualCheckUpdate());
      } else {
        unawaited(_handleOpenUpdateDialog());
      }
    }
  }

  Future<void> _handleManualCheckUpdate() async {
    if (!mounted) return;
    if (!_updateController.isSupported) {
      showToast(context.vibeL10n.workbenchToastUpdaterUnconfigured);
      return;
    }
    final phase = _updateController.state.effectivePhase;
    final alreadyActive = _updateController.state.isTransferInFlight ||
        phase == VibeUpdatePhase.readyToInstall;
    if (!alreadyActive) {
      unawaited(_updateController.checkForUpdates(manual: true));
    }
    await _handleOpenUpdateDialog();
  }

  Future<void> _handleOpenUpdateDialog() async {
    if (!mounted || _updateDialogOpen || !_updateController.isSupported) return;
    _updateDialogOpen = true;
    try {
      await showVibeUpdateDialog(context, controller: _updateController);
    } finally {
      _updateDialogOpen = false;
    }
  }

  void _emitNotice(String message) {
    if (widget.onNotice != null) {
      widget.onNotice!(message);
    } else {
      showToast(message);
    }
  }

  void _onPassLinkChanged() {
    if (!mounted) return;
    if (WidgetsBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      unawaited(_maybeShowPassActivationDialog());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeShowPassActivationDialog();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  Future<void> _maybeShowPassActivationDialog() async {
    if (!mounted || _passDialogOpen) return;
    final pendingCode = _passLinkCoordinator.peekPendingCode();
    if (pendingCode == null || pendingCode.isEmpty) return;

    _passDialogOpen = true;
    final isCurrentlyLoggedIn = widget.enableLiveRuntime
        ? (_authService.isLoggedIn || gFFI.userModel.isLogin)
        : _authService.isLoggedIn;
    final currentUserName = _authService.currentUser?.effectiveDisplayName ??
        (widget.enableLiveRuntime ? gFFI.userModel.displayNameOrUserName : '');
    final isDark = Theme.of(context).brightness == Brightness.dark;
    VibeLoginResult? result;
    try {
      result = await showGeneralDialog<VibeLoginResult?>(
        context: context,
        barrierDismissible: true,
        barrierLabel: context.vibeL10n.passDialogTitle,
        barrierColor: Colors.black.withAlpha(isDark ? 145 : 75),
        transitionDuration: const Duration(milliseconds: 160),
        pageBuilder: (ctx, animation, secondaryAnimation) =>
            _VibePassActivationDialog(
          authService: _authService,
          pendingCode: pendingCode,
          isAuthenticated: isCurrentlyLoggedIn,
          currentUserName: currentUserName,
        ),
      );
    } finally {
      _passDialogOpen = false;
    }

    if (!mounted) return;
    if (result != null) {
      // Only clear if the coordinator still holds this code (preserve a newer
      // link that may have arrived while activating).
      if (_passLinkCoordinator.peekPendingCode() == pendingCode) {
        _passLinkCoordinator.clearPendingCode();
      }
      unawaited(_devicesController.refresh());
      if (_authService.isAdmin) {
        unawaited(_authService.fetchInvites().catchError((_) => const <VibeInviteItem>[]));
        unawaited(_authService.fetchAdminPasses().catchError((_) => const <VibeAccessPassItem>[]));
      }
      _emitNotice(
        context.vibeL10n.passDialogWelcomeToast(result.user.effectiveDisplayName),
      );
    } else {
      if (_passLinkCoordinator.peekPendingCode() == pendingCode) {
        _passLinkCoordinator.clearPendingCode();
      }
    }

    if (mounted && _passLinkCoordinator.hasPendingCode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeShowPassActivationDialog();
      });
    }
  }

  void _onAuthChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshAuthState() async {
    final me = await _authService.refreshProfile(quiet: true);
    if (mounted && me != null && _authService.isAdmin) {
      try {
        await _authService.fetchInvites();
      } catch (_) {}
      try {
        await _authService.fetchAdminPasses();
      } catch (_) {}
    }
  }

  void _handleAuthExpired() {
    if (!mounted) return;
    _authService.handleSessionExpired();
    showToast(context.vibeL10n.workbenchToastSessionExpired);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed && mounted) {
      final refreshed = _probePermissions();
      if (refreshed != _permissions) {
        setState(() {
          _permissions = refreshed;
        });
      }
      unawaited(_updateController.onAppResumed());
      unawaited(_deskSyncController.onAppResumed());
      unawaited(_devicesController.refresh(quiet: true));
    }
  }

  void _onDevicesChanged() {
    _syncNativeStatusBarMenu();
    if (mounted) setState(() {});
  }

  void _onServerModelChanged() {
    if (mounted) {
      _devicesController.recompute();
      _syncNativeStatusBarMenu();
      setState(() {});
    }
  }

  void _handleExternalOpenSettings(SettingsTabKey initialPage) {
    if (!mounted) return;
    setState(() {
      _activeNav = VibeHomeNavTab.settings;
    });
  }

  void _openDeskSyncSettings() {
    if (!mounted) return;
    if (_activeNav != VibeHomeNavTab.settings) {
      setState(() {
        _activeNav = VibeHomeNavTab.settings;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final targetCtx = _deskSyncSectionKey.currentContext;
      if (targetCtx != null && mounted) {
        unawaited(
          Scrollable.ensureVisible(
            targetCtx,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            alignment: 0.08,
          ),
        );
      }
    });
  }

  void _openTailscaleSettings() {
    if (!mounted) return;
    if (_activeNav != VibeHomeNavTab.settings) {
      setState(() {
        _activeNav = VibeHomeNavTab.settings;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final targetCtx = _tailscaleSectionKey.currentContext;
      if (targetCtx != null && mounted) {
        unawaited(
          Scrollable.ensureVisible(
            targetCtx,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            alignment: 0.08,
          ),
        );
      }
    });
  }

  void _onTailscaleChanged() {
    if (!mounted) return;
    setState(() {});
    _maybePresentTailscaleSecurityDialogs();
  }

  void _bringMainWindowToFrontForSecurityDialog() {
    if (!isDesktop || isWeb || !widget.bindNativeMenuChannel) return;
    try {
      unawaited(windowOnTop(null));
    } catch (_) {}
  }

  void _maybePresentTailscaleSecurityDialogs() {
    if (!mounted) return;

    final tofu = _tailscaleController.activeTofuRequest;
    if (tofu != null && _activeTofuDialogTraceId != tofu.traceId) {
      _activeTofuDialogTraceId = tofu.traceId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _bringMainWindowToFrontForSecurityDialog();
        unawaited(
          showVibeTailscaleTofuDialog(
            context,
            request: tofu,
            onDecision: (accept) =>
                _tailscaleController.submitTofuDecision(tofu.traceId, accept),
          ).whenComplete(() {
            if (_activeTofuDialogTraceId == tofu.traceId) {
              _activeTofuDialogTraceId = null;
            }
          }),
        );
      });
      return;
    }

    final pkAlert = _tailscaleController.activePkChangedAlert;
    if (pkAlert != null && !_pkChangedDialogOpen) {
      _pkChangedDialogOpen = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _bringMainWindowToFrontForSecurityDialog();
        unawaited(
          showVibeTailscalePkChangedDialog(
            context,
            alert: pkAlert,
            onManageTrustedCache: _openTailscaleSettings,
            onDismissed: () => _tailscaleController.dismissPkChangedAlert(),
          ).whenComplete(() {
            _pkChangedDialogOpen = false;
          }),
        );
      });
    }
  }

  VibePermissionSnapshot _probePermissions({bool onlyMissing = false}) {
    if (widget.permissionProbe != null) {
      return widget.permissionProbe!();
    }
    final screenRecording = (onlyMissing && _permissions.screenRecording)
        ? true
        : bind.mainIsCanScreenRecording(prompt: false);
    final accessibility = (onlyMissing && _permissions.accessibility)
        ? true
        : bind.mainIsProcessTrusted(prompt: false);
    // `mainIsCanInputMonitoring` writes an `NSLog` line in `macos.mm` on every
    // call; in periodic ticks only probe it while actively awaiting a grant
    // requested by the user (app-resume always performs a full re-probe).
    final inputMonitoring = (onlyMissing &&
            (_permissions.inputMonitoring || !_watchingInputMonitoring))
        ? _permissions.inputMonitoring
        : bind.mainIsCanInputMonitoring(prompt: false);
    if (inputMonitoring) {
      _watchingInputMonitoring = false;
    }
    return VibePermissionSnapshot(
      screenRecording: screenRecording,
      accessibility: accessibility,
      inputMonitoring: inputMonitoring,
    );
  }

  Future<void> _requestPermission(VibePermissionKind kind) async {
    if (widget.permissionRequester != null) {
      await widget.permissionRequester!(kind);
    } else {
      switch (kind) {
        case VibePermissionKind.screenRecording:
          bind.mainIsCanScreenRecording(prompt: true);
          await launchUrl(Uri.parse(
              'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture'));
          break;
        case VibePermissionKind.accessibility:
          bind.mainIsProcessTrusted(prompt: true);
          await launchUrl(Uri.parse(
              'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'));
          break;
        case VibePermissionKind.inputMonitoring:
          _watchingInputMonitoring = true;
          bind.mainIsCanInputMonitoring(prompt: true);
          await launchUrl(Uri.parse(
              'x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent'));
          break;
      }
    }
    if (!mounted) return;
    final refreshed = _probePermissions();
    if (refreshed != _permissions) {
      setState(() {
        _permissions = refreshed;
      });
    }
  }

  Future<void> _refreshPermanentPasswordState() async {
    if (!mounted || _queryingPermanentPassword) return;
    _queryingPermanentPassword = true;
    try {
      final hasPw =
          (await bind.mainGetCommon(key: 'permanent-password-set')) == 'true';
      if (mounted && hasPw != _hasPermanentPassword) {
        setState(() {
          _hasPermanentPassword = hasPw;
        });
      }
    } catch (_) {
    } finally {
      _queryingPermanentPassword = false;
    }
  }

  Future<void> _pollRuntimeState() async {
    if (!mounted || _pollingRuntime) return;
    _pollingRuntime = true;
    try {
      try {
        final rawStatus = await bind.mainGetConnectStatus();
        final status = jsonDecode(rawStatus) as Map<String, dynamic>;
        final statusNum = status['status_num'] as int? ?? -1;
        if (statusNum == 0) {
          stateGlobal.svcStatus.value = SvcStatus.connecting;
        } else if (statusNum == 1) {
          stateGlobal.svcStatus.value = SvcStatus.ready;
        } else {
          stateGlobal.svcStatus.value = SvcStatus.notReady;
        }
        if (status['video_conn_count'] is int) {
          stateGlobal.videoConnCount.value = status['video_conn_count'] as int;
        }
      } catch (_) {}

      // Only poll missing macOS TCC permissions (and input monitoring only
      // while actively watching after user clicked authorize); app-resume
      // always runs a full re-probe to catch external changes.
      final nextPerms = _permissions.allReady
          ? _permissions
          : _probePermissions(onlyMissing: true);
      String nextGateway = _gatewayHost;
      bool nextApiConfigured = _apiServerConfigured;
      bool nextWhitelist = _hasWhitelist;

      try {
        final rendezvous =
            await bind.mainGetOption(key: 'custom-rendezvous-server');
        final apiServer = await bind.mainGetApiServer();
        nextGateway = (rendezvous.trim().isEmpty && apiServer.trim().isEmpty)
            ? ''
            : sanitizeGatewayHost(rendezvous, apiServer);
        nextApiConfigured = apiServer.trim().isNotEmpty;
        nextWhitelist = idWhitelistNotEmpty() || whitelistNotEmpty();
      } catch (_) {}

      if (!mounted) return;
      _syncNativeStatusBarMenu();
      if (nextPerms != _permissions ||
          nextGateway != _gatewayHost ||
          nextApiConfigured != _apiServerConfigured ||
          nextWhitelist != _hasWhitelist) {
        setState(() {
          _permissions = nextPerms;
          _gatewayHost = nextGateway;
          _apiServerConfigured = nextApiConfigured;
          _hasWhitelist = nextWhitelist;
        });
      }
    } finally {
      _pollingRuntime = false;
    }
  }

  String get _effectiveLocalDeviceId {
    final fromController = _devicesController.myDeviceId;
    if (fromController.isNotEmpty) return fromController;
    if (widget.enableLiveRuntime) {
      return trimID(gFFI.serverModel.serverId.text);
    }
    return '';
  }

  Future<void> _handleConnect(
    String peerId,
    VibeConnectAction action, {
    bool takeoverActiveSession = false,
    bool skipCardPreCheck = false,
  }) async {
    final trimmed = trimID(peerId);
    if (trimmed.isEmpty) return;

    var resolvedTakeover = takeoverActiveSession;
    if (!skipCardPreCheck &&
        !resolvedTakeover &&
        action == VibeConnectAction.desktop) {
      final target = _devicesController.devices
          .firstWhereOrNull((d) => trimID(d.id) == trimmed);
      final otherSessions =
          target?.otherRemoteSessions(_effectiveLocalDeviceId) ?? const [];
      if (otherSessions.isNotEmpty && mounted) {
        final confirmed = await showVibeTakeoverConfirmDialog(
          context,
          payload:
              VibeRemoteOccupiedPayload.fromRemoteSessions(otherSessions),
        );
        if (!confirmed || !mounted) return;
        resolvedTakeover = true;
      }
    }

    if (widget.onConnectExecutor != null) {
      await widget.onConnectExecutor!(
        trimmed,
        action,
        takeoverActiveSession: resolvedTakeover,
      );
      return;
    }

    await connect(
      context,
      trimmed,
      isFileTransfer: action == VibeConnectAction.fileTransfer,
      isTerminal: action == VibeConnectAction.terminal,
      isTcpTunneling: action == VibeConnectAction.portForward,
      takeoverActiveSession: resolvedTakeover,
    );
  }

  Future<void> _handleDisconnectAllRemoteSessions(VibeDeviceItem device) async {
    final result =
        await _devicesController.disconnectAllRemoteSessions(device.id);
    if (!mounted) return;
    final l10n = context.vibeL10n;
    if (result.ok) {
      if (!result.online) {
        _emitNotice(l10n.deviceDisconnectAllOfflineToast);
      } else if (result.cleared) {
        _emitNotice(l10n.deviceDisconnectAllSuccessToast);
      } else {
        _emitNotice(l10n.deviceDisconnectAllQueuedToast);
      }
    } else if (result.errorCode != 'IN_PROGRESS') {
      _emitNotice(l10n.deviceDisconnectAllFailedToast);
    }
  }

  Future<void> _handleToggleService(
    bool allowIncoming, {
    bool showWindowAfterAuth = true,
  }) async {
    await start_service(
      allowIncoming,
      showWindowAfterAuth: showWindowAfterAuth,
    );
    if (mounted) {
      final stopped = await mainGetBoolOption(kOptionStopService);
      _svcStopped.value = stopped;
      _syncNativeStatusBarMenu();
      setState(() {});
    }
  }

  Future<void> _handleCopyMyId() async {
    final id = gFFI.serverModel.serverId.text.trim();
    if (id.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: id));
    showToast(VibeL10n.current.commonCopied);
  }

  Future<void> _handleLogin() async {
    final res = await showVibeAuthModal(
      context,
      authService: _authService,
    );
    if ((res == true || _authService.isLoggedIn) && mounted) {
      await _devicesController.refresh();
      if (_authService.isAdmin) {
        try {
          await _authService.fetchInvites();
        } catch (_) {}
        try {
          await _authService.fetchAdminPasses();
        } catch (_) {}
      }
    }
  }

  Future<void> _handleOpenAccountCenter({
    bool initialCreateInvite = false,
    bool initialOpenPassCreator = false,
  }) async {
    if (!_authService.isLoggedIn && !gFFI.userModel.isLogin) {
      await _handleLogin();
      return;
    }
    if (_authService.currentUser == null) {
      await _authService.refreshProfile(quiet: true);
      if (!mounted) return;
      if (_authService.currentUser == null) {
        if (!gFFI.userModel.isLogin) {
          await _handleLogin();
        } else {
          showToast(context.vibeL10n.workbenchToastAccountLoadFailed);
        }
        return;
      }
    }
    await showVibeAccountCenterModal(
      context,
      authService: _authService,
      initialCreateInvite: initialCreateInvite,
      initialOpenPassCreator: initialOpenPassCreator,
      onDevicesMutated: () => _devicesController.refresh(),
      onSignedOut: () => _devicesController.refresh(),
    );
  }

  Future<void> _handleCopyInvite(VibeInviteItem item) async {
    await Clipboard.setData(ClipboardData(text: item.formattedCode));
    showToast(VibeL10n.current.workbenchToastInviteCopied(item.formattedCode));
  }

  Future<void> _handleLogout() async {
    await _authService.logout();
    if (mounted) {
      await _devicesController.refresh();
    }
  }

  Future<void> _handleCycleThemeMode() async {
    final current = MyTheme.getThemeModePreference();
    final next = switch (current) {
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
      ThemeMode.system => ThemeMode.light,
    };
    await MyTheme.changeDarkMode(next);
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.vibeL10n;
    final resolvedGatewayHost =
        _gatewayHost.isEmpty ? l10n.gatewayNotConfigured : _gatewayHost;
    final currentThemeMode = widget.enableLiveRuntime
        ? MyTheme.getThemeModePreference()
        : ThemeMode.light;
    final authUser = _authService.currentUser;
    final loggedIn = widget.enableLiveRuntime
        ? (_authService.isLoggedIn || gFFI.userModel.isLogin)
        : _authService.isLoggedIn;
    final displayName = authUser?.effectiveDisplayName ??
        (widget.enableLiveRuntime ? gFFI.userModel.displayNameOrUserName : '');
    final maskedPhone = authUser?.maskedPhone ?? '';
    return VibeHomeWorkbenchView(
      devices: _devicesController.devices,
      serverTime: _devicesController.serverTime,
      isLoading: widget.enableLiveRuntime ? !_devicesController.hasLoadedOnce : false,
      isRefreshing: _devicesController.isRefreshing,
      myId: widget.enableLiveRuntime ? gFFI.serverModel.serverId.text : '999888777',
      gatewayHost: resolvedGatewayHost,
      svcStatus: stateGlobal.svcStatus.value,
      svcStopped: _svcStopped.value,
      wssEnabled: _devicesController.wssEnabled,
      isLoggedIn: loggedIn,
      userName: displayName,
      maskedPhone: maskedPhone,
      isAdmin: _authService.isAdmin,
      adminInvites: _authService.invites,
      apiServerConfigured: _apiServerConfigured,
      hasWhitelist: _hasWhitelist,
      hasPermanentPassword: _hasPermanentPassword,
      permissions: _permissions,
      activeNav: _activeNav,
      themeMode: currentThemeMode,
      onSelectNav: (tab) {
        final leavingSettings = _activeNav == VibeHomeNavTab.settings &&
            tab == VibeHomeNavTab.devices;
        setState(() {
          _activeNav = tab;
        });
        if (leavingSettings && widget.enableLiveRuntime) {
          _refreshPermanentPasswordState();
          if (gFFI.userModel.isLogin &&
              bind.mainGetLocalOption(key: 'access_token').trim().isNotEmpty &&
              !_devicesController.vrApiActive) {
            _devicesController.refresh(quiet: true);
          }
        }
      },
      onToggleService: _handleToggleService,
      onRefreshDevices: () => _devicesController.refresh(),
      onConnect: _handleConnect,
      onConnectWithTakeover: (peerId, action, {required bool takeoverActiveSession}) {
        unawaited(
          _handleConnect(
            peerId,
            action,
            takeoverActiveSession: takeoverActiveSession,
            skipCardPreCheck: true,
          ),
        );
      },
      disconnectingDeviceIds: _devicesController.disconnectingDeviceIds,
      onDisconnectAllRemoteSessions: _handleDisconnectAllRemoteSessions,
      onCopyMyId: _handleCopyMyId,
      onLogin: _handleLogin,
      onLogout: _handleLogout,
      onOpenAccountCenter: () => _handleOpenAccountCenter(),
      onQuickCreateInvite: () =>
          _handleOpenAccountCenter(initialCreateInvite: true),
      onQuickCreatePass: () =>
          _handleOpenAccountCenter(initialOpenPassCreator: true),
      onCopyInvite: _handleCopyInvite,
      onOpenContact: () => showVibeContactModal(context),
      onRequestPermission: _requestPermission,
      onCycleThemeMode: _handleCycleThemeMode,
      kvmState: _kvmController.state,
      kvmSupported: _kvmController.isSupported,
      onKvmPrimaryAction: _handleKvmPrimaryAction,
      onKvmConfigure: _handleKvmConfigure,
      onKvmTogglePause: () {
        if (_kvmController.state.status == VibeKvmStatus.paused) {
          unawaited(_kvmController.resumeSharing());
        } else {
          unawaited(_kvmController.pauseSharing());
        }
      },
      onKvmStop: () => unawaited(_kvmController.stopSharing()),
      onKvmDismissError: _kvmController.dismissError,
      updateState:
          _updateController.isSupported ? _updateController.state : null,
      showSettingsUpdateDot: _updateController.showSidebarDot,
      showUpdateBanner: _updateController.showTopBanner,
      onCheckForUpdates:
          _updateController.isSupported ? _handleManualCheckUpdate : null,
      onOpenUpdateDialog:
          _updateController.isSupported ? _handleOpenUpdateDialog : null,
      onDismissUpdateBanner: _updateController.isSupported
          ? _updateController.dismissBannerForSession
          : null,
      tailscaleRunning: _tailscaleController.status.running,
      tailscalePolicy: _tailscaleController.config.policy,
      tailscaleTrustedPeerIds: _tailscaleController.trustedPeerIds,
      tailscaleDiscoveredPeers: _tailscaleController.discoveredPeers,
      isTailscaleScanning: _tailscaleController.isScanning,
      onScanTailnet: _tailscaleController.isSupported
          ? () => unawaited(_tailscaleController.triggerScan())
          : null,
      onConnectTailnetDiscovered: (peer) {
        final target = peer.connectTarget;
        if (target.isNotEmpty) {
          _handleConnect(target, VibeConnectAction.desktop);
        }
      },
      onStartWindowDrag: () => startDragging(true),
      onEndWindowDrag: () {
        if (isMacOS) setMovable(true, false);
      },
      onToggleMaximize: () {
        toggleMaximize(true).then((v) => stateGlobal.setMaximized(v));
      },
      localSettingsBuilder: (ctx) => VibeLocalSettingsPanel(
        permissions: _permissions,
        svcStopped: _svcStopped.value,
        gatewayHost: resolvedGatewayHost,
        wssEnabled: _devicesController.wssEnabled,
        svcStatus: stateGlobal.svcStatus.value,
        onToggleService: _handleToggleService,
        onRequestPermission: _requestPermission,
        onPasswordChanged: _refreshPermanentPasswordState,
        onOpenContact: () => showVibeContactModal(ctx),
        updateController:
            _updateController.isSupported ? _updateController : null,
        onCheckForUpdates:
            _updateController.isSupported ? _handleManualCheckUpdate : null,
        onOpenUpdateDialog:
            _updateController.isSupported ? _handleOpenUpdateDialog : null,
        deskSyncController:
            _deskSyncController.isSupported ? _deskSyncController : null,
        deskSyncSectionKey: _deskSyncSectionKey,
        tailscaleController:
            _tailscaleController.isSupported ? _tailscaleController : null,
        tailscaleSectionKey: _tailscaleSectionKey,
      ),
      settingsBuilder: (ctx) => VibeLocalSettingsPanel(
        permissions: _permissions,
        svcStopped: _svcStopped.value,
        gatewayHost: resolvedGatewayHost,
        wssEnabled: _devicesController.wssEnabled,
        svcStatus: stateGlobal.svcStatus.value,
        onToggleService: _handleToggleService,
        onRequestPermission: _requestPermission,
        onPasswordChanged: _refreshPermanentPasswordState,
        onOpenContact: () => showVibeContactModal(ctx),
        updateController:
            _updateController.isSupported ? _updateController : null,
        onCheckForUpdates:
            _updateController.isSupported ? _handleManualCheckUpdate : null,
        onOpenUpdateDialog:
            _updateController.isSupported ? _handleOpenUpdateDialog : null,
        deskSyncController:
            _deskSyncController.isSupported ? _deskSyncController : null,
        deskSyncSectionKey: _deskSyncSectionKey,
        tailscaleController:
            _tailscaleController.isSupported ? _tailscaleController : null,
        tailscaleSectionKey: _tailscaleSectionKey,
      ),
    );
  }
}

/// Pure, injectable UI implementation of the macOS Starport Workbench
/// (`M01` Light / `M01-Dark`). Contains zero direct native FFI calls so every
/// layout, theme, action, and permission state can be deterministically tested.
class VibeHomeWorkbenchView extends StatefulWidget {
  const VibeHomeWorkbenchView({
    super.key,
    required this.devices,
    required this.serverTime,
    required this.isLoading,
    required this.isRefreshing,
    required this.myId,
    required this.gatewayHost,
    required this.svcStatus,
    required this.svcStopped,
    required this.wssEnabled,
    required this.isLoggedIn,
    required this.userName,
    this.maskedPhone = '',
    this.isAdmin = false,
    this.adminInvites = const [],
    required this.apiServerConfigured,
    required this.hasWhitelist,
    required this.hasPermanentPassword,
    required this.permissions,
    required this.activeNav,
    required this.themeMode,
    required this.onSelectNav,
    required this.onToggleService,
    required this.onRefreshDevices,
    required this.onConnect,
    this.onConnectWithTakeover,
    this.disconnectingDeviceIds = const <String>{},
    this.onDisconnectAllRemoteSessions,
    required this.onCopyMyId,
    required this.onLogin,
    required this.onLogout,
    this.onOpenAccountCenter,
    this.onQuickCreateInvite,
    this.onQuickCreatePass,
    this.onCopyInvite,
    this.onOpenContact,
    required this.onRequestPermission,
    required this.onCycleThemeMode,
    required this.settingsBuilder,
    this.localSettingsBuilder,
    this.showAdvancedSettings = false,
    this.onToggleAdvancedSettings,
    this.onStartWindowDrag,
    this.onEndWindowDrag,
    this.onToggleMaximize,
    this.kvmState = const VibeKvmState(),
    this.kvmSupported = false,
    this.onKvmPrimaryAction,
    this.onKvmConfigure,
    this.onKvmTogglePause,
    this.onKvmStop,
    this.onKvmDismissError,
    this.updateState,
    this.showSettingsUpdateDot = false,
    this.showUpdateBanner = false,
    this.onCheckForUpdates,
    this.onOpenUpdateDialog,
    this.onDismissUpdateBanner,
    this.tailscaleRunning = false,
    this.tailscalePolicy = VibeTailscalePolicy.auto,
    this.tailscaleTrustedPeerIds = const <String>{},
    this.tailscaleDiscoveredPeers = const <VibeTailscaleDiscoveredPeer>[],
    this.isTailscaleScanning = false,
    this.onScanTailnet,
    this.onConnectTailnetDiscovered,
  });

  final List<VibeDeviceItem> devices;
  final int serverTime;
  final bool isLoading;
  final bool isRefreshing;
  final String myId;
  final String gatewayHost;
  final SvcStatus svcStatus;
  final bool svcStopped;
  final bool wssEnabled;
  final bool isLoggedIn;
  final String userName;
  final String maskedPhone;
  final bool isAdmin;
  final List<VibeInviteItem> adminInvites;
  final bool apiServerConfigured;
  final bool hasWhitelist;
  final bool hasPermanentPassword;
  final VibePermissionSnapshot permissions;
  final VibeHomeNavTab activeNav;
  final ThemeMode themeMode;

  final ValueChanged<VibeHomeNavTab> onSelectNav;
  final ValueChanged<bool> onToggleService;
  final VoidCallback onRefreshDevices;
  final void Function(String peerId, VibeConnectAction action) onConnect;
  final void Function(
    String peerId,
    VibeConnectAction action, {
    required bool takeoverActiveSession,
  })? onConnectWithTakeover;
  final Set<String> disconnectingDeviceIds;
  final Future<void> Function(VibeDeviceItem device)?
      onDisconnectAllRemoteSessions;
  final VoidCallback onCopyMyId;
  final VoidCallback onLogin;
  final VoidCallback onLogout;
  final VoidCallback? onOpenAccountCenter;
  final VoidCallback? onQuickCreateInvite;
  final VoidCallback? onQuickCreatePass;
  final ValueChanged<VibeInviteItem>? onCopyInvite;
  final VoidCallback? onOpenContact;
  final ValueChanged<VibePermissionKind> onRequestPermission;
  final VoidCallback onCycleThemeMode;
  final WidgetBuilder settingsBuilder;
  final WidgetBuilder? localSettingsBuilder;
  final bool showAdvancedSettings;
  final ValueChanged<bool>? onToggleAdvancedSettings;
  final VoidCallback? onStartWindowDrag;
  final VoidCallback? onEndWindowDrag;
  final VoidCallback? onToggleMaximize;
  final VibeKvmState kvmState;
  final bool kvmSupported;
  final ValueChanged<VibeDeviceItem>? onKvmPrimaryAction;
  final ValueChanged<VibeDeviceItem>? onKvmConfigure;
  final VoidCallback? onKvmTogglePause;
  final VoidCallback? onKvmStop;
  final VoidCallback? onKvmDismissError;
  final VibeUpdateState? updateState;
  final bool showSettingsUpdateDot;
  final bool showUpdateBanner;
  final VoidCallback? onCheckForUpdates;
  final VoidCallback? onOpenUpdateDialog;
  final VoidCallback? onDismissUpdateBanner;
  final bool tailscaleRunning;
  final VibeTailscalePolicy tailscalePolicy;
  final Set<String> tailscaleTrustedPeerIds;
  final List<VibeTailscaleDiscoveredPeer> tailscaleDiscoveredPeers;
  final bool isTailscaleScanning;
  final VoidCallback? onScanTailnet;
  final ValueChanged<VibeTailscaleDiscoveredPeer>? onConnectTailnetDiscovered;

  @override
  State<VibeHomeWorkbenchView> createState() => _VibeHomeWorkbenchViewState();
}

class _VibeHomeWorkbenchViewState extends State<VibeHomeWorkbenchView> {
  final IDTextEditingController _quickIdController = IDTextEditingController();
  final FocusNode _quickIdFocusNode = FocusNode();
  bool _showQuickConnect = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleShortcutKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleShortcutKey);
    _quickIdController.dispose();
    _quickIdFocusNode.dispose();
    super.dispose();
  }

  List<VibeDeviceItem> get _shortcutTargets => _remoteDevices;

  bool _handleShortcutKey(KeyEvent event) {
    if (!mounted || widget.activeNav != VibeHomeNavTab.devices) return false;
    if (event is! KeyDownEvent) return false;
    if (!HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return false;
    }
    // Never hijack shortcuts while a text field has focus.
    final focusedWidget = FocusManager.instance.primaryFocus?.context?.widget;
    if (focusedWidget is EditableText || _quickIdFocusNode.hasFocus) {
      return false;
    }

    const digitKeys = <LogicalKeyboardKey>[
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ];
    final idx = digitKeys.indexOf(event.logicalKey);
    if (idx == -1) return false;
    final targets = _shortcutTargets;
    if (idx >= targets.length) return false;

    unawaited(_dispatchConnect(
      targets[idx].id,
      VibeConnectAction.desktop,
      device: targets[idx],
    ));
    return true;
  }

  Future<void> _dispatchConnect(
    String peerId,
    VibeConnectAction action, {
    VibeDeviceItem? device,
  }) async {
    final cleanId = trimID(peerId);
    if (cleanId.isEmpty) return;

    var takeoverActiveSession = false;
    if (action == VibeConnectAction.desktop) {
      final target = device ??
          _remoteDevices.firstWhereOrNull((d) => trimID(d.id) == cleanId);
      final otherSessions =
          target?.otherRemoteSessions(widget.myId) ?? const [];
      if (otherSessions.isNotEmpty) {
        final confirmed = await showVibeTakeoverConfirmDialog(
          context,
          payload:
              VibeRemoteOccupiedPayload.fromRemoteSessions(otherSessions),
        );
        if (!confirmed || !mounted) return;
        takeoverActiveSession = true;
      }
    }

    if (widget.onConnectWithTakeover != null) {
      widget.onConnectWithTakeover!(
        cleanId,
        action,
        takeoverActiveSession: takeoverActiveSession,
      );
    } else {
      widget.onConnect(cleanId, action);
    }
  }

  Future<void> _confirmAndDisconnectAll(VibeDeviceItem device) async {
    final handler = widget.onDisconnectAllRemoteSessions;
    if (handler == null) return;
    final confirmed = await showVibeDisconnectAllConfirmDialog(
      context,
      deviceTitle: device.displayTitle,
      sessionCount: device.remoteSessions.length,
    );
    if (!confirmed || !mounted) return;
    await handler(device);
  }

  void _toggleQuickConnect() {
    setState(() {
      _showQuickConnect = !_showQuickConnect;
    });
    if (_showQuickConnect) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _quickIdFocusNode.requestFocus();
      });
    }
  }

  void _submitQuickConnect(VibeConnectAction action) {
    final id = _quickIdController.id;
    if (id.isEmpty) return;
    unawaited(_dispatchConnect(id, action));
  }

  List<VibeDeviceItem> get _remoteDevices {
    final normalizedMyId = trimID(widget.myId);
    return widget.devices
        .where((d) =>
            !d.isSelf &&
            (normalizedMyId.isEmpty || trimID(d.id) != normalizedMyId))
        .toList(growable: false);
  }

  bool get _isTailnetActive =>
      widget.tailscaleRunning &&
      widget.tailscalePolicy != VibeTailscalePolicy.off;

  bool _isTailnetTrustedDevice(VibeDeviceItem device) {
    if (!_isTailnetActive) return false;
    final normalized = trimID(device.id);
    if (normalized.isEmpty) return false;
    return widget.tailscaleTrustedPeerIds.contains(device.id) ||
        widget.tailscaleTrustedPeerIds.contains(normalized);
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final remoteDevices = _remoteDevices;
    final onlineCount = remoteDevices.where((d) => d.online).length;

    return VibeAuroraBackdrop(
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            _buildTitleBar(context, glass),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 236,
                      child: _buildSidebar(context, glass, onlineCount),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: widget.activeNav == VibeHomeNavTab.devices
                          ? _buildDevicesPane(context, glass)
                          : _buildSettingsPane(context, glass),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTitleBar(BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    final statusPillData = _resolveGatewayStatus(glass, l10n);

    return LayoutBuilder(
      builder: (context, constraints) {
        final showStarportBadge = constraints.maxWidth >= 880;
        final compactUpdateControl = constraints.maxWidth < 860;

        final statusPills = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (statusPillData != null) ...[
              // Minimal status capsule shown only when incoming is off,
              // connecting, or encountering a connection issue.
              Container(
                key: const ValueKey('vibe-titlebar-status-pill'),
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                decoration: BoxDecoration(
                  color: statusPillData.$2,
                  borderRadius: BorderRadius.circular(glass.pillRadius),
                  border: Border.all(
                    color: statusPillData.$1.withAlpha(glass.isDark ? 90 : 65),
                    width: 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: statusPillData.$1,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      statusPillData.$3,
                      style: TextStyle(
                        fontSize: 12,
                        color: statusPillData.$1,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
            ],

            // Allow incoming remote control toggle pill
            Container(
              padding:
                  const EdgeInsets.only(left: 11, right: 6, top: 2, bottom: 2),
              decoration: BoxDecoration(
                color: glass.glassElevated,
                borderRadius: BorderRadius.circular(glass.pillRadius),
                border: Border.all(color: glass.glassBorderOuter, width: 1),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.workbenchAllowIncoming,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  SizedBox(
                    width: 44,
                    height: 26,
                    child: FittedBox(
                      fit: BoxFit.contain,
                      child: Switch(
                        key: const ValueKey('vibe-allow-incoming-switch'),
                        value: !widget.svcStopped,
                        activeThumbColor: Colors.white,
                        activeTrackColor: glass.mint,
                        inactiveThumbColor: Colors.white,
                        inactiveTrackColor: glass.textMuted.withAlpha(110),
                        onChanged: widget.onToggleService,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );

        return Container(
          height: 52,
          padding: const EdgeInsets.only(left: 88, right: 16),
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(16, 22, 36, 0.56)
                : const Color.fromRGBO(255, 255, 255, 0.52),
            border: Border(
              bottom: BorderSide(color: glass.divider, width: 1),
            ),
          ),
          child: Row(
            children: [
              // Left brand cluster
              const VibeBotBadge(size: 26),
              const SizedBox(width: 9),
              Text(
                'VibeRemote',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: glass.textPrimary,
                ),
              ),
              if (showStarportBadge) ...[
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: glass.brandSoft,
                    borderRadius: BorderRadius.circular(glass.pillRadius),
                  ),
                  child: Text(
                    l10n.workbenchBadgeStarport,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: glass.brandOrbitStart,
                    ),
                  ),
                ),
              ],

              // Draggable macOS titlebar spacer + status pills (guarantees
              // usable drag area & zero overflow even at 800px narrow width)
              Expanded(
                child: LayoutBuilder(
                  builder: (ctx, middleBox) {
                    const double minDragWidth = 16;
                    final maxPillsWidth =
                        (middleBox.maxWidth - minDragWidth).clamp(0.0, double.infinity);
                    return Row(
                      children: [
                        Expanded(
                          key: const ValueKey('vibe-titlebar-drag-spacer'),
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onPanStart: (_) => widget.onStartWindowDrag?.call(),
                            onPanEnd: (_) => widget.onEndWindowDrag?.call(),
                            onPanCancel: () => widget.onEndWindowDrag?.call(),
                            onDoubleTap: () => widget.onToggleMaximize?.call(),
                            child: const SizedBox.expand(),
                          ),
                        ),
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: maxPillsWidth),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: statusPills,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(width: 8),

              // Persistent titlebar update entry & adaptive status pill
              if (widget.updateState != null &&
                  (widget.onCheckForUpdates != null ||
                      widget.onOpenUpdateDialog != null)) ...[
                _TitleBarUpdateControl(
                  state: widget.updateState!,
                  compact: compactUpdateControl,
                  onCheckForUpdates: widget.onCheckForUpdates,
                  onOpenUpdateDialog: widget.onOpenUpdateDialog,
                ),
                const SizedBox(width: 6),
              ],

              // Theme mode switcher
              _TitleBarIconButton(
                key: const ValueKey('vibe-theme-toggle-button'),
                tooltip: _themeTooltip(widget.themeMode, l10n),
                icon: _themeIcon(widget.themeMode),
                onPressed: widget.onCycleThemeMode,
              ),
              const SizedBox(width: 6),

              // Settings button
              _TitleBarIconButton(
                key: const ValueKey('vibe-settings-gear-button'),
                tooltip: l10n.workbenchNavSettings,
                icon: Icons.settings_outlined,
                active: widget.activeNav == VibeHomeNavTab.settings,
                onPressed: () {
                  widget.onSelectNav(
                    widget.activeNav == VibeHomeNavTab.settings
                        ? VibeHomeNavTab.devices
                        : VibeHomeNavTab.settings,
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  (Color, Color, String)? _resolveGatewayStatus(
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    if (widget.svcStopped) {
      return (glass.coral, glass.coralSoft, l10n.workbenchSvcIncomingOff);
    }
    switch (widget.svcStatus) {
      case SvcStatus.ready:
        return null;
      case SvcStatus.connecting:
        return (glass.amber, glass.amberSoft, l10n.workbenchSvcConnecting);
      case SvcStatus.notReady:
        return (glass.coral, glass.coralSoft, l10n.workbenchSvcError);
    }
  }

  IconData _themeIcon(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return Icons.light_mode_outlined;
      case ThemeMode.dark:
        return Icons.dark_mode_outlined;
      case ThemeMode.system:
        return Icons.brightness_auto_outlined;
    }
  }

  String _themeTooltip(ThemeMode mode, VibeStrings l10n) {
    switch (mode) {
      case ThemeMode.light:
        return l10n.workbenchThemeLightTooltip;
      case ThemeMode.dark:
        return l10n.workbenchThemeDarkTooltip;
      case ThemeMode.system:
        return l10n.workbenchThemeSystemTooltip;
    }
  }

  Widget _buildSidebar(
      BuildContext context, VibeGlassTheme glass, int onlineCount) {
    final l10n = context.vibeL10n;
    return VibeGlassCard(
      borderRadius: glass.panelRadius,
      padding: const EdgeInsets.all(14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _SidebarNavItem(
                      key: const ValueKey('vibe-nav-devices'),
                      icon: Icons.laptop_mac_rounded,
                      label: l10n.workbenchNavDevices,
                      selected: widget.activeNav == VibeHomeNavTab.devices,
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: onlineCount > 0
                              ? glass.mintSoft
                              : glass.divider,
                          borderRadius:
                              BorderRadius.circular(glass.pillRadius),
                        ),
                        child: Text(
                          l10n.workbenchOnlineCount(onlineCount),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: onlineCount > 0
                                ? glass.mint
                                : glass.textMuted,
                          ),
                        ),
                      ),
                      onTap: () => widget.onSelectNav(VibeHomeNavTab.devices),
                    ),
                    const SizedBox(height: 6),
                    _SidebarNavItem(
                      key: const ValueKey('vibe-nav-settings'),
                      icon: Icons.settings_outlined,
                      label: l10n.workbenchNavSettings,
                      selected: widget.activeNav == VibeHomeNavTab.settings,
                      trailing: widget.showSettingsUpdateDot
                          ? Container(
                              key: const ValueKey(
                                  'vibe-sidebar-settings-update-dot'),
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: glass.brandOrbitStart,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: glass.brandOrbitStart.withAlpha(140),
                                    blurRadius: 6,
                                  ),
                                ],
                              ),
                            )
                          : null,
                      onTap: () => widget.onSelectNav(VibeHomeNavTab.settings),
                    ),
                    const SizedBox(height: 16),
                    _buildAccountIdentityCard(context, glass),
                    if (widget.isLoggedIn && widget.isAdmin) ...[
                      const SizedBox(height: 12),
                      _buildAdminInviteQuickCard(context, glass),
                    ],
                    const Spacer(),
                    const SizedBox(height: 14),
                    _buildPermissionsCard(context, glass),
                    const SizedBox(height: 10),
                    _buildSidebarContactEntry(context, glass),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSidebarContactEntry(
    BuildContext context,
    VibeGlassTheme glass,
  ) {
    final l10n = context.vibeL10n;
    return InkWell(
      key: const ValueKey('vibe-sidebar-contact-entry'),
      borderRadius: BorderRadius.circular(14),
      onTap: () {
        if (widget.onOpenContact != null) {
          widget.onOpenContact!();
        } else {
          showVibeContactModal(context);
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.04)
              : const Color.fromRGBO(255, 255, 255, 0.66),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: glass.glassBorderOuter, width: 1),
        ),
        child: Row(
          children: [
            Icon(
              Icons.chat_bubble_outline_rounded,
              size: 16,
              color: glass.brandOrbitStart,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.workbenchContactTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    l10n.workbenchContactSubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: glass.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 16,
              color: glass.textMuted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAccountIdentityCard(BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    final formattedId = widget.myId.trim().isEmpty
        ? l10n.workbenchIdAssigning
        : formatID(widget.myId.trim());
    final displayName = widget.userName.trim().isNotEmpty
        ? widget.userName.trim()
        : l10n.workbenchDefaultUserName;
    final initials = computeAvatarInitials(displayName);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(255, 255, 255, 0.62),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.isLoggedIn)
            InkWell(
              key: const ValueKey('vibe-sidebar-account-card'),
              borderRadius: BorderRadius.circular(12),
              onTap: widget.onOpenAccountCenter,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: glass.orbitGradient,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        initials,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: glass.isDark
                              ? const Color(0xFF0F172A)
                              : Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: glass.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.maskedPhone.trim().isNotEmpty
                                ? widget.maskedPhone.trim()
                                : l10n.accountDirectAccessSubtitle,
                            key: const ValueKey('vibe-sidebar-account-subtitle'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: widget.maskedPhone.trim().isNotEmpty
                                ? glass.monoStyle(
                                    fontSize: 11.5,
                                    color: glass.textSecondary,
                                  )
                                : TextStyle(
                                    fontSize: 11.5,
                                    color: glass.textSecondary,
                                  ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: glass.textMuted,
                    ),
                  ],
                ),
              ),
            )
          else
            Column(
              key: const ValueKey('vibe-sidebar-logged-out-card'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const VibeBotBadge(size: 34),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.workbenchLoginCardTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: glass.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            l10n.workbenchLoginCardSubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: glass.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey('vibe-sidebar-login-btn'),
                    onTap: widget.onLogin,
                    child: Container(
                      height: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        gradient: glass.orbitGradient,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        l10n.workbenchPhoneLoginButton,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: glass.isDark
                              ? const Color(0xFF0F172A)
                              : Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 10),
          // Local ID copy chip
          InkWell(
            onTap: widget.myId.trim().isEmpty ? null : widget.onCopyMyId,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(14, 19, 32, 0.55)
                    : const Color.fromRGBO(243, 246, 252, 0.90),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: glass.divider, width: 1),
              ),
              child: Row(
                children: [
                  Text(
                    l10n.workbenchLocalIdLabel,
                    style: TextStyle(fontSize: 11, color: glass.textMuted),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      formattedId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: glass.monoStyle(
                        fontSize: 12,
                        color: glass.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    l10n.commonCopy,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: glass.brandOrbitStart,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdminInviteQuickCard(
      BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    final visibleInvites = widget.adminInvites.take(3).toList(growable: false);
    return Container(
      key: const ValueKey('vibe-sidebar-admin-invites-card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: glass.amberSoft,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.amber.withAlpha(80), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.workbenchAdminInvitesTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: glass.amber.withAlpha(35),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  l10n.workbenchAdminOnlyBadge,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: glass.amber,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (visibleInvites.isEmpty)
            Text(
              l10n.workbenchAdminNoInvites,
              style: TextStyle(fontSize: 11.5, color: glass.textSecondary),
            )
          else
            Column(
              children: [
                for (var i = 0; i < visibleInvites.length; i++) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          visibleInvites[i].formattedCode,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: glass.monoStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: visibleInvites[i].isActive
                                ? glass.textPrimary
                                : glass.textMuted,
                          ),
                        ),
                      ),
                      Text(
                        '${visibleInvites[i].usedCount}/${visibleInvites[i].maxUses}',
                        style: glass.monoStyle(
                          fontSize: 11,
                          color: glass.textMuted,
                        ),
                      ),
                      if (visibleInvites[i].isActive) ...[
                        const SizedBox(width: 6),
                        InkWell(
                          onTap: () =>
                              widget.onCopyInvite?.call(visibleInvites[i]),
                          child: Icon(
                            Icons.copy_rounded,
                            size: 13.5,
                            color: glass.amber,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (i < visibleInvites.length - 1) const SizedBox(height: 5),
                ],
              ],
            ),
          const SizedBox(height: 9),
          InkWell(
            key: const ValueKey('vibe-sidebar-create-invite-btn'),
            borderRadius: BorderRadius.circular(9),
            onTap: widget.onQuickCreateInvite ?? widget.onOpenAccountCenter,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(251, 191, 36, 0.14)
                    : Colors.white.withAlpha(210),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: glass.amber.withAlpha(90)),
              ),
              alignment: Alignment.center,
              child: Text(
                l10n.workbenchAdminCreateInvite,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: glass.amber,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          InkWell(
            key: const ValueKey('vibe-sidebar-create-pass-btn'),
            borderRadius: BorderRadius.circular(9),
            onTap: widget.onQuickCreatePass ?? widget.onOpenAccountCenter,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(251, 191, 36, 0.10)
                    : Colors.white.withAlpha(190),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: glass.amber.withAlpha(80)),
              ),
              alignment: Alignment.center,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.link_rounded, size: 13, color: glass.amber),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      l10n.workbenchAdminDirectPassBtn,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: glass.amber,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPermissionsCard(BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    final perms = widget.permissions;
    final readyCount = perms.readyCount;
    final statusColor = perms.allReady ? glass.mint : glass.coral;

    return Container(
      key: const ValueKey('vibe-permissions-card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(255, 255, 255, 0.62),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.workbenchPermissionsTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                l10n.workbenchPermissionsSummary(readyCount),
                key: const ValueKey('vibe-permissions-summary'),
                style: glass.monoStyle(
                  fontSize: 11.5,
                  color: statusColor,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          _PermissionRow(
            key: const ValueKey('vibe-perm-screen-recording'),
            label: l10n.workbenchPermScreenRecording,
            granted: perms.screenRecording,
            onRequest: () =>
                widget.onRequestPermission(VibePermissionKind.screenRecording),
          ),
          const SizedBox(height: 6),
          _PermissionRow(
            key: const ValueKey('vibe-perm-accessibility'),
            label: l10n.workbenchPermAccessibility,
            granted: perms.accessibility,
            onRequest: () =>
                widget.onRequestPermission(VibePermissionKind.accessibility),
          ),
          const SizedBox(height: 6),
          _PermissionRow(
            key: const ValueKey('vibe-perm-input-monitoring'),
            label: l10n.workbenchPermInputMonitoring,
            granted: perms.inputMonitoring,
            onRequest: () =>
                widget.onRequestPermission(VibePermissionKind.inputMonitoring),
          ),
          const SizedBox(height: 8),
          Text(
            perms.allReady
                ? l10n.workbenchPermFooterReady
                : l10n.workbenchPermFooterMissing,
            style: TextStyle(
              fontSize: 10.5,
              color: glass.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDevicesPane(BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    final remoteDevices = _remoteDevices;
    final shortcutMap = <String, int>{};
    var nextShortcut = 1;
    for (final dev in remoteDevices) {
      if (nextShortcut <= 9) {
        shortcutMap[dev.id] = nextShortcut++;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Main header
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.workbenchNavDevices,
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.4,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    l10n.workbenchDevicesSubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: glass.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            if (_isTailnetActive) ...[
              VibeGlassCapsule(
                key: const ValueKey('vibe-tailscale-scan-button'),
                label: widget.isTailscaleScanning
                    ? l10n.tailscaleScanningButton
                    : l10n.tailscaleScanButton,
                icon: Icons.radar_rounded,
                textColor: glass.mint,
                backgroundColor: glass.mintSoft,
                borderColor: glass.mint.withAlpha(glass.isDark ? 95 : 65),
                onPressed: widget.isTailscaleScanning
                    ? null
                    : widget.onScanTailnet,
              ),
              const SizedBox(width: 8),
            ],
            VibeGlassCapsule(
              key: const ValueKey('vibe-quick-connect-toggle'),
              label: _showQuickConnect
                  ? l10n.workbenchQuickConnectClose
                  : l10n.workbenchQuickConnectOpen,
              icon: _showQuickConnect ? Icons.close_rounded : Icons.add_rounded,
              onPressed: _toggleQuickConnect,
            ),
            const SizedBox(width: 8),
            VibeGlassCapsule(
              key: const ValueKey('vibe-refresh-devices-button'),
              label: widget.isRefreshing
                  ? l10n.workbenchRefreshingDevices
                  : l10n.workbenchRefreshDevices,
              icon: Icons.refresh_rounded,
              onPressed: widget.isRefreshing ? null : widget.onRefreshDevices,
            ),
          ],
        ),
        const SizedBox(height: 14),

        // Optional inline quick-connect bar
        if (_showQuickConnect) ...[
          _buildQuickConnectBar(context, glass),
          const SizedBox(height: 14),
        ],

        // Optional non-intrusive sign-in prompt when logged out & API configured
        if (!widget.isLoggedIn && widget.apiServerConfigured) ...[
          VibeGlassCard(
            borderRadius: 16,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(Icons.cloud_sync_outlined,
                    size: 18, color: glass.brandOrbitStart),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    l10n.workbenchSignInSyncPrompt,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: glass.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                VibeGlassCapsule(
                  label: l10n.workbenchPhoneLoginButton,
                  textColor: glass.brandOrbitStart,
                  backgroundColor: glass.brandSoft,
                  borderColor:
                      glass.brandOrbitStart.withAlpha(glass.isDark ? 95 : 55),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  onPressed: widget.onLogin,
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        // Optional dismissible in-app update banner
        if (widget.showUpdateBanner && widget.updateState != null) ...[
          VibeUpdateBanner(
            state: widget.updateState!,
            onViewUpdate: widget.onOpenUpdateDialog,
            onDismiss: widget.onDismissUpdateBanner,
          ),
          const SizedBox(height: 14),
        ],

        // Device card stream (plus optional same-Tailnet discovered group) or empty state
        Expanded(
          child: Builder(
            builder: (ctx) {
              final knownDeviceIds = <String>{
                for (final device in remoteDevices)
                  if (trimID(device.id).isNotEmpty) trimID(device.id),
              };
              final visibleDiscoveredPeers = _isTailnetActive
                  ? widget.tailscaleDiscoveredPeers.where((peer) {
                      if (peer.peerId.contains('*')) return true;
                      final normalized = trimID(peer.peerId);
                      return normalized.isEmpty ||
                          !knownDeviceIds.contains(normalized);
                    }).toList(growable: false)
                  : const <VibeTailscaleDiscoveredPeer>[];

              if (remoteDevices.isEmpty && visibleDiscoveredPeers.isEmpty) {
                return _buildEmptyState(context, glass);
              }
              return ListView(
                padding: const EdgeInsets.only(bottom: 12),
                children: [
                  for (var index = 0;
                      index < remoteDevices.length;
                      index++) ...[
                    if (index > 0) const SizedBox(height: 14),
                    Builder(
                      builder: (ctx) {
                        final device = remoteDevices[index];
                        final tailnetTrusted =
                            _isTailnetTrustedDevice(device);
                        final gatewayOffline =
                            widget.svcStatus != SvcStatus.ready;
                        return _VibeDeviceCard(
                          device: device,
                          localDeviceId: widget.myId,
                          serverTime: widget.serverTime,
                          shortcutIndex: shortcutMap[device.id],
                          isDisconnecting: widget.disconnectingDeviceIds
                              .contains(trimID(device.id)),
                          onDisconnectAll:
                              widget.onDisconnectAllRemoteSessions != null
                                  ? () =>
                                      unawaited(_confirmAndDisconnectAll(device))
                                  : null,
                          tailnetReachable: tailnetTrusted,
                          tailnetOfflineDirect: tailnetTrusted &&
                              (!device.online || gatewayOffline),
                          onConnect: (action) => unawaited(
                            _dispatchConnect(
                              device.id,
                              action,
                              device: device,
                            ),
                          ),
                          kvmState: widget.kvmState,
                          kvmSupported: widget.kvmSupported,
                          onKvmPrimaryAction:
                              widget.onKvmPrimaryAction != null
                                  ? () => widget.onKvmPrimaryAction!(device)
                                  : null,
                          onKvmConfigure: widget.onKvmConfigure != null
                              ? () => widget.onKvmConfigure!(device)
                              : null,
                          onKvmTogglePause: widget.onKvmTogglePause,
                          onKvmStop: widget.onKvmStop,
                          onKvmDismissError: widget.onKvmDismissError,
                        );
                      },
                    ),
                  ],
                  if (visibleDiscoveredPeers.isNotEmpty) ...[
                    if (remoteDevices.isNotEmpty) const SizedBox(height: 18),
                    _VibeTailscaleDiscoveredSection(
                      peers: visibleDiscoveredPeers,
                      onConnectPeer: (peer) {
                        if (widget.onConnectTailnetDiscovered != null) {
                          widget.onConnectTailnetDiscovered!(peer);
                        } else {
                          final target = peer.connectTarget;
                          if (target.isNotEmpty) {
                            widget.onConnect(
                              target,
                              VibeConnectAction.desktop,
                            );
                          }
                        }
                      },
                    ),
                  ],
                ],
              );
            },
          ),
        ),

        const SizedBox(height: 8),
        _buildFooterStrip(context, glass),
      ],
    );
  }

  Widget _buildQuickConnectBar(BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    return VibeGlassCard(
      key: const ValueKey('vibe-quick-connect-bar'),
      borderRadius: 16,
      elevated: true,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Icon(Icons.rocket_launch_outlined,
              size: 18, color: glass.brandOrbitStart),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              key: const ValueKey('vibe-quick-connect-input'),
              controller: _quickIdController,
              focusNode: _quickIdFocusNode,
              inputFormatters: [IDTextInputFormatter()],
              style: glass.monoStyle(
                fontSize: 13.5,
                color: glass.textPrimary,
                fontWeight: FontWeight.w600,
              ),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                hintText: l10n.workbenchQuickConnectHint,
                hintStyle: TextStyle(fontSize: 12.5, color: glass.textMuted),
              ),
              onSubmitted: (_) =>
                  _submitQuickConnect(VibeConnectAction.desktop),
            ),
          ),
          const SizedBox(width: 8),
          VibeOrbitButton(
            label: l10n.workbenchActionDesktop,
            icon: Icons.play_arrow_rounded,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            onPressed: () => _submitQuickConnect(VibeConnectAction.desktop),
          ),
          const SizedBox(width: 6),
          VibeGlassCapsule(
            label: l10n.workbenchActionFileShort,
            icon: Icons.folder_outlined,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            fontSize: 12,
            onPressed: () =>
                _submitQuickConnect(VibeConnectAction.fileTransfer),
          ),
          const SizedBox(width: 6),
          VibeGlassCapsule(
            label: l10n.workbenchActionTerminalShort,
            icon: Icons.terminal_rounded,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            fontSize: 12,
            onPressed: () => _submitQuickConnect(VibeConnectAction.terminal),
          ),
          const SizedBox(width: 6),
          VibeGlassCapsule(
            label: l10n.workbenchActionPortShort,
            icon: Icons.swap_horiz_rounded,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            fontSize: 12,
            onPressed: () =>
                _submitQuickConnect(VibeConnectAction.portForward),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: VibeGlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 30),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const VibeBotBadge(size: 56),
              const SizedBox(height: 14),
              Text(
                widget.isLoading
                    ? l10n.workbenchEmptyLoading
                    : l10n.workbenchEmptyTitle,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.workbenchEmptyDesc,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: glass.textSecondary,
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  if (!widget.isLoggedIn)
                    VibeOrbitButton(
                      label: l10n.workbenchPhoneLoginButton,
                      icon: Icons.login_rounded,
                      onPressed: widget.onLogin,
                    ),
                  VibeGlassCapsule(
                    label: l10n.workbenchEmptyDirectConnect,
                    icon: Icons.bolt_rounded,
                    onPressed: _showQuickConnect ? null : _toggleQuickConnect,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFooterStrip(BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    return VibeGlassCard(
      borderRadius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      child: Row(
        children: [
          Expanded(
            child: Text(
              l10n.workbenchFooterEncrypted,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: glass.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            l10n.workbenchFooterBrand,
            style: glass.monoStyle(
              fontSize: 11,
              color: glass.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsPane(BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    final contentBuilder = widget.localSettingsBuilder ?? widget.settingsBuilder;

    return VibeGlassCard(
      borderRadius: glass.panelRadius,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: glass.divider, width: 1),
              ),
            ),
            child: Row(
              children: [
                VibeGlassCapsule(
                  key: const ValueKey('vibe-back-to-devices'),
                  label: l10n.workbenchBackToDevices,
                  icon: Icons.arrow_back_rounded,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  fontSize: 12,
                  onPressed: () => widget.onSelectNav(VibeHomeNavTab.devices),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    l10n.workbenchNavSettings,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: glass.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.only(
                bottomLeft: Radius.circular(glass.panelRadius - 1),
                bottomRight: Radius.circular(glass.panelRadius - 1),
              ),
              child: contentBuilder(context),
            ),
          ),
        ],
      ),
    );
  }
}

class _TitleBarUpdateControl extends StatefulWidget {
  const _TitleBarUpdateControl({
    required this.state,
    this.compact = false,
    this.onCheckForUpdates,
    this.onOpenUpdateDialog,
  });

  final VibeUpdateState state;
  final bool compact;
  final VoidCallback? onCheckForUpdates;
  final VoidCallback? onOpenUpdateDialog;

  @override
  State<_TitleBarUpdateControl> createState() => _TitleBarUpdateControlState();
}

class _TitleBarUpdateControlState extends State<_TitleBarUpdateControl> {
  bool _hovered = false;

  Widget _buildCompactStatusButton({
    required Key boxKey,
    required String tooltip,
    required Color backgroundColor,
    required Color borderColor,
    required Widget child,
    Color? badgeDotColor,
    VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          key: const ValueKey('vibe-titlebar-update-button'),
          onTap: onTap,
          child: AnimatedContainer(
            key: boxKey,
            duration: const Duration(milliseconds: 120),
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: backgroundColor,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: borderColor, width: 1),
            ),
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                child,
                if (badgeDotColor != null)
                  Positioned(
                    top: 4,
                    right: 4,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: badgeDotColor,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: badgeDotColor.withAlpha(140),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final state = widget.state;
    final phase = state.effectivePhase;
    final openHandler = widget.onOpenUpdateDialog ?? widget.onCheckForUpdates;
    final checkHandler = widget.onCheckForUpdates ?? widget.onOpenUpdateDialog;

    if (phase == VibeUpdatePhase.checking) {
      return _buildCompactStatusButton(
        boxKey: const ValueKey('vibe-titlebar-update-checking-box'),
        tooltip: l10n.workbenchUpdateCheckingTooltip,
        backgroundColor: glass.brandSoft,
        borderColor: glass.brandOrbitStart.withAlpha(_hovered ? 140 : 95),
        onTap: openHandler,
        child: SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(
            strokeWidth: 1.9,
            valueColor: AlwaysStoppedAnimation<Color>(glass.brandOrbitStart),
          ),
        ),
      );
    }

    if ((phase == VibeUpdatePhase.available && !state.isVersionSkipped) &&
        state.latestVersion.isNotEmpty) {
      final versionLabel = state.formattedLatestVersion;
      if (widget.compact) {
        return _buildCompactStatusButton(
          boxKey: const ValueKey('vibe-titlebar-update-available-compact'),
          tooltip: l10n.workbenchUpdateAvailableTooltip(versionLabel),
          backgroundColor: glass.brandSoft,
          borderColor: glass.brandOrbitStart.withAlpha(
            _hovered ? 165 : (glass.isDark ? 120 : 95),
          ),
          badgeDotColor: glass.brandOrbitStart,
          onTap: openHandler,
          child: Icon(
            Icons.arrow_circle_up_outlined,
            size: 16,
            color: glass.brandOrbitStart,
          ),
        );
      }
      return Tooltip(
        message: l10n.workbenchUpdateAvailableTooltip(versionLabel),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            key: const ValueKey('vibe-titlebar-update-button'),
            onTap: openHandler,
            child: AnimatedContainer(
              key: const ValueKey('vibe-titlebar-update-available-pill'),
              duration: const Duration(milliseconds: 130),
              height: 30,
              padding: const EdgeInsets.only(left: 9, right: 10),
              decoration: BoxDecoration(
                color: glass.brandSoft,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: glass.brandOrbitStart.withAlpha(
                    _hovered ? 165 : (glass.isDark ? 120 : 95),
                  ),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: glass.brandOrbitStart,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: glass.brandOrbitStart.withAlpha(130),
                          blurRadius: 5,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    Icons.arrow_upward_rounded,
                    size: 13,
                    color: glass.brandOrbitStart,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    versionLabel,
                    style: glass.monoStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: glass.brandOrbitStart,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (phase == VibeUpdatePhase.downloading ||
        phase == VibeUpdatePhase.verifying) {
      final progressLabel = phase == VibeUpdatePhase.verifying
          ? l10n.updateVerifyingShort
          : '${state.progressPercent}%';
      if (widget.compact) {
        return _buildCompactStatusButton(
          boxKey: const ValueKey('vibe-titlebar-update-downloading-compact'),
          tooltip: l10n.workbenchUpdateDownloadingTooltip(progressLabel),
          backgroundColor: glass.brandSoft,
          borderColor: glass.brandOrbitStart.withAlpha(_hovered ? 150 : 100),
          onTap: openHandler,
          child: SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 1.9,
              valueColor: AlwaysStoppedAnimation<Color>(glass.brandOrbitStart),
            ),
          ),
        );
      }
      return Tooltip(
        message: l10n.workbenchUpdateDownloadingTooltip(progressLabel),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            key: const ValueKey('vibe-titlebar-update-button'),
            onTap: openHandler,
            child: AnimatedContainer(
              key: const ValueKey('vibe-titlebar-update-downloading-pill'),
              duration: const Duration(milliseconds: 130),
              height: 30,
              padding: const EdgeInsets.only(left: 9, right: 10),
              decoration: BoxDecoration(
                color: glass.brandSoft,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: glass.brandOrbitStart.withAlpha(_hovered ? 150 : 100),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      valueColor:
                          AlwaysStoppedAnimation<Color>(glass.brandOrbitStart),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    progressLabel,
                    style: glass.monoStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: glass.brandOrbitStart,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (phase == VibeUpdatePhase.readyToInstall ||
        phase == VibeUpdatePhase.installing) {
      if (widget.compact) {
        return _buildCompactStatusButton(
          boxKey: const ValueKey('vibe-titlebar-update-ready-compact'),
          tooltip: l10n.workbenchUpdateReadyTooltip,
          backgroundColor: glass.mintSoft,
          borderColor: glass.mint.withAlpha(
            _hovered ? 165 : (glass.isDark ? 120 : 95),
          ),
          badgeDotColor: glass.mint,
          onTap: openHandler,
          child: Icon(
            Icons.restart_alt_rounded,
            size: 16,
            color: glass.mint,
          ),
        );
      }
      return Tooltip(
        message: l10n.workbenchUpdateReadyTooltip,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            key: const ValueKey('vibe-titlebar-update-button'),
            onTap: openHandler,
            child: AnimatedContainer(
              key: const ValueKey('vibe-titlebar-update-ready-pill'),
              duration: const Duration(milliseconds: 130),
              height: 30,
              padding: const EdgeInsets.only(left: 9, right: 10),
              decoration: BoxDecoration(
                color: glass.mintSoft,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: glass.mint.withAlpha(
                    _hovered ? 165 : (glass.isDark ? 120 : 95),
                  ),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.restart_alt_rounded,
                    size: 14,
                    color: glass.mint,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    l10n.workbenchUpdateReadyPill,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: glass.mint,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return _TitleBarIconButton(
      key: const ValueKey('vibe-titlebar-update-button'),
      tooltip: l10n.workbenchUpdateCheckTooltip(state.formattedCurrentVersion),
      icon: Icons.arrow_circle_up_outlined,
      onPressed: checkHandler ?? () {},
    );
  }
}

class _TitleBarIconButton extends StatefulWidget {
  const _TitleBarIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;

  @override
  State<_TitleBarIconButton> createState() => _TitleBarIconButtonState();
}

class _TitleBarIconButtonState extends State<_TitleBarIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: widget.active
                  ? glass.brandSoft
                  : (_hovered ? glass.glassElevated : Colors.transparent),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color: widget.active
                    ? glass.brandOrbitStart.withAlpha(110)
                    : (_hovered ? glass.glassBorderOuter : Colors.transparent),
                width: 1,
              ),
            ),
            child: Icon(
              widget.icon,
              size: 17,
              color: widget.active
                  ? glass.brandOrbitStart
                  : glass.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarNavItem extends StatefulWidget {
  const _SidebarNavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  State<_SidebarNavItem> createState() => _SidebarNavItemState();
}

class _SidebarNavItemState extends State<_SidebarNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final bg = widget.selected
        ? glass.brandSoft
        : (_hovered
            ? (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.05)
                : const Color.fromRGBO(15, 23, 42, 0.04))
            : Colors.transparent);
    final border = widget.selected
        ? glass.brandOrbitStart.withAlpha(glass.isDark ? 95 : 55)
        : Colors.transparent;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: border, width: 1),
          ),
          child: Row(
            children: [
              Icon(
                widget.icon,
                size: 17,
                color: widget.selected
                    ? glass.brandOrbitStart
                    : glass.textSecondary,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight:
                        widget.selected ? FontWeight.w600 : FontWeight.w500,
                    color: widget.selected
                        ? glass.brandOrbitStart
                        : glass.textPrimary,
                  ),
                ),
              ),
              if (widget.trailing != null) ...[
                const SizedBox(width: 6),
                widget.trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PermissionRow extends StatefulWidget {
  const _PermissionRow({
    super.key,
    required this.label,
    required this.granted,
    required this.onRequest,
  });

  final String label;
  final bool granted;
  final VoidCallback onRequest;

  @override
  State<_PermissionRow> createState() => _PermissionRowState();
}

class _PermissionRowState extends State<_PermissionRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final accent = widget.granted ? glass.mint : glass.coral;
    final bg = widget.granted ? glass.mintSoft : glass.coralSoft;

    final row = AnimatedContainer(
      duration: const Duration(milliseconds: 130),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: !widget.granted && _hovered
            ? Color.alphaBlend(accent.withAlpha(24), bg)
            : bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: accent.withAlpha(widget.granted ? 50 : 95),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 6.5,
            height: 6.5,
            decoration: BoxDecoration(
              color: accent,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: glass.textPrimary,
              ),
            ),
          ),
          if (widget.granted)
            Icon(
              Icons.check_circle_outline_rounded,
              size: 15,
              color: glass.mint,
            )
          else
            Text(
              context.vibeL10n.workbenchPermAuthorize,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: glass.coral,
              ),
            ),
        ],
      ),
    );

    if (widget.granted) return row;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onRequest,
        child: row,
      ),
    );
  }
}

bool _isMacOsKvmEligibleDevice(VibeDeviceItem device) {
  if (device.formFactor == VibeDeviceFormFactor.mobile) return false;
  final plat = device.platform.trim().toLowerCase();
  final os = device.os.trim().toLowerCase();
  final combined = '$plat $os';
  if (combined.contains('windows') ||
      combined.contains('linux') ||
      combined.contains('android') ||
      combined.contains('ios')) {
    return false;
  }
  return true;
}

class _VibeDeviceCard extends StatelessWidget {
  const _VibeDeviceCard({
    required this.device,
    this.localDeviceId = '',
    required this.serverTime,
    required this.shortcutIndex,
    required this.onConnect,
    this.isDisconnecting = false,
    this.onDisconnectAll,
    this.tailnetReachable = false,
    this.tailnetOfflineDirect = false,
    this.kvmState = const VibeKvmState(),
    this.kvmSupported = false,
    this.onKvmPrimaryAction,
    this.onKvmConfigure,
    this.onKvmTogglePause,
    this.onKvmStop,
    this.onKvmDismissError,
  });

  final VibeDeviceItem device;
  final String localDeviceId;
  final int serverTime;
  final int? shortcutIndex;
  final ValueChanged<VibeConnectAction> onConnect;
  final bool isDisconnecting;
  final VoidCallback? onDisconnectAll;
  final bool tailnetReachable;
  final bool tailnetOfflineDirect;
  final VibeKvmState kvmState;
  final bool kvmSupported;
  final VoidCallback? onKvmPrimaryAction;
  final VoidCallback? onKvmConfigure;
  final VoidCallback? onKvmTogglePause;
  final VoidCallback? onKvmStop;
  final VoidCallback? onKvmDismissError;

  bool get _showKvmControls =>
      kvmSupported && _isMacOsKvmEligibleDevice(device);

  bool get _isKvmForThisCard => _showKvmControls && kvmState.isForPeer(device.id);

  bool get _isKvmRunningForThisCard =>
      _isKvmForThisCard && kvmState.isRunning;

  bool get _isKvmErrorForThisCard =>
      _isKvmForThisCard && kvmState.status == VibeKvmStatus.error;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final hardwareBadge = device.hardwareBadge;
    final heartbeat = device.heartbeatLabel(serverTime, l10n);
    final secondaryStatusLine = _buildSecondaryStatusLine(heartbeat, l10n);
    final rightCaption = _buildRightCaption(l10n);

    Color? activeCardBorder;
    if (_isKvmRunningForThisCard) {
      if (kvmState.status == VibeKvmStatus.paused) {
        activeCardBorder = glass.amber.withAlpha(glass.isDark ? 160 : 140);
      } else if (kvmState.isThunderbolt) {
        activeCardBorder = glass.brandOrbitEnd.withAlpha(glass.isDark ? 180 : 165);
      } else if (kvmState.status == VibeKvmStatus.connecting) {
        activeCardBorder =
            glass.brandOrbitStart.withAlpha(glass.isDark ? 150 : 120);
      } else {
        activeCardBorder = glass.mint.withAlpha(glass.isDark ? 170 : 150);
      }
    }

    return VibeGlassCard(
      key: ValueKey('vibe-device-card-${device.id}'),
      hoverable: true,
      borderColor: activeCardBorder,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VibeDeviceGlyph(
                formFactor: device.formFactor,
                online: device.online || tailnetReachable,
              ),
              const SizedBox(width: 15),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 7,
                      runSpacing: 5,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          device.displayTitle,
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                            color: glass.textPrimary,
                          ),
                        ),
                        if (hardwareBadge.isNotEmpty)
                          _MetaPill(
                            text: hardwareBadge,
                            textColor: glass.brandOrbitStart,
                            backgroundColor: glass.brandSoft,
                          ),
                        if (device.isSelf)
                          _MetaPill(
                            text: l10n.workbenchDeviceSelfBadge,
                            textColor: glass.amber,
                            backgroundColor: glass.amberSoft,
                          ),
                        for (final tag in device.tags.take(2))
                          _MetaPill(
                            text: tag,
                            textColor: glass.textSecondary,
                            backgroundColor: glass.divider,
                          ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      device.metadataLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: glass.monoStyle(
                        fontSize: 12,
                        color: glass.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            secondaryStatusLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: glass.textMuted,
                            ),
                          ),
                        ),
                        if (tailnetReachable) ...[
                          const SizedBox(width: 8),
                          Container(
                            key: ValueKey(
                              'vibe-device-tailnet-pill-${device.id}',
                            ),
                            height: 20,
                            padding: const EdgeInsets.symmetric(horizontal: 7),
                            decoration: BoxDecoration(
                              color: glass.mintSoft,
                              borderRadius:
                                  BorderRadius.circular(glass.pillRadius),
                              border: Border.all(
                                color: glass.mint
                                    .withAlpha(glass.isDark ? 105 : 80),
                                width: 0.85,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 5.5,
                                  height: 5.5,
                                  decoration: BoxDecoration(
                                    color: glass.mint,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  tailnetOfflineDirect
                                      ? l10n.tailscaleDeviceBadgeOfflineDirect
                                      : l10n.tailscaleDeviceBadgeDirect,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: glass.mint,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (_isKvmRunningForThisCard && kvmState.isConnected)
                    _buildKvmFocusHeaderPill(glass, l10n)
                  else
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 11, vertical: 5),
                      decoration: BoxDecoration(
                        color: device.online ? glass.mintSoft : glass.divider,
                        borderRadius: BorderRadius.circular(glass.pillRadius),
                        border: Border.all(
                          color: (device.online ? glass.mint : glass.textMuted)
                              .withAlpha(device.online ? 85 : 55),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color:
                                  device.online ? glass.mint : glass.textMuted,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            device.online
                                ? l10n.deviceStatusOnline
                                : l10n.deviceStatusOffline,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color:
                                  device.online ? glass.mint : glass.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (rightCaption.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      rightCaption,
                      style: glass.monoStyle(
                        fontSize: 11,
                        color: glass.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
          if (device.isRemotelyControlled) ...[
            const SizedBox(height: 12),
            VibeDeviceControlledStrip(
              deviceId: device.id,
              sessions: device.remoteSessions,
              localDeviceId: localDeviceId,
              isDisconnecting: isDisconnecting,
              onDisconnectAll: onDisconnectAll,
            ),
          ],
          if (_isKvmRunningForThisCard || _isKvmErrorForThisCard) ...[
            const SizedBox(height: 12),
            _buildKvmStatusBanner(context, glass, l10n),
          ],
          const SizedBox(height: 14),
          Divider(height: 1, color: glass.divider),
          const SizedBox(height: 13),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 9,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    VibeOrbitButton(
                      key: ValueKey('vibe-action-desktop-${device.id}'),
                      label: l10n.workbenchActionDesktop,
                      icon: Icons.play_arrow_rounded,
                      onPressed: () => onConnect(VibeConnectAction.desktop),
                    ),
                    if (_showKvmControls)
                      _buildKvmActionControl(context, glass, l10n),
                    VibeGlassCapsule(
                      key: ValueKey('vibe-action-file-${device.id}'),
                      label: l10n.workbenchActionFileTransfer,
                      icon: Icons.folder_outlined,
                      onPressed: () =>
                          onConnect(VibeConnectAction.fileTransfer),
                    ),
                    VibeGlassCapsule(
                      key: ValueKey('vibe-action-terminal-${device.id}'),
                      label: l10n.workbenchActionTerminal,
                      icon: Icons.terminal_rounded,
                      onPressed: () => onConnect(VibeConnectAction.terminal),
                    ),
                    VibeGlassCapsule(
                      key: ValueKey('vibe-action-port-${device.id}'),
                      label: l10n.workbenchActionPortForward,
                      icon: Icons.swap_horiz_rounded,
                      onPressed: () =>
                          onConnect(VibeConnectAction.portForward),
                    ),
                  ],
                ),
              ),
              if (shortcutIndex != null) ...[
                const SizedBox(width: 10),
                VibeKeycap(text: l10n.workbenchShortcutKeycap(shortcutIndex!)),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildKvmFocusHeaderPill(VibeGlassTheme glass, VibeStrings l10n) {
    final isRemote = kvmState.isActiveRemote;
    final focusName =
        isRemote ? device.displayTitle : l10n.kvmLocalDeviceName;
    final accent = kvmState.isThunderbolt
        ? glass.brandOrbitEnd
        : (isRemote ? glass.brandOrbitStart : glass.mint);
    final bg = kvmState.isThunderbolt
        ? glass.brandSoft
        : (isRemote ? glass.brandSoft : glass.mintSoft);
    return Container(
      key: ValueKey('vibe-kvm-focus-pill-${device.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(glass.pillRadius),
        border: Border.all(
          color: accent.withAlpha(glass.isDark ? 120 : 85),
          width: 1,
        ),
      ),
      child: Text(
        l10n.kvmFocusBadge(focusName),
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: accent,
        ),
      ),
    );
  }

  Widget _buildKvmStatusBanner(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    if (_isKvmErrorForThisCard) {
      return Container(
        key: ValueKey('vibe-kvm-banner-error-${device.id}'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: glass.coralSoft,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: glass.coral.withAlpha(110), width: 1),
        ),
        child: Row(
          children: [
            Icon(Icons.error_outline_rounded, size: 15, color: glass.coral),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                formatVibeKvmErrorMessage(l10n, kvmState),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: glass.coral,
                ),
              ),
            ),
            const SizedBox(width: 8),
            _BannerActionChip(
              key: ValueKey('vibe-kvm-retry-${device.id}'),
              label: l10n.kvmActionRetry,
              textColor: glass.brandOrbitStart,
              bgColor: glass.brandSoft,
              onTap: onKvmPrimaryAction,
            ),
            const SizedBox(width: 6),
            _BannerActionChip(
              key: ValueKey('vibe-kvm-dismiss-${device.id}'),
              label: l10n.kvmActionDismiss,
              textColor: glass.textSecondary,
              bgColor: glass.glassElevated,
              onTap: onKvmDismissError,
            ),
          ],
        ),
      );
    }

    if (kvmState.status == VibeKvmStatus.connecting) {
      return Container(
        key: ValueKey('vibe-kvm-banner-connecting-${device.id}'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: glass.brandSoft,
          borderRadius: BorderRadius.circular(12),
          border:
              Border.all(color: glass.brandOrbitStart.withAlpha(85), width: 1),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 13,
              height: 13,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                valueColor: AlwaysStoppedAnimation<Color>(glass.brandOrbitStart),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                l10n.kvmStatusConnectingLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: glass.brandOrbitStart,
                ),
              ),
            ),
            const SizedBox(width: 8),
            _BannerActionChip(
              key: ValueKey('vibe-kvm-cancel-${device.id}'),
              label: l10n.kvmActionCancelConnect,
              textColor: glass.coral,
              bgColor: glass.coralSoft,
              onTap: onKvmStop,
            ),
          ],
        ),
      );
    }

    final isPaused = kvmState.status == VibeKvmStatus.paused;
    final isTb = kvmState.isThunderbolt && !isPaused;
    final routeLabel = formatVibeKvmRouteLabel(l10n, kvmState.route, kvmState.rttMs);
    final accent = isPaused
        ? glass.amber
        : (isTb ? glass.brandOrbitEnd : glass.mint);
    final bg = isPaused
        ? glass.amberSoft
        : (isTb ? glass.brandSoft : glass.mintSoft);

    final statusParts = <String>[
      isPaused
          ? l10n.kvmStatusPausedLabel
          : (isTb ? l10n.kvmStatusThunderboltDirect : l10n.kvmStatusActiveLabel),
      if (routeLabel.isNotEmpty) routeLabel,
    ];

    return Container(
      key: ValueKey('vibe-kvm-banner-active-${device.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: accent.withAlpha(glass.isDark ? 115 : 85),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          if (isPaused)
            Icon(Icons.pause_circle_outline_rounded, size: 15, color: accent)
          else if (isTb)
            Icon(Icons.bolt_rounded, size: 15, color: accent)
          else
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              statusParts.join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: accent,
              ),
            ),
          ),
          const SizedBox(width: 8),
          _BannerActionChip(
            key: ValueKey('vibe-kvm-layout-${device.id}'),
            label: l10n.kvmActionLayout,
            textColor: glass.textPrimary,
            bgColor: glass.glassElevated,
            onTap: onKvmConfigure,
          ),
          const SizedBox(width: 6),
          _BannerActionChip(
            key: ValueKey('vibe-kvm-pause-${device.id}'),
            label: isPaused ? l10n.kvmActionResume : l10n.kvmActionPause,
            textColor: glass.textPrimary,
            bgColor: glass.glassElevated,
            onTap: onKvmTogglePause,
          ),
          const SizedBox(width: 6),
          _BannerActionChip(
            key: ValueKey('vibe-kvm-stop-${device.id}'),
            label: l10n.kvmActionDisconnect,
            textColor: glass.coral,
            bgColor: glass.coralSoft,
            onTap: onKvmStop,
          ),
        ],
      ),
    );
  }

  Widget _buildKvmActionControl(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    if (_isKvmRunningForThisCard) {
      if (kvmState.status == VibeKvmStatus.connecting) {
        return VibeGlassCapsule(
          key: ValueKey('vibe-action-kvm-${device.id}'),
          label: l10n.kvmActionConnecting,
          icon: Icons.sync_rounded,
          textColor: glass.brandOrbitStart,
          backgroundColor: glass.brandSoft,
          borderColor: glass.brandOrbitStart.withAlpha(90),
          onPressed: onKvmPrimaryAction,
        );
      }
      if (kvmState.status == VibeKvmStatus.paused) {
        return VibeGlassCapsule(
          key: ValueKey('vibe-action-kvm-${device.id}'),
          label: l10n.kvmActionResume,
          icon: Icons.play_arrow_rounded,
          textColor: glass.amber,
          backgroundColor: glass.amberSoft,
          borderColor: glass.amber.withAlpha(100),
          onPressed: onKvmPrimaryAction,
        );
      }
      final hotkeyText = kvmState.layout.toggleHotkey?.compactLabel ?? '';
      final label = kvmState.isThunderbolt
          ? l10n.kvmActionThunderboltSharing
          : (hotkeyText.isNotEmpty
              ? l10n.kvmActionSharingSwitchFocusWithHotkey(hotkeyText)
              : l10n.kvmActionSharingSwitchFocus);
      return VibeOrbitButton(
        key: ValueKey('vibe-action-kvm-${device.id}'),
        label: label,
        icon: kvmState.isThunderbolt
            ? Icons.bolt_rounded
            : Icons.keyboard_alt_outlined,
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        onPressed: onKvmPrimaryAction,
      );
    }

    // Idle state: split liquid-glass capsule [⌨️ Share Input | ▾]
    return Container(
      decoration: BoxDecoration(
        color: glass.brandSoft,
        borderRadius: BorderRadius.circular(glass.pillRadius),
        border: Border.all(
          color: glass.brandOrbitStart.withAlpha(glass.isDark ? 100 : 75),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: ValueKey('vibe-action-kvm-${device.id}'),
              onTap: onKvmPrimaryAction,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.keyboard_alt_outlined,
                      size: 15,
                      color: glass.brandOrbitStart,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      l10n.kvmActionShareInput,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: glass.brandOrbitStart,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Container(
            width: 1,
            height: 16,
            color: glass.brandOrbitStart.withAlpha(55),
          ),
          Tooltip(
            message: l10n.kvmActionConfigureTooltip,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: ValueKey('vibe-action-kvm-config-${device.id}'),
                onTap: onKvmConfigure,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 8, 9, 8),
                  child: Icon(
                    Icons.tune_rounded,
                    size: 14,
                    color: glass.brandOrbitStart,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _buildSecondaryStatusLine(String heartbeat, VibeStrings l10n) {
    final parts = <String>[];
    if (heartbeat.isNotEmpty) {
      parts.add(heartbeat);
    } else if (device.inAddressBook) {
      parts.add(l10n.workbenchDeviceFromAddressBook);
    } else if (device.isFavorite) {
      parts.add(l10n.workbenchDeviceFromFavorites);
    } else if (device.isRecent) {
      parts.add(l10n.workbenchDeviceFromRecent);
    }
    if (device.username.trim().isNotEmpty) {
      parts.add(l10n.workbenchDeviceUserLabel(device.username.trim()));
    }
    if (device.version.trim().isNotEmpty) {
      parts.add('v${device.version.trim()}');
    }
    return parts.isEmpty ? l10n.workbenchDeviceReadyHint : parts.join(' · ');
  }

  String _buildRightCaption(VibeStrings l10n) {
    if (!device.isRemotelyControlled && device.activeConnCount > 0) {
      return l10n.workbenchDeviceActiveConns(device.activeConnCount);
    }
    if (device.inAddressBook) {
      return l10n.workbenchDeviceTagAddressBook;
    }
    if (device.isFavorite) {
      return l10n.workbenchDeviceTagFavorite;
    }
    if (device.isRecent) {
      return l10n.workbenchDeviceTagRecent;
    }
    return '';
  }
}

class _BannerActionChip extends StatelessWidget {
  const _BannerActionChip({
    super.key,
    required this.label,
    required this.textColor,
    required this.bgColor,
    this.onTap,
  });

  final String label;
  final Color textColor;
  final Color bgColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: textColor,
            ),
          ),
        ),
      ),
    );
  }
}

/// Precise Input Share permission guidance modal (`K01` bottom-right).
/// Checks Accessibility & Input Monitoring only — never falsely asks for
/// Screen Recording permission since KVM runs a zero-video lightweight session.
Future<bool?> showVibeKvmPermissionDialog(
  BuildContext context, {
  required VibePermissionProbe probePermissions,
  required VibePermissionRequester onRequestPermission,
}) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) => _VibeKvmPermissionDialog(
      probePermissions: probePermissions,
      onRequestPermission: onRequestPermission,
    ),
  );
}

class _VibeKvmPermissionDialog extends StatefulWidget {
  const _VibeKvmPermissionDialog({
    required this.probePermissions,
    required this.onRequestPermission,
  });

  final VibePermissionProbe probePermissions;
  final VibePermissionRequester onRequestPermission;

  @override
  State<_VibeKvmPermissionDialog> createState() =>
      _VibeKvmPermissionDialogState();
}

class _VibeKvmPermissionDialogState extends State<_VibeKvmPermissionDialog> {
  late VibePermissionSnapshot _perms;

  @override
  void initState() {
    super.initState();
    _perms = widget.probePermissions();
  }

  Future<void> _authorize(VibePermissionKind kind) async {
    await widget.onRequestPermission(kind);
    if (!mounted) return;
    setState(() => _perms = widget.probePermissions());
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    return Dialog(
      key: const ValueKey('vibe-kvm-permission-dialog'),
      backgroundColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(26, 35, 56, 0.96)
                : const Color.fromRGBO(255, 255, 255, 0.97),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.verified_user_outlined,
                    size: 19,
                    color: glass.mint,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.kvmPermDialogTitle,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: glass.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                l10n.kvmPermDialogSubtitle,
                style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
              ),
              const SizedBox(height: 14),
              _KvmPermissionItemRow(
                rowKey: const ValueKey('vibe-kvm-perm-accessibility'),
                title: l10n.kvmPermAccessibilityTitle,
                subtitle: l10n.kvmPermAccessibilityDesc,
                granted: _perms.accessibility,
                actionLabel: l10n.kvmPermOpenSettings,
                grantedLabel: l10n.kvmPermGrantedBadge,
                onTap: () => _authorize(VibePermissionKind.accessibility),
              ),
              const SizedBox(height: 8),
              _KvmPermissionItemRow(
                rowKey: const ValueKey('vibe-kvm-perm-input-monitoring'),
                title: l10n.kvmPermInputMonitoringTitle,
                subtitle: l10n.kvmPermInputMonitoringDesc,
                granted: _perms.inputMonitoring,
                actionLabel: l10n.kvmPermOpenSettings,
                grantedLabel: l10n.kvmPermGrantedBadge,
                onTap: () => _authorize(VibePermissionKind.inputMonitoring),
              ),
              const SizedBox(height: 8),
              _KvmPermissionItemRow(
                rowKey: const ValueKey('vibe-kvm-perm-local-network'),
                title: l10n.kvmPermLocalNetworkTitle,
                subtitle: l10n.kvmPermLocalNetworkDesc,
                granted: false,
                informational: true,
                actionLabel: l10n.kvmPermOpenSettings,
                grantedLabel: l10n.kvmPermGrantedBadge,
                onTap: () => launchUrl(Uri.parse(
                    'x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork')),
              ),
              const SizedBox(height: 12),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                decoration: BoxDecoration(
                  color: glass.mintSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: glass.mint.withAlpha(75), width: 1),
                ),
                child: Text(
                  l10n.kvmPermZeroScreenRecordingNote,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: glass.mint,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  VibeGlassDialogButton(
                    label: l10n.commonCancel,
                    variant: VibeGlassButtonVariant.secondary,
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                  const SizedBox(width: 8),
                  VibeGlassDialogButton(
                    key: const ValueKey('vibe-kvm-perm-recheck'),
                    label: l10n.kvmPermRecheckAndContinue,
                    variant: VibeGlassButtonVariant.primary,
                    onPressed: () {
                      final refreshed = widget.probePermissions();
                      setState(() => _perms = refreshed);
                      if (refreshed.accessibility &&
                          refreshed.inputMonitoring) {
                        Navigator.of(context).pop(true);
                      }
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _KvmPermissionItemRow extends StatelessWidget {
  const _KvmPermissionItemRow({
    required this.rowKey,
    required this.title,
    required this.subtitle,
    required this.granted,
    this.informational = false,
    required this.actionLabel,
    required this.grantedLabel,
    required this.onTap,
  });

  final Key rowKey;
  final String title;
  final String subtitle;
  final bool granted;
  final bool informational;
  final String actionLabel;
  final String grantedLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final accent = granted
        ? glass.mint
        : (informational ? glass.amber : glass.coral);
    final pillBg = granted
        ? glass.mintSoft
        : (informational ? glass.amberSoft : glass.coralSoft);

    return Container(
      key: rowKey,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(243, 246, 252, 0.92),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: glass.divider, width: 1),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11, color: glass.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          MouseRegion(
            cursor: granted
                ? SystemMouseCursors.basic
                : SystemMouseCursors.click,
            child: GestureDetector(
              onTap: granted ? null : onTap,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: pillBg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: accent.withAlpha(85), width: 1),
                ),
                child: Text(
                  granted ? grantedLabel : actionLabel,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: accent,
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

class _MetaPill extends StatelessWidget {
  const _MetaPill({
    required this.text,
    required this.textColor,
    required this.backgroundColor,
  });

  final String text;
  final Color textColor;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: textColor,
        ),
      ),
    );
  }
}

class _VibeTailscaleDiscoveredSection extends StatelessWidget {
  const _VibeTailscaleDiscoveredSection({
    required this.peers,
    required this.onConnectPeer,
  });

  final List<VibeTailscaleDiscoveredPeer> peers;
  final ValueChanged<VibeTailscaleDiscoveredPeer> onConnectPeer;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    return Column(
      key: const ValueKey('vibe-tailscale-discovered-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              Icons.radar_rounded,
              size: 16,
              color: glass.mint,
            ),
            const SizedBox(width: 7),
            Text(
              l10n.tailscaleDiscoveredSectionTitle,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.tailscaleDiscoveredSubtitle(peers.length),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: glass.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        for (var i = 0; i < peers.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          _buildDiscoveredCard(context, glass, l10n, peers[i]),
        ],
      ],
    );
  }

  Widget _buildDiscoveredCard(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeTailscaleDiscoveredPeer peer,
  ) {
    final normalizedPath = peer.path.trim().toLowerCase();
    final (pathLabel, pathColor, pathBg) = switch (normalizedPath) {
      'direct' => (l10n.tailscalePathShortDirect, glass.mint, glass.mintSoft),
      'peer_relay' || 'peerrelay' => (
          l10n.tailscalePathShortPeerRelay,
          glass.brandOrbitEnd,
          glass.brandSoft,
        ),
      'derp' => (l10n.tailscalePathShortDerp, glass.amber, glass.amberSoft),
      _ => ('', glass.textMuted, glass.divider),
    };

    return VibeGlassCard(
      key: ValueKey('vibe-tailscale-discovered-card-${peer.peerId}'),
      borderRadius: 16,
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: glass.mintSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.laptop_mac_rounded,
              size: 18,
              color: glass.mint,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 7,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      peer.displayName,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: glass.textPrimary,
                      ),
                    ),
                    if (pathLabel.isNotEmpty)
                      _MetaPill(
                        text: pathLabel,
                        textColor: pathColor,
                        backgroundColor: pathBg,
                      ),
                    if (!peer.acceptingIncoming)
                      _MetaPill(
                        text: l10n.tailscaleDiscoveredNotAccepting,
                        textColor: glass.textMuted,
                        backgroundColor: glass.divider,
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  peer.displayAddress,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(
                    fontSize: 11.5,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          VibeOrbitButton(
            key: ValueKey('vibe-tailscale-discovered-connect-${peer.peerId}'),
            label: l10n.tailscaleDiscoveredConnectAction,
            icon: Icons.play_arrow_rounded,
            onPressed: peer.acceptingIncoming
                ? () => onConnectPeer(peer)
                : null,
          ),
        ],
      ),
    );
  }
}

class _VibePassActivationDialog extends StatefulWidget {
  const _VibePassActivationDialog({
    required this.authService,
    required this.pendingCode,
    required this.isAuthenticated,
    required this.currentUserName,
  });

  final VibeAuthService authService;
  final String pendingCode;
  final bool isAuthenticated;
  final String currentUserName;

  @override
  State<_VibePassActivationDialog> createState() =>
      _VibePassActivationDialogState();
}

class _VibePassActivationDialogState extends State<_VibePassActivationDialog> {
  bool _busy = false;
  String Function(VibeStrings l10n)? _errorBuilder;

  Future<void> _confirm() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _errorBuilder = null;
    });
    try {
      final result =
          await widget.authService.loginWithPass(code: widget.pendingCode);
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      setState(() => _errorBuilder = (s) => e.localizedMessage(s));
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorBuilder = (s) => s.authErrGeneric);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final errorText = _errorBuilder?.call(l10n);
    final currentName = widget.currentUserName.trim().isNotEmpty
        ? widget.currentUserName.trim()
        : l10n.workbenchDefaultUserName;

    return VibeGlassDialogShell(
      key: const ValueKey('vibe-pass-activation-dialog'),
      contentBoxConstraints: const BoxConstraints(maxWidth: 440, minWidth: 340),
      onCancel: _busy ? null : () => Navigator.of(context).pop(null),
      onSubmit: _busy ? null : _confirm,
      title: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: widget.isAuthenticated ? glass.amberSoft : glass.brandSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Icon(
              widget.isAuthenticated
                  ? Icons.warning_amber_rounded
                  : Icons.link_rounded,
              size: 19,
              color: widget.isAuthenticated
                  ? glass.amber
                  : glass.brandOrbitStart,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              l10n.passDialogTitle,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.isAuthenticated) ...[
            Container(
              key: const ValueKey('vibe-pass-dialog-switch-warning'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: glass.coralSoft,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: glass.coral.withAlpha(95)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 18,
                    color: glass.coral,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.passDialogSwitchWarning(currentName),
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        fontWeight: FontWeight.w600,
                        color: glass.coral,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          Text(
            l10n.passDialogUnauthDesc,
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: glass.textSecondary,
            ),
          ),
          if (errorText != null) ...[
            const SizedBox(height: 12),
            Container(
              key: const ValueKey('vibe-pass-dialog-error'),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: glass.coralSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: glass.coral.withAlpha(85)),
              ),
              child: Text(
                errorText,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: glass.coral,
                ),
              ),
            ),
          ],
        ],
      ),
      actions: [
        VibeGlassDialogButton(
          key: const ValueKey('vibe-pass-dialog-cancel-btn'),
          label: widget.isAuthenticated
              ? l10n.passDialogKeepCurrentBtn
              : l10n.commonCancel,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: _busy ? null : () => Navigator.of(context).pop(null),
        ),
        VibeGlassDialogButton(
          key: const ValueKey('vibe-pass-dialog-confirm-btn'),
          label: _busy
              ? l10n.passDialogActivatingBtn
              : (widget.isAuthenticated
                  ? l10n.passDialogSwitchActivateBtn
                  : l10n.passDialogActivateBtn),
          variant: widget.isAuthenticated
              ? VibeGlassButtonVariant.danger
              : VibeGlassButtonVariant.primary,
          onPressed: _busy ? null : _confirm,
        ),
      ],
    );
  }
}


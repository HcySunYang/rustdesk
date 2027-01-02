import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' hide Dialog;
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_device_cover_store.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_menu.dart';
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
import 'package:flutter_hbb/desktop/widgets/vibe_workbench_glass_views.dart';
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
    this.coverStore,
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
  final VibeDeviceCoverStore? coverStore;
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
  late final VibeDeviceCoverStore _coverStore;
  late final bool _ownsCoverStore;
  final GlobalKey _deskSyncSectionKey = GlobalKey();
  final GlobalKey _tailscaleSectionKey = GlobalKey();
  late final RxBool _svcStopped;
  final ValueNotifier<int> _settingsModalSyncTick = ValueNotifier<int>(0);
  List<String> _quickToolsOrder = List<String>.from(kVibeDefaultQuickToolsOrder);
  bool _settingsModalOpen = false;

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
  String _lastAuthUid = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _authService = widget.authService ?? VibeAuthService.instance;
    _lastAuthUid = _authService.currentUser?.uid.trim() ?? '';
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
    _ownsCoverStore = widget.coverStore == null;
    _coverStore = widget.coverStore ?? VibeDeviceCoverStore.live();
    if (widget.enableLiveRuntime) {
      _loadQuickToolsOrder();
      _devicesController.attachLiveRuntime();
      _devicesController.refresh();
      _coverStore.startAutoWallpaperSync();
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
      _userNameWorker = ever<String>(gFFI.userModel.userName, (nextName) {
        if (nextName.trim().isNotEmpty) {
          unawaited(_coverStore.syncLocalMacWallpaperCover());
        }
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
    if (_ownsCoverStore) {
      _coverStore.dispose();
    }
    _settingsModalSyncTick.dispose();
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
    if (!widget.enableLiveRuntime ||
        !isMacOS ||
        isWeb ||
        !widget.bindNativeMenuChannel) {
      return;
    }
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
      _notifySettingsModal();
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
      _notifySettingsModal();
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
    final previousUid = _lastAuthUid;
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
      final nextUid = result.user.uid.trim();
      final switchedAccount = previousUid.isNotEmpty && previousUid != nextUid;
      _lastAuthUid = nextUid;
      if (switchedAccount) {
        _devicesController.clearLastUsed();
        await _coverStore.clearAll(clearDisk: true);
      }
      if (!mounted) return;
      unawaited(_devicesController.refresh());
      if (widget.enableLiveRuntime) {
        unawaited(_coverStore.syncLocalMacWallpaperCover());
      }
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

  void _reconcileAuthUidChange() {
    final nextUid = _authService.currentUser?.uid.trim() ?? '';
    if (nextUid == _lastAuthUid) return;
    final hadPreviousAccount = _lastAuthUid.isNotEmpty;
    _lastAuthUid = nextUid;
    if (hadPreviousAccount) {
      _devicesController.clearLastUsed();
      unawaited(_coverStore.clearAll(clearDisk: true));
    }
  }

  void _onAuthChanged() {
    _reconcileAuthUidChange();
    if (widget.enableLiveRuntime && _authService.isLoggedIn) {
      unawaited(_coverStore.syncLocalMacWallpaperCover());
    }
    if (mounted) setState(() {});
  }

  Future<void> _refreshAuthState() async {
    final me = await _authService.refreshProfile(quiet: true);
    if (mounted && me != null) {
      if (widget.enableLiveRuntime) {
        unawaited(_coverStore.syncLocalMacWallpaperCover());
      }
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

  void _handleAuthExpired() {
    if (!mounted) return;
    _authService.handleSessionExpired();
    unawaited(_handleAfterSignOut());
    showToast(context.vibeL10n.workbenchToastSessionExpired);
  }

  void _notifySettingsModal() {
    if (mounted) {
      _settingsModalSyncTick.value++;
    }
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
        _notifySettingsModal();
      }
      unawaited(_updateController.onAppResumed());
      unawaited(_deskSyncController.onAppResumed());
      unawaited(_devicesController.refresh(quiet: true));
      if (widget.enableLiveRuntime) {
        unawaited(_coverStore.syncLocalMacWallpaperCover());
      }
    }
  }

  void _onDevicesChanged() {
    _syncNativeStatusBarMenu();
    if (widget.enableLiveRuntime) {
      unawaited(_coverStore.syncFromDevices(_devicesController.devices));
    }
    if (mounted) setState(() {});
  }

  void _onServerModelChanged() {
    if (mounted) {
      _devicesController.recompute();
      _syncNativeStatusBarMenu();
      if (widget.enableLiveRuntime &&
          trimID(gFFI.serverModel.serverId.text).isNotEmpty) {
        unawaited(_coverStore.syncLocalMacWallpaperCover());
      }
      setState(() {});
    }
  }

  static const String _kQuickToolsOrderOptionKey =
      'vibe-macos-quick-tools-order';

  void _loadQuickToolsOrder() {
    try {
      final raw = bind.getLocalFlutterOption(k: _kQuickToolsOrderOptionKey);
      if (raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _quickToolsOrder = normalizeVibeQuickToolsOrder(
            decoded.map((e) => e.toString()),
          );
        }
      }
    } catch (_) {}
  }

  void _handleReorderQuickTools(List<String> nextOrder) {
    final normalized = normalizeVibeQuickToolsOrder(nextOrder);
    setState(() {
      _quickToolsOrder = normalized;
    });
    if (widget.enableLiveRuntime) {
      try {
        unawaited(
          bind.setLocalFlutterOption(
            k: _kQuickToolsOrderOptionKey,
            v: jsonEncode(normalized),
          ),
        );
      } catch (_) {}
    }
  }

  Future<void> _openSettingsModal([
    VibeLocalSettingsTab initialTab = VibeLocalSettingsTab.general,
  ]) async {
    if (!mounted || _settingsModalOpen) return;
    _settingsModalOpen = true;
    try {
      await showVibeLocalSettingsModal(
        context,
        builder: (dialogCtx) => ListenableBuilder(
          listenable: Listenable.merge([
            _settingsModalSyncTick,
            _devicesController,
          ]),
          builder: (ctx, _) => Obx(() {
            final l10n = ctx.vibeL10n;
            final resolvedGatewayHost =
                _gatewayHost.isEmpty ? l10n.gatewayNotConfigured : _gatewayHost;
            return VibeLocalSettingsPanel(
              initialTab: initialTab,
              onClose: () => Navigator.of(dialogCtx).pop(),
              permissions: _permissions,
              svcStopped: _svcStopped.value,
              gatewayHost: resolvedGatewayHost,
              wssEnabled: _devicesController.wssEnabled,
              svcStatus: stateGlobal.svcStatus.value,
              onToggleService: _handleToggleService,
              onRequestPermission: _requestPermission,
              onPasswordChanged: _refreshPermanentPasswordState,
              onOpenContact: () => showVibeContactModal(dialogCtx),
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
            );
          }),
        ),
      );
    } finally {
      _settingsModalOpen = false;
      if (mounted && widget.enableLiveRuntime) {
        _refreshPermanentPasswordState();
      }
    }
  }

  Future<void> _handleChangeDeviceCover(VibeDeviceItem device) async {
    final l10n = context.vibeL10n;
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: l10n.deviceCoverPickDialogTitle,
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
        withData: true,
      );
      if (result == null || result.files.isEmpty || !mounted) return;
      final picked = result.files.first;
      Uint8List? bytes = picked.bytes;
      if ((bytes == null || bytes.isEmpty) &&
          picked.path != null &&
          picked.path!.isNotEmpty) {
        bytes = await File(picked.path!).readAsBytes();
      }
      if (bytes == null || bytes.isEmpty) {
        showToast(l10n.deviceCoverInvalidImageError);
        return;
      }
      final res = await _coverStore.uploadCustomCover(
        deviceId: device.id,
        rawImageBytes: bytes,
      );
      if (!mounted) return;
      if (res.ok) {
        showToast(l10n.deviceCoverUpdatedToast);
        unawaited(_devicesController.refresh(quiet: true));
      } else if (res.errorCode == 'INVALID_COVER_IMAGE') {
        showToast(l10n.deviceCoverInvalidImageError);
      } else {
        showToast(l10n.deviceCoverUpdateFailedToast);
      }
    } catch (_) {
      if (mounted) {
        showToast(l10n.deviceCoverUpdateFailedToast);
      }
    }
  }

  Future<void> _handleRestoreDefaultDeviceCover(VibeDeviceItem device) async {
    final l10n = context.vibeL10n;
    final ok = await _coverStore.deleteCustomCover(deviceId: device.id);
    if (!mounted) return;
    if (ok) {
      showToast(l10n.deviceCoverRestoredToast);
      unawaited(_devicesController.refresh(quiet: true));
    } else {
      showToast(l10n.deviceCoverRestoreFailedToast);
    }
  }

  void _handleExternalOpenSettings(SettingsTabKey initialPage) {
    if (!mounted) return;
    unawaited(_openSettingsModal(VibeLocalSettingsTab.general));
  }

  void _openDeskSyncSettings() {
    if (!mounted) return;
    unawaited(_openSettingsModal(VibeLocalSettingsTab.crossMac));
  }

  void _openTailscaleSettings() {
    if (!mounted) return;
    unawaited(_openSettingsModal(VibeLocalSettingsTab.network));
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
      _notifySettingsModal();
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
        _notifySettingsModal();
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
      _devicesController.markDeviceUsed(trimmed);
      await widget.onConnectExecutor!(
        trimmed,
        action,
        takeoverActiveSession: resolvedTakeover,
      );
      return;
    }

    _devicesController.markDeviceUsed(trimmed);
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
      if (widget.enableLiveRuntime) {
        unawaited(_coverStore.syncLocalMacWallpaperCover());
      }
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
      onSignedOut: () => unawaited(_handleAfterSignOut()),
    );
  }

  Future<void> _handleCopyInvite(VibeInviteItem item) async {
    await Clipboard.setData(ClipboardData(text: item.formattedCode));
    showToast(VibeL10n.current.workbenchToastInviteCopied(item.formattedCode));
  }

  Future<void> _handleAfterSignOut() async {
    _devicesController.clearLastUsed();
    await _coverStore.clearAll(clearDisk: true);
    if (mounted) {
      await _devicesController.refresh();
    }
  }

  Future<void> _handleLogout() async {
    await _authService.logout();
    await _handleAfterSignOut();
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

  /// Resolves the immediate opposite light/dark [ThemeMode] for the top-bar
  /// menu's explicit "Switch to Dark Glass / Switch to Light Glass" toggle so
  /// users starting from `ThemeMode.system` see an immediate visual switch.
  Future<void> _handleToggleLightDarkGlass(bool currentlyDark) async {
    final next = currentlyDark ? ThemeMode.light : ThemeMode.dark;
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
      onRefreshDevices: () {
        if (widget.enableLiveRuntime) {
          unawaited(_coverStore.syncLocalMacWallpaperCover());
        }
        _devicesController.refresh();
      },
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
      onToggleDarkGlass: _handleToggleLightDarkGlass,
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
      coverStore: _coverStore,
      quickToolsOrder: _quickToolsOrder,
      onReorderQuickTools: _handleReorderQuickTools,
      onOpenSettingsModal: (tab) => unawaited(_openSettingsModal(tab)),
      onChangeDeviceCover: loggedIn
          ? (device) => unawaited(_handleChangeDeviceCover(device))
          : null,
      onRestoreDefaultDeviceCover: loggedIn
          ? (device) => unawaited(_handleRestoreDefaultDeviceCover(device))
          : null,
      onEditPermanentPassword: () =>
          unawaited(_openSettingsModal(VibeLocalSettingsTab.security)),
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

/// Pure, injectable UI implementation of the macOS Pure Liquid Glass V2.1
/// Workbench (`S01` / `S01-Dark` / `S02` / `S02b` / `S03a` / `S03b`).
///
/// Contains zero direct native FFI calls so every layout, theme, cover,
/// shortcut, action, and permission state can be deterministically tested.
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
    this.onToggleDarkGlass,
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
    this.coverStore,
    this.quickToolsOrder = kVibeDefaultQuickToolsOrder,
    this.onReorderQuickTools,
    this.onOpenSettingsModal,
    this.onChangeDeviceCover,
    this.onRestoreDefaultDeviceCover,
    this.onEditPermanentPassword,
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
  final ValueChanged<bool>? onToggleDarkGlass;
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
  final VibeDeviceCoverStore? coverStore;
  final List<String> quickToolsOrder;
  final ValueChanged<List<String>>? onReorderQuickTools;
  final void Function(VibeLocalSettingsTab initialTab)? onOpenSettingsModal;
  final ValueChanged<VibeDeviceItem>? onChangeDeviceCover;
  final ValueChanged<VibeDeviceItem>? onRestoreDefaultDeviceCover;
  final VoidCallback? onEditPermanentPassword;

  @override
  State<VibeHomeWorkbenchView> createState() => _VibeHomeWorkbenchViewState();
}

class _VibeHomeWorkbenchViewState extends State<VibeHomeWorkbenchView> {
  VibeMacWorkspaceSection _section = VibeMacWorkspaceSection.deviceDetail;
  String? _selectedDeviceId;
  late List<String> _localToolsOrder;
  final GlobalKey _moreButtonKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _localToolsOrder = normalizeVibeQuickToolsOrder(widget.quickToolsOrder);
    _syncSelectedDevice();
    HardwareKeyboard.instance.addHandler(_handleShortcutKey);
  }

  @override
  void didUpdateWidget(covariant VibeHomeWorkbenchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.quickToolsOrder != widget.quickToolsOrder) {
      _localToolsOrder = normalizeVibeQuickToolsOrder(widget.quickToolsOrder);
    }
    _syncSelectedDevice();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleShortcutKey);
    super.dispose();
  }

  List<VibeDeviceItem> get _remoteDevices {
    final normalizedMyId = trimID(widget.myId);
    return widget.devices
        .where((d) =>
            !d.isSelf &&
            (normalizedMyId.isEmpty || trimID(d.id) != normalizedMyId))
        .toList(growable: false);
  }

  void _syncSelectedDevice() {
    final remotes = _remoteDevices;
    if (remotes.isEmpty) {
      _selectedDeviceId = null;
      return;
    }
    final current = _selectedDeviceId;
    if (current != null &&
        remotes.any((d) => trimID(d.id) == trimID(current))) {
      return;
    }
    final firstOnline = remotes.firstWhereOrNull((d) => d.online);
    _selectedDeviceId = (firstOnline ?? remotes.first).id;
  }

  VibeDeviceItem? get _selectedDevice {
    final remotes = _remoteDevices;
    if (remotes.isEmpty) return null;
    final id = _selectedDeviceId;
    if (id != null) {
      final found = remotes.firstWhereOrNull((d) => trimID(d.id) == trimID(id));
      if (found != null) return found;
    }
    return remotes.first;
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

  bool _handleShortcutKey(KeyEvent event) {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (event is! KeyDownEvent) return false;
    if (!HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return false;
    }
    // Never hijack shortcuts while a text field has focus.
    // EditableText attaches its FocusNode to an internal Focus child, so check
    // both the focused widget itself and its ancestor chain.
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext != null &&
        (focusContext.widget is EditableText ||
            focusContext.findAncestorWidgetOfExactType<EditableText>() !=
                null)) {
      return false;
    }

    // ⌘, opens the independent Sequoia Left-Rail Settings modal.
    if (event.logicalKey == LogicalKeyboardKey.comma) {
      _openSettings(VibeLocalSettingsTab.general);
      return true;
    }

    if (widget.activeNav != VibeHomeNavTab.devices) return false;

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
    final targets = _remoteDevices;
    if (idx >= targets.length) return false;

    unawaited(_dispatchConnect(
      targets[idx].id,
      VibeConnectAction.desktop,
      device: targets[idx],
    ));
    return true;
  }

  void _openSettings(VibeLocalSettingsTab tab) {
    if (widget.onOpenSettingsModal != null) {
      widget.onOpenSettingsModal!(tab);
    } else {
      widget.onSelectNav(VibeHomeNavTab.settings);
    }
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

  Future<void> _showPermissionsDialog() async {
    final l10n = context.vibeL10n;
    final perms = widget.permissions;
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierColor: const Color.fromRGBO(10, 12, 18, 0.30),
      builder: (ctx) {
        final glass = VibeGlassTheme.of(ctx);
        Widget permRow(
          String title,
          bool granted,
          VibePermissionKind kind,
        ) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: glass.surfaceInset,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: glass.borderHairline, width: 1),
            ),
            child: Row(
              children: [
                Icon(
                  granted
                      ? Icons.check_circle_rounded
                      : Icons.error_outline_rounded,
                  size: 16,
                  color: granted ? glass.mint : glass.amber,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: glass.textPrimary,
                    ),
                  ),
                ),
                if (!granted)
                  VibeGlassCapsule(
                    key: ValueKey('vibe-perm-grant-${kind.name}'),
                    label: l10n.workbenchPermAuthorize,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    fontSize: 11.5,
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      widget.onRequestPermission(kind);
                    },
                  )
                else
                  Text(
                    l10n.workbenchStatusReadyBadge,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: glass.mint,
                    ),
                  ),
              ],
            ),
          );
        }

        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: Container(
            key: const Key('vibe_permissions_dialog'),
            width: 390,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: glass.surfaceCard,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: glass.isDark
                    ? glass.glassBorderInner
                    : glass.glassBorderOuter,
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: glass.glassShadow,
                  blurRadius: 28,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.workbenchPermissionsTitle,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: glass.textPrimary,
                        ),
                      ),
                    ),
                    Text(
                      l10n.workbenchPermissionsSummary(perms.readyCount),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: perms.allReady ? glass.mint : glass.amber,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                permRow(
                  l10n.workbenchPermScreenRecording,
                  perms.screenRecording,
                  VibePermissionKind.screenRecording,
                ),
                const SizedBox(height: 8),
                permRow(
                  l10n.workbenchPermAccessibility,
                  perms.accessibility,
                  VibePermissionKind.accessibility,
                ),
                const SizedBox(height: 8),
                permRow(
                  l10n.workbenchPermInputMonitoring,
                  perms.inputMonitoring,
                  VibePermissionKind.inputMonitoring,
                ),
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerRight,
                  child: VibeOrbitButton(
                    label: l10n.commonDone,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 8,
                    ),
                    borderRadius: 10,
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _showTopBarMoreMenu(BuildContext context) async {
    final l10n = context.vibeL10n;
    final glass = VibeGlassTheme.of(context);
    final selected = _selectedDevice;
    final activeDetailDevice = (widget.activeNav == VibeHomeNavTab.devices &&
            _section == VibeMacWorkspaceSection.deviceDetail)
        ? selected
        : null;
    final box = _moreButtonKey.currentContext?.findRenderObject() as RenderBox?;
    final globalPos = box != null
        ? box.localToGlobal(Offset(box.size.width, box.size.height + 6))
        : const Offset(860, 58);

    final versionLabel =
        widget.updateState?.formattedCurrentVersion ?? '';

    final entries = <VibeGlassMenuEntry>[
      VibeGlassMenuItem(
        label: l10n.workbenchMenuPermissions,
        icon: Icons.verified_user_outlined,
        trailingLabel: '${widget.permissions.readyCount}/3',
        onTap: () => unawaited(_showPermissionsDialog()),
      ),
      if (activeDetailDevice != null &&
          widget.isLoggedIn &&
          activeDetailDevice.vrApiBacked &&
          widget.onChangeDeviceCover != null)
        VibeGlassMenuItem(
          label: l10n.deviceCoverChangeAction,
          icon: Icons.image_outlined,
          onTap: () => widget.onChangeDeviceCover!(activeDetailDevice),
        ),
      if (activeDetailDevice != null &&
          widget.isLoggedIn &&
          activeDetailDevice.vrApiBacked &&
          activeDetailDevice.hasCustomCover &&
          widget.onRestoreDefaultDeviceCover != null)
        VibeGlassMenuItem(
          label: l10n.deviceCoverRestoreDefaultAction,
          icon: Icons.restore_rounded,
          onTap: () => widget.onRestoreDefaultDeviceCover!(activeDetailDevice),
        ),
      VibeGlassMenuItem(
        label: glass.isDark
            ? l10n.workbenchMenuSwitchLightGlass
            : l10n.workbenchMenuSwitchDarkGlass,
        icon: glass.isDark
            ? Icons.light_mode_outlined
            : Icons.dark_mode_outlined,
        onTap: widget.onToggleDarkGlass != null
            ? () => widget.onToggleDarkGlass!(glass.isDark)
            : widget.onCycleThemeMode,
      ),
      const VibeGlassMenuDivider(),
      VibeGlassMenuItem(
        label: l10n.workbenchMenuPreferences,
        icon: Icons.settings_outlined,
        shortcut: '⌘,',
        onTap: () => _openSettings(VibeLocalSettingsTab.general),
      ),
      if (widget.onOpenContact != null)
        VibeGlassMenuItem(
          label: l10n.workbenchMenuContactFeedback,
          icon: Icons.chat_bubble_outline_rounded,
          onTap: widget.onOpenContact,
        ),
      if (widget.onCheckForUpdates != null ||
          widget.onOpenUpdateDialog != null) ...[
        const VibeGlassMenuDivider(),
        VibeGlassMenuItem(
          label: l10n.workbenchMenuCheckUpdates,
          icon: Icons.arrow_circle_up_rounded,
          trailingLabel: versionLabel.isNotEmpty ? versionLabel : null,
          onTap: _handleUpdateAction,
        ),
      ],
    ];

    await showVibeGlassContextMenu(
      context: context,
      globalPosition: globalPos,
      entries: entries,
    );
  }

  void _handleUpdateAction({bool fallbackToSettings = false}) {
    final curPhase = widget.updateState?.effectivePhase ?? VibeUpdatePhase.idle;
    final shouldStartCheck = curPhase == VibeUpdatePhase.idle ||
        curPhase == VibeUpdatePhase.upToDate ||
        curPhase == VibeUpdatePhase.error;
    if (shouldStartCheck && widget.onCheckForUpdates != null) {
      widget.onCheckForUpdates!();
    } else if (widget.onOpenUpdateDialog != null) {
      widget.onOpenUpdateDialog!();
    } else if (widget.onCheckForUpdates != null) {
      widget.onCheckForUpdates!();
    } else if (fallbackToSettings) {
      _openSettings(VibeLocalSettingsTab.general);
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final remoteDevices = _remoteDevices;
    final selected = _selectedDevice;

    return VibeAuroraBackdrop(
      child: Material(
        type: MaterialType.transparency,
        child: LayoutBuilder(
          builder: (context, viewport) {
            final sidebarWidth = viewport.maxWidth < 840 ? 200.0 : 234.0;
            final eligibleKvmDevices = widget.kvmSupported
                ? remoteDevices
                    .where(isVibeMacOsKvmEligibleDevice)
                    .toList(growable: false)
                : const <VibeDeviceItem>[];
            final sidebarKvmTarget = (selected != null &&
                    widget.kvmSupported &&
                    isVibeMacOsKvmEligibleDevice(selected))
                ? selected
                : (eligibleKvmDevices.firstWhereOrNull((d) => d.online) ??
                    (eligibleKvmDevices.isNotEmpty
                        ? eligibleKvmDevices.first
                        : null));
            final sidebarKvmAvailable = widget.kvmSupported &&
                sidebarKvmTarget != null &&
                (widget.onKvmConfigure != null ||
                    widget.onKvmPrimaryAction != null);

            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Detached floating frosted glass sidebar
                VibeDetachedGlassSidebar(
                  width: sidebarWidth,
                  remoteDevices: remoteDevices,
              selectedDeviceId: selected?.id,
              activeSection: widget.activeNav == VibeHomeNavTab.settings
                  ? VibeMacWorkspaceSection.allDevices
                  : _section,
              isLoggedIn: widget.isLoggedIn,
              userName: widget.userName,
              permissions: widget.permissions,
              kvmSupported: sidebarKvmAvailable,
              kvmState: widget.kvmState,
              myId: widget.myId,
              isTailnetTrusted: _isTailnetTrustedDevice,
              onSelectDevice: (device) {
                if (widget.activeNav != VibeHomeNavTab.devices) {
                  widget.onSelectNav(VibeHomeNavTab.devices);
                }
                setState(() {
                  _selectedDeviceId = device.id;
                  _section = VibeMacWorkspaceSection.deviceDetail;
                });
              },
              onSelectAllDevices: () {
                if (widget.activeNav != VibeHomeNavTab.devices) {
                  widget.onSelectNav(VibeHomeNavTab.devices);
                }
                setState(() {
                  _section = VibeMacWorkspaceSection.allDevices;
                });
              },
              onSelectRemoteHelp: () {
                if (widget.activeNav != VibeHomeNavTab.devices) {
                  widget.onSelectNav(VibeHomeNavTab.devices);
                }
                setState(() {
                  _section = VibeMacWorkspaceSection.remoteHelp;
                });
              },
              onOpenKvm: sidebarKvmAvailable
                  ? () {
                      final target = sidebarKvmTarget;
                      if (widget.onKvmConfigure != null) {
                        widget.onKvmConfigure!(target);
                      } else if (widget.onKvmPrimaryAction != null) {
                        widget.onKvmPrimaryAction!(target);
                      }
                    }
                  : null,
              onOpenDeskSync: () =>
                  _openSettings(VibeLocalSettingsTab.crossMac),
              onLogin: widget.onLogin,
              onOpenAccountCenter: widget.onOpenAccountCenter ?? widget.onLogin,
              onOpenPermissions: () => unawaited(_showPermissionsDialog()),
              onStartWindowDrag: widget.onStartWindowDrag,
              onEndWindowDrag: widget.onEndWindowDrag,
              onToggleMaximize: widget.onToggleMaximize,
            ),

            // Right workspace pane
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildRightTopBar(context, glass, l10n, remoteDevices,
                        selected),
                    if (_shouldShowKvmBanner) ...[
                      const SizedBox(height: 8),
                      _buildCompactKvmBanner(glass, l10n),
                    ],
                    if (widget.showUpdateBanner &&
                        widget.updateState != null) ...[
                      const SizedBox(height: 8),
                      _buildCompactUpdateBanner(glass, l10n),
                    ],
                    const SizedBox(height: 10),
                    Expanded(
                      child: _buildRightBody(
                        context,
                        glass,
                        l10n,
                        remoteDevices,
                        selected,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
          },
        ),
      ),
    );
  }

  bool get _shouldShowKvmBanner {
    final s = widget.kvmState;
    return s.isRunning ||
        s.status == VibeKvmStatus.paused ||
        s.status == VibeKvmStatus.connecting ||
        s.status == VibeKvmStatus.error ||
        (s.errorCode?.isNotEmpty ?? false);
  }

  Widget _buildRightTopBar(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    List<VibeDeviceItem> remoteDevices,
    VibeDeviceItem? selected,
  ) {
    final onlineCount = remoteDevices.where((d) => d.online).length;
    final phase = widget.updateState?.effectivePhase;
    final hasUpdateBadge = widget.showSettingsUpdateDot ||
        phase == VibeUpdatePhase.available ||
        phase == VibeUpdatePhase.readyToInstall;

    Widget buildLeftHeader({
      required bool compactBar,
      required bool ultraCompactBar,
    }) {
      if (widget.activeNav == VibeHomeNavTab.settings) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            VibeGlassCapsule(
              key: const ValueKey('vibe-back-to-devices'),
              label: l10n.workbenchBackToDevices,
              icon: Icons.arrow_back_rounded,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              fontSize: 12,
              onPressed: () => widget.onSelectNav(VibeHomeNavTab.devices),
            ),
            const SizedBox(width: 10),
            Text(
              l10n.workbenchNavSettings,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
          ],
        );
      }

      if (_section == VibeMacWorkspaceSection.remoteHelp) {
        return Text(
          l10n.workbenchQuickConnectOpen,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.25,
            color: glass.textPrimary,
          ),
        );
      }

      if (_section == VibeMacWorkspaceSection.allDevices || selected == null) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                l10n.workbenchAllDevicesNav,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.25,
                  color: glass.textPrimary,
                ),
              ),
            ),
            if (!ultraCompactBar) ...[
              const SizedBox(width: 9),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: glass.surfaceInset,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: glass.borderHairline, width: 1),
                ),
                child: Text(
                  l10n.workbenchOnlineCount(onlineCount),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: glass.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        );
      }

      // S01 Device Detail top header: Device Title + Chip pill + Status pill
      final online = selected.online;
      final isDirect = online && _isTailnetTrustedDevice(selected);
      final occupied = selected.otherRemoteSessions(widget.myId).isNotEmpty;
      final statusColor = !online
          ? glass.textMuted
          : (occupied ? glass.amber : glass.mint);
      final statusBg = !online
          ? glass.surfaceInset
          : (occupied ? glass.amberSoft : glass.mintSoft);
      final statusText = !online
          ? l10n.deviceStatusOffline
          : (occupied
              ? l10n.deviceInUseBadge
              : (isDirect
                  ? '${l10n.deviceStatusOnline} · ${l10n.workbenchStatusDirectShort}'
                  : l10n.deviceStatusOnline));

      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              selected.displayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.25,
                color: glass.textPrimary,
              ),
            ),
          ),
          if (!compactBar && selected.cpu.trim().isNotEmpty) ...[
            const SizedBox(width: 9),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: glass.surfaceInset,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: glass.borderHairline, width: 1),
              ),
              child: Text(
                selected.cpu.trim(),
                style: glass.monoStyle(
                  fontSize: 11,
                  color: glass.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          if (!ultraCompactBar) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
              decoration: BoxDecoration(
                color: statusBg,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: statusColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    statusText,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: statusColor,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      );
    }

    return SizedBox(
      height: 44,
      child: LayoutBuilder(
        builder: (context, barBox) {
          final compactBar = barBox.maxWidth < 560;
          final ultraCompactBar = barBox.maxWidth < 495;

          final leftHeader = buildLeftHeader(
            compactBar: compactBar,
            ultraCompactBar: ultraCompactBar,
          );
          final rightControls = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Allow incoming control pill
              Container(
                padding: EdgeInsets.fromLTRB(
                  ultraCompactBar ? 6 : 10,
                  5,
                  6,
                  5,
                ),
                decoration: BoxDecoration(
                  color: glass.surfaceCard,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: glass.borderHairline, width: 1),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!ultraCompactBar) ...[
                      Text(
                        l10n.workbenchAllowControlShort,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: glass.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 7),
                    ],
                    VibeGlassSwitch(
                      key: const ValueKey('vibe-allow-incoming-switch'),
                      value: !widget.svcStopped,
                      width: 36,
                      height: 21,
                      onChanged: widget.onToggleService,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              // 3-icon frosted glass group (Update / More Menu / Settings)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                decoration: BoxDecoration(
                  color: glass.surfaceCard,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: glass.borderHairline, width: 1),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _TopBarGlassIconButton(
                      key: const ValueKey('vibe-topbar-update-btn'),
                      icon: Icons.arrow_circle_up_rounded,
                      tooltip: l10n.workbenchMenuCheckUpdates,
                      showDot: hasUpdateBadge,
                      onTap: () => _handleUpdateAction(fallbackToSettings: true),
                    ),
                    _TopBarGlassIconButton(
                      key: _moreButtonKey,
                      icon: Icons.more_horiz_rounded,
                      tooltip: l10n.workbenchQuickToolsTitle,
                      onTap: () => unawaited(_showTopBarMoreMenu(context)),
                    ),
                    _TopBarGlassIconButton(
                      key: const ValueKey('vibe-topbar-settings-btn'),
                      icon: Icons.settings_outlined,
                      tooltip: '${l10n.workbenchMenuPreferences} (⌘,)',
                      onTap: () => _openSettings(VibeLocalSettingsTab.general),
                    ),
                  ],
                ),
              ),
            ],
          );

          return Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onPanStart: (_) => widget.onStartWindowDrag?.call(),
                  onPanEnd: (_) => widget.onEndWindowDrag?.call(),
                  onPanCancel: () => widget.onEndWindowDrag?.call(),
                  onDoubleTap: () => widget.onToggleMaximize?.call(),
                  child: const SizedBox.expand(),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: leftHeader,
                    ),
                  ),
                  const SizedBox(width: 8),
                  rightControls,
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildCompactKvmBanner(VibeGlassTheme glass, VibeStrings l10n) {
    final s = widget.kvmState;
    final isError =
        s.status == VibeKvmStatus.error || (s.errorCode?.isNotEmpty ?? false);
    final accent = isError
        ? glass.coral
        : (s.status == VibeKvmStatus.paused ? glass.amber : glass.mint);
    final bg = isError
        ? glass.coralSoft
        : (s.status == VibeKvmStatus.paused ? glass.amberSoft : glass.mintSoft);
    final text = isError
        ? formatVibeKvmErrorMessage(l10n, s)
        : (s.status == VibeKvmStatus.paused
            ? l10n.kvmStatusPausedLabel
            : l10n.kvmStatusActiveLabel);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: accent.withAlpha(90), width: 1),
      ),
      child: Row(
        children: [
          Icon(
            isError ? Icons.error_outline_rounded : Icons.devices_rounded,
            size: 15,
            color: accent,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: accent,
              ),
            ),
          ),
          if (!isError && widget.onKvmTogglePause != null) ...[
            const SizedBox(width: 8),
            VibeGlassCapsule(
              label: s.status == VibeKvmStatus.paused
                  ? l10n.kvmActionResume
                  : l10n.kvmActionPause,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              fontSize: 11,
              onPressed: widget.onKvmTogglePause,
            ),
          ],
          if (!isError && widget.onKvmStop != null) ...[
            const SizedBox(width: 6),
            VibeGlassCapsule(
              label: l10n.kvmActionDisconnect,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              fontSize: 11,
              textColor: glass.coral,
              backgroundColor: glass.coralSoft,
              borderColor: glass.coral.withAlpha(80),
              onPressed: widget.onKvmStop,
            ),
          ],
          if (isError && widget.onKvmDismissError != null) ...[
            const SizedBox(width: 8),
            VibeGlassCapsule(
              label: l10n.kvmActionDismiss,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              fontSize: 11,
              onPressed: widget.onKvmDismissError,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCompactUpdateBanner(VibeGlassTheme glass, VibeStrings l10n) {
    final update = widget.updateState!;
    final isReady = update.effectivePhase == VibeUpdatePhase.readyToInstall;
    final label = isReady
        ? l10n.updateBannerReady
        : l10n.updateBannerAvailable;
    return Container(
      key: VibeUpdateBanner.bannerKey,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
      decoration: BoxDecoration(
        color: glass.surfaceCard,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: glass.borderHairline, width: 1),
      ),
      child: Row(
        children: [
          Icon(Icons.arrow_circle_up_rounded, size: 15, color: glass.mint),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: glass.textPrimary,
              ),
            ),
          ),
          if (widget.onOpenUpdateDialog != null)
            VibeOrbitButton(
              key: VibeUpdateBanner.actionButtonKey,
              label: isReady
                  ? l10n.updateBannerInstallAction
                  : l10n.updateBannerViewAction,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
              borderRadius: 8,
              onPressed: widget.onOpenUpdateDialog,
            ),
          if (widget.onDismissUpdateBanner != null) ...[
            const SizedBox(width: 6),
            IconButton(
              key: VibeUpdateBanner.dismissButtonKey,
              onPressed: widget.onDismissUpdateBanner,
              icon: Icon(Icons.close_rounded, size: 15, color: glass.textMuted),
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              padding: EdgeInsets.zero,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRightBody(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    List<VibeDeviceItem> remoteDevices,
    VibeDeviceItem? selected,
  ) {
    if (widget.activeNav == VibeHomeNavTab.settings) {
      final builder = widget.localSettingsBuilder ?? widget.settingsBuilder;
      return Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: glass.surfaceCard,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: glass.borderHairline, width: 1),
        ),
        child: builder(context),
      );
    }

    if (_section == VibeMacWorkspaceSection.remoteHelp) {
      return VibeRemoteHelpView(
        myId: widget.myId,
        allowIncoming: !widget.svcStopped,
        svcStatus: widget.svcStatus,
        hasPermanentPassword: widget.hasPermanentPassword,
        recentDevices: remoteDevices,
        onCopyMyId: widget.onCopyMyId,
        onEditPermanentPassword: widget.onEditPermanentPassword ??
            () => _openSettings(VibeLocalSettingsTab.security),
        onConnect: (peerId, action) => unawaited(_dispatchConnect(peerId, action)),
      );
    }

    if (widget.isLoading && remoteDevices.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VibeBotBadge(size: 42),
            const SizedBox(height: 14),
            Text(
              l10n.workbenchEmptyLoading,
              style: TextStyle(fontSize: 13.5, color: glass.textSecondary),
            ),
          ],
        ),
      );
    }

    final visibleDiscoveredPeers = _isTailnetActive
        ? widget.tailscaleDiscoveredPeers
        : const <VibeTailscaleDiscoveredPeer>[];

    if (remoteDevices.isEmpty && visibleDiscoveredPeers.isEmpty) {
      return Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 440),
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            color: glass.surfaceCard,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: glass.borderHairline, width: 1),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const VibeBotBadge(size: 46),
              const SizedBox(height: 14),
              Text(
                l10n.workbenchEmptyTitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.workbenchEmptyDesc,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: glass.textSecondary,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (!widget.isLoggedIn)
                    VibeOrbitButton(
                      label: l10n.workbenchPhoneLoginButton,
                      onPressed: widget.onLogin,
                    ),
                  VibeGlassCapsule(
                    label: l10n.workbenchQuickConnectOpen,
                    icon: Icons.bolt_rounded,
                    onPressed: () => setState(
                      () => _section = VibeMacWorkspaceSection.remoteHelp,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    if (_section == VibeMacWorkspaceSection.allDevices || selected == null) {
      return VibeAllDevicesCoverGridView(
        devices: remoteDevices,
        serverTime: widget.serverTime,
        myId: widget.myId,
        coverStore: widget.coverStore,
        disconnectingDeviceIds: widget.disconnectingDeviceIds,
        isTailnetTrusted: _isTailnetTrustedDevice,
        tailscaleDiscoveredPeers: visibleDiscoveredPeers,
        isTailscaleScanning: widget.isTailscaleScanning,
        onSelectDevice: (device) {
          setState(() {
            _selectedDeviceId = device.id;
            _section = VibeMacWorkspaceSection.deviceDetail;
          });
        },
        onConnect: (device, action) =>
            unawaited(_dispatchConnect(device.id, action, device: device)),
        onKvmPrimaryAction:
            widget.kvmSupported ? widget.onKvmPrimaryAction : null,
        onDisconnectAll: widget.onDisconnectAllRemoteSessions == null
            ? null
            : (device) => unawaited(_confirmAndDisconnectAll(device)),
        onChangeCover: widget.isLoggedIn ? widget.onChangeDeviceCover : null,
        onRestoreDefaultCover:
            widget.isLoggedIn ? widget.onRestoreDefaultDeviceCover : null,
        onScanTailnet: widget.onScanTailnet,
        onConnectTailnetDiscovered: widget.onConnectTailnetDiscovered,
      );
    }

    // S01 / S01-Dark · Device Dedicated Home View
    final deviceIdx = remoteDevices.indexWhere(
      (d) => trimID(d.id) == trimID(selected.id),
    );
    final selectedKvmEligible =
        widget.kvmSupported && isVibeMacOsKvmEligibleDevice(selected);
    return VibeDeviceHeroStageView(
      device: selected,
      deviceIndex: deviceIdx,
      serverTime: widget.serverTime,
      myId: widget.myId,
      coverStore: widget.coverStore,
      quickToolsOrder: _localToolsOrder,
      isDirect: _isTailnetTrustedDevice(selected),
      isRefreshing: widget.isRefreshing,
      isDisconnecting:
          widget.disconnectingDeviceIds.contains(trimID(selected.id)),
      onConnect: (action) =>
          unawaited(_dispatchConnect(selected.id, action, device: selected)),
      onKvmPrimaryAction:
          (selectedKvmEligible && widget.onKvmPrimaryAction != null)
              ? () => widget.onKvmPrimaryAction!(selected)
              : null,
      onOpenQuickTools: () => unawaited(
        showVibeQuickToolsSheet(
          context: context,
          device: selected,
          canConnect: selected.online || _isTailnetTrustedDevice(selected),
          quickToolsOrder: _localToolsOrder,
          onReorderTools: (next) {
            setState(() => _localToolsOrder = next);
            widget.onReorderQuickTools?.call(next);
          },
          onConnect: (action) =>
              unawaited(_dispatchConnect(selected.id, action, device: selected)),
          onKvmPrimaryAction:
              (selectedKvmEligible && widget.onKvmPrimaryAction != null)
                  ? () => widget.onKvmPrimaryAction!(selected)
                  : null,
          onKvmConfigure: (selectedKvmEligible && widget.onKvmConfigure != null)
              ? () => widget.onKvmConfigure!(selected)
              : null,
          onOpenDeskSync: () => _openSettings(VibeLocalSettingsTab.crossMac),
          onChangeCover: (widget.isLoggedIn &&
                  selected.vrApiBacked &&
                  widget.onChangeDeviceCover != null)
              ? () => widget.onChangeDeviceCover!(selected)
              : null,
          onRestoreDefaultCover: (widget.isLoggedIn &&
                  selected.vrApiBacked &&
                  widget.onRestoreDefaultDeviceCover != null)
              ? () => widget.onRestoreDefaultDeviceCover!(selected)
              : null,
          onDisconnectAll: widget.onDisconnectAllRemoteSessions == null
              ? null
              : () => unawaited(_confirmAndDisconnectAll(selected)),
          isOccupied: selected.otherRemoteSessions(widget.myId).isNotEmpty,
        ),
      ),
      onRefresh: widget.onRefreshDevices,
      onCopyDeviceId: () {
        unawaited(Clipboard.setData(ClipboardData(text: trimID(selected.id))));
        showToast(l10n.commonCopied);
      },
      onDisconnectAll: widget.onDisconnectAllRemoteSessions == null
          ? null
          : () => unawaited(_confirmAndDisconnectAll(selected)),
    );
  }
}

class _TopBarGlassIconButton extends StatefulWidget {
  const _TopBarGlassIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.showDot = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool showDot;

  @override
  State<_TopBarGlassIconButton> createState() => _TopBarGlassIconButtonState();
}

class _TopBarGlassIconButtonState extends State<_TopBarGlassIconButton> {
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
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 30,
            height: 28,
            decoration: BoxDecoration(
              color: _hovered
                  ? (glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.10)
                      : const Color.fromRGBO(15, 23, 42, 0.06))
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  widget.icon,
                  size: 16,
                  color: glass.textPrimary,
                ),
                if (widget.showDot)
                  Positioned(
                    top: 5,
                    right: 5,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: glass.mint,
                        shape: BoxShape.circle,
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


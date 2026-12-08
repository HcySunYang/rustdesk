import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_update_controller.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/desktop/pages/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_account_center_modal.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_auth_modal.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_contact_modal.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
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
    this.bindNativeMenuChannel = true,
  });

  /// Registered by the active macOS workbench so external callers of
  /// `DesktopTabPage.onAddSetting` / `DesktopSettingPage.switch2page` route
  /// smoothly into the unified Starport shell without spawning a legacy tabbar.
  static void Function(SettingsTabKey initialPage)? activeOpenSettingsHandler;

  final VibePermissionProbe? permissionProbe;
  final VibePermissionRequester? permissionRequester;
  final VibeUpdateController? updateController;
  final bool bindNativeMenuChannel;

  @override
  State<VibeHomeWorkbench> createState() => _VibeHomeWorkbenchState();
}

class _VibeHomeWorkbenchState extends State<VibeHomeWorkbench>
    with WidgetsBindingObserver {
  static const MethodChannel _macHostChannel = MethodChannel('viberemote/host');

  final VibeAuthService _authService = VibeAuthService.instance;
  late final VibeDevicesController _devicesController;
  late final VibeUpdateController _updateController;
  late final bool _ownsUpdateController;
  late final RxBool _svcStopped;

  Timer? _statusTimer;
  Worker? _svcStoppedWorker;
  Worker? _svcStatusWorker;
  Worker? _userNameWorker;

  VibeHomeNavTab _activeNav = VibeHomeNavTab.devices;
  VibePermissionSnapshot _permissions = const VibePermissionSnapshot.none();
  String _gatewayHost = '未配置私有网关';
  bool _apiServerConfigured = false;
  bool _hasWhitelist = false;
  bool _hasPermanentPassword = false;
  bool _pollingRuntime = false;
  bool _queryingPermanentPassword = false;
  bool _watchingInputMonitoring = false;
  bool _updateDialogOpen = false;
  bool _boundNativeMenuChannel = false;
  SvcStatus _lastSvcStatus = SvcStatus.connecting;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _svcStopped = Get.isRegistered<RxBool>(tag: 'stop-service')
        ? Get.find<RxBool>(tag: 'stop-service')
        : false.obs;
    _lastSvcStatus = stateGlobal.svcStatus.value;
    _permissions = _probePermissions();

    _devicesController = VibeDevicesController.live(
      onUnauthorized: _handleAuthExpired,
    );
    _devicesController.addListener(_onDevicesChanged);
    _devicesController.attachLiveRuntime();
    _devicesController.refresh();

    _ownsUpdateController = widget.updateController == null;
    _updateController = widget.updateController ?? VibeUpdateController();
    _updateController.addListener(_onUpdateChanged);
    unawaited(_updateController.initialize());

    if (isMacOS && !isWeb && widget.bindNativeMenuChannel) {
      _macHostChannel.setMethodCallHandler(_handleMacHostMethodCall);
      _boundNativeMenuChannel = true;
    }

    _authService.addListener(_onAuthChanged);
    _refreshAuthState();

    gFFI.serverModel.addListener(_onServerModelChanged);

    _svcStoppedWorker = ever<bool>(_svcStopped, (_) {
      if (mounted) setState(() {});
    });
    _svcStatusWorker = ever<SvcStatus>(stateGlobal.svcStatus, (next) {
      final becameReady =
          _lastSvcStatus != SvcStatus.ready && next == SvcStatus.ready;
      _lastSvcStatus = next;
      if (becameReady) {
        _refreshPermanentPasswordState();
      }
      if (mounted) setState(() {});
    });
    _userNameWorker = ever<String>(gFFI.userModel.userName, (_) {
      if (mounted) setState(() {});
    });

    VibeHomeWorkbench.activeOpenSettingsHandler = _handleExternalOpenSettings;

    _refreshPermanentPasswordState();
    _statusTimer = periodic_immediate(const Duration(seconds: 1), () async {
      await _pollRuntimeState();
    });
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
    _statusTimer?.cancel();
    _svcStoppedWorker?.dispose();
    _svcStatusWorker?.dispose();
    _userNameWorker?.dispose();
    gFFI.serverModel.removeListener(_onServerModelChanged);
    _authService.removeListener(_onAuthChanged);
    _updateController.removeListener(_onUpdateChanged);
    if (_ownsUpdateController) {
      _updateController.dispose();
    }
    _devicesController.removeListener(_onDevicesChanged);
    _devicesController.dispose();
    super.dispose();
  }

  void _onUpdateChanged() {
    if (mounted) setState(() {});
  }

  Future<dynamic> _handleMacHostMethodCall(MethodCall call) async {
    if (call.method == 'vibeTriggerCheckUpdate') {
      await ensureMainWindowRegisteredForNativeWake();
      unawaited(_handleManualCheckUpdate());
    }
    return null;
  }

  Future<void> _handleManualCheckUpdate() async {
    if (!mounted) return;
    if (!_updateController.isSupported) {
      showToast('当前构建未配置更新服务');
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

  void _onAuthChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshAuthState() async {
    final me = await _authService.refreshProfile(quiet: true);
    if (mounted && me != null && _authService.isAdmin) {
      try {
        await _authService.fetchInvites();
      } catch (_) {}
    }
  }

  void _handleAuthExpired() {
    if (!mounted) return;
    _authService.handleSessionExpired();
    showToast('登录状态已失效，请重新登录');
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
    }
  }

  void _onDevicesChanged() {
    if (mounted) setState(() {});
  }

  void _onServerModelChanged() {
    if (mounted) {
      _devicesController.recompute();
      setState(() {});
    }
  }

  void _handleExternalOpenSettings(SettingsTabKey initialPage) {
    if (!mounted) return;
    setState(() {
      _activeNav = VibeHomeNavTab.settings;
    });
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
        nextGateway = sanitizeGatewayHost(rendezvous, apiServer);
        nextApiConfigured = apiServer.trim().isNotEmpty;
        nextWhitelist = idWhitelistNotEmpty() || whitelistNotEmpty();
      } catch (_) {}

      if (!mounted) return;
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

  Future<void> _handleConnect(String peerId, VibeConnectAction action) async {
    final trimmed = trimID(peerId);
    if (trimmed.isEmpty) return;
    await connect(
      context,
      trimmed,
      isFileTransfer: action == VibeConnectAction.fileTransfer,
      isTerminal: action == VibeConnectAction.terminal,
      isTcpTunneling: action == VibeConnectAction.portForward,
    );
  }

  Future<void> _handleToggleService(bool allowIncoming) async {
    await start_service(allowIncoming);
    if (mounted) {
      final stopped = await mainGetBoolOption(kOptionStopService);
      _svcStopped.value = stopped;
      setState(() {});
    }
  }

  Future<void> _handleCopyMyId() async {
    final id = gFFI.serverModel.serverId.text.trim();
    if (id.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: id));
    showToast(translate('Copied'));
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
      }
    }
  }

  Future<void> _handleOpenAccountCenter({
    bool initialCreateInvite = false,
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
          showToast('暂时无法获取账号信息，请稍后重试');
        }
        return;
      }
    }
    await showVibeAccountCenterModal(
      context,
      authService: _authService,
      initialCreateInvite: initialCreateInvite,
      onDevicesMutated: () => _devicesController.refresh(),
      onSignedOut: () => _devicesController.refresh(),
    );
  }

  Future<void> _handleCopyInvite(VibeInviteItem item) async {
    await Clipboard.setData(ClipboardData(text: item.formattedCode));
    showToast('已复制邀请码 ${item.formattedCode}');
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
    final currentThemeMode = MyTheme.getThemeModePreference();
    final authUser = _authService.currentUser;
    final loggedIn = _authService.isLoggedIn || gFFI.userModel.isLogin;
    final displayName = authUser?.effectiveDisplayName ??
        gFFI.userModel.displayNameOrUserName;
    final maskedPhone = authUser?.maskedPhone ?? '';
    return VibeHomeWorkbenchView(
      devices: _devicesController.devices,
      serverTime: _devicesController.serverTime,
      isLoading: !_devicesController.hasLoadedOnce,
      isRefreshing: _devicesController.isRefreshing,
      myId: gFFI.serverModel.serverId.text,
      gatewayHost: _gatewayHost,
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
        if (leavingSettings) {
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
      onCopyMyId: _handleCopyMyId,
      onLogin: _handleLogin,
      onLogout: _handleLogout,
      onOpenAccountCenter: () => _handleOpenAccountCenter(),
      onQuickCreateInvite: () =>
          _handleOpenAccountCenter(initialCreateInvite: true),
      onCopyInvite: _handleCopyInvite,
      onOpenContact: () => showVibeContactModal(context),
      onRequestPermission: _requestPermission,
      onCycleThemeMode: _handleCycleThemeMode,
      updateState:
          _updateController.isSupported ? _updateController.state : null,
      showSettingsUpdateDot: _updateController.showSidebarDot,
      showUpdateBanner: _updateController.showTopBanner,
      onOpenUpdateDialog:
          _updateController.isSupported ? _handleOpenUpdateDialog : null,
      onDismissUpdateBanner: _updateController.isSupported
          ? _updateController.dismissBannerForSession
          : null,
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
        gatewayHost: _gatewayHost,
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
      ),
      settingsBuilder: (ctx) => VibeLocalSettingsPanel(
        permissions: _permissions,
        svcStopped: _svcStopped.value,
        gatewayHost: _gatewayHost,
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
    required this.onCopyMyId,
    required this.onLogin,
    required this.onLogout,
    this.onOpenAccountCenter,
    this.onQuickCreateInvite,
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
    this.updateState,
    this.showSettingsUpdateDot = false,
    this.showUpdateBanner = false,
    this.onOpenUpdateDialog,
    this.onDismissUpdateBanner,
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
  final VoidCallback onCopyMyId;
  final VoidCallback onLogin;
  final VoidCallback onLogout;
  final VoidCallback? onOpenAccountCenter;
  final VoidCallback? onQuickCreateInvite;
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
  final VibeUpdateState? updateState;
  final bool showSettingsUpdateDot;
  final bool showUpdateBanner;
  final VoidCallback? onOpenUpdateDialog;
  final VoidCallback? onDismissUpdateBanner;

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

    widget.onConnect(targets[idx].id, VibeConnectAction.desktop);
    return true;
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
    widget.onConnect(id, action);
  }

  List<VibeDeviceItem> get _remoteDevices {
    final normalizedMyId = trimID(widget.myId);
    return widget.devices
        .where((d) =>
            !d.isSelf &&
            (normalizedMyId.isEmpty || trimID(d.id) != normalizedMyId))
        .toList(growable: false);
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
    final (statusDotColor, statusBgColor, statusText) =
        _resolveGatewayStatus(glass);

    return Container(
      height: 52,
      padding: const EdgeInsets.only(left: 78, right: 16),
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
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(glass.pillRadius),
            ),
            child: Text(
              '星港舱',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: glass.brandOrbitStart,
              ),
            ),
          ),

          // Draggable macOS titlebar spacer
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => widget.onStartWindowDrag?.call(),
              onPanEnd: (_) => widget.onEndWindowDrag?.call(),
              onPanCancel: () => widget.onEndWindowDrag?.call(),
              onDoubleTap: () => widget.onToggleMaximize?.call(),
              child: const SizedBox.expand(),
            ),
          ),

          // Gateway health capsule
          Flexible(
            flex: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
              decoration: BoxDecoration(
                color: statusBgColor,
                borderRadius: BorderRadius.circular(glass.pillRadius),
                border: Border.all(
                  color: statusDotColor.withAlpha(glass.isDark ? 90 : 65),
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
                      color: statusDotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    statusText,
                    style: TextStyle(
                      fontSize: 12,
                      color: statusDotColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),

          // "允许本设备被控" toggle pill
          Container(
            padding: const EdgeInsets.only(left: 11, right: 5, top: 2, bottom: 2),
            decoration: BoxDecoration(
              color: glass.glassElevated,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(color: glass.glassBorderOuter, width: 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '允许本设备被控',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(width: 4),
                SizedBox(
                  height: 26,
                  child: Transform.scale(
                    scale: 0.78,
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
          const SizedBox(width: 8),

          // Theme mode switcher
          _TitleBarIconButton(
            key: const ValueKey('vibe-theme-toggle-button'),
            tooltip: _themeTooltip(widget.themeMode),
            icon: _themeIcon(widget.themeMode),
            onPressed: widget.onCycleThemeMode,
          ),
          const SizedBox(width: 6),

          // Settings button
          _TitleBarIconButton(
            key: const ValueKey('vibe-settings-gear-button'),
            tooltip: '本机设置',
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
  }

  (Color, Color, String) _resolveGatewayStatus(VibeGlassTheme glass) {
    if (widget.svcStopped) {
      return (glass.coral, glass.coralSoft, '被控已关闭');
    }
    switch (widget.svcStatus) {
      case SvcStatus.ready:
        return (glass.mint, glass.mintSoft, '服务正常');
      case SvcStatus.connecting:
        return (glass.amber, glass.amberSoft, '连接中...');
      case SvcStatus.notReady:
        return (glass.coral, glass.coralSoft, '连接异常');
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

  String _themeTooltip(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return '外观：浅色极光玻璃（点击切换）';
      case ThemeMode.dark:
        return '外观：深空液态玻璃（点击切换）';
      case ThemeMode.system:
        return '外观：跟随系统（点击切换）';
    }
  }

  Widget _buildSidebar(
      BuildContext context, VibeGlassTheme glass, int onlineCount) {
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
                      label: '我的设备',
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
                          '$onlineCount 在线',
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
                      label: '本机设置',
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
                    '联系我们',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    '邀请码 · 合作交流',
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
    final formattedId =
        widget.myId.trim().isEmpty ? '正在分配...' : formatID(widget.myId.trim());
    final displayName = widget.userName.trim().isNotEmpty
        ? widget.userName.trim()
        : 'VibeRemote 用户';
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
                          if (widget.maskedPhone.trim().isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              widget.maskedPhone.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: glass.monoStyle(
                                fontSize: 11.5,
                                color: glass.textSecondary,
                              ),
                            ),
                          ],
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
                            '登录账号',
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
                            '同步你的全部 Mac',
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
                      decoration: BoxDecoration(
                        gradient: glass.orbitGradient,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        '手机号登录',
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
                    '本机 ID',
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
                  Text(
                    '复制',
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
              Text(
                '我的邀请码',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: glass.amber.withAlpha(35),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '仅你可见',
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
              '暂无邀请码',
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
              padding: const EdgeInsets.symmetric(vertical: 6),
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(251, 191, 36, 0.14)
                    : Colors.white.withAlpha(210),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: glass.amber.withAlpha(90)),
              ),
              alignment: Alignment.center,
              child: Text(
                '+ 生成新邀请码',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: glass.amber,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPermissionsCard(BuildContext context, VibeGlassTheme glass) {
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
              Text(
                '本机权限自检',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                '$readyCount/3 就绪',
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
            label: '屏幕录制与录音',
            granted: perms.screenRecording,
            onRequest: () =>
                widget.onRequestPermission(VibePermissionKind.screenRecording),
          ),
          const SizedBox(height: 6),
          _PermissionRow(
            key: const ValueKey('vibe-perm-accessibility'),
            label: '辅助功能',
            granted: perms.accessibility,
            onRequest: () =>
                widget.onRequestPermission(VibePermissionKind.accessibility),
          ),
          const SizedBox(height: 6),
          _PermissionRow(
            key: const ValueKey('vibe-perm-input-monitoring'),
            label: '输入监控',
            granted: perms.inputMonitoring,
            onRequest: () =>
                widget.onRequestPermission(VibePermissionKind.inputMonitoring),
          ),
          const SizedBox(height: 8),
          Text(
            perms.allReady ? '签名公证后升级不掉权限' : '点击缺失项前往系统设置授权',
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
                    '我的设备',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.4,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '点击一键进入高清桌面 · 同步管理你的每一台 Mac',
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
            VibeGlassCapsule(
              key: const ValueKey('vibe-quick-connect-toggle'),
              label: _showQuickConnect ? '收起直连' : '快速连接',
              icon: _showQuickConnect ? Icons.close_rounded : Icons.add_rounded,
              onPressed: _toggleQuickConnect,
            ),
            const SizedBox(width: 8),
            VibeGlassCapsule(
              key: const ValueKey('vibe-refresh-devices-button'),
              label: widget.isRefreshing ? '刷新中...' : '刷新状态',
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
                    '登录账号后可自动同步你的全部 Mac 与在线状态',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: glass.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                VibeGlassCapsule(
                  label: '手机号登录',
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

        // Device card stream or empty state
        Expanded(
          child: remoteDevices.isEmpty
              ? _buildEmptyState(context, glass)
              : ListView.separated(
                  itemCount: remoteDevices.length,
                  padding: const EdgeInsets.only(bottom: 12),
                  separatorBuilder: (_, __) => const SizedBox(height: 14),
                  itemBuilder: (ctx, index) {
                    final device = remoteDevices[index];
                    return _VibeDeviceCard(
                      device: device,
                      serverTime: widget.serverTime,
                      shortcutIndex: shortcutMap[device.id],
                      onConnect: (action) =>
                          widget.onConnect(device.id, action),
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
                hintText: '输入目标 Mac 设备 ID（如 123 456 789）直连',
                hintStyle: TextStyle(fontSize: 12.5, color: glass.textMuted),
              ),
              onSubmitted: (_) =>
                  _submitQuickConnect(VibeConnectAction.desktop),
            ),
          ),
          const SizedBox(width: 8),
          VibeOrbitButton(
            label: '进入桌面',
            icon: Icons.play_arrow_rounded,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            onPressed: () => _submitQuickConnect(VibeConnectAction.desktop),
          ),
          const SizedBox(width: 6),
          VibeGlassCapsule(
            label: '文件',
            icon: Icons.folder_outlined,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            fontSize: 12,
            onPressed: () =>
                _submitQuickConnect(VibeConnectAction.fileTransfer),
          ),
          const SizedBox(width: 6),
          VibeGlassCapsule(
            label: '终端',
            icon: Icons.terminal_rounded,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            fontSize: 12,
            onPressed: () => _submitQuickConnect(VibeConnectAction.terminal),
          ),
          const SizedBox(width: 6),
          VibeGlassCapsule(
            label: '端口',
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
                widget.isLoading ? '正在同步星港设备...' : '还没有已发现的 Apple 设备',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '登录账号同步你的公司 Mac 与家里 Mac，或直接输入设备 ID 发起连接。',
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
                      label: '手机号登录',
                      icon: Icons.login_rounded,
                      onPressed: widget.onLogin,
                    ),
                  VibeGlassCapsule(
                    label: '输入设备 ID 直连',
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
    return VibeGlassCard(
      borderRadius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'VibeRemote · 全程安全加密连接',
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
            'VibeRemote for macOS',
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
                  label: '返回我的设备',
                  icon: Icons.arrow_back_rounded,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  fontSize: 12,
                  onPressed: () => widget.onSelectNav(VibeHomeNavTab.devices),
                ),
                const SizedBox(width: 12),
                Text(
                  '本机设置',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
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
              if (widget.trailing != null) widget.trailing!,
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
              '去授权',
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

class _VibeDeviceCard extends StatelessWidget {
  const _VibeDeviceCard({
    required this.device,
    required this.serverTime,
    required this.shortcutIndex,
    required this.onConnect,
  });

  final VibeDeviceItem device;
  final int serverTime;
  final int? shortcutIndex;
  final ValueChanged<VibeConnectAction> onConnect;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final hardwareBadge = device.hardwareBadge;
    final heartbeat = device.heartbeatLabel(serverTime);
    final secondaryStatusLine = _buildSecondaryStatusLine(heartbeat);
    final rightCaption = _buildRightCaption();

    return VibeGlassCard(
      key: ValueKey('vibe-device-card-${device.id}'),
      hoverable: true,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VibeDeviceGlyph(
                formFactor: device.formFactor,
                online: device.online,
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
                            text: '本机',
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
                    Text(
                      secondaryStatusLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: glass.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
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
                          device.online ? '在线' : '离线',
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
                      label: '进入桌面',
                      icon: Icons.play_arrow_rounded,
                      onPressed: () => onConnect(VibeConnectAction.desktop),
                    ),
                    VibeGlassCapsule(
                      key: ValueKey('vibe-action-file-${device.id}'),
                      label: '文件传输',
                      icon: Icons.folder_outlined,
                      onPressed: () =>
                          onConnect(VibeConnectAction.fileTransfer),
                    ),
                    VibeGlassCapsule(
                      key: ValueKey('vibe-action-terminal-${device.id}'),
                      label: '辅助终端',
                      icon: Icons.terminal_rounded,
                      onPressed: () => onConnect(VibeConnectAction.terminal),
                    ),
                    VibeGlassCapsule(
                      key: ValueKey('vibe-action-port-${device.id}'),
                      label: '端口转发',
                      icon: Icons.swap_horiz_rounded,
                      onPressed: () =>
                          onConnect(VibeConnectAction.portForward),
                    ),
                  ],
                ),
              ),
              if (shortcutIndex != null) ...[
                const SizedBox(width: 10),
                VibeKeycap(text: '⌘ $shortcutIndex 秒连'),
              ],
            ],
          ),
        ],
      ),
    );
  }

  String _buildSecondaryStatusLine(String heartbeat) {
    final parts = <String>[];
    if (heartbeat.isNotEmpty) {
      parts.add(heartbeat);
    } else if (device.inAddressBook) {
      parts.add('来自个人设备簿');
    } else if (device.isFavorite) {
      parts.add('来自收藏设备');
    } else if (device.isRecent) {
      parts.add('来自最近连接');
    }
    if (device.username.trim().isNotEmpty) {
      parts.add('用户 ${device.username.trim()}');
    }
    if (device.version.trim().isNotEmpty) {
      parts.add('v${device.version.trim()}');
    }
    return parts.isEmpty ? '已就绪 · 点击下方快捷入口发起连接' : parts.join(' · ');
  }

  String _buildRightCaption() {
    if (device.activeConnCount > 0) {
      return '活跃连接 ${device.activeConnCount}';
    }
    if (device.inAddressBook) {
      return '已入簿';
    }
    if (device.isFavorite) {
      return '已收藏';
    }
    if (device.isRecent) {
      return '最近连接';
    }
    return '';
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

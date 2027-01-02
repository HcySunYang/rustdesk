import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_device_cover_store.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_takeover_dialogs.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_port_forward_controller.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_port_forward_sheet.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_settings_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_account_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_auth_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_device_detail_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_pass_dialog.dart';
import 'package:flutter_hbb/utils/http_service.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

/// Responsive width breakpoint separating iPhone single-column layout (`< 700`)
/// and iPad split-sidebar + multi-column grid layout (`>= 700`).
const double kVibeIosTabletBreakpoint = 700.0;

/// Formats an end-user-friendly metadata summary line for an iOS device card
/// using the shared [VibeDeviceItem.metadataLine] single source of truth.
String formatVibeIosDeviceMetadataLine(VibeDeviceItem device) =>
    device.metadataLine;

/// Resolves iOS controller-only gateway health status from real observable
/// signals (since iOS does not compile the desktop `rendezvous_mediator`
/// heartbeat service).
SvcStatus resolveVibeIosGatewayStatus({
  required bool hasConfiguredGateway,
  required bool vrApiActive,
  required bool? healthProbeOk,
}) {
  if (!hasConfiguredGateway) {
    return SvcStatus.notReady;
  }
  if (vrApiActive || healthProbeOk == true) {
    return SvcStatus.ready;
  }
  if (healthProbeOk == false) {
    return SvcStatus.notReady;
  }
  return SvcStatus.connecting;
}

/// 3-slot Pure Apple Liquid Glass navigation tabs (`I01` / `I04` / `I05a`):
/// My Devices | Remote Assist | Me.
enum VibeIosNavTab { devices, remoteHelp, settings }

enum VibeIosConnectAction {
  desktop,
  fileTransfer,
  terminal,
  portForward,
}

typedef VibeIosConnectCallback = Future<void> Function(
  String peerId,
  VibeIosConnectAction action, {
  VibeDeviceItem? device,
});

typedef VibeIosConnectWithTakeoverCallback = Future<void> Function(
  String peerId,
  VibeIosConnectAction action, {
  VibeDeviceItem? device,
  bool takeoverActiveSession,
});

/// Native iOS MethodChannel bridge (`viberemote/ios_host`) aligned with
/// `docs/viberemote/ios/spec.md` §3.1.
class VibeIosHostBridge {
  VibeIosHostBridge._();

  static const MethodChannel channel = MethodChannel('viberemote/ios_host');

  static Future<bool> openAppSettings() async {
    try {
      final opened = await channel.invokeMethod<bool>('openAppSettings');
      return opened == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openInAppSafari(Uri uri) {
    return launchVibeIosInAppSafari(uri, channel: channel);
  }

  static Future<bool> shareFile(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;
    try {
      final shared = await channel.invokeMethod<bool>(
        'vibeIosShareFile',
        <String, dynamic>{'path': trimmed},
      );
      return shared == true;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> consumePendingLaunchUrl() async {
    try {
      final raw =
          await channel.invokeMethod<String>('consumePendingLaunchUrl');
      final trimmed = raw?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    } catch (_) {
      return null;
    }
  }

  static void setOnOpenUrlHandler(ValueChanged<String>? handler) {
    if (handler == null) {
      channel.setMethodCallHandler(null);
      return;
    }
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onOpenUrl') {
        final raw = call.arguments?.toString().trim() ?? '';
        if (raw.isNotEmpty) {
          handler(raw);
        }
      }
      return null;
    });
  }
}

/// Pure Apple Liquid Glass V2.1 Mobile Home Shell for iOS & iPadOS
/// (`I01` / `I01-Dark` / `I02` / `I03` / `I04` / `I05a`).
///
/// Consumes shared [VibeDevicesController], [VibeAuthService], and
/// [VibeDeviceCoverStore] with zero fabricated telemetry, zero purple/blue
/// legacy chrome, and zero per-frame `BackdropFilter`.
class VibeIosHomePage extends StatefulWidget {
  const VibeIosHomePage({
    super.key,
    this.authService,
    this.devicesController,
    this.coverStore,
    this.passLinkCoordinator,
    this.enableLiveRuntime = true,
    this.initialSvcStatus,
    this.currentAppVersion,
    this.onConnectAction,
    this.onConnectWithTakeover,
    this.onPortForward,
    this.onOpenAppSettings,
    this.onOpenFeedback,
    this.onNotice,
    this.themeModeOverride,
    this.onThemeModeChanged,
    this.currentLangOverride,
    this.onLanguageChanged,
    this.initialQuickToolsOrder,
    this.onSaveQuickToolsOrder,
    this.onPickCoverBytes,
  });

  final VibeAuthService? authService;
  final VibeDevicesController? devicesController;
  final VibeDeviceCoverStore? coverStore;
  final VibePassLinkCoordinator? passLinkCoordinator;
  final bool enableLiveRuntime;
  final SvcStatus? initialSvcStatus;
  final String? currentAppVersion;
  final VibeIosConnectCallback? onConnectAction;
  final VibeIosConnectWithTakeoverCallback? onConnectWithTakeover;
  final Future<void> Function(VibeDeviceItem device)? onPortForward;
  final Future<void> Function()? onOpenAppSettings;
  final VoidCallback? onOpenFeedback;
  final ValueChanged<String>? onNotice;
  final ThemeMode? themeModeOverride;
  final Future<void> Function(ThemeMode mode)? onThemeModeChanged;
  final String? currentLangOverride;
  final Future<void> Function(String lang)? onLanguageChanged;
  final List<String>? initialQuickToolsOrder;
  final Future<void> Function(List<String> order)? onSaveQuickToolsOrder;
  final VibeIosPickCoverBytesCallback? onPickCoverBytes;

  @override
  State<VibeIosHomePage> createState() => _VibeIosHomePageState();
}

class _VibeIosHomePageState extends State<VibeIosHomePage> {
  late final VibeAuthService _authService;
  late final VibeDevicesController _devicesController;
  late final bool _ownsDevicesController;
  late final VibeDeviceCoverStore _coverStore;
  late final bool _ownsCoverStore;
  late final VibePassLinkCoordinator _passLinkCoordinator;

  final TextEditingController _quickIdController = TextEditingController();
  final FocusNode _quickIdFocus = FocusNode();

  StreamSubscription? _uniLinksSubscription;
  Timer? _statusTimer;

  VibeIosNavTab _activeTab = VibeIosNavTab.devices;
  VibeIosConnectAction _remoteHelpMode = VibeIosConnectAction.desktop;
  List<String> _quickToolsOrder =
      List<String>.from(kVibeIosDefaultQuickToolsOrder);
  final List<String> _recentAssistIds = <String>[];
  String _lastSyncedAuthUid = '';
  Completer<void>? _pendingCoverClearGate;

  bool _passDialogOpen = false;
  bool _pollingStatus = false;

  SvcStatus _svcStatus = SvcStatus.connecting;
  String _resolvedAppVersion = '';

  @override
  void initState() {
    super.initState();
    _authService = widget.authService ?? VibeAuthService.instance;
    _lastSyncedAuthUid = _authService.isLoggedIn
        ? (_authService.currentUser?.uid.trim() ?? '')
        : '';
    _passLinkCoordinator =
        widget.passLinkCoordinator ?? VibePassLinkCoordinator.instance;
    _svcStatus = widget.initialSvcStatus ??
        (widget.enableLiveRuntime
            ? stateGlobal.svcStatus.value
            : SvcStatus.ready);

    _ownsDevicesController = widget.devicesController == null;
    _devicesController = widget.devicesController ??
        VibeDevicesController.live(
          onUnauthorized: _handleAuthExpired,
        );

    _ownsCoverStore = widget.coverStore == null;
    _coverStore = widget.coverStore ?? VibeDeviceCoverStore.live();

    _quickToolsOrder = _loadQuickToolsOrder();

    _authService.addListener(_onAuthChanged);
    _devicesController.addListener(_onDevicesChanged);
    _passLinkCoordinator.addListener(_onPassLinkChanged);

    if (_devicesController.devices.isNotEmpty) {
      unawaited(_coverStore.syncFromDevices(_devicesController.devices));
    }

    if (widget.enableLiveRuntime) {
      stateGlobal.isInMainPage = true;
      _devicesController.attachLiveRuntime();
      unawaited(
        gFFI.serverModel.fetchID().then((_) {
          if (mounted) _devicesController.recompute();
        }).catchError((_) {}),
      );
      unawaited(_devicesController.refresh());
      unawaited(_refreshAuthProfile());
      unawaited(_pollRuntimeGateway());
      if (widget.currentAppVersion == null) {
        unawaited(_resolveLocalPackageInfo());
      }
      _statusTimer = Timer.periodic(
        const Duration(seconds: 15),
        (_) => unawaited(_pollRuntimeGateway()),
      );

      if (!isWeb) {
        _uniLinksSubscription = listenUniLinks();
        VibeIosHostBridge.setOnOpenUrlHandler(_handleNativeOpenUrl);
        unawaited(_drainPendingNativeLaunchUrl());
      }
    }

    if (_passLinkCoordinator.hasPendingCode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeShowPassActivationDialog();
      });
    }
  }

  @override
  void dispose() {
    _statusTimer?.cancel();
    _uniLinksSubscription?.cancel();
    if (widget.enableLiveRuntime && !isWeb) {
      VibeIosHostBridge.setOnOpenUrlHandler(null);
    }
    _authService.removeListener(_onAuthChanged);
    _devicesController.removeListener(_onDevicesChanged);
    _passLinkCoordinator.removeListener(_onPassLinkChanged);
    if (_ownsDevicesController) {
      _devicesController.dispose();
    }
    if (_ownsCoverStore) {
      _coverStore.dispose();
    }
    _quickIdController.dispose();
    _quickIdFocus.dispose();
    super.dispose();
  }

  List<String> _loadQuickToolsOrder() {
    if (widget.initialQuickToolsOrder != null) {
      return normalizeVibeIosQuickToolsOrder(widget.initialQuickToolsOrder!);
    }
    if (!widget.enableLiveRuntime) {
      return List<String>.from(kVibeIosDefaultQuickToolsOrder);
    }
    try {
      final raw =
          bind.mainGetLocalOption(key: kVibeIosQuickToolsOrderKey).trim();
      if (raw.isEmpty) {
        return List<String>.from(kVibeIosDefaultQuickToolsOrder);
      }
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return normalizeVibeIosQuickToolsOrder(
          decoded.map((e) => e.toString()),
        );
      }
    } catch (_) {}
    return List<String>.from(kVibeIosDefaultQuickToolsOrder);
  }

  Future<void> _persistQuickToolsOrder(List<String> next) async {
    final normalized = normalizeVibeIosQuickToolsOrder(next);
    if (mounted) {
      setState(() => _quickToolsOrder = normalized);
    }
    if (widget.onSaveQuickToolsOrder != null) {
      await widget.onSaveQuickToolsOrder!(normalized);
      return;
    }
    if (!widget.enableLiveRuntime) return;
    try {
      await bind.mainSetLocalOption(
        key: kVibeIosQuickToolsOrderKey,
        value: jsonEncode(normalized),
      );
    } catch (_) {}
  }

  void _reconcileAuthUidChange() {
    final nextUid = _authService.isLoggedIn
        ? (_authService.currentUser?.uid.trim() ?? '')
        : '';
    if (nextUid == _lastSyncedAuthUid) return;
    final hadPreviousAccount = _lastSyncedAuthUid.isNotEmpty;
    _lastSyncedAuthUid = nextUid;
    if (hadPreviousAccount) {
      _recentAssistIds.clear();
      _devicesController.clearLastUsed();
      final gate = Completer<void>();
      _pendingCoverClearGate = gate;
      unawaited(
        _coverStore.clearAll(clearDisk: true).whenComplete(() {
          if (identical(_pendingCoverClearGate, gate)) {
            _pendingCoverClearGate = null;
          }
          if (!gate.isCompleted) {
            gate.complete();
          }
        }),
      );
    }
  }

  Future<void> _awaitPendingCoverClearThenRefresh({
    bool forceClearDisk = false,
  }) async {
    _reconcileAuthUidChange();
    final pendingGate = _pendingCoverClearGate;
    if (pendingGate != null && !pendingGate.isCompleted) {
      await pendingGate.future;
    } else if (forceClearDisk) {
      _recentAssistIds.clear();
      _devicesController.clearLastUsed();
      await _coverStore.clearAll(clearDisk: true);
    }
    if (!mounted) return;
    unawaited(_devicesController.refresh());
  }

  void _onAuthChanged() {
    _reconcileAuthUidChange();
    if (_authService.isLoggedIn && _devicesController.devices.isNotEmpty) {
      unawaited(_coverStore.syncFromDevices(_devicesController.devices));
    }
    if (mounted) setState(() {});
  }

  void _onDevicesChanged() {
    if (!mounted) return;
    if (widget.enableLiveRuntime &&
        _devicesController.vrApiActive &&
        _svcStatus != SvcStatus.ready) {
      _svcStatus = SvcStatus.ready;
      stateGlobal.svcStatus.value = SvcStatus.ready;
    }
    if (_devicesController.devices.isNotEmpty) {
      unawaited(_coverStore.syncFromDevices(_devicesController.devices));
    }
    setState(() {});
  }

  void _onPassLinkChanged() {
    if (!mounted || !_passLinkCoordinator.hasPendingCode) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      unawaited(_maybeShowPassActivationDialog());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeShowPassActivationDialog();
      });
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  void _handleNativeOpenUrl(String rawUrl) {
    if (!mounted) return;
    handleUriLink(uriString: rawUrl);
  }

  Future<void> _drainPendingNativeLaunchUrl() async {
    final pending = await VibeIosHostBridge.consumePendingLaunchUrl();
    if (!mounted || pending == null || pending.isEmpty) return;
    handleUriLink(uriString: pending);
  }

  Future<void> _resolveLocalPackageInfo() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final parsedBuild = int.tryParse(info.buildNumber.trim()) ?? 0;
      if (parsedBuild > 0 && appBuildNumber <= 0) {
        appBuildNumber = parsedBuild;
      }
      final trimmedVer = info.version.trim();
      if (trimmedVer.isNotEmpty && version.trim().isEmpty) {
        version = trimmedVer;
      }
      if (mounted && _resolvedAppVersion != trimmedVer) {
        setState(() {
          _resolvedAppVersion = trimmedVer;
        });
      }
    } catch (_) {
      // Best-effort version hydration for the About section.
    }
  }

  Future<void> _refreshAuthProfile() async {
    final me = await _authService.refreshProfile(quiet: true);
    if (!mounted || me == null) return;
    if (_authService.isAdmin) {
      unawaited(
        _authService
            .fetchInvites()
            .catchError((_) => const <VibeInviteItem>[]),
      );
      unawaited(
        _authService
            .fetchAdminPasses()
            .catchError((_) => const <VibeAccessPassItem>[]),
      );
    }
  }

  Future<void> _pollRuntimeGateway() async {
    if (!mounted || _pollingStatus) return;
    _pollingStatus = true;
    try {
      var rendezvous = '';
      var apiServer = '';
      var apiBase = '';
      try {
        rendezvous =
            (await bind.mainGetOption(key: 'custom-rendezvous-server')).trim();
      } catch (_) {}
      try {
        apiServer = (await bind.mainGetApiServer()).trim();
      } catch (_) {}
      try {
        apiBase = await VibeAuthService.resolveLiveApiBaseUrl();
      } catch (_) {}

      final hasConfiguredGateway =
          rendezvous.isNotEmpty || apiServer.isNotEmpty || apiBase.isNotEmpty;

      bool? healthProbeOk;
      if (!hasConfiguredGateway) {
        healthProbeOk = false;
      } else if (_devicesController.vrApiActive) {
        healthProbeOk = true;
      } else if (apiBase.isNotEmpty) {
        final healthUri = Uri.tryParse('$apiBase/health');
        if (healthUri != null) {
          try {
            final resp = await http.get(healthUri);
            healthProbeOk = resp.statusCode >= 200 && resp.statusCode < 300;
          } catch (_) {
            healthProbeOk = false;
          }
        } else {
          healthProbeOk = false;
        }
      }

      final nextStatus = resolveVibeIosGatewayStatus(
        hasConfiguredGateway: hasConfiguredGateway,
        vrApiActive: _devicesController.vrApiActive,
        healthProbeOk: healthProbeOk,
      );
      stateGlobal.svcStatus.value = nextStatus;

      if (mounted && nextStatus != _svcStatus) {
        setState(() {
          _svcStatus = nextStatus;
        });
      }
    } finally {
      _pollingStatus = false;
    }
  }

  void _emitNotice(String message, {VibeToastTone tone = VibeToastTone.neutral}) {
    if (widget.onNotice != null) {
      widget.onNotice!(message);
    } else {
      showToast(message, tone: tone);
    }
  }

  void _handleAuthExpired() {
    unawaited(_authService.handleSessionExpired());
    if (mounted) {
      _emitNotice(
        context.vibeL10n.workbenchToastSessionExpired,
        tone: VibeToastTone.warning,
      );
    }
  }

  String get _effectiveAppVersion {
    final override = widget.currentAppVersion?.trim() ?? '';
    if (override.isNotEmpty) return override;
    if (_resolvedAppVersion.isNotEmpty) return _resolvedAppVersion;
    final globalVer = version.trim();
    if (globalVer.isNotEmpty) return globalVer;
    return '0.0.0';
  }

  Future<void> _openAppSettings() async {
    if (widget.onOpenAppSettings != null) {
      await widget.onOpenAppSettings!();
      return;
    }
    await VibeIosHostBridge.openAppSettings();
  }

  Future<void> _openAuthSheet() async {
    final signedIn = await showVibeIosAuthSheet(
      context,
      authService: _authService,
      onNotice: (m) => _emitNotice(m),
      onSwitchToPassCode: () => unawaited(_openManualPassDialog()),
    );
    if (signedIn == true && mounted) {
      unawaited(_devicesController.refresh());
      if (_authService.isAdmin) {
        unawaited(
          _authService
              .fetchInvites()
              .catchError((_) => const <VibeInviteItem>[]),
        );
        unawaited(
          _authService
              .fetchAdminPasses()
              .catchError((_) => const <VibeAccessPassItem>[]),
        );
      }
    }
  }

  Future<void> _openAccountSheet() async {
    await showVibeIosAccountSheet(
      context,
      authService: _authService,
      onDevicesMutated: () => unawaited(_devicesController.refresh()),
      onSignedOut: () => unawaited(
        _awaitPendingCoverClearThenRefresh(forceClearDisk: true),
      ),
    );
  }

  Future<void> _openManualPassDialog() async {
    if (_passDialogOpen) return;
    _passDialogOpen = true;
    VibeLoginResult? result;
    try {
      result = await showVibeIosPassActivateDialog(
        context,
        authService: _authService,
        pendingCode: null,
        isAuthenticated: _authService.isLoggedIn,
        currentUserName: _authService.currentUser?.effectiveDisplayName ?? '',
      );
    } finally {
      _passDialogOpen = false;
    }
    if (!mounted || result == null) return;
    await _onPassActivated(result);
  }

  Future<void> _maybeShowPassActivationDialog() async {
    if (!mounted || _passDialogOpen) return;
    final pendingCode = _passLinkCoordinator.peekPendingCode();
    if (pendingCode == null || pendingCode.isEmpty) return;

    _passDialogOpen = true;
    final isAuthenticated = widget.enableLiveRuntime
        ? (_authService.isLoggedIn || gFFI.userModel.isLogin)
        : _authService.isLoggedIn;
    final currentUserName = _authService.currentUser?.effectiveDisplayName ??
        (widget.enableLiveRuntime ? gFFI.userModel.displayNameOrUserName : '');

    VibeLoginResult? result;
    try {
      result = await showVibeIosPassActivateDialog(
        context,
        authService: _authService,
        pendingCode: pendingCode,
        isAuthenticated: isAuthenticated,
        currentUserName: currentUserName,
      );
    } finally {
      _passDialogOpen = false;
    }

    if (!mounted) return;
    if (_passLinkCoordinator.peekPendingCode() == pendingCode) {
      _passLinkCoordinator.clearPendingCode();
    }
    if (result != null) {
      await _onPassActivated(result);
    }
    if (mounted && _passLinkCoordinator.hasPendingCode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeShowPassActivationDialog();
      });
    }
  }

  Future<void> _onPassActivated(VibeLoginResult result) async {
    final nextUid = result.user.uid.trim();
    final switchedAccount =
        _lastSyncedAuthUid.isNotEmpty && _lastSyncedAuthUid != nextUid;
    if (switchedAccount) {
      _lastSyncedAuthUid = nextUid;
      _recentAssistIds.clear();
      _devicesController.clearLastUsed();
      await _coverStore.clearAll(clearDisk: true);
    } else {
      await _awaitPendingCoverClearThenRefresh();
      if (!mounted) return;
      _finishPassActivatedPostRefresh(result);
      return;
    }
    if (!mounted) return;
    unawaited(_devicesController.refresh());
    _finishPassActivatedPostRefresh(result);
  }

  void _finishPassActivatedPostRefresh(VibeLoginResult result) {
    if (_authService.isAdmin) {
      unawaited(
        _authService
            .fetchInvites()
            .catchError((_) => const <VibeInviteItem>[]),
      );
      unawaited(
        _authService
            .fetchAdminPasses()
            .catchError((_) => const <VibeAccessPassItem>[]),
      );
    }
    _emitNotice(
      context.vibeL10n.passDialogWelcomeToast(
        result.user.effectiveDisplayName,
      ),
      tone: VibeToastTone.success,
    );
  }

  String get _effectiveLocalDeviceId {
    final fromController = _devicesController.myDeviceId;
    if (fromController.isNotEmpty) return fromController;
    if (widget.enableLiveRuntime) {
      return trimID(gFFI.serverModel.serverId.text);
    }
    return '';
  }

  VibeDeviceItem? _findDeviceById(String cleanId) {
    for (final item in _devicesController.devices) {
      if (trimID(item.id) == cleanId) return item;
    }
    return null;
  }

  void _recordRecentAssistId(String cleanId) {
    if (cleanId.isEmpty) return;
    void apply() {
      _recentAssistIds.remove(cleanId);
      _recentAssistIds.insert(0, cleanId);
      if (_recentAssistIds.length > 8) {
        _recentAssistIds.removeRange(8, _recentAssistIds.length);
      }
    }

    if (mounted) {
      setState(apply);
    } else {
      apply();
    }
  }

  Future<void> _openDeviceDetail(VibeDeviceItem device) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => VibeIosDeviceDetailPage(
          device: device,
          devicesController: _devicesController,
          coverStore: _coverStore,
          localDeviceId: _effectiveLocalDeviceId,
          quickToolsOrder: _quickToolsOrder,
          onQuickToolsOrderChanged: (next) =>
              unawaited(_persistQuickToolsOrder(next)),
          onConnectAction: (dev, action) => _triggerConnect(
            dev.id,
            action,
            device: dev,
          ),
          onDisconnectAll: _handleDisconnectAllRemoteSessions,
          onPickCoverBytes: widget.onPickCoverBytes,
          onNotice: (msg, {tone = VibeToastTone.neutral}) =>
              _emitNotice(msg, tone: tone),
        ),
      ),
    );
  }

  Future<void> _handleDisconnectAllRemoteSessions(VibeDeviceItem device) async {
    final confirmed = await showVibeDisconnectAllConfirmDialog(
      context,
      deviceTitle: device.displayTitle,
      sessionCount: device.remoteSessions.length,
    );
    if (!confirmed || !mounted) return;

    final result =
        await _devicesController.disconnectAllRemoteSessions(device.id);
    if (!mounted) return;
    final l10n = context.vibeL10n;
    if (result.ok) {
      if (!result.online) {
        _emitNotice(
          l10n.deviceDisconnectAllOfflineToast,
          tone: VibeToastTone.neutral,
        );
      } else if (result.cleared) {
        _emitNotice(
          l10n.deviceDisconnectAllSuccessToast,
          tone: VibeToastTone.success,
        );
      } else {
        _emitNotice(
          l10n.deviceDisconnectAllQueuedToast,
          tone: VibeToastTone.neutral,
        );
      }
    } else if (result.errorCode != 'IN_PROGRESS') {
      _emitNotice(
        l10n.deviceDisconnectAllFailedToast,
        tone: VibeToastTone.error,
      );
    }
  }

  Future<void> _triggerConnect(
    String peerId,
    VibeIosConnectAction action, {
    VibeDeviceItem? device,
  }) async {
    final cleanId = trimID(peerId);
    if (cleanId.isEmpty) {
      _emitNotice(
        context.vibeL10n.iosQuickConnectInvalidId,
        tone: VibeToastTone.warning,
      );
      return;
    }

    _recordRecentAssistId(cleanId);
    final targetDevice = device ?? _findDeviceById(cleanId);

    if (action == VibeIosConnectAction.portForward) {
      _devicesController.markDeviceUsed(cleanId);
      if (widget.onPortForward != null && targetDevice != null) {
        await widget.onPortForward!(targetDevice);
        return;
      }
      if (widget.onConnectWithTakeover != null) {
        await widget.onConnectWithTakeover!(
          cleanId,
          action,
          device: targetDevice,
          takeoverActiveSession: false,
        );
        return;
      }
      if (widget.onConnectAction != null) {
        await widget.onConnectAction!(cleanId, action, device: targetDevice);
        return;
      }
      await _openPortForwardSheet(
        peerId: cleanId,
        deviceTitle: targetDevice?.displayTitle ?? formatID(cleanId),
      );
      return;
    }

    var takeoverActiveSession = false;
    if (action == VibeIosConnectAction.desktop && targetDevice != null) {
      final otherSessions =
          targetDevice.otherRemoteSessions(_effectiveLocalDeviceId);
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

    _devicesController.markDeviceUsed(cleanId);

    if (widget.onConnectWithTakeover != null) {
      await widget.onConnectWithTakeover!(
        cleanId,
        action,
        device: targetDevice,
        takeoverActiveSession: takeoverActiveSession,
      );
      return;
    }

    if (widget.onConnectAction != null) {
      await widget.onConnectAction!(cleanId, action, device: targetDevice);
      return;
    }

    await connect(
      context,
      cleanId,
      isFileTransfer: action == VibeIosConnectAction.fileTransfer,
      isTerminal: action == VibeIosConnectAction.terminal,
      takeoverActiveSession: takeoverActiveSession,
    );
  }

  Future<void> _openPortForwardSheet({
    required String peerId,
    required String deviceTitle,
  }) async {
    final controller = VibePortForwardTunnelController(
      peerId: peerId,
      urlLauncher: VibeIosHostBridge.openInAppSafari,
    );
    await showVibeIosPortForwardSheet(
      context: context,
      controller: controller,
      deviceTitle: deviceTitle,
      disposeControllerOnClose: true,
    );
  }

  void _submitRemoteHelpConnect() {
    final cleanId = trimID(_quickIdController.text);
    if (cleanId.length < 6) {
      _emitNotice(
        context.vibeL10n.iosQuickConnectInvalidId,
        tone: VibeToastTone.warning,
      );
      return;
    }
    _quickIdFocus.unfocus();
    unawaited(_triggerConnect(cleanId, _remoteHelpMode));
  }

  String _gatewayStatusText(VibeStrings l10n) {
    return switch (_svcStatus) {
      SvcStatus.ready => l10n.iosGatewayConnected,
      SvcStatus.connecting => l10n.iosGatewayConnecting,
      SvcStatus.notReady => l10n.iosGatewayOffline,
    };
  }

  Color _gatewayStatusColor(VibeGlassTheme glass) {
    return switch (_svcStatus) {
      SvcStatus.ready => glass.mint,
      SvcStatus.connecting => glass.amber,
      SvcStatus.notReady => glass.coral,
    };
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final isTablet = width >= kVibeIosTabletBreakpoint;

    return Scaffold(
      backgroundColor: VibeGlassTheme.of(context).windowBg,
      body: VibeAuroraBackdrop(
        child: SafeArea(
          bottom: false,
          child: isTablet
              ? _buildTabletLayout(context)
              : _buildPhoneLayout(context),
        ),
      ),
    );
  }

  Widget _buildActiveTabBody(
    VibeGlassTheme glass,
    VibeStrings l10n, {
    required bool isTablet,
  }) {
    return switch (_activeTab) {
      VibeIosNavTab.devices =>
        _buildDevicesBody(glass, l10n, isTablet: isTablet),
      VibeIosNavTab.remoteHelp =>
        _buildRemoteHelpBody(glass, l10n, isTablet: isTablet),
      VibeIosNavTab.settings => _buildSettingsBody(l10n),
    };
  }

  Widget _buildPhoneLayout(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    return Stack(
      children: [
        Column(
          children: [
            _buildTopHeader(glass, l10n, compact: true),
            Expanded(
              child: _buildActiveTabBody(glass, l10n, isTablet: false),
            ),
          ],
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 0,
          child: SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: 10),
            child: _buildPhoneBottomNav(glass, l10n),
          ),
        ),
      ],
    );
  }

  Widget _buildTabletLayout(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final user = _authService.currentUser;
    final isSignedIn = _authService.isLoggedIn && user != null;
    final gwColor = _gatewayStatusColor(glass);

    return Row(
      key: const ValueKey('vibe-ios-tablet-layout'),
      children: [
        // Left Pure Liquid Glass floating detached rail
        Container(
          width: 248,
          margin: const EdgeInsets.fromLTRB(14, 10, 0, 14),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(22, 25, 34, 0.92)
                : const Color.fromRGBO(255, 255, 255, 0.88),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color:
                  glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
            ),
            boxShadow: [
              BoxShadow(
                color: glass.glassShadow,
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const VibeBotBadge(size: 32),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'VibeRemote',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: glass.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              _TabletNavTile(
                key: const ValueKey('vibe-ios-nav-devices'),
                icon: Icons.devices_rounded,
                label: l10n.workbenchNavDevices,
                badge: _devicesController.devices.isNotEmpty
                    ? '${_devicesController.onlineCount}'
                    : null,
                selected: _activeTab == VibeIosNavTab.devices,
                onTap: () => setState(() => _activeTab = VibeIosNavTab.devices),
              ),
              const SizedBox(height: 6),
              _TabletNavTile(
                key: const ValueKey('vibe-ios-nav-remote-help'),
                icon: Icons.support_agent_rounded,
                label: l10n.iosNavRemoteHelp,
                selected: _activeTab == VibeIosNavTab.remoteHelp,
                onTap: () =>
                    setState(() => _activeTab = VibeIosNavTab.remoteHelp),
              ),
              const SizedBox(height: 6),
              _TabletNavTile(
                key: const ValueKey('vibe-ios-nav-settings'),
                icon: Icons.person_outline_rounded,
                label: l10n.iosNavMe,
                selected: _activeTab == VibeIosNavTab.settings,
                onTap: () =>
                    setState(() => _activeTab = VibeIosNavTab.settings),
              ),
              const Spacer(),
              if (_svcStatus != SvcStatus.ready) ...[
                Container(
                  key: const ValueKey('vibe-ios-connection-status-pill'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: glass.surfaceInset,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: glass.divider),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: gwColor,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          _gatewayStatusText(l10n),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: glass.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],
              GestureDetector(
                key: const ValueKey('vibe-ios-account-avatar-btn'),
                behavior: HitTestBehavior.opaque,
                onTap: isSignedIn ? _openAccountSheet : _openAuthSheet,
                child: Container(
                  padding: const EdgeInsets.all(10),
                  constraints: const BoxConstraints(minHeight: 54),
                  decoration: BoxDecoration(
                    color: glass.surfaceInset,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: glass.divider),
                  ),
                  child: Row(
                    children: [
                      _buildAvatarCircle(glass, user, isSignedIn, size: 34),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              isSignedIn
                                  ? user.effectiveDisplayName
                                  : l10n.iosSignInBannerCta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: glass.textPrimary,
                              ),
                            ),
                            Text(
                              isSignedIn
                                  ? (user.maskedPhone.isNotEmpty
                                      ? '+86 ${user.maskedPhone}'
                                      : l10n.accountDirectAccessSubtitle)
                                  : l10n.iosPassCodeQuickEntry,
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
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _buildActiveTabBody(glass, l10n, isTablet: true),
        ),
      ],
    );
  }

  Widget _buildTopHeader(
    VibeGlassTheme glass,
    VibeStrings l10n, {
    required bool compact,
  }) {
    final user = _authService.currentUser;
    final isSignedIn = _authService.isLoggedIn && user != null;
    final gwColor = _gatewayStatusColor(glass);

    return Padding(
      padding: EdgeInsets.fromLTRB(16, compact ? 8 : 12, 16, 6),
      child: Row(
        children: [
          const VibeBotBadge(size: 30),
          const SizedBox(width: 8),
          Text(
            'VibeRemote',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
              color: glass.textPrimary,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _svcStatus != SvcStatus.ready
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      key: const ValueKey('vibe-ios-connection-status-pill'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: glass.surfaceCard,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: glass.isDark
                              ? glass.glassBorderInner
                              : glass.glassBorderOuter,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: gwColor,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              _gatewayStatusText(l10n),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: glass.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          const SizedBox(width: 6),
          Semantics(
            button: true,
            label: l10n.iosAccountAvatarTooltip,
            child: GestureDetector(
              key: const ValueKey('vibe-ios-account-avatar-btn'),
              behavior: HitTestBehavior.opaque,
              onTap: isSignedIn ? _openAccountSheet : _openAuthSheet,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: _buildAvatarCircle(glass, user, isSignedIn, size: 34),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAvatarCircle(
    VibeGlassTheme glass,
    VibeUserProfile? user,
    bool isSignedIn, {
    required double size,
  }) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: isSignedIn ? glass.primaryCtaGradient : null,
        color: isSignedIn ? null : glass.surfaceInset,
        border: Border.all(
          color: isSignedIn
              ? (glass.isDark
                  ? const Color.fromRGBO(255, 255, 255, 0.30)
                  : glass.primaryCtaTopHighlight)
              : glass.divider,
          width: 1.0,
        ),
      ),
      alignment: Alignment.center,
      child: isSignedIn && user != null
          ? Text(
              computeAvatarInitials(user.effectiveDisplayName),
              style: TextStyle(
                fontSize: size * 0.40,
                fontWeight: FontWeight.w700,
                color: glass.primaryCtaFg,
              ),
            )
          : Icon(
              Icons.person_outline_rounded,
              size: size * 0.54,
              color: glass.textPrimary,
            ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 1: My Devices (I01 / I01-Dark)
  // Primary Mac Full-Width Cover Hero + 2-Column Cover Bento Grid + Offline Rows
  // ---------------------------------------------------------------------------

  Widget _buildDevicesBody(
    VibeGlassTheme glass,
    VibeStrings l10n, {
    required bool isTablet,
  }) {
    final devices = _devicesController.devices;
    final isSignedIn = _authService.isLoggedIn;
    final onlineDevices = devices.where((d) => d.online).toList(growable: false);
    final offlineDevices =
        devices.where((d) => !d.online).toList(growable: false);
    final VibeDeviceItem? heroDevice = onlineDevices.isNotEmpty
        ? onlineDevices.first
        : (devices.isNotEmpty ? devices.first : null);
    final List<VibeDeviceItem> secondaryOnline = onlineDevices.length > 1
        ? onlineDevices.sublist(1)
        : const <VibeDeviceItem>[];
    final List<VibeDeviceItem> remainingOffline = heroDevice != null
        ? offlineDevices
            .where((d) => d.id != heroDevice.id)
            .toList(growable: false)
        : offlineDevices;

    return RefreshIndicator(
      key: const ValueKey('vibe-ios-devices-refresh'),
      color: glass.textPrimary,
      onRefresh: () => _devicesController.refresh(),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          16,
          isTablet ? 14 : 4,
          16,
          isTablet ? 28 : 118,
        ),
        children: [
          // Section Header (`I01`: title + inline soft-mint `N 在线` pill + sleek glass pill)
          Row(
            children: [
              Expanded(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        l10n.workbenchNavDevices,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isTablet ? 26 : 25,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                          color: glass.textPrimary,
                        ),
                      ),
                    ),
                    if (devices.isNotEmpty) ...[
                      const SizedBox(width: 9),
                      Container(
                        key: const ValueKey('vibe-ios-online-count-pill'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: _devicesController.onlineCount > 0
                              ? (glass.isDark
                                  ? const Color.fromRGBO(52, 211, 153, 0.16)
                                  : const Color.fromRGBO(16, 185, 129, 0.12))
                              : glass.surfaceInset,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          _devicesController.onlineCount > 0
                              ? l10n.iosHeaderOnlinePill(
                                  _devicesController.onlineCount,
                                )
                              : l10n.iosHeaderAllOfflinePill,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: _devicesController.onlineCount > 0
                                ? (glass.isDark
                                    ? const Color(0xFF34D399)
                                    : const Color(0xFF059669))
                                : glass.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 36,
                child: TextButton.icon(
                  key: const ValueKey('vibe-ios-quick-connect-toggle'),
                  onPressed: () =>
                      setState(() => _activeTab = VibeIosNavTab.remoteHelp),
                  style: TextButton.styleFrom(
                    backgroundColor: glass.surfaceCard,
                    foregroundColor: glass.textPrimary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 0,
                    ),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(999),
                      side: BorderSide(
                        color: glass.isDark
                            ? glass.glassBorderInner
                            : glass.glassBorderOuter,
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.support_agent_rounded, size: 15),
                  label: Text(
                    l10n.iosNavRemoteHelp,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),

          if (!isSignedIn) ...[
            const SizedBox(height: 12),
            _buildSignInPromptBanner(glass, l10n),
          ],

          const SizedBox(height: 14),

          if (devices.isEmpty)
            _buildEmptyState(glass, l10n)
          else if (isTablet)
            Column(
              key: const ValueKey('vibe-ios-tablet-device-grid'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (heroDevice != null) ...[
                  _buildHeroDeviceCard(
                    glass,
                    l10n,
                    heroDevice,
                    isTablet: true,
                  ),
                  const SizedBox(height: 14),
                ],
                if (secondaryOnline.isNotEmpty) ...[
                  _buildSectionLabel(
                    glass,
                    l10n.iosOtherOnlineDevicesTitle,
                  ),
                  const SizedBox(height: 8),
                  _buildTwoColumnCoverGrid(glass, l10n, secondaryOnline),
                  const SizedBox(height: 14),
                ],
                if (remainingOffline.isNotEmpty) ...[
                  _buildSectionLabel(glass, l10n.iosOfflineDevicesTitle),
                  const SizedBox(height: 8),
                  ...remainingOffline.map(
                    (dev) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _buildOfflineCompactRow(glass, l10n, dev),
                    ),
                  ),
                ],
              ],
            )
          else ...[
            if (heroDevice != null) ...[
              _buildHeroDeviceCard(glass, l10n, heroDevice, isTablet: false),
              const SizedBox(height: 14),
            ],
            if (secondaryOnline.isNotEmpty) ...[
              _buildSectionLabel(glass, l10n.iosOtherOnlineDevicesTitle),
              const SizedBox(height: 8),
              _buildTwoColumnCoverGrid(glass, l10n, secondaryOnline),
              const SizedBox(height: 14),
            ],
            if (remainingOffline.isNotEmpty) ...[
              _buildSectionLabel(glass, l10n.iosOfflineDevicesTitle),
              const SizedBox(height: 8),
              Column(
                key: const ValueKey('vibe-ios-offline-section'),
                children: remainingOffline
                    .map(
                      (dev) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _buildOfflineCompactRow(glass, l10n, dev),
                      ),
                    )
                    .toList(growable: false),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildSectionLabel(VibeGlassTheme glass, String label) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.1,
          color: glass.textSecondary,
        ),
      ),
    );
  }

  String _formatShortControlledLabel(
    VibeDeviceItem device,
    VibeStrings l10n,
  ) {
    final sessions = device.remoteSessions;
    if (sessions.length == 1) {
      return l10n.iosCardControlledByShort(sessions.first.displayLabel(l10n));
    }
    return l10n.iosCardControlledCountShort(sessions.length);
  }

  Widget _buildCoverStatusPill(
    VibeStrings l10n,
    VibeDeviceItem device, {
    bool compact = false,
  }) {
    final controlled = device.isRemotelyControlled;
    final bgColor = controlled
        ? const Color.fromRGBO(146, 64, 14, 0.80)
        : const Color.fromRGBO(17, 19, 24, 0.60);
    final borderColor = controlled
        ? const Color.fromRGBO(251, 191, 36, 0.36)
        : const Color.fromRGBO(255, 255, 255, 0.20);
    final dotColor = controlled
        ? const Color(0xFFFBBF24)
        : (device.online ? const Color(0xFF34D399) : const Color(0xFF9CA3AF));
    final label = controlled
        ? l10n.iosStatusControlledPill
        : (device.online ? l10n.deviceStatusOnline : l10n.deviceStatusOffline);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 9.5,
        vertical: compact ? 3.5 : 4.5,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: borderColor, width: 0.6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: compact ? 6 : 6.5,
            height: compact ? 6 : 6.5,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dotColor,
            ),
          ),
          SizedBox(width: compact ? 4.5 : 5),
          Text(
            label,
            style: TextStyle(
              fontSize: compact ? 10.5 : 11,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  /// Primary / Last-Used Online Mac Full-Width Real Cover Hero Card (`I01` / `I01-Dark`).
  Widget _buildHeroDeviceCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeDeviceItem device, {
    required bool isTablet,
  }) {
    final hwBadge = device.hardwareBadge;
    final controlled = device.isRemotelyControlled;
    final isDisconnecting = _devicesController.isDisconnecting(device.id);
    final amberTextColor =
        glass.isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);
    final coralTextColor =
        glass.isDark ? const Color(0xFFFB7185) : const Color(0xFFE11D48);

    return Container(
      key: ValueKey('vibe-ios-hero-device-card-${device.id}'),
      decoration: BoxDecoration(
        color: glass.surfaceCard,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
        ),
        boxShadow: [
          BoxShadow(
            color: glass.glassShadow,
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: GestureDetector(
        key: ValueKey('vibe-ios-device-card-${device.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => unawaited(_openDeviceDetail(device)),
        child: AspectRatio(
          aspectRatio: isTablet ? 2.2 : 1.54,
          child: Stack(
            fit: StackFit.expand,
            children: [
              VibeDeviceCoverView(
                store: _coverStore,
                deviceId: device.id,
                coverHash: device.coverHash,
                isDark: glass.isDark,
                offline: !device.online,
              ),
              // Subtle top/bottom gradient scrim for legibility
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color.fromRGBO(0, 0, 0, 0.22),
                      Colors.transparent,
                      Color.fromRGBO(0, 0, 0, 0.36),
                    ],
                    stops: [0.0, 0.44, 1.0],
                  ),
                ),
              ),
              // Top-left status pill (`在线` / amber `被控中`), top-right hardware chip pill
              Positioned(
                top: 12,
                left: 12,
                right: 12,
                child: Row(
                  children: [
                    _buildCoverStatusPill(l10n, device),
                    const Spacer(),
                    if (hwBadge.isNotEmpty)
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9.5,
                            vertical: 4.5,
                          ),
                          decoration: BoxDecoration(
                            color: const Color.fromRGBO(17, 19, 24, 0.54),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: const Color.fromRGBO(255, 255, 255, 0.18),
                              width: 0.6,
                            ),
                          ),
                          child: Text(
                            hwBadge,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              // Floating Liquid Glass bottom dock inside the hero cover (zero outer strip)
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                  decoration: BoxDecoration(
                    gradient: glass.glassDockGradient,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.16)
                          : const Color.fromRGBO(255, 255, 255, 0.85),
                      width: 0.8,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color.fromRGBO(0, 0, 0, 0.14),
                        blurRadius: 16,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              device.displayTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.25,
                                color: glass.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            if (controlled)
                              Row(
                                key: ValueKey(
                                  'vibe-device-inuse-strip-${device.id}',
                                ),
                                children: [
                                  Flexible(
                                    child: Text(
                                      _formatShortControlledLabel(device, l10n),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: amberTextColor,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  GestureDetector(
                                    key: ValueKey(
                                      'vibe-device-disconnect-all-${device.id}',
                                    ),
                                    behavior: HitTestBehavior.opaque,
                                    onTap: isDisconnecting
                                        ? null
                                        : () => unawaited(
                                              _handleDisconnectAllRemoteSessions(
                                                device,
                                              ),
                                            ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 2,
                                        vertical: 1,
                                      ),
                                      child: isDisconnecting
                                          ? SizedBox(
                                              width: 12,
                                              height: 12,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 1.8,
                                                valueColor:
                                                    AlwaysStoppedAnimation<
                                                        Color>(coralTextColor),
                                              ),
                                            )
                                          : Text(
                                              l10n.iosCardDisconnectShort,
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                                color: coralTextColor,
                                              ),
                                            ),
                                    ),
                                  ),
                                ],
                              )
                            else
                              Text(
                                device.hasRecentUsage
                                    ? l10n.iosHeroLastUsedSubtitle
                                    : l10n.iosHeroPrimarySubtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: glass.textSecondary,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        height: 40,
                        child: VibeOrbitButton(
                          key: ValueKey(
                            'vibe-ios-device-desktop-${device.id}',
                          ),
                          label: l10n.iosHeroEnterBtn,
                          icon: Icons.play_arrow_rounded,
                          borderRadius: 999,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 8,
                          ),
                          onPressed: () => unawaited(
                            _triggerConnect(
                              device.id,
                              VibeIosConnectAction.desktop,
                              device: device,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 2-Column Real Cover Bento Grid for secondary online Macs (`I01` / `I01-Dark`).
  ///
  /// Uses [IntrinsicHeight] + [CrossAxisAlignment.stretch] with a fixed 3-row
  /// body so idle and remotely-controlled cards are mathematically guaranteed
  /// to share identical pixel height.
  Widget _buildTwoColumnCoverGrid(
    VibeGlassTheme glass,
    VibeStrings l10n,
    List<VibeDeviceItem> devices,
  ) {
    final rows = <Widget>[];
    for (var i = 0; i < devices.length; i += 2) {
      final left = devices[i];
      final right = i + 1 < devices.length ? devices[i + 1] : null;
      rows.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _buildBentoCoverCard(glass, l10n, left)),
                const SizedBox(width: 12),
                Expanded(
                  child: right != null
                      ? _buildBentoCoverCard(glass, l10n, right)
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Column(
      key: const ValueKey('vibe-ios-bento-online-grid'),
      children: rows,
    );
  }

  Widget _buildBentoCoverCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeDeviceItem device,
  ) {
    final hwBadge = device.hardwareBadge;
    final heartbeat =
        device.heartbeatLabel(_devicesController.serverTime, l10n);
    final metaLine = (hwBadge.isNotEmpty && heartbeat.isNotEmpty)
        ? '$hwBadge · $heartbeat'
        : (hwBadge.isNotEmpty
            ? hwBadge
            : (heartbeat.isNotEmpty ? heartbeat : formatID(device.id)));
    final controlled = device.isRemotelyControlled;
    final isDisconnecting = _devicesController.isDisconnecting(device.id);
    final amberTextColor =
        glass.isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);
    final coralTextColor =
        glass.isDark ? const Color(0xFFFB7185) : const Color(0xFFE11D48);

    return Container(
      key: ValueKey('vibe-ios-device-card-${device.id}'),
      decoration: BoxDecoration(
        color: glass.surfaceCard,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
        ),
        boxShadow: [
          BoxShadow(
            color: glass.glassShadow,
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => unawaited(_openDeviceDetail(device)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 10,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  VibeDeviceCoverView(
                    store: _coverStore,
                    deviceId: device.id,
                    coverHash: device.coverHash,
                    isDark: glass.isDark,
                    offline: !device.online,
                  ),
                  Positioned(
                    top: 8,
                    left: 8,
                    child: _buildCoverStatusPill(l10n, device, compact: true),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    device.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    metaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: glass.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 22,
                    child: controlled
                        ? Row(
                            key: ValueKey(
                              'vibe-device-inuse-strip-${device.id}',
                            ),
                            children: [
                              Expanded(
                                child: Text(
                                  _formatShortControlledLabel(device, l10n),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: amberTextColor,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              GestureDetector(
                                key: ValueKey(
                                  'vibe-device-disconnect-all-${device.id}',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onTap: isDisconnecting
                                    ? null
                                    : () => unawaited(
                                          _handleDisconnectAllRemoteSessions(
                                            device,
                                          ),
                                        ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                    vertical: 1,
                                  ),
                                  child: isDisconnecting
                                      ? SizedBox(
                                          width: 13,
                                          height: 13,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.8,
                                            valueColor:
                                                AlwaysStoppedAnimation<Color>(
                                              coralTextColor,
                                            ),
                                          ),
                                        )
                                      : Text(
                                          l10n.iosCardDisconnectShort,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: coralTextColor,
                                          ),
                                        ),
                                ),
                              ),
                            ],
                          )
                        : Row(
                            children: [
                              Expanded(
                                child: Text(
                                  l10n.iosCardTapToEnter,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: glass.textMuted,
                                  ),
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
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Compact single-line offline device row with 45% frosted dim thumbnail (`I01`).
  Widget _buildOfflineCompactRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeDeviceItem device,
  ) {
    final heartbeat =
        device.heartbeatLabel(_devicesController.serverTime, l10n);
    final subtitle = heartbeat.isNotEmpty
        ? '${l10n.deviceStatusOffline} · $heartbeat'
        : l10n.deviceStatusOffline;

    return Material(
      key: ValueKey('vibe-ios-device-card-${device.id}'),
      color: glass.surfaceCard,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: () => unawaited(_openDeviceDetail(device)),
        borderRadius: BorderRadius.circular(18),
        child: Container(
          constraints: const BoxConstraints(minHeight: 66),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color:
                  glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 68,
                height: 44,
                child: VibeDeviceCoverView(
                  store: _coverStore,
                  deviceId: device.id,
                  coverHash: device.coverHash,
                  isDark: glass.isDark,
                  offline: true,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      device.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: glass.textMuted,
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
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 2: Remote Assist (I04)
  // Segmented Mode + Top-Right Pass Code Pill + 9-Digit ID + Recent w/ Covers
  // ---------------------------------------------------------------------------

  Widget _buildRemoteHelpBody(
    VibeGlassTheme glass,
    VibeStrings l10n, {
    required bool isTablet,
  }) {
    final recentDevices = _resolveRecentAssistDevices();

    return ListView(
      key: const ValueKey('vibe-ios-remote-help-view'),
      padding: EdgeInsets.fromLTRB(
        16,
        isTablet ? 14 : 6,
        16,
        isTablet ? 28 : 118,
      ),
      children: [
        // Header + Top-Right Pass Code Pill
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.iosNavRemoteHelp,
                    style: TextStyle(
                      fontSize: isTablet ? 24 : 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.iosRemoteHelpSubtitle,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: glass.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              height: 44,
              child: TextButton.icon(
                key: const ValueKey('vibe-ios-remote-help-pass-btn'),
                onPressed: _openManualPassDialog,
                style: TextButton.styleFrom(
                  backgroundColor: glass.surfaceCard,
                  foregroundColor: glass.textPrimary,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999),
                    side: BorderSide(
                      color: glass.isDark
                          ? glass.glassBorderInner
                          : glass.glassBorderOuter,
                    ),
                  ),
                ),
                icon: const Icon(Icons.vpn_key_outlined, size: 15),
                label: Text(
                  l10n.iosRemoteHelpPassCodePill,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Direct-Connect Glass Card
        Container(
          key: const ValueKey('vibe-ios-quick-connect-panel'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: glass.surfaceCard,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color:
                  glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
            ),
            boxShadow: [
              BoxShadow(
                color: glass.glassShadow,
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 4-Mode Segmented Control
              Container(
                key: const ValueKey('vibe-ios-remote-help-mode-selector'),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: glass.surfaceInset,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: glass.divider),
                ),
                child: Row(
                  children: [
                    _RemoteHelpModeChip(
                      key: const ValueKey('vibe-ios-remote-help-mode-desktop'),
                      label: l10n.iosRemoteHelpModeDesktop,
                      selected:
                          _remoteHelpMode == VibeIosConnectAction.desktop,
                      onTap: () => setState(
                        () => _remoteHelpMode = VibeIosConnectAction.desktop,
                      ),
                    ),
                    _RemoteHelpModeChip(
                      key: const ValueKey('vibe-ios-remote-help-mode-file'),
                      label: l10n.iosRemoteHelpModeFile,
                      selected:
                          _remoteHelpMode == VibeIosConnectAction.fileTransfer,
                      onTap: () => setState(
                        () =>
                            _remoteHelpMode = VibeIosConnectAction.fileTransfer,
                      ),
                    ),
                    _RemoteHelpModeChip(
                      key: const ValueKey('vibe-ios-remote-help-mode-terminal'),
                      label: l10n.iosRemoteHelpModeTerminal,
                      selected:
                          _remoteHelpMode == VibeIosConnectAction.terminal,
                      onTap: () => setState(
                        () => _remoteHelpMode = VibeIosConnectAction.terminal,
                      ),
                    ),
                    _RemoteHelpModeChip(
                      key: const ValueKey('vibe-ios-remote-help-mode-port'),
                      label: l10n.iosRemoteHelpModePort,
                      selected:
                          _remoteHelpMode == VibeIosConnectAction.portForward,
                      onTap: () => setState(
                        () =>
                            _remoteHelpMode = VibeIosConnectAction.portForward,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              // 9-Digit Device ID Input
              TextField(
                key: const ValueKey('vibe-ios-quick-connect-input'),
                controller: _quickIdController,
                focusNode: _quickIdFocus,
                keyboardType: TextInputType.number,
                inputFormatters: [IDTextInputFormatter()],
                textInputAction: TextInputAction.go,
                style: glass.monoStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
                decoration: InputDecoration(
                  hintText: l10n.iosQuickConnectPlaceholder,
                  filled: true,
                  fillColor: glass.surfaceInset,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                ),
                onSubmitted: (_) => _submitRemoteHelpConnect(),
              ),
              const SizedBox(height: 14),
              // Primary Connect CTA
              SizedBox(
                height: 48,
                child: VibeOrbitButton(
                  key: const ValueKey('vibe-ios-quick-connect-submit'),
                  label: l10n.workbenchRemoteHelpConnectNow,
                  icon: Icons.arrow_forward_rounded,
                  borderRadius: 14,
                  onPressed: _submitRemoteHelpConnect,
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 18),

        // Recent Assisted Sessions with Real Cover Thumbnails
        _buildSectionLabel(glass, l10n.iosRemoteHelpRecentTitle),
        const SizedBox(height: 8),
        if (recentDevices.isEmpty)
          Container(
            key: const ValueKey('vibe-ios-remote-help-recent-empty'),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            decoration: BoxDecoration(
              color: glass.surfaceCard,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: glass.isDark
                    ? glass.glassBorderInner
                    : glass.glassBorderOuter,
              ),
            ),
            child: Text(
              l10n.iosRemoteHelpRecentEmpty,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
            ),
          )
        else
          Column(
            key: const ValueKey('vibe-ios-remote-help-recent'),
            children: recentDevices
                .map(
                  (dev) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _buildRecentAssistRow(glass, l10n, dev),
                  ),
                )
                .toList(growable: false),
          ),
      ],
    );
  }

  List<VibeDeviceItem> _resolveRecentAssistDevices() {
    final result = <VibeDeviceItem>[];
    final seen = <String>{};

    for (final rawId in _recentAssistIds) {
      final clean = trimID(rawId);
      if (clean.isEmpty || !seen.add(clean)) continue;
      final known = _findDeviceById(clean);
      if (known != null) {
        result.add(known);
      } else {
        result.add(
          VibeDeviceItem(
            id: clean,
            alias: formatID(clean),
            hostname: '',
            platform: 'macOS',
            online: true,
          ),
        );
      }
    }

    for (final dev in _devicesController.devices) {
      final clean = trimID(dev.id);
      if (clean.isEmpty || !seen.add(clean)) continue;
      result.add(dev);
      if (result.length >= 6) break;
    }

    return result;
  }

  Widget _buildRecentAssistRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeDeviceItem device,
  ) {
    return Container(
      key: ValueKey('vibe-ios-recent-row-${device.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
      decoration: BoxDecoration(
        color: glass.surfaceCard,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 58,
            height: 38,
            child: VibeDeviceCoverView(
              store: _coverStore,
              deviceId: device.id,
              coverHash: device.coverHash,
              isDark: glass.isDark,
              offline: !device.online,
              borderRadius: BorderRadius.circular(9),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  device.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  formatID(device.id),
                  style: glass.monoStyle(
                    fontSize: 11.5,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 44,
            child: TextButton(
              key: ValueKey('vibe-ios-recent-connect-${device.id}'),
              onPressed: () => unawaited(
                _triggerConnect(device.id, _remoteHelpMode, device: device),
              ),
              style: TextButton.styleFrom(
                backgroundColor: glass.surfaceInset,
                foregroundColor: glass.textPrimary,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(11),
                  side: BorderSide(color: glass.divider),
                ),
              ),
              child: Text(
                l10n.iosQuickConnectButton,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSignInPromptBanner(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: const ValueKey('vibe-ios-signin-banner'),
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: glass.surfaceCard,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
        ),
        boxShadow: [
          BoxShadow(
            color: glass.glassShadow,
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.iosSignInBannerTitle,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: glass.textPrimary,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            l10n.iosSignInBannerSubtitle,
            style: TextStyle(fontSize: 12, color: glass.textSecondary),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              VibeGlassDialogButton(
                key: const ValueKey('vibe-ios-signin-banner-cta'),
                label: l10n.iosSignInBannerCta,
                minHeight: 44,
                onPressed: _openAuthSheet,
              ),
              VibeGlassDialogButton(
                key: const ValueKey('vibe-ios-signin-banner-pass-btn'),
                label: l10n.iosPassCodeQuickEntry,
                variant: VibeGlassButtonVariant.secondary,
                minHeight: 44,
                onPressed: _openManualPassDialog,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(VibeGlassTheme glass, VibeStrings l10n) {
    final loading =
        _devicesController.isRefreshing && !_devicesController.hasLoadedOnce;
    return Container(
      key: const ValueKey('vibe-ios-empty-state'),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
      decoration: BoxDecoration(
        color: glass.surfaceCard,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
        ),
      ),
      child: Column(
        children: [
          const VibeBotBadge(size: 48),
          const SizedBox(height: 12),
          Text(
            loading ? l10n.workbenchEmptyLoading : l10n.workbenchEmptyTitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: glass.textPrimary,
            ),
          ),
          if (!loading) ...[
            const SizedBox(height: 6),
            Text(
              l10n.workbenchEmptyDesc,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: glass.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            VibeGlassDialogButton(
              key: const ValueKey('vibe-ios-empty-direct-connect-btn'),
              label: l10n.iosNavRemoteHelp,
              minHeight: 44,
              onPressed: () =>
                  setState(() => _activeTab = VibeIosNavTab.remoteHelp),
            ),
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 3: Me (I05a)
  // ---------------------------------------------------------------------------

  Widget _buildSettingsBody(VibeStrings l10n) {
    return VibeIosSettingsPage(
      authService: _authService,
      currentVersion: _effectiveAppVersion,
      onOpenAccount: _openAccountSheet,
      onOpenAuth: _openAuthSheet,
      onOpenPassDialog: _openManualPassDialog,
      onOpenAppSettings: _openAppSettings,
      onOpenFeedback: widget.onOpenFeedback,
      themeModeOverride: widget.themeModeOverride,
      onThemeModeChanged: widget.onThemeModeChanged,
      currentLangOverride: widget.currentLangOverride,
      onLanguageChanged: widget.onLanguageChanged,
    );
  }

  // ---------------------------------------------------------------------------
  // iOS 26 Floating 3-Slot Liquid Glass Bottom Tab Bar
  // ---------------------------------------------------------------------------

  Widget _buildPhoneBottomNav(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: const ValueKey('vibe-ios-bottom-nav'),
      height: 64,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(23, 25, 33, 0.94)
            : const Color.fromRGBO(255, 255, 255, 0.94),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
        ),
        boxShadow: [
          BoxShadow(
            color: glass.isDark
                ? const Color.fromRGBO(0, 0, 0, 0.48)
                : const Color.fromRGBO(15, 23, 42, 0.10),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: _BottomNavButton(
              key: const ValueKey('vibe-ios-nav-devices'),
              icon: Icons.devices_rounded,
              label: l10n.workbenchNavDevices,
              selected: _activeTab == VibeIosNavTab.devices,
              onTap: () => setState(() => _activeTab = VibeIosNavTab.devices),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _BottomNavButton(
              key: const ValueKey('vibe-ios-nav-remote-help'),
              icon: Icons.support_agent_rounded,
              label: l10n.iosNavRemoteHelp,
              selected: _activeTab == VibeIosNavTab.remoteHelp,
              onTap: () =>
                  setState(() => _activeTab = VibeIosNavTab.remoteHelp),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _BottomNavButton(
              key: const ValueKey('vibe-ios-nav-settings'),
              icon: Icons.person_outline_rounded,
              label: l10n.iosNavMe,
              selected: _activeTab == VibeIosNavTab.settings,
              onTap: () => setState(() => _activeTab = VibeIosNavTab.settings),
            ),
          ),
        ],
      ),
    );
  }
}

class _RemoteHelpModeChip extends StatelessWidget {
  const _RemoteHelpModeChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: 44,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            gradient: selected ? glass.primaryCtaGradient : null,
            color: selected ? null : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? glass.primaryCtaFg : glass.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _BottomNavButton extends StatelessWidget {
  const _BottomNavButton({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final activePillBg = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.14)
        : const Color.fromRGBO(17, 19, 24, 0.08);
    final activeFg = glass.textPrimary;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: 54,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: selected ? activePillBg : Colors.transparent,
          borderRadius: BorderRadius.circular(22),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 20,
              color: selected ? activeFg : glass.textSecondary,
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? activeFg : glass.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TabletNavTile extends StatelessWidget {
  const _TabletNavTile({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final activePillBg = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.12)
        : const Color.fromRGBO(17, 19, 24, 0.07);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: selected ? activePillBg : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 19,
              color: selected ? glass.textPrimary : glass.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? glass.textPrimary : glass.textSecondary,
                ),
              ),
            ),
            if (badge != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: glass.mintSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  badge!,
                  style: glass.monoStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: glass.mint,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

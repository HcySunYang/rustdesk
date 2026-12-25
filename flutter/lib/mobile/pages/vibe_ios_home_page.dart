import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_update_controller.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_settings_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_account_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_auth_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_pass_dialog.dart';
import 'package:flutter_hbb/utils/http_service.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Responsive width breakpoint separating iPhone single-column layout (`< 700`)
/// and iPad split-sidebar + 2-column grid layout (`>= 700`).
const double kVibeIosTabletBreakpoint = 700.0;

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

enum VibeIosNavTab { devices, settings }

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

  static Future<String?> consumePendingLaunchUrl() async {
    try {
      final raw = await channel.invokeMethod<String>('consumePendingLaunchUrl');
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

/// Mobile Starport Workbench for iOS & iPadOS (`P02` & `P07a` Light & Dark).
///
/// Consumes the shared [VibeDevicesController] and [VibeAuthService] with zero
/// fabricated telemetry and pure translucent glass surfaces (zero per-frame blur).
class VibeIosHomePage extends StatefulWidget {
  const VibeIosHomePage({
    super.key,
    this.authService,
    this.devicesController,
    this.passLinkCoordinator,
    this.enableLiveRuntime = true,
    this.initialGatewayHost,
    this.initialSvcStatus,
    this.currentAppVersion,
    this.currentAppBuildNumber = 0,
    this.showLocalNetworkHintInitially = true,
    this.onConnectAction,
    this.onPortForward,
    this.onOpenAppSettings,
    this.onOpenTestFlight,
    this.onNotice,
    this.themeModeOverride,
    this.onThemeModeChanged,
    this.currentLangOverride,
    this.onLanguageChanged,
  });

  final VibeAuthService? authService;
  final VibeDevicesController? devicesController;
  final VibePassLinkCoordinator? passLinkCoordinator;
  final bool enableLiveRuntime;
  final String? initialGatewayHost;
  final SvcStatus? initialSvcStatus;
  final String? currentAppVersion;
  final int currentAppBuildNumber;
  final bool showLocalNetworkHintInitially;
  final VibeIosConnectCallback? onConnectAction;
  final Future<void> Function(VibeDeviceItem device)? onPortForward;
  final Future<void> Function()? onOpenAppSettings;
  final Future<void> Function()? onOpenTestFlight;
  final ValueChanged<String>? onNotice;
  final ThemeMode? themeModeOverride;
  final Future<void> Function(ThemeMode mode)? onThemeModeChanged;
  final String? currentLangOverride;
  final Future<void> Function(String lang)? onLanguageChanged;

  @override
  State<VibeIosHomePage> createState() => _VibeIosHomePageState();
}

class _VibeIosHomePageState extends State<VibeIosHomePage> {
  late final VibeAuthService _authService;
  late final VibeDevicesController _devicesController;
  late final bool _ownsDevicesController;
  late final VibePassLinkCoordinator _passLinkCoordinator;

  final TextEditingController _quickIdController = TextEditingController();
  final FocusNode _quickIdFocus = FocusNode();

  StreamSubscription? _uniLinksSubscription;
  Timer? _statusTimer;

  VibeIosNavTab _activeTab = VibeIosNavTab.devices;
  bool _quickConnectExpanded = false;
  bool _localNetworkHintVisible = true;
  String _dismissedTestFlightKey = '';
  bool _passDialogOpen = false;
  bool _pollingStatus = false;

  String _gatewayHost = '';
  SvcStatus _svcStatus = SvcStatus.connecting;
  String _resolvedAppVersion = '';
  int _resolvedAppBuildNumber = 0;

  @override
  void initState() {
    super.initState();
    _authService = widget.authService ?? VibeAuthService.instance;
    _passLinkCoordinator =
        widget.passLinkCoordinator ?? VibePassLinkCoordinator.instance;
    _localNetworkHintVisible = widget.showLocalNetworkHintInitially;
    _gatewayHost = widget.initialGatewayHost ?? '';
    _svcStatus = widget.initialSvcStatus ??
        (widget.enableLiveRuntime ? stateGlobal.svcStatus.value : SvcStatus.ready);

    _ownsDevicesController = widget.devicesController == null;
    _devicesController = widget.devicesController ??
        VibeDevicesController.live(
          onUnauthorized: _handleAuthExpired,
        );

    _authService.addListener(_onAuthChanged);
    _devicesController.addListener(_onDevicesChanged);
    _passLinkCoordinator.addListener(_onPassLinkChanged);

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
      if (widget.currentAppBuildNumber <= 0 && appBuildNumber <= 0) {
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
    _quickIdController.dispose();
    _quickIdFocus.dispose();
    super.dispose();
  }

  void _onAuthChanged() {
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
      if (info.version.trim().isNotEmpty && version.trim().isEmpty) {
        version = info.version.trim();
      }
      if (mounted &&
          (_resolvedAppVersion != info.version.trim() ||
              _resolvedAppBuildNumber != parsedBuild)) {
        setState(() {
          _resolvedAppVersion = info.version.trim();
          _resolvedAppBuildNumber = parsedBuild;
        });
      }
    } catch (_) {
      // Best-effort: fallback keeps SemVer-only update comparison safe.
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
      final nextHost = hasConfiguredGateway
          ? sanitizeGatewayHost(
              rendezvous,
              apiServer.isNotEmpty ? apiServer : apiBase,
            )
          : '';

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

      if (mounted && (nextStatus != _svcStatus || nextHost != _gatewayHost)) {
        setState(() {
          _svcStatus = nextStatus;
          _gatewayHost = nextHost;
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

  int get _effectiveAppBuildNumber {
    if (widget.currentAppBuildNumber > 0) return widget.currentAppBuildNumber;
    if (_resolvedAppBuildNumber > 0) return _resolvedAppBuildNumber;
    if (appBuildNumber > 0) return appBuildNumber;
    return 0;
  }

  VibeReleaseHint? get _activeTestFlightUpdate {
    final hint = _devicesController.latestReleaseHint;
    if (hint == null) return null;
    final releaseKey = buildVibeReleaseKey(hint.version, hint.buildNumber);
    if (releaseKey.isNotEmpty && releaseKey == _dismissedTestFlightKey) {
      return null;
    }
    final isNewer = isVibeTestFlightUpdateAvailable(
      currentVersion: _effectiveAppVersion,
      currentBuild: _effectiveAppBuildNumber,
      remoteVersion: hint.version,
      remoteBuild: hint.buildNumber,
    );
    return isNewer ? hint : null;
  }

  Future<void> _openTestFlight() async {
    if (widget.onOpenTestFlight != null) {
      await widget.onOpenTestFlight!();
      return;
    }
    final uri = Uri.parse('itms-beta://');
    try {
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        _emitNotice(
          context.vibeL10n.iosTestFlightOpenFailedToast,
          tone: VibeToastTone.warning,
        );
      }
    } catch (_) {
      if (mounted) {
        _emitNotice(
          context.vibeL10n.iosTestFlightOpenFailedToast,
          tone: VibeToastTone.warning,
        );
      }
    }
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
      onSignedOut: () => unawaited(_devicesController.refresh()),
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
    _onPassActivated(result);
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
      _onPassActivated(result);
    }
    if (mounted && _passLinkCoordinator.hasPendingCode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeShowPassActivationDialog();
      });
    }
  }

  void _onPassActivated(VibeLoginResult result) {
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
    _emitNotice(
      context.vibeL10n.passDialogWelcomeToast(
        result.user.effectiveDisplayName,
      ),
      tone: VibeToastTone.success,
    );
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

    if (action == VibeIosConnectAction.portForward) {
      if (widget.onPortForward != null && device != null) {
        await widget.onPortForward!(device);
        return;
      }
      if (widget.onConnectAction != null) {
        await widget.onConnectAction!(cleanId, action, device: device);
        return;
      }
      await _showPortForwardPlaceholder(device?.displayTitle ?? formatID(cleanId));
      return;
    }

    if (widget.onConnectAction != null) {
      await widget.onConnectAction!(cleanId, action, device: device);
      return;
    }

    await connect(
      context,
      cleanId,
      isFileTransfer: action == VibeIosConnectAction.fileTransfer,
      isTerminal: action == VibeIosConnectAction.terminal,
    );
  }

  Future<void> _showPortForwardPlaceholder(String deviceTitle) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: context.vibeL10n.iosPortForwardNoticeTitle,
      barrierColor: Colors.black.withAlpha(isDark ? 150 : 75),
      transitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (ctx, animation, secondaryAnimation) {
        final l10n = ctx.vibeL10n;
        final glass = VibeGlassTheme.of(ctx);
        return VibeGlassDialogShell(
          key: const ValueKey('vibe-ios-port-forward-notice'),
          contentBoxConstraints: const BoxConstraints(maxWidth: 380),
          onCancel: () => Navigator.of(ctx).pop(),
          onSubmit: () => Navigator.of(ctx).pop(),
          title: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: glass.brandSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.hub_outlined,
                  size: 18,
                  color: glass.brandOrbitStart,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.iosPortForwardNoticeTitle,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            l10n.iosPortForwardNoticeBody(deviceTitle),
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: glass.textSecondary,
            ),
          ),
          actions: [
            VibeGlassDialogButton(
              key: const ValueKey('vibe-ios-port-forward-notice-ok'),
              label: l10n.iosPortForwardNoticeAction,
              minHeight: 44,
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ],
        );
      },
    );
  }

  void _submitQuickConnect() {
    final cleanId = trimID(_quickIdController.text);
    if (cleanId.length < 6) {
      _emitNotice(
        context.vibeL10n.iosQuickConnectInvalidId,
        tone: VibeToastTone.warning,
      );
      return;
    }
    _quickIdFocus.unfocus();
    unawaited(_triggerConnect(cleanId, VibeIosConnectAction.desktop));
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

  Widget _buildPhoneLayout(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    return Stack(
      children: [
        Column(
          children: [
            _buildTopHeader(glass, l10n, compact: true),
            Expanded(
              child: _activeTab == VibeIosNavTab.devices
                  ? _buildDevicesBody(glass, l10n, isTablet: false)
                  : _buildSettingsBody(l10n),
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
        // Left liquid-glass navigation rail
        Container(
          width: 260,
          margin: const EdgeInsets.fromLTRB(16, 12, 0, 16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(24, 32, 52, 0.88)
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
                key: const ValueKey('vibe-ios-nav-settings'),
                icon: Icons.tune_rounded,
                label: l10n.workbenchNavSettings,
                selected: _activeTab == VibeIosNavTab.settings,
                onTap: () => setState(() => _activeTab = VibeIosNavTab.settings),
              ),
              const Spacer(),
              // Gateway status mini card
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.05)
                      : const Color.fromRGBO(243, 246, 252, 0.90),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: glass.divider),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: gwColor,
                          ),
                        ),
                        const SizedBox(width: 6),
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
                    const SizedBox(height: 4),
                    Text(
                      _gatewayHost.isEmpty
                          ? l10n.gatewayNotConfigured
                          : _gatewayHost,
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
              const SizedBox(height: 10),
              // Account entry button
              GestureDetector(
                key: const ValueKey('vibe-ios-account-avatar-btn'),
                behavior: HitTestBehavior.opaque,
                onTap: isSignedIn ? _openAccountSheet : _openAuthSheet,
                child: Container(
                  padding: const EdgeInsets.all(10),
                  constraints: const BoxConstraints(minHeight: 54),
                  decoration: BoxDecoration(
                    color: glass.brandSoft,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: glass.brandOrbitStart.withAlpha(65),
                    ),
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
          child: _activeTab == VibeIosNavTab.devices
              ? _buildDevicesBody(glass, l10n, isTablet: true)
              : _buildSettingsBody(l10n),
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
    final gwLabel = _gatewayHost.isEmpty
        ? _gatewayStatusText(l10n)
        : _gatewayHost;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, compact ? 8 : 12, 16, 8),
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
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                key: const ValueKey('vibe-ios-gateway-pill'),
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: glass.isDark
                      ? const Color.fromRGBO(28, 36, 56, 0.85)
                      : const Color.fromRGBO(255, 255, 255, 0.86),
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
                        gwLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: glass.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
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
        gradient: isSignedIn ? glass.orbitGradient : null,
        color: isSignedIn ? null : glass.brandSoft,
        border: Border.all(
          color: isSignedIn
              ? Colors.white.withAlpha(110)
              : glass.brandOrbitStart.withAlpha(80),
          width: 1.2,
        ),
      ),
      alignment: Alignment.center,
      child: isSignedIn && user != null
          ? Text(
              computeAvatarInitials(user.effectiveDisplayName),
              style: TextStyle(
                fontSize: size * 0.40,
                fontWeight: FontWeight.w700,
                color: glass.isDark ? const Color(0xFF0F172A) : Colors.white,
              ),
            )
          : Icon(
              Icons.person_outline_rounded,
              size: size * 0.56,
              color: glass.brandOrbitStart,
            ),
    );
  }

  Widget _buildDevicesBody(
    VibeGlassTheme glass,
    VibeStrings l10n, {
    required bool isTablet,
  }) {
    final devices = _devicesController.devices;
    final updateHint = _activeTestFlightUpdate;
    final isSignedIn = _authService.isLoggedIn;

    return RefreshIndicator(
      key: const ValueKey('vibe-ios-devices-refresh'),
      color: glass.brandOrbitStart,
      onRefresh: () => _devicesController.refresh(),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          16,
          isTablet ? 14 : 4,
          16,
          isTablet ? 24 : 112,
        ),
        children: [
          // Section title + Quick Connect toggle
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.workbenchNavDevices,
                      style: TextStyle(
                        fontSize: isTablet ? 24 : 21,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                        color: glass.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      devices.isEmpty
                          ? l10n.workbenchDevicesSubtitle
                          : l10n.iosOnlineDevicesCount(
                              _devicesController.onlineCount,
                              devices.length,
                            ),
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
                  key: const ValueKey('vibe-ios-quick-connect-toggle'),
                  onPressed: () {
                    setState(() {
                      _quickConnectExpanded = !_quickConnectExpanded;
                    });
                    if (_quickConnectExpanded) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _quickIdFocus.requestFocus();
                      });
                    }
                  },
                  style: TextButton.styleFrom(
                    backgroundColor: _quickConnectExpanded
                        ? glass.brandSoft
                        : (glass.isDark
                            ? const Color.fromRGBO(28, 36, 56, 0.85)
                            : const Color.fromRGBO(255, 255, 255, 0.88)),
                    foregroundColor: _quickConnectExpanded
                        ? glass.brandOrbitStart
                        : glass.textPrimary,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: _quickConnectExpanded
                            ? glass.brandOrbitStart.withAlpha(90)
                            : glass.glassBorderOuter,
                      ),
                    ),
                  ),
                  icon: Icon(
                    _quickConnectExpanded
                        ? Icons.close_rounded
                        : Icons.bolt_rounded,
                    size: 17,
                  ),
                  label: Text(
                    _quickConnectExpanded
                        ? l10n.workbenchQuickConnectClose
                        : l10n.workbenchQuickConnectOpen,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),

          if (_quickConnectExpanded) ...[
            const SizedBox(height: 10),
            _buildQuickConnectBar(glass, l10n),
          ],

          // TestFlight Update Banner
          if (updateHint != null) ...[
            const SizedBox(height: 10),
            _buildTestFlightBanner(glass, l10n, updateHint),
          ],

          // Local Network Permission Banner (iOS-only guidance)
          if (_localNetworkHintVisible) ...[
            const SizedBox(height: 10),
            _buildLocalNetworkBanner(glass, l10n),
          ],

          // Signed-out prompt banner
          if (!isSignedIn) ...[
            const SizedBox(height: 10),
            _buildSignInPromptBanner(glass, l10n),
          ],

          const SizedBox(height: 12),

          if (devices.isEmpty)
            _buildEmptyState(glass, l10n)
          else if (isTablet)
            _buildTabletDeviceGrid(glass, l10n, devices)
          else
            ...devices.map(
              (dev) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _buildDeviceCard(glass, l10n, dev),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildQuickConnectBar(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: const ValueKey('vibe-ios-quick-connect-panel'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(28, 36, 56, 0.90)
            : const Color.fromRGBO(255, 255, 255, 0.92),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: glass.brandOrbitStart.withAlpha(80),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('vibe-ios-quick-connect-input'),
              controller: _quickIdController,
              focusNode: _quickIdFocus,
              keyboardType: TextInputType.number,
              inputFormatters: [IDTextInputFormatter()],
              textInputAction: TextInputAction.go,
              style: glass.monoStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: glass.textPrimary,
              ),
              decoration: InputDecoration(
                isDense: true,
                hintText: l10n.iosQuickConnectPlaceholder,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
              ),
              onSubmitted: (_) => _submitQuickConnect(),
            ),
          ),
          const SizedBox(width: 8),
          VibeGlassDialogButton(
            key: const ValueKey('vibe-ios-quick-connect-submit'),
            label: l10n.iosQuickConnectButton,
            minHeight: 44,
            onPressed: _submitQuickConnect,
          ),
        ],
      ),
    );
  }

  Widget _buildTestFlightBanner(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeReleaseHint hint,
  ) {
    final versionLabel = formatVibeUpdateVersion(hint.version);
    return Container(
      key: const ValueKey('vibe-ios-testflight-banner'),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: glass.brandSoft,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.brandOrbitStart.withAlpha(85)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.rocket_launch_rounded,
            size: 19,
            color: glass.brandOrbitStart,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.iosTestFlightUpdateTitle(versionLabel),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.iosTestFlightUpdateSubtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: glass.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            height: 44,
            child: TextButton(
              key: const ValueKey('vibe-ios-testflight-open-btn'),
              onPressed: () => unawaited(_openTestFlight()),
              style: TextButton.styleFrom(
                backgroundColor: glass.brandOrbitStart,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: Text(
                l10n.iosTestFlightOpenBtn,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          SizedBox(
            width: 44,
            height: 44,
            child: IconButton(
              key: const ValueKey('vibe-ios-testflight-dismiss-btn'),
              tooltip: l10n.commonCancel,
              onPressed: () => setState(() {
                _dismissedTestFlightKey =
                    buildVibeReleaseKey(hint.version, hint.buildNumber);
              }),
              icon: Icon(Icons.close_rounded, size: 17, color: glass.textMuted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocalNetworkBanner(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: const ValueKey('vibe-ios-local-network-banner'),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: glass.amberSoft,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.amber.withAlpha(85)),
      ),
      child: Row(
        children: [
          Icon(Icons.wifi_tethering_rounded, size: 19, color: glass.amber),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.iosLocalNetworkTitle,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.iosLocalNetworkSubtitle,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            height: 44,
            child: TextButton(
              key: const ValueKey('vibe-ios-local-net-settings-btn'),
              onPressed: () => unawaited(_openAppSettings()),
              style: TextButton.styleFrom(
                backgroundColor: glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.08)
                    : Colors.white.withAlpha(220),
                foregroundColor: glass.textPrimary,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: Text(
                l10n.iosLocalNetworkOpenSettingsBtn,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          SizedBox(
            width: 44,
            height: 44,
            child: IconButton(
              key: const ValueKey('vibe-ios-local-net-dismiss-btn'),
              tooltip: l10n.iosLocalNetworkDismissTooltip,
              onPressed: () => setState(() => _localNetworkHintVisible = false),
              icon: Icon(Icons.close_rounded, size: 17, color: glass.textMuted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSignInPromptBanner(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: const ValueKey('vibe-ios-signin-banner'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(28, 36, 56, 0.88)
            : const Color.fromRGBO(255, 255, 255, 0.90),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
        ),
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
          const SizedBox(height: 10),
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
        color: glass.isDark
            ? const Color.fromRGBO(28, 36, 56, 0.82)
            : const Color.fromRGBO(255, 255, 255, 0.86),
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
              label: l10n.workbenchEmptyDirectConnect,
              minHeight: 44,
              onPressed: () => setState(() => _quickConnectExpanded = true),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTabletDeviceGrid(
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
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _buildDeviceCard(glass, l10n, left)),
              const SizedBox(width: 12),
              Expanded(
                child: right != null
                    ? _buildDeviceCard(glass, l10n, right)
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      key: const ValueKey('vibe-ios-tablet-device-grid'),
      children: rows,
    );
  }

  Widget _buildDeviceCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeDeviceItem device,
  ) {
    final hwBadge = device.hardwareBadge;
    final heartbeat = device.heartbeatLabel(_devicesController.serverTime, l10n);

    return VibeGlassCard(
      key: ValueKey('vibe-ios-device-card-${device.id}'),
      padding: const EdgeInsets.all(14),
      borderRadius: 22,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VibeDeviceGlyph(
                formFactor: device.formFactor,
                online: device.online,
                size: 48,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            device.displayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: glass.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: device.online
                                ? glass.mintSoft
                                : glass.divider,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: device.online
                                      ? glass.mint
                                      : glass.textMuted,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                device.online
                                    ? l10n.deviceStatusOnline
                                    : l10n.deviceStatusOffline,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: device.online
                                      ? glass.mint
                                      : glass.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (hwBadge.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: glass.brandSoft,
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: Text(
                              hwBadge,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: glass.brandOrbitStart,
                              ),
                            ),
                          ),
                        if (heartbeat.isNotEmpty)
                          Text(
                            heartbeat,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: glass.textMuted,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      device.metadataLine,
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
            ],
          ),
          const SizedBox(height: 12),
          // Primary CTA: Enter Desktop (>= 44pt)
          SizedBox(
            height: 44,
            child: VibeOrbitButton(
              key: ValueKey('vibe-ios-device-desktop-${device.id}'),
              label: l10n.workbenchActionDesktop,
              icon: Icons.desktop_mac_rounded,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              onPressed: () => unawaited(
                _triggerConnect(
                  device.id,
                  VibeIosConnectAction.desktop,
                  device: device,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          // 3 quick action capsules (>= 44x44pt touch target each)
          Row(
            children: [
              Expanded(
                child: _DeviceQuickCapsule(
                  key: ValueKey('vibe-ios-device-file-${device.id}'),
                  icon: Icons.folder_open_rounded,
                  label: l10n.workbenchActionFileShort,
                  onTap: () => unawaited(
                    _triggerConnect(
                      device.id,
                      VibeIosConnectAction.fileTransfer,
                      device: device,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _DeviceQuickCapsule(
                  key: ValueKey('vibe-ios-device-terminal-${device.id}'),
                  icon: Icons.terminal_rounded,
                  label: l10n.workbenchActionTerminalShort,
                  onTap: () => unawaited(
                    _triggerConnect(
                      device.id,
                      VibeIosConnectAction.terminal,
                      device: device,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _DeviceQuickCapsule(
                  key: ValueKey('vibe-ios-device-port-${device.id}'),
                  icon: Icons.hub_outlined,
                  label: l10n.workbenchActionPortShort,
                  onTap: () => unawaited(
                    _triggerConnect(
                      device.id,
                      VibeIosConnectAction.portForward,
                      device: device,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsBody(VibeStrings l10n) {
    return VibeIosSettingsPage(
      authService: _authService,
      gatewayHost: _gatewayHost,
      gatewayStatusLabel: _gatewayStatusText(l10n),
      gatewayOnline: _svcStatus == SvcStatus.ready,
      currentVersion: _effectiveAppVersion,
      currentBuildNumber: _effectiveAppBuildNumber,
      latestReleaseHint: _devicesController.latestReleaseHint,
      onOpenAccount: _openAccountSheet,
      onOpenAuth: _openAuthSheet,
      onOpenPassDialog: _openManualPassDialog,
      onOpenAppSettings: _openAppSettings,
      onOpenTestFlight: _openTestFlight,
      themeModeOverride: widget.themeModeOverride,
      onThemeModeChanged: widget.onThemeModeChanged,
      currentLangOverride: widget.currentLangOverride,
      onLanguageChanged: widget.onLanguageChanged,
    );
  }

  Widget _buildPhoneBottomNav(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: const ValueKey('vibe-ios-bottom-nav'),
      height: 62,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(22, 30, 48, 0.94)
            : const Color.fromRGBO(255, 255, 255, 0.94),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
        ),
        boxShadow: [
          BoxShadow(
            color: glass.isDark
                ? const Color.fromRGBO(2, 6, 23, 0.45)
                : const Color.fromRGBO(15, 23, 42, 0.10),
            blurRadius: 22,
            offset: const Offset(0, 8),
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
          const SizedBox(width: 6),
          Expanded(
            child: _BottomNavButton(
              key: const ValueKey('vibe-ios-nav-settings'),
              icon: Icons.tune_rounded,
              label: l10n.workbenchNavSettings,
              selected: _activeTab == VibeIosNavTab.settings,
              onTap: () => setState(() => _activeTab = VibeIosNavTab.settings),
            ),
          ),
        ],
      ),
    );
  }
}

class _DeviceQuickCapsule extends StatelessWidget {
  const _DeviceQuickCapsule({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.06)
              : const Color.fromRGBO(243, 246, 252, 0.92),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: glass.divider),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 15, color: glass.textSecondary),
            const SizedBox(width: 5),
            Flexible(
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
          ],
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
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: 50,
        decoration: BoxDecoration(
          color: selected ? glass.brandSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 19,
              color: selected ? glass.brandOrbitStart : glass.textSecondary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? glass.brandOrbitStart : glass.textSecondary,
                ),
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
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: selected ? glass.brandSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 19,
              color: selected ? glass.brandOrbitStart : glass.textSecondary,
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
                  color: selected ? glass.brandOrbitStart : glass.textPrimary,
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

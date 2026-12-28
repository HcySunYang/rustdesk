import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_tailscale_controller.dart';
import 'package:flutter_hbb/common/vibe_update_controller.dart';
import 'package:flutter_hbb/common/vibe_window_geometry.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/desktop/pages/vibe_desk_sync_controller.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_contact_modal.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_control_center.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_desk_sync_settings_card.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_tailscale_settings_card.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';

/// Immutable snapshot of the real backend toggles, preferences, and sanitized
/// gateway summary rendered in `VibeLocalSettingsView`.
@immutable
class VibeLocalSettingsSnapshot {
  const VibeLocalSettingsSnapshot({
    required this.allowIncoming,
    required this.privacyAutoMute,
    required this.defaultPrivacyMode,
    required this.defaultLockAfterSessionEnd,
    required this.keepAwakeWhenIdle,
    required this.gatewayHost,
    required this.wssEnabled,
    required this.svcStatus,
    this.idServerSummary = '',
    this.relayServerSummary = '',
    this.apiServerSummary = '',
    this.backupRelayServer = '',
    this.autoRelayOnQos = false,
    this.autoMatchHiDpi = false,
    this.capsLockPassthrough = true,
    this.rememberLastDisplay = true,
    this.confirmClosingRemoteWindow = true,
    this.hasPermanentPassword = false,
    this.isAppInstalled = true,
    this.daemonInstalled = false,
    this.daemonBusy = false,
    this.themeMode = ThemeMode.system,
    this.languageCode = '',
    this.appVersion = '',
  });

  final bool allowIncoming;
  final bool privacyAutoMute;
  final bool defaultPrivacyMode;
  final bool defaultLockAfterSessionEnd;
  final bool keepAwakeWhenIdle;
  final String gatewayHost;
  final bool wssEnabled;
  final SvcStatus svcStatus;
  final String idServerSummary;
  final String relayServerSummary;
  final String apiServerSummary;
  final String backupRelayServer;
  final bool autoRelayOnQos;
  final bool autoMatchHiDpi;
  final bool capsLockPassthrough;
  final bool rememberLastDisplay;
  final bool confirmClosingRemoteWindow;
  final bool hasPermanentPassword;
  final bool isAppInstalled;
  final bool daemonInstalled;
  final bool daemonBusy;
  final ThemeMode themeMode;
  final String languageCode;
  final String appVersion;

  VibeLocalSettingsSnapshot copyWith({
    bool? allowIncoming,
    bool? privacyAutoMute,
    bool? defaultPrivacyMode,
    bool? defaultLockAfterSessionEnd,
    bool? keepAwakeWhenIdle,
    String? gatewayHost,
    bool? wssEnabled,
    SvcStatus? svcStatus,
    String? idServerSummary,
    String? relayServerSummary,
    String? apiServerSummary,
    String? backupRelayServer,
    bool? autoRelayOnQos,
    bool? autoMatchHiDpi,
    bool? capsLockPassthrough,
    bool? rememberLastDisplay,
    bool? confirmClosingRemoteWindow,
    bool? hasPermanentPassword,
    bool? isAppInstalled,
    bool? daemonInstalled,
    bool? daemonBusy,
    ThemeMode? themeMode,
    String? languageCode,
    String? appVersion,
  }) {
    return VibeLocalSettingsSnapshot(
      allowIncoming: allowIncoming ?? this.allowIncoming,
      privacyAutoMute: privacyAutoMute ?? this.privacyAutoMute,
      defaultPrivacyMode: defaultPrivacyMode ?? this.defaultPrivacyMode,
      defaultLockAfterSessionEnd:
          defaultLockAfterSessionEnd ?? this.defaultLockAfterSessionEnd,
      keepAwakeWhenIdle: keepAwakeWhenIdle ?? this.keepAwakeWhenIdle,
      gatewayHost: gatewayHost ?? this.gatewayHost,
      wssEnabled: wssEnabled ?? this.wssEnabled,
      svcStatus: svcStatus ?? this.svcStatus,
      idServerSummary: idServerSummary ?? this.idServerSummary,
      relayServerSummary: relayServerSummary ?? this.relayServerSummary,
      apiServerSummary: apiServerSummary ?? this.apiServerSummary,
      backupRelayServer: backupRelayServer ?? this.backupRelayServer,
      autoRelayOnQos: autoRelayOnQos ?? this.autoRelayOnQos,
      autoMatchHiDpi: autoMatchHiDpi ?? this.autoMatchHiDpi,
      capsLockPassthrough: capsLockPassthrough ?? this.capsLockPassthrough,
      rememberLastDisplay: rememberLastDisplay ?? this.rememberLastDisplay,
      confirmClosingRemoteWindow:
          confirmClosingRemoteWindow ?? this.confirmClosingRemoteWindow,
      hasPermanentPassword: hasPermanentPassword ?? this.hasPermanentPassword,
      isAppInstalled: isAppInstalled ?? this.isAppInstalled,
      daemonInstalled: daemonInstalled ?? this.daemonInstalled,
      daemonBusy: daemonBusy ?? this.daemonBusy,
      themeMode: themeMode ?? this.themeMode,
      languageCode: languageCode ?? this.languageCode,
      appVersion: appVersion ?? this.appVersion,
    );
  }
}

/// Live stateful M05 Card 3 panel bound directly to real RustDesk options.
class VibeLocalSettingsPanel extends StatefulWidget {
  const VibeLocalSettingsPanel({
    super.key,
    required this.permissions,
    required this.svcStopped,
    required this.gatewayHost,
    required this.wssEnabled,
    required this.svcStatus,
    required this.onToggleService,
    required this.onRequestPermission,
    this.onPasswordChanged,
    this.onOpenContact,
    this.updateController,
    this.onCheckForUpdates,
    this.onOpenUpdateDialog,
    this.deskSyncController,
    this.deskSyncSectionKey,
    this.tailscaleController,
    this.tailscaleSectionKey,
  });

  final VibePermissionSnapshot permissions;
  final bool svcStopped;
  final String gatewayHost;
  final bool wssEnabled;
  final SvcStatus svcStatus;
  final Future<void> Function(bool allowIncoming) onToggleService;
  final ValueChanged<VibePermissionKind> onRequestPermission;
  final VoidCallback? onPasswordChanged;
  final VoidCallback? onOpenContact;
  final VibeUpdateController? updateController;
  final VoidCallback? onCheckForUpdates;
  final VoidCallback? onOpenUpdateDialog;
  final VibeDeskSyncController? deskSyncController;
  final GlobalKey? deskSyncSectionKey;
  final VibeTailscaleController? tailscaleController;
  final GlobalKey? tailscaleSectionKey;

  @override
  State<VibeLocalSettingsPanel> createState() => _VibeLocalSettingsPanelState();
}

class _VibeLocalSettingsPanelState extends State<VibeLocalSettingsPanel>
    with WidgetsBindingObserver {
  bool _privacyAutoMute = false;
  bool _defaultPrivacyMode = false;
  bool _defaultLockAfterSessionEnd = false;
  bool _keepAwakeWhenIdle = false;
  bool _hasPermanentPassword = false;
  bool _isAppInstalled = false;
  bool _daemonInstalled = false;
  bool _daemonBusy = false;
  Timer? _daemonPollTimer;
  ThemeMode _themeMode = ThemeMode.system;
  String _languageCode = vibeFollowSystemLangCode;
  String _appVersion = '';
  String _idServerSummary = '';
  String _relayServerSummary = '';
  String _apiServerSummary = '';
  String _backupRelayServer = '';
  bool _autoRelayOnQos = false;
  VibeHotkeyConfig _hotkeyConfig = VibeHotkeyConfig.defaults;
  bool _passThroughEnabled = true;
  bool _autoMatchHiDpi = false;
  bool _capsLockPassthrough = true;
  bool _rememberLastDisplay = true;
  bool _confirmClosingRemoteWindow = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadOptions();
  }

  @override
  void dispose() {
    _daemonPollTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed && mounted) {
      _refreshDaemonStatus();
    }
  }

  void _refreshDaemonStatus() {
    if (!isMacOS || isWeb) return;
    var appInstalled = _isAppInstalled;
    var daemonInstalled = _daemonInstalled;
    try {
      appInstalled = bind.mainIsInstalled();
    } catch (_) {}
    try {
      daemonInstalled = bind.mainIsInstalledDaemon(prompt: false);
    } catch (_) {}
    if (!mounted) return;
    if (appInstalled != _isAppInstalled ||
        daemonInstalled != _daemonInstalled) {
      setState(() {
        _isAppInstalled = appInstalled;
        _daemonInstalled = daemonInstalled;
      });
    }
  }

  void _startDaemonStatusPoll({required bool expectInstalled}) {
    _daemonPollTimer?.cancel();
    var ticks = 0;
    const maxTicks = 30;
    _daemonPollTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      ticks++;
      if (!mounted) {
        timer.cancel();
        return;
      }
      var currentInstalled = _daemonInstalled;
      try {
        currentInstalled = bind.mainIsInstalledDaemon(prompt: false);
      } catch (_) {}
      if (currentInstalled == expectInstalled) {
        timer.cancel();
        setState(() {
          _daemonInstalled = currentInstalled;
          _daemonBusy = false;
        });
        showToast(
          expectInstalled
              ? VibeL10n.current.settingsDaemonInstalledToast
              : VibeL10n.current.settingsDaemonUninstalledToast,
          tone: VibeToastTone.success,
        );
      } else if (ticks >= maxTicks) {
        timer.cancel();
        setState(() {
          _daemonInstalled = currentInstalled;
          _daemonBusy = false;
        });
      }
    });
  }

  Future<void> _handleInstallDaemon() async {
    if (!isMacOS || isWeb || _daemonBusy) return;
    var appInstalled = false;
    try {
      appInstalled = bind.mainIsInstalled();
    } catch (_) {}
    if (!appInstalled) {
      if (mounted) {
        setState(() => _isAppInstalled = false);
      }
      showToast(VibeL10n.current.settingsDaemonNeedApplicationsHint);
      return;
    }
    if (widget.svcStopped) {
      showToast(VibeL10n.current.settingsDaemonEnableIncomingFirstHint);
      return;
    }
    setState(() => _daemonBusy = true);
    try {
      bind.mainIsInstalledDaemon(prompt: true);
      showToast(VibeL10n.current.settingsDaemonInstallPromptToast);
      _startDaemonStatusPoll(expectInstalled: true);
    } catch (e) {
      debugPrint('Failed to install macOS daemon: $e');
      if (mounted) {
        setState(() => _daemonBusy = false);
      }
    }
  }

  Future<void> _handleUninstallDaemon() async {
    if (!isMacOS || isWeb || _daemonBusy) return;
    final l10n = context.vibeL10n;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: const Color.fromRGBO(10, 14, 24, 0.36),
      builder: (dialogCtx) {
        final glass = VibeGlassTheme.of(dialogCtx);
        return VibeGlassDialogShell(
          title: Text(
            l10n.settingsDaemonUninstallConfirmTitle,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: glass.textPrimary,
            ),
          ),
          content: Text(
            l10n.settingsDaemonUninstallConfirmBody,
            style: TextStyle(
              fontSize: 12.5,
              color: glass.textSecondary,
              height: 1.45,
            ),
          ),
          onCancel: () => Navigator.of(dialogCtx).pop(false),
          onSubmit: () => Navigator.of(dialogCtx).pop(true),
          actions: [
            VibeGlassDialogButton(
              label: l10n.commonCancel,
              variant: VibeGlassButtonVariant.secondary,
              onPressed: () => Navigator.of(dialogCtx).pop(false),
            ),
            VibeGlassDialogButton(
              label: l10n.settingsDaemonUninstallConfirmAction,
              variant: VibeGlassButtonVariant.danger,
              onPressed: () => Navigator.of(dialogCtx).pop(true),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;

    setState(() => _daemonBusy = true);
    try {
      // On macOS, setting `stop-service` = 'Y' invokes
      // `crate::platform::uninstall_service(true, false)` via `src/ui_interface.rs`
      // without needing any additional FRB binding.
      await bind.mainSetOption(key: kOptionStopService, value: 'Y');
      showToast(VibeL10n.current.settingsDaemonUninstallPromptToast);
      _startDaemonStatusPoll(expectInstalled: false);
    } catch (e) {
      debugPrint('Failed to uninstall macOS daemon: $e');
      if (mounted) {
        setState(() => _daemonBusy = false);
      }
    }
  }

  Future<void> _loadOptions() async {
    var privacyAutoMute = false;
    var defaultPrivacy = false;
    var defaultLock = false;
    var keepAwake = false;
    var hasPermanentPassword = false;
    var isAppInstalled = false;
    var daemonInstalled = false;
    var themeMode = ThemeMode.system;
    var languageCode = vibeFollowSystemLangCode;
    var appVersion = '';
    var idServer = '';
    var relayServer = '';
    var apiServer = '';
    var backupRelayServer = '';
    var autoRelayOnQos = false;

    try {
      privacyAutoMute =
          await mainGetBoolOption(kOptionEnablePrivacyModeAutoMute);
    } catch (_) {}
    try {
      keepAwake = await mainGetBoolOption(kOptionAllowKeepAwakeWhenIdle);
    } catch (_) {}
    var userDefaultPrivacy = false;
    var hostAutoPrivacy = false;
    var userDefaultLock = false;
    var hostAutoLock = false;
    try {
      userDefaultPrivacy =
          bind.mainGetUserDefaultOption(key: kOptionPrivacyMode) == 'Y';
    } catch (_) {}
    try {
      hostAutoPrivacy =
          await mainGetBoolOption(kOptionAllowAutoPrivacyOnIncoming);
    } catch (_) {}
    defaultPrivacy = userDefaultPrivacy || hostAutoPrivacy;
    if (defaultPrivacy && !hostAutoPrivacy) {
      unawaited(
        mainSetBoolOption(kOptionAllowAutoPrivacyOnIncoming, true)
            .catchError((_) {}),
      );
    } else if (defaultPrivacy && !userDefaultPrivacy) {
      unawaited(
        bind
            .mainSetUserDefaultOption(key: kOptionPrivacyMode, value: 'Y')
            .catchError((_) {}),
      );
    }
    try {
      userDefaultLock =
          bind.mainGetUserDefaultOption(key: kOptionLockAfterSessionEnd) == 'Y';
    } catch (_) {}
    try {
      hostAutoLock = await mainGetBoolOption(kOptionAllowAutoLockOnDisconnect);
    } catch (_) {}
    defaultLock = userDefaultLock || hostAutoLock;
    if (defaultLock && !hostAutoLock) {
      unawaited(
        mainSetBoolOption(kOptionAllowAutoLockOnDisconnect, true)
            .catchError((_) {}),
      );
    } else if (defaultLock && !userDefaultLock) {
      unawaited(
        bind
            .mainSetUserDefaultOption(
                key: kOptionLockAfterSessionEnd, value: 'Y')
            .catchError((_) {}),
      );
    }
    try {
      hasPermanentPassword =
          (await bind.mainGetCommon(key: 'permanent-password-set')) == 'true';
    } catch (_) {}
    if (isMacOS && !isWeb) {
      try {
        isAppInstalled = bind.mainIsInstalled();
      } catch (_) {}
      try {
        daemonInstalled = bind.mainIsInstalledDaemon(prompt: false);
      } catch (_) {}
    }
    try {
      themeMode = MyTheme.getThemeModePreference();
    } catch (_) {}
    try {
      final rawLang = bind.mainGetLocalOption(key: kCommConfKeyLang);
      languageCode = normalizeVibeSettingsLangValue(rawLang);
    } catch (_) {}
    try {
      appVersion = (await bind.mainGetVersion()).trim();
    } catch (_) {}
    try {
      final rawId = await bind.mainGetOption(key: 'custom-rendezvous-server');
      final rawRelay = await bind.mainGetOption(key: 'relay-server');
      final rawApi = await bind.mainGetApiServer();
      idServer = rawId.trim().isEmpty ? '' : sanitizeGatewayHost(rawId, '');
      relayServer =
          rawRelay.trim().isEmpty ? '' : sanitizeGatewayHost(rawRelay, '');
      apiServer = rawApi.trim().isEmpty ? '' : sanitizeGatewayHost('', rawApi);
    } catch (_) {}
    try {
      backupRelayServer =
          (await bind.mainGetOption(key: kOptionVibeBackupRelayServer)).trim();
    } catch (_) {}
    try {
      autoRelayOnQos =
          bind.mainGetLocalOption(key: kOptionVibeAutoRelayOnQos).trim().toUpperCase() ==
              'Y';
    } catch (_) {}

    final hotkeys = VibeHotkeyConfig.load();
    final passThrough = VibeSystemShortcutPassthrough.load();
    final autoMatchHiDpi = VibeAutoMatchHiDpi.load();
    final capsLockPassthrough = VibeCapsLockPassthrough.load();
    final rememberLastDisplay = VibeRememberLastDisplayPreference.load();
    bool confirmClosingRemoteWindow = _confirmClosingRemoteWindow;
    try {
      confirmClosingRemoteWindow = option2bool(
        kOptionEnableConfirmClosingTabs,
        bind.mainGetLocalOption(key: kOptionEnableConfirmClosingTabs),
      );
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _privacyAutoMute = privacyAutoMute;
      _defaultPrivacyMode = defaultPrivacy;
      _defaultLockAfterSessionEnd = defaultLock;
      _keepAwakeWhenIdle = keepAwake;
      _hasPermanentPassword = hasPermanentPassword;
      _isAppInstalled = isAppInstalled;
      _daemonInstalled = daemonInstalled;
      _themeMode = themeMode;
      _languageCode = languageCode;
      _appVersion = appVersion;
      _idServerSummary = idServer;
      _relayServerSummary = relayServer;
      _apiServerSummary = apiServer;
      _backupRelayServer = backupRelayServer;
      _autoRelayOnQos = autoRelayOnQos;
      _hotkeyConfig = hotkeys;
      _passThroughEnabled = passThrough;
      _autoMatchHiDpi = autoMatchHiDpi;
      _capsLockPassthrough = capsLockPassthrough;
      _rememberLastDisplay = rememberLastDisplay;
      _confirmClosingRemoteWindow = confirmClosingRemoteWindow;
    });
  }

  Future<void> _setBoolOption(
    String key,
    bool value,
    void Function(bool) assign,
  ) async {
    final prev = switch (key) {
      kOptionEnablePrivacyModeAutoMute => _privacyAutoMute,
      kOptionAllowKeepAwakeWhenIdle => _keepAwakeWhenIdle,
      _ => false,
    };
    setState(() => assign(value));
    try {
      await mainSetBoolOption(key, value);
    } catch (e) {
      debugPrint('Failed to persist $key: $e');
      if (mounted) {
        setState(() => assign(prev));
      }
    }
  }

  Future<void> _setUserDefaultFlag(
    String key,
    bool value,
    void Function(bool) assign,
  ) async {
    final prev = switch (key) {
      kOptionPrivacyMode => _defaultPrivacyMode,
      kOptionLockAfterSessionEnd => _defaultLockAfterSessionEnd,
      _ => false,
    };
    final hostPolicyKey = switch (key) {
      kOptionPrivacyMode => kOptionAllowAutoPrivacyOnIncoming,
      kOptionLockAfterSessionEnd => kOptionAllowAutoLockOnDisconnect,
      _ => null,
    };
    setState(() => assign(value));
    try {
      await bind.mainSetUserDefaultOption(
        key: key,
        value: value ? 'Y' : '',
      );
      if (hostPolicyKey != null) {
        await mainSetBoolOption(hostPolicyKey, value);
      }
    } catch (e) {
      debugPrint('Failed to persist user default $key: $e');
      if (mounted) {
        setState(() => assign(prev));
      }
    }
  }

  Future<void> _openHotkeyEditor() async {
    final updated = await showDialog<VibeHotkeyConfig>(
      context: context,
      barrierColor: const Color.fromRGBO(10, 14, 24, 0.36),
      builder: (_) => VibeHotkeyEditorDialog(
        initialConfig: _hotkeyConfig,
        passThroughEnabled: _passThroughEnabled,
      ),
    );
    if (!mounted || updated == null) return;
    setState(() => _hotkeyConfig = updated);
    await VibeHotkeyConfig.save(updated);
  }

  Future<void> _handleChangeThemeMode(ThemeMode mode) async {
    setState(() => _themeMode = mode);
    try {
      await MyTheme.changeDarkMode(mode);
    } catch (e) {
      debugPrint('Failed to change theme mode: $e');
    }
  }

  Future<void> _handleChangeLanguage(String lang) async {
    setState(() => _languageCode = lang);
    try {
      await applyVibeLanguageChange(lang);
    } catch (e) {
      debugPrint('Failed to change language: $e');
    }
  }

  void _handleEditPermanentPassword() {
    setPasswordDialog(notEmptyCallback: () {
      _loadOptions();
      widget.onPasswordChanged?.call();
    });
  }

  Future<void> _handleSaveBackupRelay(String address) async {
    final trimmed = address.trim();
    if (validateVibeBackupRelayAddress(trimmed) != null) return;
    final prev = _backupRelayServer;
    setState(() => _backupRelayServer = trimmed);
    try {
      await bind.mainSetOption(
        key: kOptionVibeBackupRelayServer,
        value: trimmed,
      );
      if (mounted) {
        showToast(
          trimmed.isEmpty
              ? VibeL10n.current.settingsBackupRelayClearedToast
              : VibeL10n.current.settingsBackupRelaySavedToast,
          tone: VibeToastTone.success,
        );
      }
    } catch (e) {
      debugPrint('Failed to persist $kOptionVibeBackupRelayServer: $e');
      if (mounted) {
        setState(() => _backupRelayServer = prev);
      }
    }
  }

  Future<void> _handleToggleAutoRelayOnQos(bool enabled) async {
    final prev = _autoRelayOnQos;
    setState(() => _autoRelayOnQos = enabled);
    try {
      await bind.mainSetLocalOption(
        key: kOptionVibeAutoRelayOnQos,
        value: enabled ? 'Y' : '',
      );
    } catch (e) {
      debugPrint('Failed to persist $kOptionVibeAutoRelayOnQos: $e');
      if (mounted) {
        setState(() => _autoRelayOnQos = prev);
      }
    }
  }

  Future<void> _handleToggleAutoMatchHiDpi(bool enabled) async {
    final prev = _autoMatchHiDpi;
    setState(() => _autoMatchHiDpi = enabled);
    try {
      await VibeAutoMatchHiDpi.save(enabled);
    } catch (e) {
      debugPrint('Failed to persist $kOptionVibeAutoMatchHiDpi: $e');
      if (mounted) {
        setState(() => _autoMatchHiDpi = prev);
      }
    }
  }

  Future<void> _handleToggleCapsLockPassthrough(bool enabled) async {
    final prev = _capsLockPassthrough;
    setState(() => _capsLockPassthrough = enabled);
    try {
      await VibeCapsLockPassthrough.save(enabled);
    } catch (e) {
      debugPrint('Failed to persist $kOptionVibeCapsLockPassthrough: $e');
      if (mounted) {
        setState(() => _capsLockPassthrough = prev);
      }
    }
  }

  Future<void> _handleToggleRememberLastDisplay(bool enabled) async {
    final prev = _rememberLastDisplay;
    setState(() => _rememberLastDisplay = enabled);
    try {
      await VibeRememberLastDisplayPreference.save(enabled);
    } catch (e) {
      debugPrint('Failed to persist $kOptionVibeRememberLastDisplay: $e');
      if (mounted) {
        setState(() => _rememberLastDisplay = prev);
      }
    }
  }

  Future<void> _handleToggleConfirmClosingRemoteWindow(bool enabled) async {
    final prev = _confirmClosingRemoteWindow;
    setState(() => _confirmClosingRemoteWindow = enabled);
    try {
      await bind.mainSetLocalOption(
        key: kOptionEnableConfirmClosingTabs,
        value: bool2option(kOptionEnableConfirmClosingTabs, enabled),
      );
    } catch (e) {
      debugPrint('Failed to persist $kOptionEnableConfirmClosingTabs: $e');
      if (mounted) {
        setState(() => _confirmClosingRemoteWindow = prev);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final updateController = widget.updateController;
    Widget buildView(VibeUpdateState? updateState) {
      return VibeLocalSettingsView(
        snapshot: VibeLocalSettingsSnapshot(
          allowIncoming: !widget.svcStopped,
          privacyAutoMute: _privacyAutoMute,
          defaultPrivacyMode: _defaultPrivacyMode,
          defaultLockAfterSessionEnd: _defaultLockAfterSessionEnd,
          keepAwakeWhenIdle: _keepAwakeWhenIdle,
          gatewayHost: widget.gatewayHost,
          wssEnabled: widget.wssEnabled,
          svcStatus: widget.svcStatus,
          idServerSummary: _idServerSummary,
          relayServerSummary: _relayServerSummary,
          apiServerSummary: _apiServerSummary,
          backupRelayServer: _backupRelayServer,
          autoRelayOnQos: _autoRelayOnQos,
          autoMatchHiDpi: _autoMatchHiDpi,
          capsLockPassthrough: _capsLockPassthrough,
          rememberLastDisplay: _rememberLastDisplay,
          confirmClosingRemoteWindow: _confirmClosingRemoteWindow,
          hasPermanentPassword: _hasPermanentPassword,
          isAppInstalled: _isAppInstalled,
          daemonInstalled: _daemonInstalled,
          daemonBusy: _daemonBusy,
          themeMode: _themeMode,
          languageCode: _languageCode,
          appVersion: _appVersion,
        ),
        showDaemonSection: isMacOS && !isWeb,
        onInstallDaemon: _handleInstallDaemon,
        onUninstallDaemon: _handleUninstallDaemon,
        permissions: widget.permissions,
        hotkeyConfig: _hotkeyConfig,
        onToggleAllowIncoming: (v) => widget.onToggleService(v),
        onTogglePrivacyAutoMute: (v) => _setBoolOption(
          kOptionEnablePrivacyModeAutoMute,
          v,
          (next) => _privacyAutoMute = next,
        ),
        onToggleDefaultPrivacyMode: (v) => _setUserDefaultFlag(
          kOptionPrivacyMode,
          v,
          (next) => _defaultPrivacyMode = next,
        ),
        onToggleDefaultLockAfterEnd: (v) => _setUserDefaultFlag(
          kOptionLockAfterSessionEnd,
          v,
          (next) => _defaultLockAfterSessionEnd = next,
        ),
        onToggleKeepAwakeWhenIdle: (v) => _setBoolOption(
          kOptionAllowKeepAwakeWhenIdle,
          v,
          (next) => _keepAwakeWhenIdle = next,
        ),
        onEditPermanentPassword: _handleEditPermanentPassword,
        onChangeThemeMode: _handleChangeThemeMode,
        onChangeLanguage: _handleChangeLanguage,
        onSaveBackupRelay: _handleSaveBackupRelay,
        onToggleAutoRelayOnQos: _handleToggleAutoRelayOnQos,
        onToggleAutoMatchHiDpi: _handleToggleAutoMatchHiDpi,
        onToggleCapsLockPassthrough: _handleToggleCapsLockPassthrough,
        onToggleRememberLastDisplay: _handleToggleRememberLastDisplay,
        onToggleConfirmClosingRemoteWindow:
            _handleToggleConfirmClosingRemoteWindow,
        onOpenHotkeyEditor: _openHotkeyEditor,
        onRequestPermission: widget.onRequestPermission,
        onOpenContact: widget.onOpenContact,
        updateState: updateState,
        onCheckForUpdates: widget.onCheckForUpdates,
        onOpenUpdateDialog: widget.onOpenUpdateDialog,
        deskSyncController: widget.deskSyncController,
        deskSyncSectionKey: widget.deskSyncSectionKey,
        tailscaleController: widget.tailscaleController,
        tailscaleSectionKey: widget.tailscaleSectionKey,
      );
    }

    if (updateController == null) {
      return buildView(null);
    }
    return AnimatedBuilder(
      animation: updateController,
      builder: (context, _) => buildView(updateController.state),
    );
  }
}

/// Pure, testable Figma M05 Card 3 Local Host & Privacy Shield Settings view.
class VibeLocalSettingsView extends StatefulWidget {
  const VibeLocalSettingsView({
    super.key,
    required this.snapshot,
    required this.permissions,
    required this.hotkeyConfig,
    required this.onToggleAllowIncoming,
    required this.onTogglePrivacyAutoMute,
    required this.onToggleDefaultPrivacyMode,
    required this.onToggleDefaultLockAfterEnd,
    required this.onToggleKeepAwakeWhenIdle,
    required this.onOpenHotkeyEditor,
    required this.onRequestPermission,
    this.onEditPermanentPassword,
    this.onChangeThemeMode,
    this.onChangeLanguage,
    this.onSaveBackupRelay,
    this.onToggleAutoRelayOnQos,
    this.onToggleAutoMatchHiDpi,
    this.onToggleCapsLockPassthrough,
    this.onToggleRememberLastDisplay,
    this.onToggleConfirmClosingRemoteWindow,
    this.onOpenContact,
    this.updateState,
    this.onCheckForUpdates,
    this.onOpenUpdateDialog,
    this.showDaemonSection = true,
    this.onInstallDaemon,
    this.onUninstallDaemon,
    this.deskSyncController,
    this.deskSyncSectionKey,
    this.tailscaleController,
    this.tailscaleSectionKey,
  });

  final VibeLocalSettingsSnapshot snapshot;
  final VibePermissionSnapshot permissions;
  final VibeHotkeyConfig hotkeyConfig;
  final ValueChanged<bool> onToggleAllowIncoming;
  final ValueChanged<bool> onTogglePrivacyAutoMute;
  final ValueChanged<bool> onToggleDefaultPrivacyMode;
  final ValueChanged<bool> onToggleDefaultLockAfterEnd;
  final ValueChanged<bool> onToggleKeepAwakeWhenIdle;
  final VoidCallback onOpenHotkeyEditor;
  final ValueChanged<VibePermissionKind> onRequestPermission;
  final VoidCallback? onEditPermanentPassword;
  final ValueChanged<ThemeMode>? onChangeThemeMode;
  final ValueChanged<String>? onChangeLanguage;
  final Future<void> Function(String address)? onSaveBackupRelay;
  final ValueChanged<bool>? onToggleAutoRelayOnQos;
  final ValueChanged<bool>? onToggleAutoMatchHiDpi;
  final ValueChanged<bool>? onToggleCapsLockPassthrough;
  final ValueChanged<bool>? onToggleRememberLastDisplay;
  final ValueChanged<bool>? onToggleConfirmClosingRemoteWindow;
  final VoidCallback? onOpenContact;
  final VibeUpdateState? updateState;
  final VoidCallback? onCheckForUpdates;
  final VoidCallback? onOpenUpdateDialog;
  final bool showDaemonSection;
  final VoidCallback? onInstallDaemon;
  final VoidCallback? onUninstallDaemon;
  final VibeDeskSyncController? deskSyncController;
  final GlobalKey? deskSyncSectionKey;
  final VibeTailscaleController? tailscaleController;
  final GlobalKey? tailscaleSectionKey;

  static const Key viewKey = Key('vibe_local_settings_view');
  static const Key allowIncomingSwitchKey =
      Key('vibe_local_settings_allow_incoming');
  static const Key privacyAutoMuteSwitchKey =
      Key('vibe_local_settings_privacy_auto_mute');
  static const Key defaultPrivacyModeSwitchKey =
      Key('vibe_local_settings_default_privacy');
  static const Key defaultLockAfterEndSwitchKey =
      Key('vibe_local_settings_default_lock');
  static const Key keepAwakeWhenIdleSwitchKey =
      Key('vibe_local_settings_keep_awake');
  static const Key autoMatchHiDpiSwitchKey =
      Key('vibe_local_settings_auto_hidpi');
  static const Key capsLockPassthroughSwitchKey =
      Key('vibe_local_settings_capslock_passthrough');
  static const Key rememberLastDisplaySwitchKey =
      Key('vibe_local_settings_remember_last_display');
  static const Key confirmClosingRemoteWindowSwitchKey =
      Key('vibe_local_settings_confirm_closing_remote_window');
  static const Key daemonCardKey = Key('vibe_local_settings_daemon_card');
  static const Key daemonStatusBadgeKey =
      Key('vibe_local_settings_daemon_status_badge');
  static const Key daemonActionButtonKey =
      Key('vibe_local_settings_daemon_action_button');
  static const Key daemonFileVaultNoteKey =
      Key('vibe_local_settings_daemon_filevault_note');
  static const Key daemonRequirementHintKey =
      Key('vibe_local_settings_daemon_requirement_hint');
  static const Key clamshellTipKey = Key('vibe_local_settings_clamshell_tip');
  static const Key gatewayExpandButtonKey =
      Key('vibe_local_settings_gateway_expand');
  static const Key gatewayDetailsKey =
      Key('vibe_local_settings_gateway_details');
  static const Key backupRelaySectionKey =
      Key('vibe_local_settings_backup_relay_section');
  static const Key backupRelayInputKey =
      Key('vibe_local_settings_backup_relay_input');
  static const Key backupRelaySaveButtonKey =
      Key('vibe_local_settings_backup_relay_save');
  static const Key backupRelayClearButtonKey =
      Key('vibe_local_settings_backup_relay_clear');
  static const Key backupRelayErrorKey =
      Key('vibe_local_settings_backup_relay_error');
  static const Key autoRelayOnQosSwitchKey =
      Key('vibe_local_settings_auto_relay_qos');
  static const Key openHotkeysButtonKey =
      Key('vibe_local_settings_open_hotkeys');
  static const Key editPasswordButtonKey =
      Key('vibe_local_settings_edit_password');
  static const Key preferencesCardKey =
      Key('vibe_local_settings_preferences_card');
  static const Key permissionJumpStripKey =
      Key('vibe_local_settings_permission_strip');
  static const Key openSystemSettingsButtonKey =
      Key('vibe_local_settings_open_system_settings');
  static const Key contactCardKey = Key('vibe_local_settings_contact_card');
  static const Key contactButtonKey = Key('vibe_local_settings_contact_button');
  static const Key versionUpdateRowKey = Key('vibe_local_settings_version_row');
  static const Key checkUpdateButtonKey =
      Key('vibe_local_settings_check_update');
  static const Key openUpdateButtonKey = Key('vibe_local_settings_open_update');

  @override
  State<VibeLocalSettingsView> createState() => _VibeLocalSettingsViewState();
}

class _VibeLocalSettingsViewState extends State<VibeLocalSettingsView> {
  bool _gatewayExpanded = false;
  late final TextEditingController _backupRelayController;
  VibeBackupRelayValidationError? _backupRelayError;

  @override
  void initState() {
    super.initState();
    _backupRelayController =
        TextEditingController(text: widget.snapshot.backupRelayServer);
  }

  @override
  void didUpdateWidget(covariant VibeLocalSettingsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.snapshot.backupRelayServer !=
            widget.snapshot.backupRelayServer &&
        _backupRelayController.text.trim() !=
            widget.snapshot.backupRelayServer.trim()) {
      _backupRelayController.text = widget.snapshot.backupRelayServer;
      _backupRelayError = null;
    }
  }

  @override
  void dispose() {
    _backupRelayController.dispose();
    super.dispose();
  }

  Future<void> _submitBackupRelay() async {
    final trimmed = _backupRelayController.text.trim();
    final err = validateVibeBackupRelayAddress(trimmed);
    setState(() => _backupRelayError = err);
    if (err != null) return;
    await widget.onSaveBackupRelay?.call(trimmed);
  }

  Future<void> _clearBackupRelay() async {
    _backupRelayController.clear();
    setState(() => _backupRelayError = null);
    await widget.onSaveBackupRelay?.call('');
  }

  VibePermissionKind _nextPermissionTarget() {
    if (!widget.permissions.screenRecording) {
      return VibePermissionKind.screenRecording;
    }
    if (!widget.permissions.accessibility) {
      return VibePermissionKind.accessibility;
    }
    if (!widget.permissions.inputMonitoring) {
      return VibePermissionKind.inputMonitoring;
    }
    return VibePermissionKind.screenRecording;
  }

  (Color, Color, String) _resolveSvcBadge(
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    if (!widget.snapshot.allowIncoming) {
      return (glass.coral, glass.coralSoft, l10n.workbenchSvcIncomingOff);
    }
    switch (widget.snapshot.svcStatus) {
      case SvcStatus.ready:
        return (glass.mint, glass.mintSoft, l10n.settingsSvcReady);
      case SvcStatus.connecting:
        return (glass.amber, glass.amberSoft, l10n.settingsSvcConnecting);
      case SvcStatus.notReady:
        return (glass.coral, glass.coralSoft, l10n.settingsSvcNotReady);
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final snap = widget.snapshot;

    return SingleChildScrollView(
      key: VibeLocalSettingsView.viewKey,
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(glass, l10n),
              const SizedBox(height: 16),
              _buildToggleCard(glass, l10n, snap),
              if (widget.showDaemonSection) ...[
                const SizedBox(height: 12),
                _buildDaemonCard(glass, l10n, snap),
              ],
              const SizedBox(height: 12),
              _buildClamshellTip(glass, l10n),
              if (widget.deskSyncController != null) ...[
                const SizedBox(height: 12),
                KeyedSubtree(
                  key: widget.deskSyncSectionKey,
                  child: VibeDeskSyncSettingsCard(
                    controller: widget.deskSyncController!,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              _buildPreferencesCard(glass, l10n, snap),
              const SizedBox(height: 12),
              _buildGatewayCard(glass, l10n, snap),
              if (widget.tailscaleController != null) ...[
                const SizedBox(height: 12),
                KeyedSubtree(
                  key: widget.tailscaleSectionKey,
                  child: VibeTailscaleSettingsCard(
                    controller: widget.tailscaleController!,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              _buildHotkeysShortcutCard(glass, l10n),
              const SizedBox(height: 12),
              _buildPermissionQuickJump(glass, l10n),
              const SizedBox(height: 12),
              _buildAboutContactCard(glass, l10n),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(VibeGlassTheme glass, VibeStrings l10n) {
    return Row(
      children: [
        const VibeBotBadge(size: 40, mood: VibeBotMood.shield),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.settingsTitle,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                l10n.settingsSubtitle,
                style: TextStyle(
                  fontSize: 12,
                  color: glass.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPreferencesCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeLocalSettingsSnapshot snap,
  ) {
    final pwdColor = snap.hasPermanentPassword ? glass.mint : glass.textMuted;
    final pwdBg = snap.hasPermanentPassword ? glass.mintSoft : glass.divider;

    return Container(
      key: VibeLocalSettingsView.preferencesCardKey,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(255, 255, 255, 0.66),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
      ),
      child: Column(
        children: [
          // 1. Permanent password
          Row(
            children: [
              Icon(
                Icons.key_rounded,
                size: 17,
                color: glass.brandOrbitStart,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            l10n.settingsPermanentPasswordTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: glass.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: pwdBg,
                            borderRadius:
                                BorderRadius.circular(glass.pillRadius),
                          ),
                          child: Text(
                            snap.hasPermanentPassword
                                ? l10n.settingsPermanentPasswordSet
                                : l10n.settingsPermanentPasswordUnset,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: pwdColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.settingsPermanentPasswordSubtitle,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: glass.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              VibeGlassCapsule(
                key: VibeLocalSettingsView.editPasswordButtonKey,
                label: snap.hasPermanentPassword
                    ? l10n.settingsPermanentPasswordEdit
                    : l10n.settingsPermanentPasswordCreate,
                icon: Icons.edit_outlined,
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                fontSize: 11.5,
                onPressed: widget.onEditPermanentPassword,
              ),
            ],
          ),
          Divider(height: 20, color: glass.divider),
          // 2. Appearance theme
          Row(
            children: [
              Icon(
                Icons.palette_outlined,
                size: 17,
                color: glass.brandOrbitStart,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  l10n.settingsAppearanceTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _VibeSegmentedPills<ThemeMode>(
                value: snap.themeMode,
                options: [
                  (ThemeMode.light, l10n.settingsAppearanceLight),
                  (ThemeMode.dark, l10n.settingsAppearanceDark),
                  (ThemeMode.system, l10n.settingsAppearanceSystem),
                ],
                onChanged: widget.onChangeThemeMode,
              ),
            ],
          ),
          Divider(height: 20, color: glass.divider),
          // 3. Language
          Row(
            children: [
              Icon(
                Icons.translate_rounded,
                size: 17,
                color: glass.brandOrbitStart,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  l10n.settingsLanguageTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _VibeSegmentedPills<String>(
                value: normalizeVibeSettingsLangValue(snap.languageCode),
                options: [
                  (
                    vibeFollowSystemLangCode,
                    l10n.settingsLangFollowSystem,
                  ),
                  ('zh-cn', l10n.settingsLangZhCn),
                  ('en', l10n.settingsLangEn),
                ],
                onChanged: widget.onChangeLanguage,
              ),
            ],
          ),
          Divider(height: 20, color: glass.divider),
          // 4. Version / About + In-app update status
          _buildVersionUpdateRow(glass, l10n, snap),
        ],
      ),
    );
  }

  Widget _buildVersionUpdateRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeLocalSettingsSnapshot snap,
  ) {
    final update = widget.updateState;
    final resolvedVersion = snap.appVersion.trim().isNotEmpty
        ? formatVibeUpdateVersion(snap.appVersion)
        : (update?.formattedCurrentVersion ?? '');

    return Row(
      key: VibeLocalSettingsView.versionUpdateRowKey,
      children: [
        const VibeBotBadge(size: 19),
        const SizedBox(width: 9),
        Text(
          'VibeRemote',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: glass.textPrimary,
          ),
        ),
        const SizedBox(width: 8),
        if (resolvedVersion.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 2,
            ),
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(glass.pillRadius),
            ),
            child: Text(
              resolvedVersion,
              style: glass.monoStyle(
                fontSize: 11,
                color: glass.brandOrbitStart,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        const SizedBox(width: 10),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: _buildVersionUpdateTrailing(glass, l10n, update),
          ),
        ),
      ],
    );
  }

  Widget _buildVersionUpdateTrailing(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeUpdateState? update,
  ) {
    final phase = update?.effectivePhase ?? VibeUpdatePhase.idle;
    final openHandler = widget.onOpenUpdateDialog ?? widget.onCheckForUpdates;

    switch (phase) {
      case VibeUpdatePhase.checking:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 13,
              height: 13,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                valueColor: AlwaysStoppedAnimation<Color>(
                  glass.brandOrbitStart,
                ),
              ),
            ),
            const SizedBox(width: 7),
            Text(
              l10n.settingsUpdateChecking,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: glass.textSecondary,
              ),
            ),
          ],
        );
      case VibeUpdatePhase.upToDate:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.check_circle_rounded,
              size: 14,
              color: glass.mint,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                l10n.settingsUpdateUpToDate,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: glass.mint,
                ),
              ),
            ),
            if (widget.onCheckForUpdates != null) ...[
              const SizedBox(width: 10),
              VibeGlassCapsule(
                key: VibeLocalSettingsView.checkUpdateButtonKey,
                label: l10n.settingsUpdateCheckAgain,
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                fontSize: 11.5,
                onPressed: widget.onCheckForUpdates,
              ),
            ],
          ],
        );
      case VibeUpdatePhase.available:
      case VibeUpdatePhase.readyToInstall:
      case VibeUpdatePhase.installing:
        final latestVer = update?.formattedLatestVersion ?? '';
        final statusLabel = latestVer.isNotEmpty
            ? l10n.settingsUpdateVersionAvailable(latestVer)
            : l10n.settingsUpdateNewAvailable;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: glass.brandOrbitStart,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: glass.brandOrbitStart.withAlpha(120),
                    blurRadius: 6,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                statusLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: glass.brandOrbitStart,
                ),
              ),
            ),
            if (openHandler != null) ...[
              const SizedBox(width: 10),
              VibeOrbitButton(
                key: VibeLocalSettingsView.openUpdateButtonKey,
                label: l10n.settingsUpdateNow,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                onPressed: openHandler,
              ),
            ],
          ],
        );
      case VibeUpdatePhase.downloading:
      case VibeUpdatePhase.verifying:
        final progressText = phase == VibeUpdatePhase.verifying
            ? l10n.updateVerifyingShort
            : '${update?.progressPercent ?? 0}%';
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                valueColor: AlwaysStoppedAnimation<Color>(
                  glass.brandOrbitStart,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              progressText,
              style: glass.monoStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: glass.brandOrbitStart,
              ),
            ),
            if (openHandler != null) ...[
              const SizedBox(width: 10),
              VibeGlassCapsule(
                key: VibeLocalSettingsView.openUpdateButtonKey,
                label: l10n.settingsUpdateViewProgress,
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                fontSize: 11.5,
                textColor: glass.brandOrbitStart,
                backgroundColor: glass.brandSoft,
                borderColor:
                    glass.brandOrbitStart.withAlpha(glass.isDark ? 95 : 55),
                onPressed: openHandler,
              ),
            ],
          ],
        );
      case VibeUpdatePhase.idle:
      case VibeUpdatePhase.error:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                l10n.settingsAboutSubtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: glass.textMuted,
                ),
              ),
            ),
            if (widget.onCheckForUpdates != null) ...[
              const SizedBox(width: 10),
              VibeGlassCapsule(
                key: VibeLocalSettingsView.checkUpdateButtonKey,
                label: l10n.settingsUpdateCheck,
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                fontSize: 11.5,
                onPressed: widget.onCheckForUpdates,
              ),
            ],
          ],
        );
    }
  }

  Widget _buildToggleCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeLocalSettingsSnapshot snap,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(255, 255, 255, 0.66),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
      ),
      child: Column(
        children: [
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.allowIncomingSwitchKey,
            title: l10n.workbenchAllowIncoming,
            subtitle: l10n.settingsAllowIncomingSubtitle,
            value: snap.allowIncoming,
            activeColor: glass.mint,
            onChanged: widget.onToggleAllowIncoming,
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.privacyAutoMuteSwitchKey,
            title: l10n.settingsPrivacyAutoMuteTitle,
            subtitle: l10n.settingsPrivacyAutoMuteSubtitle,
            value: snap.privacyAutoMute,
            activeColor: glass.coral,
            onChanged: widget.onTogglePrivacyAutoMute,
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.defaultPrivacyModeSwitchKey,
            title: l10n.settingsDefaultPrivacyTitle,
            subtitle: l10n.settingsDefaultPrivacySubtitle,
            value: snap.defaultPrivacyMode,
            activeColor: glass.coral,
            onChanged: widget.onToggleDefaultPrivacyMode,
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.defaultLockAfterEndSwitchKey,
            title: l10n.settingsDefaultLockTitle,
            subtitle: l10n.settingsDefaultLockSubtitle,
            value: snap.defaultLockAfterSessionEnd,
            activeColor: glass.brandOrbitStart,
            onChanged: widget.onToggleDefaultLockAfterEnd,
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.keepAwakeWhenIdleSwitchKey,
            title: l10n.settingsKeepAwakeTitle,
            subtitle: l10n.settingsKeepAwakeSubtitle,
            value: snap.keepAwakeWhenIdle,
            activeColor: glass.amber,
            onChanged: widget.onToggleKeepAwakeWhenIdle,
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.autoMatchHiDpiSwitchKey,
            title: l10n.settingsAutoHiDpiTitle,
            subtitle: l10n.settingsAutoHiDpiSubtitle,
            value: snap.autoMatchHiDpi,
            activeColor: glass.brandOrbitStart,
            onChanged: widget.onToggleAutoMatchHiDpi ?? (_) {},
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.capsLockPassthroughSwitchKey,
            title: l10n.settingsCapsLockPassthroughTitle,
            subtitle: l10n.settingsCapsLockPassthroughSubtitle,
            value: snap.capsLockPassthrough,
            activeColor: glass.brandOrbitStart,
            onChanged: widget.onToggleCapsLockPassthrough ?? (_) {},
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.rememberLastDisplaySwitchKey,
            title: l10n.settingsRememberLastDisplayTitle,
            subtitle: l10n.settingsRememberLastDisplaySubtitle,
            value: snap.rememberLastDisplay,
            activeColor: glass.brandOrbitStart,
            onChanged: widget.onToggleRememberLastDisplay ?? (_) {},
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey:
                VibeLocalSettingsView.confirmClosingRemoteWindowSwitchKey,
            title: l10n.settingsConfirmCloseRemoteTitle,
            subtitle: l10n.settingsConfirmCloseRemoteSubtitle,
            value: snap.confirmClosingRemoteWindow,
            activeColor: glass.brandOrbitStart,
            onChanged: widget.onToggleConfirmClosingRemoteWindow ?? (_) {},
          ),
        ],
      ),
    );
  }

  Widget _buildDaemonCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeLocalSettingsSnapshot snap,
  ) {
    final installed = snap.daemonInstalled;
    final busy = snap.daemonBusy;
    final statusColor = installed ? glass.mint : glass.amber;
    final statusBg = installed ? glass.mintSoft : glass.amberSoft;
    final statusLabel = installed
        ? l10n.settingsDaemonInstalledBadge
        : l10n.settingsDaemonNotInstalledBadge;

    final String? requirementHint;
    if (!installed && !snap.isAppInstalled) {
      requirementHint = l10n.settingsDaemonNeedApplicationsHint;
    } else if (!installed && !snap.allowIncoming) {
      requirementHint = l10n.settingsDaemonEnableIncomingFirstHint;
    } else {
      requirementHint = null;
    }

    final bool actionEnabled = !busy &&
        (installed
            ? widget.onUninstallDaemon != null
            : (requirementHint == null && widget.onInstallDaemon != null));

    final String actionLabel = installed
        ? (busy
            ? l10n.settingsDaemonUninstallingBtn
            : l10n.settingsDaemonUninstallBtn)
        : (busy
            ? l10n.settingsDaemonInstallingBtn
            : l10n.settingsDaemonInstallBtn);

    return Container(
      key: VibeLocalSettingsView.daemonCardKey,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(255, 255, 255, 0.66),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  installed
                      ? Icons.verified_user_outlined
                      : Icons.admin_panel_settings_outlined,
                  size: 17,
                  color: installed ? glass.mint : glass.brandOrbitStart,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            l10n.settingsDaemonTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: glass.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          key: VibeLocalSettingsView.daemonStatusBadgeKey,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: statusBg,
                            borderRadius:
                                BorderRadius.circular(glass.pillRadius),
                          ),
                          child: Text(
                            statusLabel,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: statusColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      l10n.settingsDaemonCoverageDesc,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: glass.textSecondary,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (installed)
                VibeGlassCapsule(
                  key: VibeLocalSettingsView.daemonActionButtonKey,
                  label: actionLabel,
                  icon: Icons.delete_outline_rounded,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  textColor: actionEnabled ? glass.coral : glass.textMuted,
                  backgroundColor:
                      actionEnabled ? glass.coralSoft : glass.divider,
                  borderColor: actionEnabled
                      ? glass.coral.withAlpha(90)
                      : glass.divider,
                  onPressed: actionEnabled ? widget.onUninstallDaemon : null,
                )
              else
                VibeGlassCapsule(
                  key: VibeLocalSettingsView.daemonActionButtonKey,
                  label: actionLabel,
                  icon: Icons.security_rounded,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  textColor:
                      actionEnabled ? glass.brandOrbitStart : glass.textMuted,
                  backgroundColor:
                      actionEnabled ? glass.brandSoft : glass.divider,
                  borderColor: actionEnabled
                      ? glass.brandOrbitStart.withAlpha(95)
                      : glass.divider,
                  onPressed: actionEnabled ? widget.onInstallDaemon : null,
                ),
            ],
          ),
          if (requirementHint != null) ...[
            const SizedBox(height: 9),
            Container(
              key: VibeLocalSettingsView.daemonRequirementHintKey,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: glass.coralSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: glass.coral.withAlpha(85), width: 1),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: glass.coral,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      requirementHint,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: glass.coral,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 9),
          Container(
            key: VibeLocalSettingsView.daemonFileVaultNoteKey,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: glass.isDark
                  ? const Color.fromRGBO(14, 19, 32, 0.45)
                  : const Color.fromRGBO(243, 246, 252, 0.85),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: glass.divider, width: 1),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.lock_clock_outlined,
                    size: 14,
                    color: glass.textMuted,
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    l10n.settingsDaemonFileVaultNote,
                    style: TextStyle(
                      fontSize: 11,
                      color: glass.textSecondary,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClamshellTip(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: VibeLocalSettingsView.clamshellTipKey,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(
        color: glass.amberSoft,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: glass.amber.withAlpha(90), width: 1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.tips_and_updates_outlined,
              size: 16,
              color: glass.amber,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              l10n.settingsClamshellTip,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: glass.amber,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGatewayCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeLocalSettingsSnapshot snap,
  ) {
    final (badgeColor, badgeSoft, badgeText) = _resolveSvcBadge(glass, l10n);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(255, 255, 255, 0.66),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.dns_outlined,
                size: 17,
                color: glass.brandOrbitStart,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            l10n.settingsGatewayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: glass.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: badgeSoft,
                            borderRadius:
                                BorderRadius.circular(glass.pillRadius),
                          ),
                          child: Text(
                            badgeText,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: badgeColor,
                            ),
                          ),
                        ),
                        if (snap.wssEnabled) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: glass.brandSoft,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              'WSS',
                              style: glass.monoStyle(
                                fontSize: 10,
                                color: glass.brandOrbitStart,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      snap.gatewayHost.isEmpty
                          ? l10n.gatewayNotConfigured
                          : snap.gatewayHost,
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
              const SizedBox(width: 8),
              VibeGlassCapsule(
                key: VibeLocalSettingsView.gatewayExpandButtonKey,
                label: _gatewayExpanded
                    ? l10n.settingsGatewayCollapse
                    : l10n.settingsGatewayExpand,
                icon: _gatewayExpanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                fontSize: 11.5,
                onPressed: () {
                  setState(() => _gatewayExpanded = !_gatewayExpanded);
                },
              ),
            ],
          ),
          if (_gatewayExpanded) ...[
            const SizedBox(height: 11),
            Divider(height: 1, color: glass.divider),
            const SizedBox(height: 10),
            Container(
              key: VibeLocalSettingsView.gatewayDetailsKey,
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(14, 19, 32, 0.5)
                    : const Color.fromRGBO(243, 246, 252, 0.85),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: glass.divider),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _GatewayMetaLine(
                    label: l10n.settingsGatewayIdServer,
                    value: snap.idServerSummary.isEmpty
                        ? (snap.gatewayHost.isEmpty
                            ? l10n.gatewayNotConfigured
                            : snap.gatewayHost)
                        : snap.idServerSummary,
                  ),
                  const SizedBox(height: 5),
                  _GatewayMetaLine(
                    label: l10n.settingsGatewayRelayServer,
                    value: snap.relayServerSummary.isEmpty
                        ? l10n.settingsGatewayRelayDefault
                        : snap.relayServerSummary,
                  ),
                  const SizedBox(height: 5),
                  _GatewayMetaLine(
                    label: l10n.settingsGatewayApiServer,
                    value: snap.apiServerSummary.isEmpty
                        ? l10n.settingsGatewayUnconfigured
                        : snap.apiServerSummary,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 11),
            Container(
              key: VibeLocalSettingsView.backupRelaySectionKey,
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(14, 19, 32, 0.5)
                    : const Color.fromRGBO(243, 246, 252, 0.85),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: glass.divider),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.settingsBackupRelayTitle,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.settingsBackupRelaySubtitle,
                    style: TextStyle(
                      fontSize: 11,
                      color: glass.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: VibeLocalSettingsView.backupRelayInputKey,
                          controller: _backupRelayController,
                          style: glass.monoStyle(
                            fontSize: 12,
                            color: glass.textPrimary,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            hintText: l10n.settingsBackupRelayHint,
                            hintStyle: glass.monoStyle(
                              fontSize: 11.5,
                              color: glass.textMuted,
                            ),
                            filled: true,
                            fillColor: glass.isDark
                                ? const Color.fromRGBO(255, 255, 255, 0.05)
                                : Colors.white,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(9),
                              borderSide: BorderSide(color: glass.divider),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(9),
                              borderSide: BorderSide(
                                color: _backupRelayError != null
                                    ? glass.coral
                                    : glass.divider,
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(9),
                              borderSide: BorderSide(
                                color: _backupRelayError != null
                                    ? glass.coral
                                    : glass.brandOrbitStart,
                              ),
                            ),
                          ),
                          onChanged: (_) {
                            if (_backupRelayError != null) {
                              setState(() => _backupRelayError = null);
                            }
                          },
                          onSubmitted: (_) => _submitBackupRelay(),
                        ),
                      ),
                      const SizedBox(width: 7),
                      VibeGlassCapsule(
                        key: VibeLocalSettingsView.backupRelaySaveButtonKey,
                        label: l10n.commonSave,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        textColor: glass.brandOrbitStart,
                        backgroundColor: glass.brandSoft,
                        borderColor: glass.brandOrbitStart.withAlpha(85),
                        onPressed: _submitBackupRelay,
                      ),
                      const SizedBox(width: 6),
                      VibeGlassCapsule(
                        key: VibeLocalSettingsView.backupRelayClearButtonKey,
                        label: l10n.settingsBackupRelayClear,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        fontSize: 11.5,
                        onPressed: _clearBackupRelay,
                      ),
                    ],
                  ),
                  if (_backupRelayError != null) ...[
                    const SizedBox(height: 5),
                    Text(
                      localizeVibeBackupRelayError(_backupRelayError!, l10n),
                      key: VibeLocalSettingsView.backupRelayErrorKey,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: glass.coral,
                      ),
                    ),
                  ],
                  Divider(height: 18, color: glass.divider),
                  _SettingSwitchRow(
                    switchKey: VibeLocalSettingsView.autoRelayOnQosSwitchKey,
                    title: l10n.settingsAutoRelayOnQosTitle,
                    subtitle: l10n.settingsAutoRelayOnQosSubtitle,
                    value: snap.autoRelayOnQos,
                    activeColor: glass.brandOrbitStart,
                    onChanged: (v) => widget.onToggleAutoRelayOnQos?.call(v),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHotkeysShortcutCard(VibeGlassTheme glass, VibeStrings l10n) {
    final summary =
        '${widget.hotkeyConfig.toggleOrb.formatMacKeycaps(separator: '')} · ${widget.hotkeyConfig.togglePip.formatMacKeycaps(separator: '')}';
    return InkWell(
      key: VibeLocalSettingsView.openHotkeysButtonKey,
      onTap: widget.onOpenHotkeyEditor,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.04)
              : const Color.fromRGBO(255, 255, 255, 0.66),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: glass.glassBorderOuter, width: 1),
        ),
        child: Row(
          children: [
            Icon(
              Icons.keyboard_command_key_rounded,
              size: 17,
              color: glass.brandOrbitStart,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.settingsHotkeysTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    l10n.settingsHotkeysSubtitle,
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
            const SizedBox(width: 8),
            VibeKeycap(text: summary),
            const SizedBox(width: 6),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: glass.textMuted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPermissionQuickJump(VibeGlassTheme glass, VibeStrings l10n) {
    final perms = widget.permissions;
    final allReady = perms.allReady;
    final accent = allReady ? glass.mint : glass.coral;
    final summary = l10n.settingsPermissionsSummary(
      screenRecording: perms.screenRecording,
      accessibility: perms.accessibility,
      inputMonitoring: perms.inputMonitoring,
    );

    return Container(
      key: VibeLocalSettingsView.permissionJumpStripKey,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: allReady ? glass.mintSoft : glass.coralSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withAlpha(85), width: 1),
      ),
      child: Row(
        children: [
          Icon(
            allReady
                ? Icons.verified_user_rounded
                : Icons.privacy_tip_outlined,
            size: 17,
            color: accent,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: glass.monoStyle(
                fontSize: 12,
                color: accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          VibeGlassCapsule(
            key: VibeLocalSettingsView.openSystemSettingsButtonKey,
            label: l10n.settingsOpenSystemSettings,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            textColor: accent,
            backgroundColor: glass.glassElevated,
            borderColor: accent.withAlpha(105),
            onPressed: () => widget.onRequestPermission(_nextPermissionTarget()),
          ),
        ],
      ),
    );
  }

  Widget _buildAboutContactCard(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: VibeLocalSettingsView.contactCardKey,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.05)
            : const Color.fromRGBO(255, 255, 255, 0.78),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
      ),
      child: Row(
        children: [
          const VibeBotBadge(size: 34),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.settingsContactCardTitle,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.settingsContactCardSubtitle,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          VibeGlassCapsule(
            key: VibeLocalSettingsView.contactButtonKey,
            label: l10n.workbenchContactTitle,
            icon: Icons.chat_bubble_outline_rounded,
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
            fontSize: 12,
            fontWeight: FontWeight.w700,
            textColor: glass.brandOrbitStart,
            backgroundColor: glass.brandSoft,
            borderColor: glass.brandOrbitStart.withAlpha(85),
            onPressed: () {
              if (widget.onOpenContact != null) {
                widget.onOpenContact!();
              } else {
                showVibeContactModal(context);
              }
            },
          ),
        ],
      ),
    );
  }
}

class _SettingSwitchRow extends StatelessWidget {
  const _SettingSwitchRow({
    required this.switchKey,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.activeColor,
    required this.onChanged,
  });

  final Key switchKey;
  final String title;
  final String subtitle;
  final bool value;
  final Color activeColor;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 11.5,
                  color: glass.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        SizedBox(
          height: 28,
          child: Transform.scale(
            scale: 0.82,
            alignment: Alignment.centerRight,
            child: Switch(
              key: switchKey,
              value: value,
              activeThumbColor: Colors.white,
              activeTrackColor: activeColor,
              inactiveThumbColor: glass.textMuted,
              inactiveTrackColor: glass.divider,
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }
}

class _GatewayMetaLine extends StatelessWidget {
  const _GatewayMetaLine({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 11.5, color: glass.textMuted),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: glass.monoStyle(
              fontSize: 11.5,
              color: glass.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _VibeSegmentedPills<T> extends StatelessWidget {
  const _VibeSegmentedPills({
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final T value;
  final List<(T, String)> options;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.06)
            : const Color.fromRGBO(15, 23, 42, 0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: glass.divider, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (optValue, label) in options)
            _buildSegment(
              glass: glass,
              selected: optValue == value,
              label: label,
              onTap: onChanged == null ? null : () => onChanged!(optValue),
            ),
        ],
      ),
    );
  }

  Widget _buildSegment({
    required VibeGlassTheme glass,
    required bool selected,
    required String label,
    required VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: MouseRegion(
        cursor: onTap != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
          decoration: BoxDecoration(
            color: selected
                ? (glass.isDark ? glass.brandSoft : Colors.white)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            border: selected
                ? Border.all(
                    color: glass.brandOrbitStart
                        .withAlpha(glass.isDark ? 95 : 55),
                    width: 1,
                  )
                : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? glass.brandOrbitStart : glass.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

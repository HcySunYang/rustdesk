import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/desktop/pages/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_control_center.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';

/// Immutable snapshot of the 5 real backend toggles and sanitized gateway
/// summary rendered in Figma M05 Card 3 (`VibeLocalSettingsView`).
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
    required this.onOpenAdvancedSettings,
  });

  final VibePermissionSnapshot permissions;
  final bool svcStopped;
  final String gatewayHost;
  final bool wssEnabled;
  final SvcStatus svcStatus;
  final Future<void> Function(bool allowIncoming) onToggleService;
  final ValueChanged<VibePermissionKind> onRequestPermission;
  final ValueChanged<SettingsTabKey> onOpenAdvancedSettings;

  @override
  State<VibeLocalSettingsPanel> createState() => _VibeLocalSettingsPanelState();
}

class _VibeLocalSettingsPanelState extends State<VibeLocalSettingsPanel> {
  bool _privacyAutoMute = false;
  bool _defaultPrivacyMode = false;
  bool _defaultLockAfterSessionEnd = false;
  bool _keepAwakeWhenIdle = false;
  String _idServerSummary = '';
  String _relayServerSummary = '';
  String _apiServerSummary = '';
  VibeHotkeyConfig _hotkeyConfig = VibeHotkeyConfig.defaults;
  bool _passThroughEnabled = true;

  @override
  void initState() {
    super.initState();
    _loadOptions();
  }

  Future<void> _loadOptions() async {
    var privacyAutoMute = false;
    var defaultPrivacy = false;
    var defaultLock = false;
    var keepAwake = false;
    var idServer = '';
    var relayServer = '';
    var apiServer = '';

    try {
      privacyAutoMute =
          await mainGetBoolOption(kOptionEnablePrivacyModeAutoMute);
    } catch (_) {}
    try {
      keepAwake = await mainGetBoolOption(kOptionAllowKeepAwakeWhenIdle);
    } catch (_) {}
    try {
      defaultPrivacy =
          bind.mainGetUserDefaultOption(key: kOptionPrivacyMode) == 'Y';
    } catch (_) {}
    try {
      defaultLock =
          bind.mainGetUserDefaultOption(key: kOptionLockAfterSessionEnd) == 'Y';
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

    final hotkeys = VibeHotkeyConfig.load();
    final passThrough = VibeSystemShortcutPassthrough.load();

    if (!mounted) return;
    setState(() {
      _privacyAutoMute = privacyAutoMute;
      _defaultPrivacyMode = defaultPrivacy;
      _defaultLockAfterSessionEnd = defaultLock;
      _keepAwakeWhenIdle = keepAwake;
      _idServerSummary = idServer;
      _relayServerSummary = relayServer;
      _apiServerSummary = apiServer;
      _hotkeyConfig = hotkeys;
      _passThroughEnabled = passThrough;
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
    setState(() => assign(value));
    try {
      await bind.mainSetUserDefaultOption(
        key: key,
        value: value ? 'Y' : '',
      );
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

  @override
  Widget build(BuildContext context) {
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
      ),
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
      onOpenHotkeyEditor: _openHotkeyEditor,
      onRequestPermission: widget.onRequestPermission,
      onOpenAdvancedSettings: widget.onOpenAdvancedSettings,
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
    required this.onOpenAdvancedSettings,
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
  final ValueChanged<SettingsTabKey> onOpenAdvancedSettings;

  static const Key viewKey = Key('vibe_local_settings_view');
  static const Key advancedSettingsButtonKey =
      Key('vibe_local_settings_advanced_btn');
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
  static const Key clamshellTipKey = Key('vibe_local_settings_clamshell_tip');
  static const Key gatewayExpandButtonKey =
      Key('vibe_local_settings_gateway_expand');
  static const Key gatewayDetailsKey =
      Key('vibe_local_settings_gateway_details');
  static const Key openNetworkSettingsButtonKey =
      Key('vibe_local_settings_open_network');
  static const Key openHotkeysButtonKey =
      Key('vibe_local_settings_open_hotkeys');
  static const Key permissionJumpStripKey =
      Key('vibe_local_settings_permission_strip');
  static const Key openSystemSettingsButtonKey =
      Key('vibe_local_settings_open_system_settings');

  @override
  State<VibeLocalSettingsView> createState() => _VibeLocalSettingsViewState();
}

class _VibeLocalSettingsViewState extends State<VibeLocalSettingsView> {
  bool _gatewayExpanded = false;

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

  (Color, Color, String) _resolveSvcBadge(VibeGlassTheme glass) {
    if (!widget.snapshot.allowIncoming) {
      return (glass.coral, glass.coralSoft, '被控已关闭');
    }
    switch (widget.snapshot.svcStatus) {
      case SvcStatus.ready:
        return (glass.mint, glass.mintSoft, '已就绪');
      case SvcStatus.connecting:
        return (glass.amber, glass.amberSoft, '连接中');
      case SvcStatus.notReady:
        return (glass.coral, glass.coralSoft, '未就绪');
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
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
              _buildHeader(glass),
              const SizedBox(height: 16),
              _buildToggleCard(glass, snap),
              const SizedBox(height: 12),
              _buildClamshellTip(glass),
              const SizedBox(height: 12),
              _buildGatewayCard(glass, snap),
              const SizedBox(height: 12),
              _buildHotkeysShortcutCard(glass),
              const SizedBox(height: 12),
              _buildPermissionQuickJump(glass),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(VibeGlassTheme glass) {
    return Row(
      children: [
        const VibeBotBadge(size: 40, mood: VibeBotMood.shield),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '本机被控与隐私防窥',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '工位防窥、防睡眠保活与私有中继路由',
                style: TextStyle(
                  fontSize: 12,
                  color: glass.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        VibeGlassCapsule(
          key: VibeLocalSettingsView.advancedSettingsButtonKey,
          label: '高级设置（原版）',
          icon: Icons.tune_rounded,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          fontSize: 12,
          onPressed: () => widget.onOpenAdvancedSettings(SettingsTabKey.general),
        ),
      ],
    );
  }

  Widget _buildToggleCard(VibeGlassTheme glass, VibeLocalSettingsSnapshot snap) {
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
            title: '允许本设备被控',
            subtitle: '仅受信任个人设备免确认接入',
            value: snap.allowIncoming,
            activeColor: glass.mint,
            onChanged: widget.onToggleAllowIncoming,
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.privacyAutoMuteSwitchKey,
            title: '开启隐私黑屏时自动静音本机扬声器',
            subtitle: '防工位浏览器音频或系统提示音外放',
            value: snap.privacyAutoMute,
            activeColor: glass.coral,
            onChanged: widget.onTogglePrivacyAutoMute,
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.defaultPrivacyModeSwitchKey,
            title: '默认连入自动开启隐私黑屏',
            subtitle: '新建远控连入时自动请求隐藏远程物理屏',
            value: snap.defaultPrivacyMode,
            activeColor: glass.coral,
            onChanged: widget.onToggleDefaultPrivacyMode,
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.defaultLockAfterEndSwitchKey,
            title: '默认断开会话自动锁屏',
            subtitle: '严格先复位 Gamma 再触发锁屏',
            value: snap.defaultLockAfterSessionEnd,
            activeColor: glass.brandOrbitStart,
            onChanged: widget.onToggleDefaultLockAfterEnd,
          ),
          Divider(height: 14, color: glass.divider),
          _SettingSwitchRow(
            switchKey: VibeLocalSettingsView.keepAwakeWhenIdleSwitchKey,
            title: '防系统休眠保活 (Caffeinate)',
            subtitle: '0 连接待机防系统休眠，允许熄屏省电',
            value: snap.keepAwakeWhenIdle,
            activeColor: glass.amber,
            onChanged: widget.onToggleKeepAwakeWhenIdle,
          ),
        ],
      ),
    );
  }

  Widget _buildClamshellTip(VibeGlassTheme glass) {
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
              '合盖建议：搭配 Type-C 虚拟显示器欺骗器，或待 Phase 1.5 通过顶栏 + 创建软件虚拟屏',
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
    VibeLocalSettingsSnapshot snap,
  ) {
    final (badgeColor, badgeSoft, badgeText) = _resolveSvcBadge(glass);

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
                        Text(
                          '私有中继网关',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: glass.textPrimary,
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
                      snap.gatewayHost,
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
              VibeGlassCapsule(
                key: VibeLocalSettingsView.gatewayExpandButtonKey,
                label: _gatewayExpanded ? '收起网络详情' : '展开网络详情',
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
                    label: '信令服务器 (ID)',
                    value: snap.idServerSummary.isEmpty
                        ? snap.gatewayHost
                        : snap.idServerSummary,
                  ),
                  const SizedBox(height: 5),
                  _GatewayMetaLine(
                    label: '中继服务器 (Relay)',
                    value: snap.relayServerSummary.isEmpty
                        ? '跟随信令默认节点'
                        : snap.relayServerSummary,
                  ),
                  const SizedBox(height: 5),
                  _GatewayMetaLine(
                    label: '设备簿 API',
                    value: snap.apiServerSummary.isEmpty
                        ? '未配置'
                        : snap.apiServerSummary,
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: VibeGlassCapsule(
                      key: VibeLocalSettingsView.openNetworkSettingsButtonKey,
                      label: '打开高级网络设置',
                      icon: Icons.open_in_new_rounded,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 6,
                      ),
                      fontSize: 11.5,
                      textColor: glass.brandOrbitStart,
                      backgroundColor: glass.brandSoft,
                      borderColor: glass.brandOrbitStart.withAlpha(85),
                      onPressed: () =>
                          widget.onOpenAdvancedSettings(SettingsTabKey.network),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHotkeysShortcutCard(VibeGlassTheme glass) {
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
                    '自定义功能热键',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    '切屏、悬浮球、巡航小窗、逃逸键、文件传输与网络 HUD',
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

  Widget _buildPermissionQuickJump(VibeGlassTheme glass) {
    final perms = widget.permissions;
    final allReady = perms.allReady;
    final accent = allReady ? glass.mint : glass.coral;
    final summary =
        '录屏 ${perms.screenRecording ? "✓" : "✗"} · 辅助功能 ${perms.accessibility ? "✓" : "✗"} · 输入监控 ${perms.inputMonitoring ? "✓" : "✗"}';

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
            label: '系统设置 ↗',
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

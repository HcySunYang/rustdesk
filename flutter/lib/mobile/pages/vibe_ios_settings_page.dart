import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_update_controller.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Streamlined Apple-only VibeGlass Settings pane for iOS & iPadOS.
///
/// Excludes incoming-host toggles, Android/Windows/Linux options, and public
/// server / gaming clutter. Contains zero `BackdropFilter` layers.
class VibeIosSettingsPage extends StatefulWidget {
  const VibeIosSettingsPage({
    super.key,
    required this.authService,
    required this.gatewayHost,
    required this.gatewayStatusLabel,
    required this.gatewayOnline,
    required this.currentVersion,
    this.currentBuildNumber = 0,
    this.latestReleaseHint,
    required this.onOpenAccount,
    required this.onOpenAuth,
    required this.onOpenPassDialog,
    required this.onOpenAppSettings,
    required this.onOpenTestFlight,
    this.themeModeOverride,
    this.onThemeModeChanged,
    this.currentLangOverride,
    this.onLanguageChanged,
  });

  final VibeAuthService authService;
  final String gatewayHost;
  final String gatewayStatusLabel;
  final bool gatewayOnline;
  final String currentVersion;
  final int currentBuildNumber;
  final VibeReleaseHint? latestReleaseHint;
  final VoidCallback onOpenAccount;
  final VoidCallback onOpenAuth;
  final VoidCallback onOpenPassDialog;
  final Future<void> Function() onOpenAppSettings;
  final Future<void> Function() onOpenTestFlight;
  final ThemeMode? themeModeOverride;
  final Future<void> Function(ThemeMode mode)? onThemeModeChanged;
  final String? currentLangOverride;
  final Future<void> Function(String lang)? onLanguageChanged;

  @override
  State<VibeIosSettingsPage> createState() => _VibeIosSettingsPageState();
}

class _VibeIosSettingsPageState extends State<VibeIosSettingsPage> {
  late ThemeMode _themeMode;
  late String _langCode;

  @override
  void initState() {
    super.initState();
    _themeMode = _readThemePreference();
    _langCode = _readLangPreference();
  }

  @override
  void didUpdateWidget(covariant VibeIosSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.themeModeOverride != oldWidget.themeModeOverride) {
      _themeMode = _readThemePreference();
    }
    if (widget.currentLangOverride != oldWidget.currentLangOverride) {
      _langCode = _readLangPreference();
    }
  }

  ThemeMode _readThemePreference() {
    if (widget.themeModeOverride != null) return widget.themeModeOverride!;
    try {
      return MyTheme.getThemeModePreference();
    } catch (_) {
      return ThemeMode.system;
    }
  }

  String _readLangPreference() {
    if (widget.currentLangOverride != null) {
      return normalizeVibeSettingsLangValue(widget.currentLangOverride!);
    }
    try {
      return normalizeVibeSettingsLangValue(
        bind.mainGetLocalOption(key: kCommConfKeyLang),
      );
    } catch (_) {
      return vibeFollowSystemLangCode;
    }
  }

  Future<void> _selectTheme(ThemeMode mode) async {
    setState(() => _themeMode = mode);
    if (widget.onThemeModeChanged != null) {
      await widget.onThemeModeChanged!(mode);
      return;
    }
    try {
      await MyTheme.changeDarkMode(mode);
    } catch (_) {}
  }

  Future<void> _selectLanguage(String lang) async {
    setState(() => _langCode = lang);
    if (widget.onLanguageChanged != null) {
      await widget.onLanguageChanged!(lang);
      return;
    }
    try {
      await applyVibeLanguageChange(lang);
    } catch (_) {}
  }

  bool get _hasNewTestFlightBuild {
    final hint = widget.latestReleaseHint;
    if (hint == null) return false;
    return isVibeTestFlightUpdateAvailable(
      currentVersion: widget.currentVersion,
      currentBuild: widget.currentBuildNumber,
      remoteVersion: hint.version,
      remoteBuild: hint.buildNumber,
    );
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final user = widget.authService.currentUser;
    final isSignedIn = widget.authService.isLoggedIn && user != null;
    final followSystemLang = vibeFollowSystemLangCode;
    final displayVersion = widget.currentVersion.trim().isEmpty
        ? 'v1.0.0'
        : formatVibeUpdateVersion(widget.currentVersion);

    return ListView(
      key: const ValueKey('vibe-ios-settings-list'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 112),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.workbenchNavSettings,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                l10n.iosSettingsSubtitle,
                style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
              ),
            ],
          ),
        ),

        // 1. Account section
        _SettingsGlassPanel(
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: isSignedIn ? glass.orbitGradient : null,
                  color: isSignedIn ? null : glass.brandSoft,
                ),
                alignment: Alignment.center,
                child: isSignedIn
                    ? Text(
                        computeAvatarInitials(user.effectiveDisplayName),
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: glass.isDark
                              ? const Color(0xFF0F172A)
                              : Colors.white,
                        ),
                      )
                    : Icon(
                        Icons.person_outline_rounded,
                        size: 22,
                        color: glass.brandOrbitStart,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isSignedIn
                          ? user.effectiveDisplayName
                          : l10n.iosSettingsAccountSignedOutTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: glass.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      isSignedIn
                          ? (user.maskedPhone.trim().isNotEmpty
                              ? '+86 ${user.maskedPhone}'
                              : l10n.accountDirectAccessSubtitle)
                          : l10n.iosSettingsAccountSignedOutSubtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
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
                  key: const ValueKey('vibe-ios-settings-account-btn'),
                  onPressed:
                      isSignedIn ? widget.onOpenAccount : widget.onOpenAuth,
                  style: TextButton.styleFrom(
                    backgroundColor: glass.brandSoft,
                    foregroundColor: glass.brandOrbitStart,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    isSignedIn
                        ? l10n.iosSettingsAccountManageBtn
                        : l10n.iosSettingsAccountSignInBtn,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (!isSignedIn) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              height: 44,
              child: TextButton.icon(
                key: const ValueKey('vibe-ios-settings-pass-btn'),
                onPressed: widget.onOpenPassDialog,
                icon: Icon(
                  Icons.vpn_key_outlined,
                  size: 16,
                  color: glass.brandOrbitStart,
                ),
                label: Text(
                  l10n.iosPassCodeQuickEntry,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.brandOrbitStart,
                  ),
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),

        // 2. Appearance Theme
        _SettingsGlassPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SettingsSectionTitle(
                icon: Icons.palette_outlined,
                title: l10n.settingsAppearanceTitle,
              ),
              const SizedBox(height: 10),
              _IosSegmentedRow<ThemeMode>(
                selected: _themeMode,
                onSelected: _selectTheme,
                options: [
                  _SegmentedOption(
                    value: ThemeMode.system,
                    label: l10n.settingsAppearanceSystem,
                    key: const ValueKey('vibe-ios-theme-system'),
                  ),
                  _SegmentedOption(
                    value: ThemeMode.light,
                    label: l10n.settingsAppearanceLight,
                    key: const ValueKey('vibe-ios-theme-light'),
                  ),
                  _SegmentedOption(
                    value: ThemeMode.dark,
                    label: l10n.settingsAppearanceDark,
                    key: const ValueKey('vibe-ios-theme-dark'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 3. Language
        _SettingsGlassPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SettingsSectionTitle(
                icon: Icons.translate_rounded,
                title: l10n.settingsLanguageTitle,
              ),
              const SizedBox(height: 10),
              _IosSegmentedRow<String>(
                selected: _langCode,
                onSelected: _selectLanguage,
                options: [
                  _SegmentedOption(
                    value: followSystemLang,
                    label: l10n.settingsLangFollowSystem,
                    key: const ValueKey('vibe-ios-lang-system'),
                  ),
                  _SegmentedOption(
                    value: 'zh-cn',
                    label: l10n.settingsLangZhCn,
                    key: const ValueKey('vibe-ios-lang-zh'),
                  ),
                  _SegmentedOption(
                    value: 'en',
                    label: l10n.settingsLangEn,
                    key: const ValueKey('vibe-ios-lang-en'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 4. Private Gateway (read-only)
        _SettingsGlassPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SettingsSectionTitle(
                icon: Icons.dns_outlined,
                title: l10n.iosSettingsGatewaySectionTitle,
              ),
              const SizedBox(height: 10),
              _ReadOnlyRow(
                label: l10n.iosSettingsGatewayHostLabel,
                value: widget.gatewayHost.isEmpty
                    ? l10n.gatewayNotConfigured
                    : widget.gatewayHost,
                mono: true,
              ),
              const SizedBox(height: 8),
              _ReadOnlyRow(
                label: l10n.iosSettingsGatewayStatusLabel,
                value: widget.gatewayStatusLabel,
                valueColor: widget.gatewayOnline ? glass.mint : glass.amber,
              ),
              const SizedBox(height: 8),
              Text(
                l10n.iosSettingsGatewayEncryptedNote,
                style: TextStyle(fontSize: 11.5, color: glass.textMuted),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 5. Local Network Permission
        _SettingsGlassPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SettingsSectionTitle(
                icon: Icons.wifi_tethering_rounded,
                title: l10n.iosSettingsLocalNetworkTitle,
              ),
              const SizedBox(height: 6),
              Text(
                l10n.iosSettingsLocalNetworkDesc,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: glass.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: VibeGlassCapsule(
                  key: const ValueKey('vibe-ios-settings-local-net-btn'),
                  label: l10n.iosSettingsLocalNetworkBtn,
                  icon: Icons.open_in_new_rounded,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  onPressed: () => widget.onOpenAppSettings(),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 6. About & TestFlight
        _SettingsGlassPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SettingsSectionTitle(
                icon: Icons.rocket_launch_outlined,
                title: l10n.iosSettingsAboutTitle,
              ),
              const SizedBox(height: 8),
              Text(
                l10n.iosSettingsVersionLabel(displayVersion),
                style: glass.monoStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _hasNewTestFlightBuild
                    ? l10n.iosSettingsTestFlightAvailable(
                        formatVibeUpdateVersion(
                          widget.latestReleaseHint!.version,
                        ),
                      )
                    : l10n.iosSettingsTestFlightUpToDate,
                style: TextStyle(
                  fontSize: 12.5,
                  color: _hasNewTestFlightBuild
                      ? glass.brandOrbitStart
                      : glass.textSecondary,
                  fontWeight: _hasNewTestFlightBuild
                      ? FontWeight.w600
                      : FontWeight.w400,
                ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: VibeGlassCapsule(
                  key: const ValueKey('vibe-ios-settings-testflight-btn'),
                  label: l10n.iosSettingsOpenTestFlightBtn,
                  icon: Icons.system_update_alt_rounded,
                  backgroundColor: _hasNewTestFlightBuild
                      ? glass.brandSoft
                      : null,
                  textColor: _hasNewTestFlightBuild
                      ? glass.brandOrbitStart
                      : null,
                  iconColor: _hasNewTestFlightBuild
                      ? glass.brandOrbitStart
                      : null,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  onPressed: () => widget.onOpenTestFlight(),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SettingsGlassPanel extends StatelessWidget {
  const _SettingsGlassPanel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(28, 36, 56, 0.88)
            : const Color.fromRGBO(255, 255, 255, 0.90),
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
      child: child,
    );
  }
}

class _SettingsSectionTitle extends StatelessWidget {
  const _SettingsSectionTitle({
    required this.icon,
    required this.title,
  });

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Row(
      children: [
        Icon(icon, size: 17, color: glass.brandOrbitStart),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: glass.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}

class _ReadOnlyRow extends StatelessWidget {
  const _ReadOnlyRow({
    required this.label,
    required this.value,
    this.mono = false,
    this.valueColor,
  });

  final String label;
  final String value;
  final bool mono;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: mono
                ? glass.monoStyle(
                    fontSize: 12.5,
                    color: valueColor ?? glass.textPrimary,
                    fontWeight: FontWeight.w600,
                  )
                : TextStyle(
                    fontSize: 12.5,
                    color: valueColor ?? glass.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
          ),
        ),
      ],
    );
  }
}

class _SegmentedOption<T> {
  const _SegmentedOption({
    required this.value,
    required this.label,
    required this.key,
  });

  final T value;
  final String label;
  final Key key;
}

class _IosSegmentedRow<T> extends StatelessWidget {
  const _IosSegmentedRow({
    required this.selected,
    required this.options,
    required this.onSelected,
  });

  final T selected;
  final List<_SegmentedOption<T>> options;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(14, 19, 32, 0.56)
            : const Color.fromRGBO(241, 245, 252, 0.92),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: glass.divider),
      ),
      child: Row(
        children: options.map((opt) {
          final isSelected = opt.value == selected;
          return Expanded(
            child: GestureDetector(
              key: opt.key,
              behavior: HitTestBehavior.opaque,
              onTap: () => onSelected(opt.value),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                height: 44,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: isSelected
                      ? (glass.isDark
                          ? const Color.fromRGBO(45, 58, 86, 0.95)
                          : Colors.white)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(11),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: glass.glassShadow,
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : null,
                ),
                child: Text(
                  opt.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight:
                        isSelected ? FontWeight.w700 : FontWeight.w500,
                    color: isSelected
                        ? glass.brandOrbitStart
                        : glass.textSecondary,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

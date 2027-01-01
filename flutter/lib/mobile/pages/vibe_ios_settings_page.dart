import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_update_controller.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_contact_modal.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Pure Apple Liquid Glass V2.1 "Me" tab for iOS & iPadOS (`I05a`).
///
/// Features a personal profile glass card, a 2-column Bento status overview
/// (`Signed-in Devices` | `System Permissions`), appearance & language
/// controls, contact/feedback, and About — with zero `BackdropFilter` layers,
/// zero purple/blue accents, and zero private domains.
class VibeIosSettingsPage extends StatefulWidget {
  const VibeIosSettingsPage({
    super.key,
    required this.authService,
    required this.currentVersion,
    required this.onOpenAccount,
    required this.onOpenAuth,
    required this.onOpenPassDialog,
    required this.onOpenAppSettings,
    this.onOpenFeedback,
    this.boundDevicesCountOverride,
    this.themeModeOverride,
    this.onThemeModeChanged,
    this.currentLangOverride,
    this.onLanguageChanged,
  });

  final VibeAuthService authService;
  final String currentVersion;
  final VoidCallback onOpenAccount;
  final VoidCallback onOpenAuth;
  final VoidCallback onOpenPassDialog;
  final Future<void> Function() onOpenAppSettings;
  final VoidCallback? onOpenFeedback;
  final int? boundDevicesCountOverride;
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

  void _handleOpenFeedback() {
    if (widget.onOpenFeedback != null) {
      widget.onOpenFeedback!();
      return;
    }
    showVibeContactModal(context);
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
    final boundCount =
        widget.boundDevicesCountOverride ?? user?.boundDevicesCount ?? 0;
    final maxDevices = user?.maxDevices ?? 32;

    return ListView(
      key: const ValueKey('vibe-ios-settings-list'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 118),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.iosNavMe,
                style: TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                l10n.iosSettingsSubtitle,
                style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
              ),
            ],
          ),
        ),

        // 1. Personal Profile Card
        _SettingsGlassPanel(
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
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
                  ),
                ),
                alignment: Alignment.center,
                child: isSignedIn
                    ? Text(
                        computeAvatarInitials(user.effectiveDisplayName),
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: glass.primaryCtaFg,
                        ),
                      )
                    : Icon(
                        Icons.person_outline_rounded,
                        size: 22,
                        color: glass.textPrimary,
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
                        fontSize: 15.5,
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
                    backgroundColor: isSignedIn
                        ? glass.surfaceInset
                        : glass.primaryCtaStart,
                    foregroundColor: isSignedIn
                        ? glass.textPrimary
                        : glass.primaryCtaFg,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: glass.divider),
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
                  color: glass.textPrimary,
                ),
                label: Text(
                  l10n.iosPassCodeQuickEntry,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),

        // 2. 2-Column Bento Status Overview Cards (I05a)
        Row(
          key: const ValueKey('vibe-ios-me-bento-row'),
          children: [
            Expanded(
              child: _MeBentoStatusCard(
                key: const ValueKey('vibe-ios-me-bento-devices'),
                icon: Icons.devices_rounded,
                title: l10n.iosMeSignedInDevicesCardTitle,
                value: isSignedIn
                    ? l10n.iosMeSignedInDevicesCount(boundCount, maxDevices)
                    : l10n.iosMeSignedInDevicesSignedOut,
                valueColor: isSignedIn ? glass.textPrimary : glass.textMuted,
                badgeColor: isSignedIn ? glass.textPrimary : glass.textMuted,
                onTap: isSignedIn ? widget.onOpenAccount : widget.onOpenAuth,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _MeBentoStatusCard(
                key: const ValueKey('vibe-ios-settings-local-net-btn'),
                icon: Icons.verified_user_outlined,
                title: l10n.iosMePermissionsCardTitle,
                value: l10n.iosMePermissionsReady,
                valueColor: glass.mint,
                badgeColor: glass.mint,
                onTap: () => widget.onOpenAppSettings(),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // 3. Appearance Theme
        _SettingsGlassPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SettingsSectionTitle(
                icon: Icons.contrast_rounded,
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

        // 4. Language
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

        // 5. Feedback & About grouped card
        _SettingsGlassPanel(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              InkWell(
                key: const ValueKey('vibe-ios-settings-feedback-btn'),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
                onTap: _handleOpenFeedback,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 56),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: glass.surfaceInset,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: glass.divider),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.chat_bubble_outline_rounded,
                            size: 17,
                            color: glass.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.iosMeFeedbackTitle,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: glass.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                l10n.iosMeFeedbackSubtitle,
                                style: TextStyle(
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
                ),
              ),
              Divider(height: 1, indent: 62, color: glass.divider),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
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
                            l10n.iosSettingsAboutTitle,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: glass.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            l10n.iosSettingsVersionLabel(displayVersion),
                            key: const ValueKey(
                              'vibe-ios-settings-version-label',
                            ),
                            style: glass.monoStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: glass.textSecondary,
                            ),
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
      ],
    );
  }
}

class _MeBentoStatusCard extends StatelessWidget {
  const _MeBentoStatusCard({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.valueColor,
    required this.badgeColor,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String value;
  final Color valueColor;
  final Color badgeColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Material(
      color: glass.surfaceCard,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          constraints: const BoxConstraints(minHeight: 96),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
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
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: glass.surfaceInset,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: glass.divider),
                    ),
                    alignment: Alignment.center,
                    child: Icon(icon, size: 16, color: badgeColor),
                  ),
                  const Spacer(),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: glass.textMuted,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.2,
                  color: valueColor,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: glass.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsGlassPanel extends StatelessWidget {
  const _SettingsGlassPanel({
    required this.child,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: padding,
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
        Icon(icon, size: 17, color: glass.textPrimary),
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
        color: glass.surfaceInset,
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
                  gradient: isSelected ? glass.primaryCtaGradient : null,
                  color: isSelected ? null : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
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
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    color:
                        isSelected ? glass.primaryCtaFg : glass.textSecondary,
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

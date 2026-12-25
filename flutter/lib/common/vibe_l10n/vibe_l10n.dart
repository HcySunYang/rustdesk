import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';

import 'vibe_strings.dart';

export 'vibe_strings.dart';

/// Supported VibeRemote UI locales.
enum VibeLocale {
  zhCn,
  en;

  /// Canonical storage value written to Rust `LocalConfig("lang")`.
  String get configCode => switch (this) {
        VibeLocale.zhCn => 'zh-cn',
        VibeLocale.en => 'en',
      };

  /// Flutter [Locale] passed to `GetMaterialApp.locale`.
  Locale get flutterLocale => switch (this) {
        VibeLocale.zhCn => const Locale('zh', 'CN'),
        VibeLocale.en => const Locale('en', 'US'),
      };
}

/// Pure, deterministic locale resolver shared by runtime and unit tests.
///
/// - Explicit `'en'` / `'en-*'` -> [VibeLocale.en]
/// - Explicit `'zh-cn'` / `'zh_cn'` / `'zh'` -> [VibeLocale.zhCn]
/// - Empty or `'default'` (Follow System) -> `'zh*'` maps to [VibeLocale.zhCn],
///   every other OS locale maps to [VibeLocale.en].
/// - Third-party codes chosen in upstream Advanced Settings -> `'zh*'` maps to
///   [VibeLocale.zhCn], others gracefully fall back to [VibeLocale.en].
VibeLocale resolveVibeLocale({
  required String savedLang,
  required String systemLocaleTag,
}) {
  final normalized = savedLang.trim().toLowerCase();
  if (normalized == 'en' ||
      normalized.startsWith('en-') ||
      normalized.startsWith('en_')) {
    return VibeLocale.en;
  }
  if (normalized == 'zh-cn' || normalized == 'zh_cn' || normalized == 'zh') {
    return VibeLocale.zhCn;
  }
  if (normalized.isEmpty || normalized == 'default') {
    final sys = systemLocaleTag.trim().toLowerCase();
    return sys.startsWith('zh') ? VibeLocale.zhCn : VibeLocale.en;
  }
  return normalized.startsWith('zh') ? VibeLocale.zhCn : VibeLocale.en;
}

/// Returns whether [rawLang] represents the "Follow System" preference.
bool isFollowSystemLangCode(String rawLang) {
  final normalized = rawLang.trim().toLowerCase();
  return normalized.isEmpty || normalized == 'default';
}

/// Safe accessor for RustDesk's `defaultOptionLang` (`'default'` on custom
/// clients with `VR_*` build defaults, `''` on standard/headless test builds).
String get vibeFollowSystemLangCode {
  try {
    return defaultOptionLang as String;
  } catch (_) {
    return '';
  }
}

/// Normalizes persisted `LocalConfig("lang")` into the segmented selector value.
///
/// - Empty / `'default'` -> [vibeFollowSystemLangCode] (`'default'` on custom
///   client, `''` otherwise) so the Follow System pill highlights accurately.
/// - `'zh-cn'` / `'en'` -> canonical lowercase code.
/// - Any third-party code -> preserved verbatim so we never silently overwrite
///   a choice made in upstream Advanced Settings.
String normalizeVibeSettingsLangValue(
  String rawLang, {
  String? followSystemValue,
}) {
  final defaultVal = followSystemValue ?? vibeFollowSystemLangCode;
  final trimmed = rawLang.trim();
  final lower = trimmed.toLowerCase();
  if (lower.isEmpty || lower == 'default') {
    return defaultVal;
  }
  if (lower == 'zh-cn' || lower == 'en') {
    return lower;
  }
  return trimmed;
}

/// Central localization accessor & live-refresh state for VibeRemote.
class VibeL10n {
  VibeL10n._();

  static const VibeStrings zhCn = VibeStringsZhCn();
  static const VibeStrings en = VibeStringsEn();

  static VibeLocale _cachedLocale = VibeLocale.zhCn;
  static bool _initializedFromConfig = false;
  static VibeLocale? _testLocaleOverride;

  /// Returns the string table for [locale].
  static VibeStrings stringsFor(VibeLocale locale) => switch (locale) {
        VibeLocale.zhCn => zhCn,
        VibeLocale.en => en,
      };

  /// Active resolved [VibeLocale] for this Isolate.
  static VibeLocale get locale {
    final override = _testLocaleOverride;
    if (override != null) return override;
    if (!_initializedFromConfig) {
      refreshFromConfig();
    }
    return _cachedLocale;
  }

  /// Active Flutter [Locale] for `GetMaterialApp.locale`.
  static Locale get flutterLocale => locale.flutterLocale;

  /// Active [VibeStrings] table for non-[BuildContext] callers (controllers,
  /// services, toasts, formatters).
  static VibeStrings get current => stringsFor(locale);

  /// Reads the latest saved `kCommConfKeyLang` from Rust `LocalConfig` and the
  /// OS locale, updating this Isolate's cached [VibeLocale].
  ///
  /// Safe to call in unit tests where native FFI is not initialized: when FFI
  /// throws, falls back deterministically to [VibeLocale.zhCn] (unless
  /// [setTestLocale] is active) so existing test suites never depend on the
  /// host CI machine's OS locale.
  static VibeLocale refreshFromConfig() {
    final override = _testLocaleOverride;
    if (override != null) {
      _cachedLocale = override;
      _initializedFromConfig = true;
      return override;
    }
    try {
      final saved = bind.mainGetLocalOption(key: kCommConfKeyLang);
      final sysTag = _readSystemLocaleTag();
      _cachedLocale = resolveVibeLocale(
        savedLang: saved,
        systemLocaleTag: sysTag,
      );
      _initializedFromConfig = true;
    } catch (_) {
      // Native FFI not initialized (e.g. headless widget/unit tests).
      _cachedLocale = VibeLocale.zhCn;
      _initializedFromConfig = false;
    }
    return _cachedLocale;
  }

  static String _readSystemLocaleTag() {
    try {
      final bindingLocale =
          WidgetsBinding.instance.platformDispatcher.locale.toLanguageTag();
      if (bindingLocale.trim().isNotEmpty) {
        return bindingLocale;
      }
    } catch (_) {}
    try {
      return localeName;
    } catch (_) {
      return '';
    }
  }

  /// Returns the nearest [VibeStrings] from [VibeL10nScope] (reactive on
  /// rebuild), falling back to [VibeL10n.current] when widgets are mounted
  /// standalone in tests without a scope ancestor.
  static VibeStrings of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<VibeL10nScope>();
    if (scope != null) {
      return scope.strings;
    }
    return current;
  }

  /// Overrides active locale for deterministic unit & widget tests.
  /// Always reset with `setTestLocale(null)` in `tearDown`.
  @visibleForTesting
  static void setTestLocale(VibeLocale? locale) {
    _testLocaleOverride = locale;
    if (locale != null) {
      _cachedLocale = locale;
      _initializedFromConfig = true;
    } else {
      _cachedLocale = VibeLocale.zhCn;
      _initializedFromConfig = false;
    }
  }
}

/// InheritedWidget placed directly under [RefreshWrapper] so every descendant
/// reading `context.vibeL10n` rebuilds immediately when locale changes.
class VibeL10nScope extends InheritedWidget {
  VibeL10nScope({
    super.key,
    required this.locale,
    VibeStrings? strings,
    required super.child,
  }) : strings = strings ?? VibeL10n.stringsFor(locale);

  final VibeLocale locale;
  final VibeStrings strings;

  static VibeLocale localeOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<VibeL10nScope>();
    return scope?.locale ?? VibeL10n.locale;
  }

  @override
  bool updateShouldNotify(VibeL10nScope oldWidget) =>
      locale != oldWidget.locale;
}

extension VibeL10nBuildContext on BuildContext {
  VibeStrings get vibeL10n => VibeL10n.of(this);
  VibeLocale get vibeLocale => VibeL10nScope.localeOf(this);
}

/// Synchronizes macOS native `NSApp.mainMenu` item titles with the active
/// VibeRemote language via the existing `viberemote/host` MethodChannel.
Future<void> syncMacOSMenuBarLanguage([VibeLocale? target]) async {
  if (!isMacOS || isWeb) return;
  if (desktopType != null && desktopType != DesktopType.main) return;
  final resolved = target ?? VibeL10n.locale;
  try {
    await RdPlatformChannel.instance.updateMenuBarLanguage(resolved.configCode);
  } catch (_) {
    // Best-effort: ignore in headless tests or detached sub-windows.
  }
}

/// Canonical single-entry language switch invoked by both `VibeLocalSettingsPanel`
/// and upstream `DesktopSettingPage`.
Future<void> applyVibeLanguageChange(String lang) async {
  await bind.mainSetLocalOption(key: kCommConfKeyLang, value: lang);
  final resolved = VibeL10n.refreshFromConfig();
  if (isMacOS) {
    unawaited(syncMacOSMenuBarLanguage(resolved));
  }
  if (isWeb || !isDesktop) {
    reloadCurrentWindow();
    if (!isWeb) {
      bind.mainChangeLanguage(lang: lang);
    }
  } else {
    reloadAllWindows();
    bind.mainChangeLanguage(lang: lang);
  }
}

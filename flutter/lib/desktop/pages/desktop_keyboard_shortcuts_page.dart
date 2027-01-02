// flutter/lib/desktop/pages/desktop_keyboard_shortcuts_page.dart
//
// Desktop shell for the Keyboard Shortcuts configuration page. Users land
// here from the General settings tab. The page exposes:
//   * A top-level enable/disable toggle (mirrors the General-tab toggle —
//     same JSON key, same semantics).
//   * A grouped, scrollable list of actions, each with a current binding and
//     edit / clear icons.
//   * An AppBar "Reset to defaults" action with a confirmation dialog.
//
// All edits write back to LocalConfig under [kShortcutLocalConfigKey] in the
// canonical {enabled, bindings:[{action,mods,key}]} shape that the Rust and
// Web matchers consume.
//
// The body — group definitions, JSON I/O, conflict-replace flow,
// recording-dialog round-trip — lives in
// `common/widgets/keyboard_shortcuts/page_body.dart` and is shared with the
// mobile shell at `mobile/pages/mobile_keyboard_shortcuts_page.dart`.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../common/vibe_display_utils.dart' show kVibeDisplayTabBarHeight;
import '../../common/vibe_glass/vibe_glass_theme.dart';
import '../../common/vibe_glass/vibe_glass_widgets.dart';
import '../../common/vibe_l10n/vibe_l10n.dart';
import '../../common/widgets/keyboard_shortcuts/page_body.dart';
import '../../utils/platform_channel.dart';

class DesktopKeyboardShortcutsPage extends StatefulWidget {
  const DesktopKeyboardShortcutsPage({Key? key}) : super(key: key);

  @override
  State<DesktopKeyboardShortcutsPage> createState() =>
      _DesktopKeyboardShortcutsPageState();
}

class _DesktopKeyboardShortcutsPageState
    extends State<DesktopKeyboardShortcutsPage> {
  final GlobalKey<KeyboardShortcutsPageBodyState> _bodyKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (isMacOS && desktopType == DesktopType.remote) {
      unawaited(RdPlatformChannel.instance.setMacOSTitleBarMetrics(
        height: 52.0,
        leftInset: 16.0,
      ));
    }
  }

  @override
  void dispose() {
    if (isMacOS && desktopType == DesktopType.remote) {
      unawaited(RdPlatformChannel.instance.setMacOSTitleBarMetrics(
        height: kVibeDisplayTabBarHeight,
        leftInset: 14.0,
      ));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (isMacOS) {
      final glass = VibeGlassTheme.of(context);
      return Scaffold(
        backgroundColor: glass.windowBg,
        body: VibeAuroraBackdrop(
          child: Column(
            children: [
              Container(
                height: 52,
                padding: const EdgeInsets.only(left: 88, right: 16),
                decoration: BoxDecoration(
                  color: glass.isDark
                      ? const Color.fromRGBO(22, 31, 51, 0.82)
                      : const Color.fromRGBO(255, 255, 255, 0.78),
                  border: Border(
                    bottom: BorderSide(color: glass.divider, width: 1),
                  ),
                ),
                child: Row(
                  children: [
                    VibeGlassCapsule(
                      label: context.vibeL10n.commonBack,
                      icon: Icons.arrow_back_rounded,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 11, vertical: 6),
                      fontSize: 12,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      translate('Keyboard shortcuts'),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: glass.textPrimary,
                      ),
                    ),
                    const Spacer(),
                    VibeGlassCapsule(
                      label: translate('Reset to defaults'),
                      icon: Icons.restore_rounded,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 11, vertical: 6),
                      fontSize: 12,
                      onPressed: () =>
                          _bodyKey.currentState?.resetToDefaultsWithConfirm(),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: VibeGlassCard(
                    borderRadius: glass.panelRadius,
                    child: KeyboardShortcutsPageBody(
                      key: _bodyKey,
                      compact: true,
                      showMasterToggles: false,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final foregroundColor =
        AppBarTheme.of(context).titleTextStyle?.color ?? Colors.white;
    return Scaffold(
      appBar: AppBar(
        title: Text(translate('Keyboard shortcuts')),
        actions: [
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: foregroundColor),
            onPressed: () =>
                _bodyKey.currentState?.resetToDefaultsWithConfirm(),
            icon: const Icon(Icons.restore),
            label: Text(translate('Reset to defaults')),
          ).marginOnly(right: 12),
        ],
      ),
      body: KeyboardShortcutsPageBody(
        key: _bodyKey,
        compact: true,
        // Desktop's General settings tab already exposes the Enable +
        // Pass-through checkboxes (it's the only entry point to this page),
        // so we hide the duplicates here. Mobile shells keep the default
        // (true) because their entry tile doesn't carry the toggles.
        showMasterToggles: false,
      ),
    );
  }
}

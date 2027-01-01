import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_direct_ime_controller.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_quick_shortcut_strip.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_virtual_mac_keyboard.dart';

/// Active tab of [VibeIosKeyboardDock].
enum VibeIosKeyboardDockTab {
  ime(kVibeIosKeyboardTabIme),
  virtual(kVibeIosKeyboardTabVirtual);

  const VibeIosKeyboardDockTab(this.wireValue);

  final String wireValue;

  static VibeIosKeyboardDockTab parse(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    if (normalized == kVibeIosKeyboardTabVirtual) {
      return VibeIosKeyboardDockTab.virtual;
    }
    return VibeIosKeyboardDockTab.ime;
  }
}

/// Computes exact bottom occlusion height (logical px) occupied by the open
/// [VibeIosKeyboardDock] (including system IME inset or virtual Mac board and
/// optional quick shortcut strip) for `computeVibeIosSoftKeyboardCanvasShift`.
double computeVibeIosKeyboardDockOcclusionHeight({
  required bool isOpen,
  required VibeIosKeyboardDockTab activeTab,
  required bool showShortcutStrip,
  required double systemKeyboardInsetBottom,
  required Size viewportSize,
  required EdgeInsets viewPadding,
}) {
  if (!isOpen) return 0.0;
  final headerAndStrip = VibeIosKeyboardDock.kHeaderHeight +
      (showShortcutStrip ? VibeIosQuickShortcutStrip.kInteractiveHeight : 0.0);

  if (activeTab == VibeIosKeyboardDockTab.virtual) {
    return headerAndStrip +
        VibeIosVirtualMacKeyboard.computeBoardHeight(
          viewportSize: viewportSize,
          viewPadding: viewPadding,
        );
  }

  final safeInset = systemKeyboardInsetBottom > 0
      ? systemKeyboardInsetBottom
      : viewPadding.bottom;
  return headerAndStrip + safeInset;
}

/// Unified darkroom dual-mode keyboard dock (`P10` & `P11`):
/// - `44pt` dark header (`#1A1D24`, border `#2B303C`): `输入法` | `电脑键盘` | `×`
/// - Optional quick-shortcut pill strip directly below header (non-focus-stealing)
/// - Tab 1 (`ime`): zero-footprint [VibeIosDirectImeHost] driving iOS IMEs directly
/// - Tab 2 (`virtual`): 2-page swipeable [VibeIosVirtualMacKeyboard]
///
/// Zero `BackdropFilter`, zero `VibeGlassCard`, 100% `VibeL10n` bilingual.
class VibeIosKeyboardDock extends StatelessWidget {
  const VibeIosKeyboardDock({
    super.key,
    required this.activeTab,
    required this.onSelectTab,
    required this.onClose,
    required this.imeController,
    required this.imeFocusNode,
    required this.virtualController,
    required this.onVirtualSendKey,
    required this.onVirtualSendString,
    required this.showShortcutStrip,
    required this.quickActions,
    required this.shortcutStripPinned,
    required this.onTriggerQuickAction,
    required this.onTapManageShortcuts,
    required this.onTogglePinShortcuts,
    this.systemKeyboardInsetBottom = 0.0,
    this.repeatInitialDelay = kVibeIosVirtualKeyRepeatInitialDelay,
    this.repeatInterval = kVibeIosVirtualKeyRepeatInterval,
  });

  final VibeIosKeyboardDockTab activeTab;
  final ValueChanged<VibeIosKeyboardDockTab> onSelectTab;
  final VoidCallback onClose;
  final VibeIosDirectImeController imeController;
  final FocusNode imeFocusNode;
  final VibeIosVirtualMacKeyboardController virtualController;
  final VibeIosVirtualSendKey onVirtualSendKey;
  final VibeIosVirtualSendString onVirtualSendString;
  final bool showShortcutStrip;
  final List<VibeIosQuickAction> quickActions;
  final bool shortcutStripPinned;
  final ValueChanged<VibeIosQuickAction> onTriggerQuickAction;
  final VoidCallback onTapManageShortcuts;
  final VoidCallback onTogglePinShortcuts;
  final double systemKeyboardInsetBottom;
  final Duration repeatInitialDelay;
  final Duration repeatInterval;

  static const double kHeaderHeight = 44.0;
  static const Color kHeaderBg = Color(0xFF1A1D24);
  static const Color kHeaderBorder = Color.fromRGBO(255, 255, 255, 0.10);
  static const Color kCloseCircleBg = Color(0xFF262934);
  static const Color kAccent = Color(0xFFFFFFFF);
  static const Color kTextPrimary = Color(0xFFF3F5F9);
  static const Color kTextSecondary = Color(0xFF9CA3AF);

  static const Key dockKey = Key('vibe_ios_keyboard_dock');
  static const Key imeTabKey = Key('vibe_ios_kb_tab_ime');
  static const Key virtualTabKey = Key('vibe_ios_kb_tab_virtual');
  static const Key closeButtonKey = Key('vibe_ios_kb_close');

  @override
  Widget build(BuildContext context) {
    final l10n = VibeL10n.of(context);
    final viewPadding = MediaQuery.paddingOf(context);

    return Column(
      key: dockKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 44pt darkroom header: IME | Mac Keyboard | Close
        Focus(
          canRequestFocus: false,
          descendantsAreFocusable: false,
          child: SizedBox(
            height: kHeaderHeight,
            width: double.infinity,
            child: DecoratedBox(
              decoration: const BoxDecoration(color: kHeaderBg),
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: const BoxDecoration(
                  border: Border(
                    top: BorderSide(color: kHeaderBorder, width: 0.5),
                    bottom: BorderSide(color: kHeaderBorder, width: 0.5),
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.only(
                    left: viewPadding.left,
                    right: viewPadding.right + 4,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _DockTabButton(
                          key: imeTabKey,
                          label: l10n.iosKbTabIme,
                          selected: activeTab == VibeIosKeyboardDockTab.ime,
                          onTap: () => onSelectTab(VibeIosKeyboardDockTab.ime),
                        ),
                      ),
                      Expanded(
                        child: _DockTabButton(
                          key: virtualTabKey,
                          label: l10n.iosKbTabVirtual,
                          selected: activeTab == VibeIosKeyboardDockTab.virtual,
                          onTap: () =>
                              onSelectTab(VibeIosKeyboardDockTab.virtual),
                        ),
                      ),
                      Tooltip(
                        message: l10n.iosKbCloseTooltip,
                        child: Semantics(
                          button: true,
                          label: l10n.iosKbCloseTooltip,
                          child: GestureDetector(
                            key: closeButtonKey,
                            behavior: HitTestBehavior.opaque,
                            onTap: onClose,
                            child: SizedBox(
                              width: 44,
                              height: 44,
                              child: Center(
                                child: Container(
                                  width: 26,
                                  height: 26,
                                  decoration: const BoxDecoration(
                                    color: kCloseCircleBg,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.close_rounded,
                                    size: 16,
                                    color: kTextPrimary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        // Optional quick-shortcut strip inside dock
        if (showShortcutStrip)
          VibeIosQuickShortcutStrip(
            mode: VibeIosQuickShortcutStripMode.inKeyboard,
            actions: quickActions,
            isPinned: shortcutStripPinned,
            onTriggerAction: onTriggerQuickAction,
            onTapManage: onTapManageShortcuts,
            onTogglePin: onTogglePinShortcuts,
          ),
        // Active input body
        if (activeTab == VibeIosKeyboardDockTab.ime) ...[
          SizedBox(
            height: 0,
            child: OverflowBox(
              maxWidth: 1,
              maxHeight: 1,
              child: VibeIosDirectImeHost(
                controller: imeController,
                focusNode: imeFocusNode,
              ),
            ),
          ),
          if (systemKeyboardInsetBottom <= 0 && viewPadding.bottom > 0)
            Container(
              width: double.infinity,
              height: viewPadding.bottom,
              color: VibeIosQuickShortcutStrip.kStripBgSolid,
            ),
        ] else
          VibeIosVirtualMacKeyboard(
            controller: virtualController,
            onSendKey: onVirtualSendKey,
            onSendString: onVirtualSendString,
            repeatInitialDelay: repeatInitialDelay,
            repeatInterval: repeatInterval,
          ),
      ],
    );
  }
}

class _DockTabButton extends StatelessWidget {
  const _DockTabButton({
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
    return Focus(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            height: VibeIosKeyboardDock.kHeaderHeight,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected
                          ? VibeIosKeyboardDock.kAccent
                          : VibeIosKeyboardDock.kTextSecondary,
                    ),
                  ),
                ),
                if (selected)
                  Positioned(
                    bottom: 0,
                    child: Container(
                      width: 36,
                      height: 2,
                      decoration: BoxDecoration(
                        color: VibeIosKeyboardDock.kAccent,
                        borderRadius: BorderRadius.circular(999),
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

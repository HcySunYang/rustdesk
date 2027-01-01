import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';

/// Display mode of [VibeIosQuickShortcutStrip] (`P13a` & `P13b`).
enum VibeIosQuickShortcutStripMode {
  /// Embedded inside [VibeIosKeyboardDock] directly below the 44pt header.
  inKeyboard,

  /// Pinned directly above the fixed 4-slot bottom action bar in the main
  /// remote viewport (lifting floating mouse buttons by `42pt`).
  pinned,
}

/// Horizontally scrollable configurable quick-shortcut pill strip (`P13a`/`P13b`).
///
/// Key invariants:
/// - Every button (`action` pills, manage `✎`, pin `📌`) is wrapped in
///   `Focus(canRequestFocus: false, descendantsAreFocusable: false)` so tapping
///   while the system IME (`输入法`) is open NEVER steals focus or dismisses the
///   keyboard.
/// - Interactive hit boxes are `>= 44×44pt` while visual chrome remains sleek
///   (`38pt` in-keyboard / `40pt` pinned) in locked darkroom colors.
/// - Zero `BackdropFilter`, zero `VibeGlassCard`, 100% `VibeL10n` bilingual.
class VibeIosQuickShortcutStrip extends StatelessWidget {
  const VibeIosQuickShortcutStrip({
    super.key,
    required this.mode,
    required this.actions,
    required this.isPinned,
    required this.onTriggerAction,
    required this.onTapManage,
    required this.onTogglePin,
  });

  final VibeIosQuickShortcutStripMode mode;
  final List<VibeIosQuickAction> actions;
  final bool isPinned;
  final ValueChanged<VibeIosQuickAction> onTriggerAction;
  final VoidCallback onTapManage;
  final VoidCallback onTogglePin;

  static const Color kStripBgSolid = Color(0xFF14161D);
  static const Color kStripBgPinned = Color.fromRGBO(20, 22, 29, 0.94);
  static const Color kStripBorder = Color.fromRGBO(255, 255, 255, 0.10);
  static const Color kPillBg = Color(0xFF232630);
  static const Color kPillBorder = Color.fromRGBO(255, 255, 255, 0.12);
  static const Color kAccent = Color(0xFFFFFFFF);
  static const Color kTextPrimary = Color(0xFFF3F5F9);
  static const Color kTextSecondary = Color(0xFF9CA3AF);

  /// Visual strip height matching Figma `P13a` (`38pt`) and `P13b` (`40pt`).
  static const double kInKeyboardVisualHeight = 38.0;
  static const double kPinnedVisualHeight = 40.0;

  /// Interactive layout height guaranteeing every touch target is `>= 44pt`.
  static const double kInteractiveHeight = 44.0;

  /// Floating mouse overlay bottom extra offset when pinned strip is visible.
  static const double kPinnedFloatingMouseOffset = 42.0;

  static const Key stripKey = Key('vibe_ios_quick_shortcut_strip');
  static const Key manageButtonKey = Key('vibe_ios_qss_manage');
  static const Key pinButtonKey = Key('vibe_ios_qss_pin');

  static Key actionPillKey(String id) => Key('vibe_ios_qss_action_$id');

  @override
  Widget build(BuildContext context) {
    final l10n = VibeL10n.of(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final enabledActions =
        actions.where((a) => a.enabled).toList(growable: false);
    final isPinnedMode = mode == VibeIosQuickShortcutStripMode.pinned;
    final visualHeight =
        isPinnedMode ? kPinnedVisualHeight : kInKeyboardVisualHeight;
    final bgColor = isPinnedMode ? kStripBgPinned : kStripBgSolid;

    return Focus(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: SizedBox(
        key: stripKey,
        width: double.infinity,
        height: kInteractiveHeight,
        child: Stack(
          alignment: Alignment.center,
          children: [
            // Visual darkroom chrome (`38pt` in-keyboard / `40pt` pinned)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: isPinnedMode ? visualHeight : kInteractiveHeight,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: bgColor,
                  border: Border(
                    top: isPinnedMode
                        ? const BorderSide(color: kStripBorder, width: 0.5)
                        : BorderSide.none,
                    bottom: const BorderSide(color: kStripBorder, width: 0.5),
                  ),
                ),
              ),
            ),
            // Full 44pt interactive row
            Padding(
              padding: EdgeInsets.only(
                left: viewPadding.left + 8,
                right: viewPadding.right + 4,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: enabledActions.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 6),
                      itemBuilder: (context, index) {
                        final action = enabledActions[index];
                        return _QuickActionPillButton(
                          key: actionPillKey(action.id),
                          action: action,
                          onTap: () => onTriggerAction(action),
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 4),
                  Container(
                    width: 0.75,
                    height: 20,
                    color: kStripBorder,
                  ),
                  _StripIconButton(
                    key: manageButtonKey,
                    tooltip: l10n.iosShortcutManageTooltip,
                    icon: Icons.edit_outlined,
                    active: false,
                    onTap: onTapManage,
                  ),
                  _StripIconButton(
                    key: pinButtonKey,
                    tooltip: isPinned
                        ? l10n.iosShortcutUnpinTooltip
                        : l10n.iosShortcutPinTooltip,
                    icon: isPinned
                        ? Icons.push_pin_rounded
                        : Icons.push_pin_outlined,
                    active: isPinned,
                    onTap: onTogglePin,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickActionPillButton extends StatelessWidget {
  const _QuickActionPillButton({
    super.key,
    required this.action,
    required this.onTap,
  });

  final VibeIosQuickAction action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final sub = action.subLabel;
    final showSub = sub.isNotEmpty && sub != action.label;
    return Focus(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: Semantics(
        button: true,
        label: showSub ? '${action.label} $sub' : action.label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: 44,
              minHeight: VibeIosQuickShortcutStrip.kInteractiveHeight,
            ),
            child: Center(
              child: Container(
                height: 28,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: VibeIosQuickShortcutStrip.kPillBg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: VibeIosQuickShortcutStrip.kPillBorder,
                    width: 0.6,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      action.label,
                      maxLines: 1,
                      softWrap: false,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: VibeIosQuickShortcutStrip.kTextPrimary,
                      ),
                    ),
                    if (showSub) ...[
                      const SizedBox(width: 4),
                      Text(
                        sub,
                        maxLines: 1,
                        softWrap: false,
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: VibeIosQuickShortcutStrip.kTextSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StripIconButton extends StatelessWidget {
  const _StripIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          selected: active,
          label: tooltip,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: SizedBox(
              width: 44,
              height: VibeIosQuickShortcutStrip.kInteractiveHeight,
              child: Center(
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: active
                        ? const Color.fromRGBO(255, 255, 255, 0.18)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    border: active
                        ? Border.all(
                            color: VibeIosQuickShortcutStrip.kAccent,
                            width: 0.75,
                          )
                        : null,
                  ),
                  child: Icon(
                    icon,
                    size: 16,
                    color: active
                        ? VibeIosQuickShortcutStrip.kAccent
                        : VibeIosQuickShortcutStrip.kTextSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

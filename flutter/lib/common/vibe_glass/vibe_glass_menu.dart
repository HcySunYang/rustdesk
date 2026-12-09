import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';

/// Toggle indicator styles supported by [VibeGlassMenuToggleItem], matching
/// Figma `L03` Panel 02 (`2B` switch pill and `2C` rounded check badge).
enum VibeGlassMenuToggleStyle {
  switchPill,
  checkmark,
}

/// Base entry for unified macOS VibeGlass context and dropdown menus (`L03`).
sealed class VibeGlassMenuEntry {
  const VibeGlassMenuEntry();
}

/// Standard interactive row in [VibeGlassMenuPanel].
class VibeGlassMenuItem extends VibeGlassMenuEntry {
  const VibeGlassMenuItem({
    required this.label,
    this.icon,
    this.onTap,
    this.danger = false,
    this.accent = false,
    this.enabled = true,
    this.shortcut,
    this.trailingLabel,
    this.dismissOnTap = true,
  });

  final String label;
  final IconData? icon;
  final FutureOr<void> Function()? onTap;
  final bool danger;
  final bool accent;
  final bool enabled;
  final String? shortcut;
  final String? trailingLabel;
  final bool dismissOnTap;
}

/// Toggleable row in [VibeGlassMenuPanel] replacing legacy `SwitchType.scheckbox`.
class VibeGlassMenuToggleItem extends VibeGlassMenuEntry {
  const VibeGlassMenuToggleItem({
    required this.label,
    required this.value,
    required this.onChanged,
    this.icon,
    this.enabled = true,
    this.style = VibeGlassMenuToggleStyle.checkmark,
    this.dismissOnTap = true,
    this.accentWhenOn = true,
  });

  final String label;
  final bool value;
  final FutureOr<void> Function(bool nextValue) onChanged;
  final IconData? icon;
  final bool enabled;
  final VibeGlassMenuToggleStyle style;
  final bool dismissOnTap;
  final bool accentWhenOn;
}

/// Hairline separator in [VibeGlassMenuPanel].
class VibeGlassMenuDivider extends VibeGlassMenuEntry {
  const VibeGlassMenuDivider();
}

/// Unified translucent Liquid Glass context/dropdown menu panel (`L03` Panel 02).
///
/// Uses zero per-frame [BackdropFilter] so opening menus over 60fps remote
/// desktop or terminal canvases never causes frame drops.
class VibeGlassMenuPanel extends StatelessWidget {
  const VibeGlassMenuPanel({
    super.key,
    required this.entries,
    this.onDismiss,
    this.minWidth = 216,
    this.maxWidth = 328,
  });

  final List<VibeGlassMenuEntry> entries;
  final VoidCallback? onDismiss;
  final double minWidth;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final isDark = glass.isDark;
    final bgColor = isDark
        ? const Color.fromRGBO(28, 38, 60, 0.94)
        : const Color.fromRGBO(255, 255, 255, 0.95);
    final outerBorder = isDark
        ? const Color.fromRGBO(255, 255, 255, 0.18)
        : const Color.fromRGBO(15, 23, 42, 0.10);
    final innerRim = isDark
        ? const Color.fromRGBO(255, 255, 255, 0.08)
        : const Color.fromRGBO(255, 255, 255, 0.85);

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: minWidth,
          maxWidth: maxWidth,
        ),
        child: IntrinsicWidth(
          child: Container(
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: outerBorder, width: 1),
              boxShadow: [
                BoxShadow(
                  color: isDark
                      ? const Color.fromRGBO(2, 6, 23, 0.60)
                      : const Color.fromRGBO(15, 23, 42, 0.15),
                  blurRadius: 28,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: innerRim, width: 0.75),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.35, 1.0],
                  colors: isDark
                      ? const [
                          Color.fromRGBO(255, 255, 255, 0.06),
                          Color.fromRGBO(255, 255, 255, 0.0),
                          Color.fromRGBO(255, 255, 255, 0.0),
                        ]
                      : const [
                          Color.fromRGBO(255, 255, 255, 0.65),
                          Color.fromRGBO(255, 255, 255, 0.04),
                          Color.fromRGBO(255, 255, 255, 0.0),
                        ],
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < entries.length; i++) ...[
                      if (i > 0 &&
                          entries[i] is! VibeGlassMenuDivider &&
                          entries[i - 1] is! VibeGlassMenuDivider)
                        const SizedBox(height: 2),
                      _buildEntry(context, entries[i]),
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

  Widget _buildEntry(BuildContext context, VibeGlassMenuEntry entry) {
    final glass = VibeGlassTheme.of(context);
    return switch (entry) {
      VibeGlassMenuDivider() => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
          child: Container(
            height: 1,
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.10)
                : const Color.fromRGBO(15, 23, 42, 0.08),
          ),
        ),
      VibeGlassMenuItem() => _VibeGlassMenuItemRow(
          item: entry,
          onDismiss: onDismiss,
        ),
      VibeGlassMenuToggleItem() => _VibeGlassMenuToggleRow(
          item: entry,
          onDismiss: onDismiss,
        ),
    };
  }
}

class _VibeGlassMenuItemRow extends StatefulWidget {
  const _VibeGlassMenuItemRow({
    required this.item,
    this.onDismiss,
  });

  final VibeGlassMenuItem item;
  final VoidCallback? onDismiss;

  @override
  State<_VibeGlassMenuItemRow> createState() => _VibeGlassMenuItemRowState();
}

class _VibeGlassMenuItemRowState extends State<_VibeGlassMenuItemRow> {
  bool _hovered = false;

  void _handleTap() {
    final item = widget.item;
    if (!item.enabled) return;
    if (item.dismissOnTap) {
      widget.onDismiss?.call();
    }
    final res = item.onTap?.call();
    if (res is Future) {
      unawaited(res);
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final item = widget.item;
    final enabled = item.enabled;

    final Color bgColor;
    if (!enabled || !_hovered) {
      bgColor = Colors.transparent;
    } else if (item.danger) {
      bgColor = glass.coralSoft;
    } else {
      bgColor = glass.isDark
          ? const Color.fromRGBO(129, 140, 248, 0.18)
          : const Color.fromRGBO(99, 102, 241, 0.10);
    }

    final Color fgColor;
    if (!enabled) {
      fgColor = glass.textMuted.withAlpha(140);
    } else if (item.danger) {
      fgColor = glass.coral;
    } else if (_hovered) {
      fgColor = glass.brandOrbitStart;
    } else {
      fgColor = glass.textPrimary;
    }

    final Color iconColor;
    if (!enabled) {
      iconColor = glass.textMuted.withAlpha(130);
    } else if (item.danger) {
      iconColor = glass.coral;
    } else if (_hovered || item.accent) {
      iconColor = glass.brandOrbitStart;
    } else {
      iconColor = glass.textSecondary;
    }

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? _handleTap : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          constraints: const BoxConstraints(minHeight: 32),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.max,
            children: [
              if (item.icon != null) ...[
                Icon(item.icon, size: 15, color: iconColor),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: (_hovered || item.danger)
                        ? FontWeight.w500
                        : FontWeight.w400,
                    color: fgColor,
                    height: 1.25,
                  ),
                ),
              ),
              if (item.trailingLabel != null &&
                  item.trailingLabel!.isNotEmpty) ...[
                const SizedBox(width: 10),
                Text(
                  item.trailingLabel!,
                  maxLines: 1,
                  style: glass.monoStyle(
                    fontSize: 10,
                    color: glass.textMuted,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
              if (item.shortcut != null && item.shortcut!.isNotEmpty) ...[
                const SizedBox(width: 10),
                _VibeMenuKeycap(label: item.shortcut!),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _VibeGlassMenuToggleRow extends StatefulWidget {
  const _VibeGlassMenuToggleRow({
    required this.item,
    this.onDismiss,
  });

  final VibeGlassMenuToggleItem item;
  final VoidCallback? onDismiss;

  @override
  State<_VibeGlassMenuToggleRow> createState() =>
      _VibeGlassMenuToggleRowState();
}

class _VibeGlassMenuToggleRowState extends State<_VibeGlassMenuToggleRow> {
  late bool _value;
  bool _hovered = false;
  bool _updating = false;

  @override
  void initState() {
    super.initState();
    _value = widget.item.value;
  }

  @override
  void didUpdateWidget(covariant _VibeGlassMenuToggleRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.value != widget.item.value) {
      _value = widget.item.value;
    }
  }

  Future<void> _handleToggle() async {
    final item = widget.item;
    if (!item.enabled || _updating) return;
    final next = !_value;
    setState(() {
      _value = next;
      _updating = true;
    });
    if (item.dismissOnTap) {
      widget.onDismiss?.call();
    }
    try {
      await item.onChanged(next);
    } catch (_) {
      if (mounted) {
        setState(() => _value = !next);
      }
    } finally {
      if (mounted) {
        setState(() => _updating = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final item = widget.item;
    final enabled = item.enabled && !_updating;
    final bgColor = enabled && _hovered
        ? (glass.isDark
            ? const Color.fromRGBO(129, 140, 248, 0.18)
            : const Color.fromRGBO(99, 102, 241, 0.10))
        : Colors.transparent;
    final accentIcon = _hovered || (item.accentWhenOn && _value);

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => unawaited(_handleToggle()) : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          constraints: const BoxConstraints(minHeight: 32),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.max,
            children: [
              if (item.icon != null) ...[
                Icon(
                  item.icon,
                  size: 15,
                  color: !enabled
                      ? glass.textMuted.withAlpha(130)
                      : (accentIcon
                          ? glass.brandOrbitStart
                          : glass.textSecondary),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: _hovered ? FontWeight.w500 : FontWeight.w400,
                    color: !enabled
                        ? glass.textMuted.withAlpha(140)
                        : (_hovered ? glass.brandOrbitStart : glass.textPrimary),
                    height: 1.25,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              if (item.style == VibeGlassMenuToggleStyle.switchPill)
                _VibeMenuMiniSwitch(value: _value)
              else
                _VibeMenuCheckBadge(checked: _value),
            ],
          ),
        ),
      ),
    );
  }
}

class _VibeMenuKeycap extends StatelessWidget {
  const _VibeMenuKeycap({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.08)
            : const Color.fromRGBO(15, 23, 42, 0.05),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.12)
              : const Color.fromRGBO(15, 23, 42, 0.09),
          width: 0.75,
        ),
      ),
      child: Text(
        label,
        style: glass.monoStyle(
          fontSize: 9.5,
          color: glass.textMuted,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

class _VibeMenuMiniSwitch extends StatelessWidget {
  const _VibeMenuMiniSwitch({required this.value});

  final bool value;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      width: 28,
      height: 16,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        gradient: value ? glass.orbitGradient : null,
        color: value
            ? null
            : (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.14)
                : const Color.fromRGBO(15, 23, 42, 0.14)),
        borderRadius: BorderRadius.circular(999),
      ),
      child: AnimatedAlign(
        duration: const Duration(milliseconds: 140),
        alignment: value ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          width: 12,
          height: 12,
          decoration: const BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
          ),
        ),
      ),
    );
  }
}

class _VibeMenuCheckBadge extends StatelessWidget {
  const _VibeMenuCheckBadge({required this.checked});

  final bool checked;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: 16,
      height: 16,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: checked
            ? glass.brandOrbitStart
            : (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.06)
                : const Color.fromRGBO(15, 23, 42, 0.04)),
        borderRadius: BorderRadius.circular(5),
        border: checked
            ? null
            : Border.all(
                color: glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.24)
                    : const Color.fromRGBO(15, 23, 42, 0.20),
                width: 1,
              ),
      ),
      child: checked
          ? const Icon(Icons.check_rounded, size: 11.5, color: Colors.white)
          : null,
    );
  }
}

/// Shows a viewport-clamped, Esc/tap-outside dismissible VibeGlass context menu
/// anchored to [globalPosition].
Future<void> showVibeGlassContextMenu({
  required BuildContext context,
  required Offset globalPosition,
  required List<VibeGlassMenuEntry> entries,
  double minWidth = 216,
  double maxWidth = 328,
  bool alignRight = false,
}) {
  if (entries.isEmpty) return Future.value();
  return Navigator.of(context, rootNavigator: true).push<void>(
    _VibeGlassContextMenuRoute(
      globalPosition: globalPosition,
      entries: entries,
      minWidth: minWidth,
      maxWidth: maxWidth,
      alignRight: alignRight,
    ),
  );
}

class _VibeGlassContextMenuRoute extends PopupRoute<void> {
  _VibeGlassContextMenuRoute({
    required this.globalPosition,
    required this.entries,
    required this.minWidth,
    required this.maxWidth,
    required this.alignRight,
  });

  final Offset globalPosition;
  final List<VibeGlassMenuEntry> entries;
  final double minWidth;
  final double maxWidth;
  final bool alignRight;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 110);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 80);

  @override
  Widget buildModalBarrier() {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (event.buttons == kSecondaryMouseButton &&
            isActive &&
            navigator != null) {
          navigator!.pop();
        }
      },
      child: super.buildModalBarrier(),
    );
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final fade = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
    final scale = Tween<double>(begin: 0.96, end: 1.0).animate(fade);

    void dismiss() {
      if (isActive && navigator != null) {
        navigator!.pop();
      }
    }

    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              dismiss();
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: CustomSingleChildLayout(
            delegate: _VibeMenuPositionDelegate(
              anchor: globalPosition,
              alignRight: alignRight,
            ),
            child: FadeTransition(
              opacity: fade,
              child: ScaleTransition(
                scale: scale,
                alignment:
                    alignRight ? Alignment.topRight : Alignment.topLeft,
                child: VibeGlassMenuPanel(
                  entries: entries,
                  onDismiss: dismiss,
                  minWidth: minWidth,
                  maxWidth: maxWidth,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _VibeMenuPositionDelegate extends SingleChildLayoutDelegate {
  _VibeMenuPositionDelegate({
    required this.anchor,
    required this.alignRight,
  });

  final Offset anchor;
  final bool alignRight;

  static const double _edgePadding = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints.loose(
      Size(
        math.max(0, constraints.maxWidth - _edgePadding * 2),
        math.max(0, constraints.maxHeight - _edgePadding * 2),
      ),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    double dx = alignRight ? anchor.dx - childSize.width : anchor.dx;
    double dy = anchor.dy;

    final maxX = math.max(_edgePadding, size.width - childSize.width - _edgePadding);
    final maxY = math.max(_edgePadding, size.height - childSize.height - _edgePadding);

    if (dx > maxX) {
      dx = math.max(_edgePadding, anchor.dx - childSize.width);
    }
    if (dy > maxY) {
      dy = math.max(_edgePadding, anchor.dy - childSize.height);
    }

    return Offset(
      dx.clamp(_edgePadding, maxX),
      dy.clamp(_edgePadding, maxY),
    );
  }

  @override
  bool shouldRelayout(covariant _VibeMenuPositionDelegate oldDelegate) {
    return oldDelegate.anchor != anchor || oldDelegate.alignRight != alignRight;
  }
}

/// Floating Liquid Glass OSC52 terminal clipboard permission banner (`L03` Panel 03),
/// replacing upstream Material 2 `MaterialBanner` so dark terminal immersion and
/// row height are never disturbed.
class VibeGlassTerminalClipboardNotice extends StatelessWidget {
  const VibeGlassTerminalClipboardNotice({
    super.key,
    required this.message,
    required this.persistAllowed,
    required this.canClaimAction,
    required this.onPositive,
    required this.onNegative,
  });

  final String message;
  final bool persistAllowed;
  final bool canClaimAction;
  final VoidCallback onPositive;
  final VoidCallback onNegative;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final isDark = glass.isDark;
    final bgColor = isDark
        ? const Color.fromRGBO(28, 38, 60, 0.94)
        : const Color.fromRGBO(255, 255, 255, 0.95);
    final outerBorder = isDark
        ? const Color.fromRGBO(255, 255, 255, 0.18)
        : const Color.fromRGBO(15, 23, 42, 0.12);
    final innerRim = isDark
        ? const Color.fromRGBO(255, 255, 255, 0.09)
        : const Color.fromRGBO(255, 255, 255, 0.88);

    final title = persistAllowed
        ? l10n.termClipboardNoticeTitle
        : l10n.termClipboardSingleShotTitle;
    final positiveLabel =
        persistAllowed ? l10n.termClipboardAllow : l10n.termClipboardCopyOnce;
    final negativeLabel =
        persistAllowed ? l10n.termClipboardDecline : l10n.termClipboardDismiss;

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780),
        child: Container(
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: outerBorder, width: 1),
            boxShadow: [
              BoxShadow(
                color: isDark
                    ? const Color.fromRGBO(2, 6, 23, 0.72)
                    : const Color.fromRGBO(2, 6, 23, 0.30),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: innerRim, width: 0.75),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: glass.brandSoft,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(
                      Icons.content_paste_rounded,
                      size: 16,
                      color: glass.brandOrbitStart,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: glass.textPrimary,
                                  height: 1.25,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: glass.brandSoft,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                'OSC52',
                                style: glass.monoStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                  color: glass.brandOrbitStart,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (persistAllowed && message.trim().isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            message,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: glass.textSecondary,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  VibeGlassDialogButton(
                    label: negativeLabel,
                    variant: VibeGlassButtonVariant.secondary,
                    pill: true,
                    minHeight: 28,
                    horizontalPadding: 13,
                    onPressed: canClaimAction ? onNegative : null,
                  ),
                  const SizedBox(width: 7),
                  VibeGlassDialogButton(
                    label: positiveLabel,
                    variant: VibeGlassButtonVariant.primary,
                    pill: true,
                    minHeight: 28,
                    horizontalPadding: 14,
                    onPressed: canClaimAction ? onPositive : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

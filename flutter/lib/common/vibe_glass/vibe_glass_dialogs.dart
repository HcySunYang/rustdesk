import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';
import 'package:url_launcher/url_launcher.dart';

/// Four-tier VibeGlass dialog button variants matching Figma `L01` Panel 04.
enum VibeGlassButtonVariant {
  primary,
  secondary,
  danger,
  dangerSoft,
  ghost,
}

/// Semantic severity levels for `msgBox` matching Figma `L01` Panel 03.
enum VibeGlassMsgSeverity {
  info,
  success,
  warning,
  error,
}

/// Semantic tones for lightweight VibeGlass toast capsules (`L01` Panel 05).
enum VibeToastTone {
  neutral,
  success,
  warning,
  error,
}

/// Maps upstream RustDesk `msgBox` `type` strings onto VibeGlass severities.
VibeGlassMsgSeverity resolveVibeMsgSeverity(String type) {
  final lower = type.toLowerCase();
  if (lower.contains('error') || lower == 're-input-password') {
    return VibeGlassMsgSeverity.error;
  }
  if (lower.contains('insecure-connection') || lower.contains('warn')) {
    return VibeGlassMsgSeverity.warning;
  }
  if (lower.contains('success')) {
    return VibeGlassMsgSeverity.success;
  }
  return VibeGlassMsgSeverity.info;
}

/// Maps upstream `handleToast` `type` strings onto [VibeToastTone].
VibeToastTone resolveVibeToastTone(String type) {
  final lower = type.toLowerCase();
  if (lower.contains('error') || lower.contains('fail')) {
    return VibeToastTone.error;
  }
  if (lower.contains('warn')) {
    return VibeToastTone.warning;
  }
  if (lower.contains('success') || lower.contains('ok')) {
    return VibeToastTone.success;
  }
  return VibeToastTone.neutral;
}

/// Returns the unified 1px refractive outer border color for macOS subwindows
/// (`L04` Card 1C), replacing legacy opaque `#CCCCCC` / `#555555` borders.
Color vibeSubWindowBorderColor(BuildContext context) {
  final glass = VibeGlassTheme.of(context);
  return glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter;
}

/// Applies the unified Pure Liquid Glass V2.1 Material base theme across macOS
/// and iOS (Obsidian Crystal × Frosted Titanium, zero purple/blue defaults)
/// covering checkboxes, radios, switches, inputs, buttons, progress bars, and menus.
ThemeData applyVibeGlassMacOSTheme(ThemeData base, VibeGlassTheme glass) {
  final isDark = glass.isDark;
  final primary = glass.brandOrbitStart;
  final onPrimary = glass.primaryCtaFg;
  final secondary = glass.brandOrbitEnd;
  final surfaceBg = isDark
      ? const Color.fromRGBO(22, 25, 34, 0.96)
      : const Color.fromRGBO(255, 255, 255, 0.96);
  final inputFill = glass.surfaceInset;
  final inputBorderColor = isDark
      ? const Color.fromRGBO(255, 255, 255, 0.14)
      : const Color.fromRGBO(15, 23, 42, 0.10);
  final secondaryBtnBg = glass.secondaryBtnStart;
  final secondaryBtnBorder = glass.secondaryBtnBorder;
  final unselectedBorder = isDark
      ? const Color.fromRGBO(255, 255, 255, 0.28)
      : const Color.fromRGBO(126, 132, 146, 0.72);
  final hoverTint = isDark
      ? const Color.fromRGBO(255, 255, 255, 0.08)
      : const Color.fromRGBO(15, 23, 42, 0.05);
  final progressTrack = isDark
      ? const Color.fromRGBO(255, 255, 255, 0.10)
      : const Color.fromRGBO(15, 23, 42, 0.08);

  final colorScheme = isDark
      ? ColorScheme.dark(
          primary: primary,
          secondary: secondary,
          error: glass.coral,
          surface: surfaceBg,
          onPrimary: onPrimary,
          onSecondary: onPrimary,
          onError: Colors.white,
          onSurface: glass.textPrimary,
        )
      : ColorScheme.light(
          primary: primary,
          secondary: secondary,
          error: glass.coral,
          surface: surfaceBg,
          onPrimary: onPrimary,
          onSecondary: onPrimary,
          onError: Colors.white,
          onSurface: glass.textPrimary,
        );

  OutlineInputBorder makeInputBorder(Color color, {double width = 1.0}) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(glass.controlRadius),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  return base.copyWith(
    primaryColor: primary,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: glass.windowBg,
    hoverColor: hoverTint,
    dividerColor: glass.divider,
    hintColor: glass.textMuted,
    dialogTheme: DialogThemeData(
      backgroundColor: surfaceBg,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(glass.windowRadius),
        side: BorderSide(
          color: isDark ? glass.glassBorderInner : glass.glassBorderOuter,
          width: 1,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: inputFill,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      hintStyle: TextStyle(color: glass.textMuted, fontSize: 12.5),
      border: makeInputBorder(inputBorderColor),
      enabledBorder: makeInputBorder(inputBorderColor),
      focusedBorder: makeInputBorder(primary, width: 1.5),
      errorBorder: makeInputBorder(glass.coral),
      focusedErrorBorder: makeInputBorder(glass.coral, width: 1.5),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: primary,
      selectionColor: glass.brandSoft,
      selectionHandleColor: primary,
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: primary,
        foregroundColor: onPrimary,
        disabledBackgroundColor: primary.withAlpha(isDark ? 65 : 85),
        disabledForegroundColor: onPrimary.withAlpha(175),
        elevation: 0,
        shadowColor: Colors.transparent,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        minimumSize: const Size(0, 32),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: secondaryBtnBg,
        foregroundColor: glass.textPrimary,
        disabledForegroundColor: glass.textMuted,
        elevation: 0,
        side: BorderSide(color: secondaryBtnBorder, width: 1),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        minimumSize: const Size(0, 32),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: glass.textPrimary,
        disabledForegroundColor: glass.textMuted,
        splashFactory: NoSplash.splashFactory,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        minimumSize: const Size(0, 32),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      splashRadius: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(5),
      ),
      side: BorderSide(color: unselectedBorder, width: 1.3),
      fillColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) {
          return glass.divider;
        }
        if (states.contains(WidgetState.selected)) {
          return primary;
        }
        return isDark
            ? const Color.fromRGBO(255, 255, 255, 0.06)
            : const Color.fromRGBO(255, 255, 255, 0.94);
      }),
      checkColor: WidgetStatePropertyAll<Color>(onPrimary),
    ),
    radioTheme: RadioThemeData(
      splashRadius: 0,
      fillColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) {
          return glass.textMuted;
        }
        if (states.contains(WidgetState.selected)) {
          return primary;
        }
        return unselectedBorder;
      }),
    ),
    switchTheme: SwitchThemeData(
      splashRadius: 0,
      thumbColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.selected)) {
          return glass.switchOnThumb;
        }
        return Colors.white;
      }),
      trackColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) {
          return glass.divider;
        }
        if (states.contains(WidgetState.selected)) {
          return glass.switchOnTrackStart;
        }
        return glass.switchOffTrack;
      }),
      trackOutlineColor:
          const WidgetStatePropertyAll<Color>(Colors.transparent),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: primary,
      linearTrackColor: progressTrack,
      circularTrackColor: progressTrack,
      linearMinHeight: 4,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: surfaceBg,
      elevation: 10,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isDark ? glass.glassBorderInner : glass.glassBorderOuter,
          width: 1,
        ),
      ),
    ),
  );
}

/// High-fidelity translucent liquid-glass container without per-frame
/// [BackdropFilter] so overlays over 60fps remote video stay stutter-free.
class _VibeGlassSurfaceBox extends StatelessWidget {
  const _VibeGlassSurfaceBox({
    required this.child,
    this.borderRadius = 20,
    this.padding = const EdgeInsets.all(20),
  });

  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final isDark = glass.isDark;
    final baseFill = isDark
        ? const Color.fromRGBO(22, 25, 34, 0.95)
        : const Color.fromRGBO(255, 255, 255, 0.95);
    final outerBorder = isDark
        ? const Color.fromRGBO(255, 255, 255, 0.13)
        : const Color.fromRGBO(15, 23, 42, 0.08);
    final innerHighlight = isDark
        ? const Color.fromRGBO(255, 255, 255, 0.07)
        : const Color.fromRGBO(255, 255, 255, 0.88);
    final boxShadows = [
      BoxShadow(
        color: isDark
            ? const Color.fromRGBO(0, 0, 0, 0.56)
            : const Color.fromRGBO(15, 23, 42, 0.12),
        blurRadius: 28,
        offset: const Offset(0, 12),
      ),
    ];

    return Container(
      decoration: BoxDecoration(
        color: baseFill,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: outerBorder, width: 1),
        boxShadow: boxShadows,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(math.max(0, borderRadius - 1)),
          border: Border.all(color: innerHighlight, width: 0.75),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0.0, 0.40, 1.0],
            colors: isDark
                ? const [
                    Color.fromRGBO(255, 255, 255, 0.06),
                    Color.fromRGBO(255, 255, 255, 0.0),
                    Color.fromRGBO(255, 255, 255, 0.0),
                  ]
                : const [
                    Color.fromRGBO(255, 255, 255, 0.72),
                    Color.fromRGBO(255, 255, 255, 0.04),
                    Color.fromRGBO(255, 255, 255, 0.0),
                  ],
          ),
        ),
        child: Padding(
          padding: padding,
          child: child,
        ),
      ),
    );
  }
}

/// Unified 4-tier button matching Figma `L01` Panel 04.
class VibeGlassDialogButton extends StatefulWidget {
  const VibeGlassDialogButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.variant = VibeGlassButtonVariant.primary,
    this.icon,
    this.pill = false,
    this.mono = false,
    this.minHeight = 32,
    this.horizontalPadding,
    this.textStyle,
  });

  final String label;
  final VoidCallback? onPressed;
  final VibeGlassButtonVariant variant;
  final Widget? icon;
  final bool pill;
  final bool mono;
  final double minHeight;
  final double? horizontalPadding;
  final TextStyle? textStyle;

  @override
  State<VibeGlassDialogButton> createState() => _VibeGlassDialogButtonState();
}

class _VibeGlassDialogButtonState extends State<VibeGlassDialogButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final isDark = glass.isDark;
    final enabled = widget.onPressed != null;
    final radius = widget.pill ? glass.pillRadius : 10.0;
    final hPad = widget.horizontalPadding ?? (widget.pill ? 20.0 : 14.0);

    Gradient? gradient;
    Color? bgColor;
    Color? borderColor;
    Color fgColor;
    List<BoxShadow>? shadows;

    switch (widget.variant) {
      case VibeGlassButtonVariant.primary:
        if (enabled) {
          gradient = glass.primaryCtaGradient;
          borderColor = isDark
              ? const Color.fromRGBO(255, 255, 255, 0.30)
              : glass.primaryCtaTopHighlight;
          shadows = [
            BoxShadow(
              color: isDark
                  ? Color.fromRGBO(255, 255, 255, _hovered ? 0.14 : 0.08)
                  : Color.fromRGBO(17, 19, 24, _hovered ? 0.24 : 0.14),
              blurRadius: _hovered ? 12 : 8,
              offset: const Offset(0, 3),
            ),
          ];
          fgColor = glass.primaryCtaFg;
        } else {
          bgColor = glass.brandOrbitStart.withAlpha(isDark ? 65 : 85);
          fgColor = glass.primaryCtaFg.withAlpha(170);
        }
        break;
      case VibeGlassButtonVariant.secondary:
        if (enabled && !_hovered) {
          gradient = glass.secondaryBtnGradient;
        } else {
          final baseBg = glass.secondaryBtnStart;
          bgColor = enabled && _hovered
              ? Color.alphaBlend(
                  (isDark ? Colors.white : glass.textPrimary)
                      .withAlpha(isDark ? 16 : 10),
                  baseBg,
                )
              : baseBg;
        }
        borderColor = enabled && _hovered
            ? (isDark
                ? const Color.fromRGBO(255, 255, 255, 0.26)
                : const Color.fromRGBO(15, 23, 42, 0.18))
            : glass.secondaryBtnBorder;
        fgColor = enabled ? glass.textPrimary : glass.textMuted;
        break;
      case VibeGlassButtonVariant.danger:
        final dangerBase = glass.coral;
        bgColor = enabled
            ? (_hovered
                ? Color.alphaBlend(Colors.white.withAlpha(18), dangerBase)
                : dangerBase)
            : dangerBase.withAlpha(100);
        fgColor = enabled ? Colors.white : Colors.white.withAlpha(175);
        break;
      case VibeGlassButtonVariant.dangerSoft:
        bgColor = enabled && _hovered
            ? Color.alphaBlend(glass.coral.withAlpha(20), glass.coralSoft)
            : glass.coralSoft;
        borderColor = glass.coral.withAlpha(isDark ? 75 : 70);
        fgColor = enabled ? glass.coral : glass.coral.withAlpha(130);
        break;
      case VibeGlassButtonVariant.ghost:
        bgColor = enabled && _hovered
            ? (isDark
                ? const Color.fromRGBO(255, 255, 255, 0.09)
                : const Color.fromRGBO(15, 23, 42, 0.06))
            : (isDark
                ? const Color.fromRGBO(255, 255, 255, 0.04)
                : const Color.fromRGBO(15, 23, 42, 0.035));
        fgColor = enabled ? glass.textSecondary : glass.textMuted;
        break;
    }

    final defaultTextStyle = widget.mono
        ? glass.monoStyle(
            fontSize: 12,
            color: fgColor,
            fontWeight: FontWeight.w500,
          )
        : TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: fgColor,
            fontFeatures: const [FontFeature.tabularFigures()],
          );

    final Widget labelRow = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.icon != null) ...[
          IconTheme(
            data: IconThemeData(size: 15, color: fgColor),
            child: widget.icon!,
          ),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: Text(
            widget.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: widget.textStyle != null
                ? defaultTextStyle.merge(widget.textStyle)
                : defaultTextStyle,
          ),
        ),
      ],
    );

    final ButtonStyle transparentStyle = ButtonStyle(
      backgroundColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
      foregroundColor: WidgetStatePropertyAll<Color>(fgColor),
      overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
      shadowColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
      surfaceTintColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
      elevation: const WidgetStatePropertyAll<double>(0),
      minimumSize: WidgetStatePropertyAll<Size>(Size(0, widget.minHeight)),
      padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
        EdgeInsets.symmetric(horizontal: hPad, vertical: 6),
      ),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      splashFactory: NoSplash.splashFactory,
      shape: WidgetStatePropertyAll<OutlinedBorder>(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
      ),
      side: const WidgetStatePropertyAll<BorderSide>(BorderSide.none),
    );

    final Widget semanticButton = switch (widget.variant) {
      VibeGlassButtonVariant.primary || VibeGlassButtonVariant.danger =>
        ElevatedButton(
          onPressed: widget.onPressed,
          style: transparentStyle,
          child: labelRow,
        ),
      VibeGlassButtonVariant.secondary || VibeGlassButtonVariant.dangerSoft =>
        OutlinedButton(
          onPressed: widget.onPressed,
          style: transparentStyle,
          child: labelRow,
        ),
      VibeGlassButtonVariant.ghost => TextButton(
          onPressed: widget.onPressed,
          style: transparentStyle,
          child: labelRow,
        ),
    };

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: Listener(
        onPointerDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onPointerUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onPointerCancel:
            enabled ? (_) => setState(() => _pressed = false) : null,
        child: AnimatedScale(
          scale: _pressed ? 0.98 : 1.0,
          duration: const Duration(milliseconds: 80),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            decoration: BoxDecoration(
              gradient: gradient,
              color: gradient == null ? bgColor : null,
              borderRadius: BorderRadius.circular(radius),
              border: borderColor != null
                  ? Border.all(color: borderColor, width: 1)
                  : null,
              boxShadow: shadows,
            ),
            child: semanticButton,
          ),
        ),
      ),
    );
  }
}

/// Unified VibeGlass modal shell replacing upstream `CustomAlertDialog` on macOS.
///
/// Preserves upstream keyboard semantics (`Esc` -> [onCancel], `Enter` ->
/// [onSubmit] prior to `Tab`, `Tab` -> next focus) without per-frame blur.
class VibeGlassDialogShell extends StatefulWidget {
  const VibeGlassDialogShell({
    super.key,
    this.title,
    required this.content,
    this.actions,
    this.contentBoxConstraints = const BoxConstraints(maxWidth: 420),
    this.padding = const EdgeInsets.all(20),
    this.onSubmit,
    this.onCancel,
    this.scrollable = true,
  });

  final Widget? title;
  final Widget content;
  final List<Widget>? actions;
  final BoxConstraints contentBoxConstraints;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onSubmit;
  final VoidCallback? onCancel;
  final bool scrollable;

  @override
  State<VibeGlassDialogShell> createState() => _VibeGlassDialogShellState();
}

class _VibeGlassDialogShellState extends State<VibeGlassDialogShell> {
  late final FocusScopeNode _scopeNode;
  bool _tabTapped = false;

  @override
  void initState() {
    super.initState();
    _scopeNode = FocusScopeNode(debugLabel: 'VibeGlassDialogShell');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_scopeNode.hasFocus) {
        _scopeNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _scopeNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) {
        widget.onCancel?.call();
      }
      return KeyEventResult.handled;
    }
    final primaryContext = FocusManager.instance.primaryFocus?.context;
    final focusedInTextField = primaryContext != null &&
        (primaryContext.widget is EditableText ||
            primaryContext.findAncestorWidgetOfExactType<EditableText>() !=
                null);
    if ((!_tabTapped || focusedInTextField) &&
        widget.onSubmit != null &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter)) {
      if (event is KeyDownEvent) {
        widget.onSubmit?.call();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      if (event is KeyDownEvent) {
        _scopeNode.nextFocus();
        _tabTapped = true;
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final media = MediaQuery.maybeOf(context);
    final screenWidth = media?.size.width ?? 1024.0;
    final screenHeight = media?.size.height ?? 768.0;
    final keyboardInset = media?.viewInsets.bottom ?? 0.0;
    final safeVertical = (media?.padding.vertical ?? 0.0);
    final hMargin = screenWidth < 430.0 ? 16.0 : 24.0;
    final vMargin = screenWidth < 430.0 ? 16.0 : 24.0;

    final requestedMaxWidth = widget.contentBoxConstraints.maxWidth.isFinite
        ? widget.contentBoxConstraints.maxWidth + 40
        : 460.0;
    final availableWidth = math.max(240.0, screenWidth - hMargin * 2);
    final maxDialogWidth = math.min(requestedMaxWidth, availableWidth);
    final minDialogWidth = math.min(280.0, maxDialogWidth);
    final maxDialogHeight = math.max(
      200.0,
      screenHeight - keyboardInset - safeVertical - vMargin * 2,
    );

    final innerMaxWidth = math.max(200.0, maxDialogWidth - 40.0);
    final effectiveContentConstraints = BoxConstraints(
      minWidth: math.min(widget.contentBoxConstraints.minWidth, innerMaxWidth),
      maxWidth: math.min(
        widget.contentBoxConstraints.maxWidth.isFinite
            ? widget.contentBoxConstraints.maxWidth
            : innerMaxWidth,
        innerMaxWidth,
      ),
      minHeight: widget.contentBoxConstraints.minHeight,
      maxHeight: widget.contentBoxConstraints.maxHeight,
    );

    final Widget contentArea = ConstrainedBox(
      constraints: effectiveContentConstraints,
      child: DefaultTextStyle.merge(
        style: TextStyle(
          fontSize: 12.5,
          height: 1.5,
          color: glass.textSecondary,
        ),
        child: widget.content,
      ),
    );

    final hasActions = widget.actions != null && widget.actions!.isNotEmpty;

    return FocusScope(
      node: _scopeNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: AnimatedPadding(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.only(bottom: keyboardInset),
        child: Center(
          child: Padding(
            padding:
                EdgeInsets.symmetric(horizontal: hMargin, vertical: vMargin),
            child: Material(
              type: MaterialType.transparency,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: minDialogWidth,
                  maxWidth: maxDialogWidth,
                  maxHeight: maxDialogHeight,
                ),
                child: _VibeGlassSurfaceBox(
                  borderRadius: glass.windowRadius,
                  padding: widget.padding,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.title != null) ...[
                        DefaultTextStyle.merge(
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: glass.textPrimary,
                            height: 1.3,
                          ),
                          child: widget.title!,
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (widget.scrollable)
                        Flexible(
                          child: SingleChildScrollView(
                            child: contentArea,
                          ),
                        )
                      else
                        contentArea,
                      if (hasActions) ...[
                        const SizedBox(height: 16),
                        Wrap(
                          alignment: WrapAlignment.end,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          runSpacing: 8,
                          children: widget.actions!,
                        ),
                      ],
                    ],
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

/// Rotating orbit ring spinner with optional centered `V-Prism` brand badge.
class VibeOrbitSpinner extends StatefulWidget {
  const VibeOrbitSpinner({
    super.key,
    this.size = 48,
    this.strokeWidth = 2.8,
    this.showBrandCenter = true,
  });

  final double size;
  final double strokeWidth;
  final bool showBrandCenter;

  @override
  State<VibeOrbitSpinner> createState() => _VibeOrbitSpinnerState();
}

class _VibeOrbitSpinnerState extends State<VibeOrbitSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1150),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              return CustomPaint(
                size: Size.square(widget.size),
                painter: _VibeOrbitRingPainter(
                  progress: _controller.value,
                  startColor: glass.brandOrbitStart,
                  endColor: glass.isDark
                      ? const Color(0xFF9CA3AF)
                      : const Color(0xFF525866),
                  trackColor: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.12)
                      : const Color.fromRGBO(15, 23, 42, 0.10),
                  strokeWidth: widget.strokeWidth,
                ),
              );
            },
          ),
          if (widget.showBrandCenter)
            VibeBotBadge(
              size: widget.size * 0.50,
              mood: VibeBotMood.warp,
            ),
        ],
      ),
    );
  }
}

class _VibeOrbitRingPainter extends CustomPainter {
  const _VibeOrbitRingPainter({
    required this.progress,
    required this.startColor,
    required this.endColor,
    required this.trackColor,
    required this.strokeWidth,
  });

  final double progress;
  final Color startColor;
  final Color endColor;
  final Color trackColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth * 0.85;
    canvas.drawCircle(center, radius, trackPaint);

    final startAngle = progress * math.pi * 2 - math.pi / 2;
    const sweepAngle = math.pi * 0.65;

    final arcPaint = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: math.pi * 2,
        transform: GradientRotation(startAngle),
        colors: [
          startColor.withAlpha(0),
          startColor,
          endColor,
        ],
        stops: const [0.0, 0.22, 0.34],
      ).createShader(rect)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(rect, startAngle, sweepAngle, false, arcPaint);

    // Subtle leading star dot at the arc head.
    final tipAngle = startAngle + sweepAngle;
    final tipOffset = Offset(
      center.dx + radius * math.cos(tipAngle),
      center.dy + radius * math.sin(tipAngle),
    );
    canvas.drawCircle(
      tipOffset,
      strokeWidth * 0.82,
      Paint()..color = endColor,
    );
  }

  @override
  bool shouldRepaint(covariant _VibeOrbitRingPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.startColor != startColor ||
        oldDelegate.endColor != endColor ||
        oldDelegate.trackColor != trackColor;
  }
}

/// Indeterminate sleek orbit gradient progress bar for stage-2 waiting card.
class VibeOrbitLinearProgress extends StatefulWidget {
  const VibeOrbitLinearProgress({
    super.key,
    this.height = 4,
  });

  final double height;

  @override
  State<VibeOrbitLinearProgress> createState() =>
      _VibeOrbitLinearProgressState();
}

class _VibeOrbitLinearProgressState extends State<VibeOrbitLinearProgress>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1450),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final trackColor = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.10)
        : const Color.fromRGBO(15, 23, 42, 0.08);
    return LayoutBuilder(
      builder: (context, constraints) {
        final totalWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 260.0;
        final barWidth = totalWidth * 0.48;
        return ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: Container(
            height: widget.height,
            color: trackColor,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                final t = Curves.easeInOut.transform(_controller.value);
                final left = -barWidth + (totalWidth + barWidth) * t;
                return Stack(
                  children: [
                    Positioned(
                      left: left,
                      top: 0,
                      bottom: 0,
                      width: barWidth,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: glass.orbitGradient,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// Resolves the bilingual headline rendered by [VibeGlassReconnectCard] across
/// both macOS and iOS/iPadOS sessions.
String resolveVibeReconnectHeadline(
  VibeStrings l10n,
  VibeReconnectState state,
) {
  if (state.isConnecting) {
    if (state.pendingRelaySwitch) return l10n.reconnectRelayQueued;
    if (state.forceRelay) return l10n.reconnectConnectingRelay;
    if (state.triggerReason == 'wake') return l10n.reconnectWakeRecovering;
    if (state.triggerReason == 'network') {
      return l10n.reconnectNetworkRecovering;
    }
    return l10n.reconnectConnecting;
  }
  final secs = state.countdownSeconds > 0 ? state.countdownSeconds : 1;
  return l10n.reconnectCountdown(secs);
}

/// Shared visual frame for initial connection ([VibeGlassLoadingCard]) and
/// automatic reconnection ([VibeGlassReconnectCard]) so both states share a
/// single liquid-glass surface, V-Prism orbit spinner, typography, and pill
/// button hierarchy without per-frame [BackdropFilter].
class _VibeGlassConnectionCard extends StatelessWidget {
  const _VibeGlassConnectionCard({
    this.cardKey,
    required this.title,
    this.subtitle,
    this.actions = const <Widget>[],
  });

  final Key? cardKey;
  final String title;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final media = MediaQuery.maybeOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final rawWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : (media?.size.width ?? 1024.0);
        final rawHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : (media?.size.height ?? 800.0);
        final compactHeight = rawHeight <= 260.0;
        final outerPadding = compactHeight ? 8.0 : 16.0;
        final availableWidth =
            math.max(200.0, rawWidth - outerPadding * 2);
        final maxCardWidth = math.min(312.0, availableWidth);
        final minCardWidth = math.min(276.0, maxCardWidth);
        final spinnerSize = compactHeight ? 36.0 : 48.0;
        final cardPadding = compactHeight
            ? const EdgeInsets.fromLTRB(18, 14, 18, 14)
            : const EdgeInsets.fromLTRB(22, 20, 22, 18);
        final titleGap = compactHeight ? 8.0 : 12.0;
        final actionsGap = compactHeight ? 10.0 : 14.0;
        final trimmedSubtitle = subtitle?.trim() ?? '';

        final card = Padding(
          padding: EdgeInsets.all(outerPadding),
          child: Material(
            type: MaterialType.transparency,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: minCardWidth,
                maxWidth: maxCardWidth,
              ),
              child: _VibeGlassSurfaceBox(
                borderRadius: glass.windowRadius,
                padding: cardPadding,
                child: Column(
                  key: cardKey,
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    VibeOrbitSpinner(
                      size: spinnerSize,
                      showBrandCenter: true,
                    ),
                    SizedBox(height: titleGap),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: compactHeight ? 13.5 : 14.5,
                        fontWeight: FontWeight.w700,
                        color: glass.textPrimary,
                        height: 1.35,
                      ),
                    ),
                    if (trimmedSubtitle.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        trimmedSubtitle,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: glass.textSecondary,
                          height: 1.4,
                        ),
                      ),
                    ],
                    if (actions.isNotEmpty) ...[
                      SizedBox(height: actionsGap),
                      Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 6,
                        children: actions,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );

        return Center(
          child: constraints.maxHeight.isFinite
              ? SingleChildScrollView(
                  physics: const ClampingScrollPhysics(),
                  child: card,
                )
              : card,
        );
      },
    );
  }
}

/// Full-bleed blurred device cover backdrop layered behind [VibeGlassLoadingCard]
/// and [VibeGlassWaitingFrameCard] (`S08a` / `S08b` / `I08a`).
///
/// Uses [ImageFiltered] directly on the static device cover image rather than
/// per-frame canvas blur so 60fps remote video stays stutter-free.
class _VibeBlurredCoverBackdrop extends StatelessWidget {
  const _VibeBlurredCoverBackdrop({
    this.coverBytes,
    this.backgroundCover,
  });

  final Uint8List? coverBytes;
  final Widget? backgroundCover;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final Widget source = backgroundCover ??
        Image.memory(
          coverBytes!,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        );

    final scrim = glass.isDark
        ? const Color.fromRGBO(15, 17, 23, 0.48)
        : const Color.fromRGBO(246, 247, 251, 0.34);

    return Positioned.fill(
      key: VibeGlassLoadingCard.coverBackdropKey,
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Transform.scale(
              scale: 1.08,
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: source,
              ),
            ),
            ColoredBox(color: scrim),
          ],
        ),
      ),
    );
  }
}

/// Centered connecting / verifying glass card (`S08a` / `S08b` / `I08a`),
/// optionally layered over a blurred device cover image during initial connect.
class VibeGlassLoadingCard extends StatefulWidget {
  const VibeGlassLoadingCard({
    super.key,
    required this.title,
    this.subtitle,
    this.showCancel = true,
    this.cancelLabel,
    this.onCancel,
    this.coverBytes,
    this.coverBytesListenable,
    this.backgroundCover,
  });

  static const Key coverBackdropKey = ValueKey('vibe-loading-cover-backdrop');

  final String title;
  final String? subtitle;
  final bool showCancel;
  final String? cancelLabel;
  final VoidCallback? onCancel;

  /// Optional encoded device cover image bytes (JPEG/PNG/WebP) blurred behind
  /// the connecting card to eliminate blank-screen flash before first video frame.
  final Uint8List? coverBytes;

  /// Optional reactive cover bytes source so the connecting card can mount
  /// synchronously and reveal the cached blurred cover in-place once disk I/O
  /// finishes (eliminating any async overlay race with password/takeover/error dialogs).
  final ValueListenable<Uint8List?>? coverBytesListenable;

  /// Optional custom cover widget blurred behind the connecting card (takes
  /// precedence over [coverBytes] and [coverBytesListenable]).
  final Widget? backgroundCover;

  @override
  State<VibeGlassLoadingCard> createState() => _VibeGlassLoadingCardState();
}

class _VibeGlassLoadingCardState extends State<VibeGlassLoadingCard> {
  late final FocusScopeNode _scopeNode;

  @override
  void initState() {
    super.initState();
    _scopeNode = FocusScopeNode(debugLabel: 'VibeGlassLoadingCard');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_scopeNode.hasFocus) {
        _scopeNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _scopeNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.vibeL10n;
    final resolvedTitle =
        widget.title.trim().isEmpty ? l10n.dialogLoadingFallback : widget.title;

    final card = _VibeGlassConnectionCard(
      title: resolvedTitle,
      subtitle: widget.subtitle,
      actions: [
        if (widget.showCancel)
          VibeGlassDialogButton(
            label: widget.cancelLabel ?? l10n.commonCancel,
            variant: VibeGlassButtonVariant.secondary,
            pill: true,
            minHeight: 30,
            horizontalPadding: 20,
            onPressed: widget.onCancel,
          ),
      ],
    );

    Widget buildWithCover(Uint8List? liveBytes) {
      final effectiveBytes =
          (liveBytes != null && liveBytes.isNotEmpty) ? liveBytes : widget.coverBytes;
      final hasCover = widget.backgroundCover != null ||
          (effectiveBytes != null && effectiveBytes.isNotEmpty);
      return hasCover
          ? Stack(
              fit: StackFit.expand,
              children: [
                _VibeBlurredCoverBackdrop(
                  coverBytes: effectiveBytes,
                  backgroundCover: widget.backgroundCover,
                ),
                card,
              ],
            )
          : card;
    }

    return FocusScope(
      node: _scopeNode,
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          if (event is KeyDownEvent && widget.showCancel) {
            widget.onCancel?.call();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: widget.coverBytesListenable != null
          ? ValueListenableBuilder<Uint8List?>(
              valueListenable: widget.coverBytesListenable!,
              builder: (_, liveBytes, __) => buildWithCover(liveBytes),
            )
          : buildWithCover(null),
    );
  }
}

/// Centered liquid-glass reconnection card sharing the exact visual language of
/// [VibeGlassLoadingCard] (`VibeOrbitSpinner` + `_VibeGlassSurfaceBox` + pill
/// action buttons) without stealing keyboard focus or mounting per-frame blur.
class VibeGlassReconnectCard extends StatelessWidget {
  const VibeGlassReconnectCard({
    super.key,
    required this.state,
    required this.onRetryNow,
    required this.onSwitchRelay,
    required this.onClose,
    this.coverBytes,
    this.cardKey,
    this.retryButtonKey,
    this.relayButtonKey,
    this.closeButtonKey,
    this.ensureMobileTouchTarget = false,
  });

  final VibeReconnectState state;
  final VoidCallback onRetryNow;
  final VoidCallback onSwitchRelay;
  final VoidCallback onClose;
  final Uint8List? coverBytes;
  final Key? cardKey;
  final Key? retryButtonKey;
  final Key? relayButtonKey;
  final Key? closeButtonKey;
  final bool ensureMobileTouchTarget;

  Widget _buildPillAction({
    Key? key,
    required String label,
    required VibeGlassButtonVariant variant,
    required VoidCallback onPressed,
    required double horizontalPadding,
  }) {
    final pill = VibeGlassDialogButton(
      key: ensureMobileTouchTarget ? null : key,
      label: label,
      variant: variant,
      pill: true,
      minHeight: ensureMobileTouchTarget ? 34 : 30,
      horizontalPadding: horizontalPadding,
      onPressed: onPressed,
    );
    if (!ensureMobileTouchTarget) {
      return pill;
    }
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        child: Center(
          widthFactor: 1.0,
          heightFactor: 1.0,
          child: pill,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!state.active) return const SizedBox.shrink();

    final l10n = context.vibeL10n;
    final headline = resolveVibeReconnectHeadline(l10n, state);
    final reason = state.reasonText.trim();
    final showRetry = !state.isConnecting;
    final showRelay = !state.forceRelay && !state.pendingRelaySwitch;
    final actionCount = (showRetry ? 1 : 0) + (showRelay ? 1 : 0) + 1;
    final horizontalPadding = actionCount >= 3 ? 14.0 : 18.0;

    final actions = <Widget>[
      if (showRetry)
        _buildPillAction(
          key: retryButtonKey,
          label: l10n.reconnectRetryNow,
          variant: VibeGlassButtonVariant.primary,
          horizontalPadding: horizontalPadding,
          onPressed: onRetryNow,
        ),
      if (showRelay)
        _buildPillAction(
          key: relayButtonKey,
          label: l10n.reconnectSwitchRelay,
          variant: VibeGlassButtonVariant.secondary,
          horizontalPadding: horizontalPadding,
          onPressed: onSwitchRelay,
        ),
      _buildPillAction(
        key: closeButtonKey,
        label: l10n.commonCancel,
        variant: VibeGlassButtonVariant.secondary,
        horizontalPadding: actionCount == 1 ? 20.0 : horizontalPadding,
        onPressed: onClose,
      ),
    ];

    final card = _VibeGlassConnectionCard(
      cardKey: cardKey,
      title: headline,
      subtitle: reason.isNotEmpty ? reason : null,
      actions: actions,
    );
    if (coverBytes != null && coverBytes!.isNotEmpty) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _VibeBlurredCoverBackdrop(coverBytes: coverBytes),
          card,
        ],
      );
    }
    return card;
  }
}

/// Seamless stage-2 "Connected · Waiting for first frame" card (`S08a` / `S08b`),
/// optionally continuing the blurred device cover backdrop from initial connect.
class VibeGlassWaitingFrameCard extends StatefulWidget {
  const VibeGlassWaitingFrameCard({
    super.key,
    required this.message,
    this.title,
    this.cancelLabel,
    this.onCancel,
    this.coverBytes,
    this.backgroundCover,
  });

  final String message;
  final String? title;
  final String? cancelLabel;
  final VoidCallback? onCancel;
  final Uint8List? coverBytes;
  final Widget? backgroundCover;

  @override
  State<VibeGlassWaitingFrameCard> createState() =>
      _VibeGlassWaitingFrameCardState();
}

class _VibeGlassWaitingFrameCardState extends State<VibeGlassWaitingFrameCard> {
  late final FocusScopeNode _scopeNode;

  @override
  void initState() {
    super.initState();
    _scopeNode = FocusScopeNode(debugLabel: 'VibeGlassWaitingFrameCard');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_scopeNode.hasFocus) {
        _scopeNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _scopeNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    final media = MediaQuery.maybeOf(context);
    final availableWidth =
        math.max(240.0, (media?.size.width ?? 1024.0) - 32.0);
    final maxCardWidth = math.min(328.0, availableWidth);
    final minCardWidth = math.min(300.0, maxCardWidth);
    final hasCover = widget.backgroundCover != null ||
        (widget.coverBytes != null && widget.coverBytes!.isNotEmpty);

    final Widget card = Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Material(
          type: MaterialType.transparency,
          child: ConstrainedBox(
            constraints:
                BoxConstraints(minWidth: minCardWidth, maxWidth: maxCardWidth),
            child: _VibeGlassSurfaceBox(
              borderRadius: glass.windowRadius,
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      _MiniStepPill(
                        label: l10n.dialogStepChannelReady,
                        fg: glass.mint,
                        bg: glass.mintSoft,
                        border: glass.mint.withAlpha(glass.isDark ? 76 : 62),
                      ),
                      Text(
                        '→',
                        style: TextStyle(
                          fontSize: 11,
                          color: glass.textMuted,
                        ),
                      ),
                      _MiniStepPill(
                        label: l10n.dialogStepWaitingFrame,
                        fg: glass.textPrimary,
                        bg: glass.surfaceInset,
                        border: glass.borderHairline,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: glass.mintSoft,
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: glass.mint.withAlpha(glass.isDark ? 76 : 64),
                          ),
                        ),
                        child: Icon(
                          Icons.desktop_mac_rounded,
                          size: 15,
                          color: glass.mint,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        widget.title ?? l10n.dialogConnectedTitle,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: glass.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    widget.message,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: glass.textSecondary,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const VibeOrbitLinearProgress(height: 4),
                  const SizedBox(height: 14),
                  VibeGlassDialogButton(
                    label: widget.cancelLabel ?? l10n.commonCancel,
                    variant: VibeGlassButtonVariant.secondary,
                    pill: true,
                    minHeight: 30,
                    horizontalPadding: 20,
                    onPressed: widget.onCancel,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return FocusScope(
      node: _scopeNode,
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          if (event is KeyDownEvent) {
            widget.onCancel?.call();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: hasCover
          ? Stack(
              fit: StackFit.expand,
              children: [
                _VibeBlurredCoverBackdrop(
                  coverBytes: widget.coverBytes,
                  backgroundCover: widget.backgroundCover,
                ),
                card,
              ],
            )
          : card,
    );
  }
}

class _MiniStepPill extends StatelessWidget {
  const _MiniStepPill({
    required this.label,
    required this.fg,
    required this.bg,
    required this.border,
  });

  final String label;
  final Color fg;
  final Color bg;
  final Color border;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border, width: 1),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w500,
          color: fg,
        ),
      ),
    );
  }
}

/// Semantic message content matching Figma `L01` Panel 03 (`Info`, `Success`,
/// `Warning`, `Error`), with selectable text and styled clickable links.
class VibeGlassMsgBoxContent extends StatelessWidget {
  const VibeGlassMsgBoxContent({
    super.key,
    required this.type,
    required this.title,
    required this.text,
  });

  final String type;
  final String title;
  final String text;

  IconData _resolveIcon(VibeGlassMsgSeverity severity) {
    final lower = type.toLowerCase();
    if (lower == 'wait-uac' || lower == 'wait-remote-accept-nook') {
      return Icons.hourglass_top_rounded;
    }
    if (lower == 'on-uac' || lower == 'on-foreground-elevated') {
      return Icons.admin_panel_settings_outlined;
    }
    switch (severity) {
      case VibeGlassMsgSeverity.error:
        return Icons.cancel_outlined;
      case VibeGlassMsgSeverity.warning:
        return Icons.warning_amber_rounded;
      case VibeGlassMsgSeverity.success:
        return Icons.check_circle_outline_rounded;
      case VibeGlassMsgSeverity.info:
        return Icons.info_outline_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final severity = resolveVibeMsgSeverity(type);
    final (Color accent, Color softBg, Color borderColor) = switch (severity) {
      VibeGlassMsgSeverity.error => (
          glass.coral,
          glass.coralSoft,
          glass.coral.withAlpha(glass.isDark ? 82 : 64),
        ),
      VibeGlassMsgSeverity.warning => (
          glass.amber,
          glass.amberSoft,
          glass.amber.withAlpha(glass.isDark ? 82 : 64),
        ),
      VibeGlassMsgSeverity.success => (
          glass.mint,
          glass.mintSoft,
          glass.mint.withAlpha(glass.isDark ? 82 : 64),
        ),
      VibeGlassMsgSeverity.info => (
          glass.textPrimary,
          glass.surfaceInset,
          glass.borderHairline,
        ),
    };

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: softBg,
            borderRadius: BorderRadius.circular(glass.controlRadius),
            border: Border.all(
              color: borderColor,
              width: 1,
            ),
          ),
          child: Icon(
            _resolveIcon(severity),
            size: 19,
            color: accent,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (title.trim().isNotEmpty) ...[
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 6),
              ],
              VibeSelectableLinkText(text: text),
            ],
          ),
        ),
      ],
    );
  }
}

/// Selectable body text that highlights `https?://` links using VibeGlass accent.
class VibeSelectableLinkText extends StatelessWidget {
  const VibeSelectableLinkText({
    super.key,
    required this.text,
    this.fontSize = 12.5,
  });

  final String text;
  final double fontSize;

  static final RegExp _linkRegExp = RegExp(r'(https?://[^\s]+)');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final baseStyle = TextStyle(
      fontSize: fontSize,
      height: 1.5,
      color: glass.textSecondary,
    );

    if (!_linkRegExp.hasMatch(text)) {
      return SelectableText(text, style: baseStyle);
    }

    final spans = <TextSpan>[];
    var start = 0;
    for (final match in _linkRegExp.allMatches(text)) {
      if (match.start > start) {
        spans.add(TextSpan(text: text.substring(start, match.start)));
      }
      final rawUrl = match.group(0) ?? '';
      spans.add(
        TextSpan(
          text: rawUrl,
          style: TextStyle(
            color: glass.brandOrbitStart,
            fontWeight: FontWeight.w500,
            decoration: TextDecoration.underline,
            decorationColor: glass.brandOrbitStart.withAlpha(160),
          ),
          recognizer: TapGestureRecognizer()
            ..onTap = () {
              final cleaned = rawUrl.replaceAll(RegExp(r'[.,;!?]+$'), '');
              final uri = Uri.tryParse(cleaned);
              if (uri != null) {
                unawaited(launchUrl(uri));
              }
            },
        ),
      );
      start = match.end;
    }
    if (start < text.length) {
      spans.add(TextSpan(text: text.substring(start)));
    }

    return SelectableText.rich(
      TextSpan(style: baseStyle, children: spans),
    );
  }
}

/// Unified Obsidian translucent frosted capsule toast (`S08a` / `S08b` / `I08b`),
/// high-contrast on both Light workbenches and Dark 60fps remote canvases with
/// zero per-frame blur.
class VibeGlassToastBanner extends StatelessWidget {
  const VibeGlassToastBanner({
    super.key,
    required this.text,
    this.tone = VibeToastTone.neutral,
  });

  final String text;
  final VibeToastTone tone;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);

    // Unified dark obsidian surface with semantic indicator colors matching S08a-b & I08b.
    const Color neutralDot = Color(0xFF9CA3AF);
    const Color successDot = Color(0xFF34D399);
    const Color warningDot = Color(0xFFFBBF24);
    const Color errorDot = Color(0xFFFB7185);

    final (IconData icon, Color accentColor) = switch (tone) {
      VibeToastTone.success => (Icons.check_circle_rounded, successDot),
      VibeToastTone.warning => (Icons.warning_amber_rounded, warningDot),
      VibeToastTone.error => (Icons.cancel_rounded, errorDot),
      VibeToastTone.neutral => (Icons.info_rounded, neutralDot),
    };

    final media = MediaQuery.maybeOf(context);
    final maxBannerWidth = math.min(
      460.0,
      math.max(220.0, (media?.size.width ?? 1024.0) - 40.0),
    );

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxBannerWidth),
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 15, 8),
          decoration: BoxDecoration(
            color: glass.toastSurface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: glass.toastBorder, width: 1),
            boxShadow: const [
              BoxShadow(
                color: Color.fromRGBO(0, 0, 0, 0.28),
                blurRadius: 18,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: accentColor.withAlpha(36),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 13.5, color: accentColor),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.left,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: glass.toastText,
                    height: 1.35,
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Inserts a VibeGlass toast capsule into [overlayState] with automatic cleanup.
void showVibeGlassOverlayToast(
  OverlayState overlayState,
  String text, {
  VibeToastTone tone = VibeToastTone.neutral,
  Duration timeout = const Duration(seconds: 3),
  Alignment alignment = const Alignment(0.0, 0.82),
}) {
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (context) {
      return IgnorePointer(
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
            child: Align(
              alignment: alignment,
              child: VibeGlassToastBanner(text: text, tone: tone),
            ),
          ),
        ),
      );
    },
  );
  overlayState.insert(entry);
  Future.delayed(timeout, () {
    if (entry.mounted) {
      entry.remove();
    }
  });
}

/// Replaces legacy `BotToast.showText` with a VibeGlass capsule on macOS.
CancelFunc showVibeGlassBotToast(
  String text, {
  VibeToastTone tone = VibeToastTone.neutral,
  Duration duration = const Duration(seconds: 3),
  Alignment align = const Alignment(0.0, 0.82),
  bool clickClose = true,
  bool onlyOne = true,
}) {
  return BotToast.showCustomText(
    duration: duration,
    align: align,
    clickClose: clickClose,
    onlyOne: onlyOne,
    toastBuilder: (_) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: VibeGlassToastBanner(text: text, tone: tone),
    ),
  );
}

/// Replaces legacy dark-box `BotToast.showLoading` for empty backend toasts.
CancelFunc showVibeGlassMiniLoadingToast({
  Duration duration = const Duration(seconds: 2),
  bool clickClose = true,
  bool allowClick = true,
}) {
  return BotToast.showCustomLoading(
    duration: duration,
    clickClose: clickClose,
    allowClick: allowClick,
    backgroundColor: Colors.transparent,
    toastBuilder: (_) => const Material(
      type: MaterialType.transparency,
      child: _VibeGlassSurfaceBox(
        borderRadius: 18,
        padding: EdgeInsets.all(14),
        child: VibeOrbitSpinner(
          size: 30,
          strokeWidth: 2.5,
          showBrandCenter: false,
        ),
      ),
    ),
  );
}

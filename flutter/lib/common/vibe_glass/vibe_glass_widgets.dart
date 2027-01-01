import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

import 'vibe_glass_theme.dart';

/// Full-canvas backdrop with restrained Titanium Pearl (Light) / Deep Obsidian
/// (Dark) atmospheric luminance gradients — zero purple / zero neon cyan.
class VibeAuroraBackdrop extends StatelessWidget {
  const VibeAuroraBackdrop({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(color: glass.windowBg),
      child: CustomPaint(
        painter: _VibeAuroraPainter(glass),
        child: child,
      ),
    );
  }
}

class _VibeAuroraPainter extends CustomPainter {
  const _VibeAuroraPainter(this.glass);

  final VibeGlassTheme glass;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    void drawGlow(Offset center, double radius, Color color, double opacity) {
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            color.withAlpha((opacity * 255).round()),
            color.withAlpha(0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }

    final longest = math.max(size.width, size.height);
    // Subtle upper-left cool titanium mist
    drawGlow(
      Offset(size.width * 0.24, size.height * 0.10),
      longest * 0.56,
      glass.auroraPrimary,
      glass.isDark ? 0.85 : 0.90,
    );
    // Subtle upper-center pearl / slate highlight
    drawGlow(
      Offset(size.width * 0.58, size.height * 0.16),
      longest * 0.42,
      glass.auroraMint,
      glass.isDark ? 0.65 : 0.55,
    );
    // Soft bottom-right obsidian / silver ambient depth
    drawGlow(
      Offset(size.width * 0.88, size.height * 0.88),
      longest * 0.56,
      glass.auroraSecondary,
      glass.isDark ? 0.85 : 0.80,
    );
  }

  @override
  bool shouldRepaint(covariant _VibeAuroraPainter oldDelegate) {
    return oldDelegate.glass.windowBg != glass.windowBg ||
        oldDelegate.glass.auroraPrimary != glass.auroraPrimary ||
        oldDelegate.glass.auroraSecondary != glass.auroraSecondary ||
        oldDelegate.glass.auroraMint != glass.auroraMint;
  }
}

/// Frosted Liquid Glass container with dual-layer refractive border, backdrop
/// blur, soft diffuse shadow, and optional hover highlight.
class VibeGlassCard extends StatefulWidget {
  const VibeGlassCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.borderRadius,
    this.elevated = false,
    this.hoverable = false,
    this.blurSigma,
    this.backgroundColor,
    this.borderColor,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? borderRadius;
  final bool elevated;
  final bool hoverable;
  final double? blurSigma;
  final Color? backgroundColor;
  final Color? borderColor;

  @override
  State<VibeGlassCard> createState() => _VibeGlassCardState();
}

class _VibeGlassCardState extends State<VibeGlassCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final radius = widget.borderRadius ?? glass.cardRadius;
    final sigma = widget.blurSigma ??
        (widget.elevated ? glass.elevatedBlur : glass.surfaceBlur);
    final baseFill = widget.backgroundColor ??
        (widget.elevated ? glass.glassElevated : glass.glassSurface);
    final fill = widget.hoverable && _hovered
        ? Color.alphaBlend(
            (glass.isDark ? Colors.white : glass.textPrimary)
                .withAlpha(glass.isDark ? 10 : 6),
            baseFill,
          )
        : baseFill;
    final innerBorder = widget.borderColor ??
        (widget.hoverable && _hovered
            ? Color.alphaBlend(
                (glass.isDark ? Colors.white : glass.textPrimary)
                    .withAlpha(glass.isDark ? 36 : 24),
                glass.glassBorderInner,
              )
            : glass.glassBorderInner);

    Widget content = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      margin: widget.margin,
      transform: widget.hoverable && _hovered
          ? Matrix4.translationValues(0.0, -1.5, 0.0)
          : Matrix4.identity(),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
        boxShadow: [
          BoxShadow(
            color: glass.glassShadow,
            blurRadius: widget.hoverable && _hovered ? 26 : 18,
            offset: Offset(0, widget.hoverable && _hovered ? 10 : 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius - 0.5),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(radius - 0.5),
              border: Border.all(color: innerBorder, width: 1),
            ),
            child: Padding(
              padding: widget.padding ?? EdgeInsets.zero,
              child: widget.child,
            ),
          ),
        ),
      ),
    );

    if (widget.hoverable) {
      content = MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: content,
      );
    }

    return content;
  }
}

/// Primary Pure Liquid Glass CTA button: Smoked Obsidian Glass in Light mode
/// and Frosted White Crystal Glass in Dark / Cinema mode (e.g. "进入桌面").
class VibeOrbitButton extends StatefulWidget {
  const VibeOrbitButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.padding = const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
    this.borderRadius,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final EdgeInsetsGeometry padding;
  final double? borderRadius;

  @override
  State<VibeOrbitButton> createState() => _VibeOrbitButtonState();
}

class _VibeOrbitButtonState extends State<VibeOrbitButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final enabled = widget.onPressed != null;
    final radius = widget.borderRadius ?? glass.controlRadius;
    final fgColor = enabled ? glass.primaryCtaFg : glass.textMuted;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        onTap: widget.onPressed,
        child: AnimatedScale(
          scale: _pressed ? 0.98 : 1.0,
          duration: const Duration(milliseconds: 90),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: widget.padding,
            decoration: BoxDecoration(
              gradient: enabled ? glass.primaryCtaGradient : null,
              color: enabled ? null : glass.surfaceInset,
              borderRadius: BorderRadius.circular(radius),
              border: enabled
                  ? Border.all(
                      color: glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.32)
                          : glass.primaryCtaTopHighlight,
                      width: 0.75,
                    )
                  : Border.all(color: glass.borderHairline, width: 1),
              boxShadow: enabled
                  ? [
                      BoxShadow(
                        color: glass.isDark
                            ? Color.fromRGBO(255, 255, 255, _hovered ? 0.14 : 0.08)
                            : Color.fromRGBO(17, 19, 24, _hovered ? 0.24 : 0.16),
                        blurRadius: _hovered ? 14 : 9,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.icon != null) ...[
                  Icon(
                    widget.icon,
                    size: 16,
                    color: fgColor,
                  ),
                  const SizedBox(width: 6),
                ],
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: fgColor,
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

/// Secondary micro-beveled frosted titanium glass button or status chip.
class VibeGlassCapsule extends StatefulWidget {
  const VibeGlassCapsule({
    super.key,
    required this.label,
    this.icon,
    this.leading,
    this.trailing,
    this.onPressed,
    this.backgroundColor,
    this.borderColor,
    this.textColor,
    this.iconColor,
    this.borderRadius,
    this.padding = const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
    this.fontSize = 13,
    this.fontWeight = FontWeight.w500,
    this.mono = false,
  });

  final String label;
  final IconData? icon;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onPressed;
  final Color? backgroundColor;
  final Color? borderColor;
  final Color? textColor;
  final Color? iconColor;
  final double? borderRadius;
  final EdgeInsetsGeometry padding;
  final double fontSize;
  final FontWeight fontWeight;
  final bool mono;

  @override
  State<VibeGlassCapsule> createState() => _VibeGlassCapsuleState();
}

class _VibeGlassCapsuleState extends State<VibeGlassCapsule> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final interactive = widget.onPressed != null;
    final radius = widget.borderRadius ?? glass.controlRadius;
    final useDefaultBevel = widget.backgroundColor == null;
    final baseBg = widget.backgroundColor ?? glass.secondaryBtnStart;
    final bg = interactive && _hovered
        ? Color.alphaBlend(
            (glass.isDark ? Colors.white : glass.textPrimary)
                .withAlpha(glass.isDark ? 16 : 10),
            baseBg,
          )
        : baseBg;
    final border = widget.borderColor ??
        (interactive && _hovered
            ? (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.24)
                : const Color.fromRGBO(15, 23, 42, 0.18))
            : glass.secondaryBtnBorder);
    final resolvedTextColor = widget.textColor ?? glass.textPrimary;

    final labelStyle = widget.mono
        ? glass.monoStyle(
            fontSize: widget.fontSize,
            color: resolvedTextColor,
            fontWeight: widget.fontWeight,
          )
        : TextStyle(
            fontSize: widget.fontSize,
            fontWeight: widget.fontWeight,
            color: resolvedTextColor,
          );

    final body = AnimatedContainer(
      duration: const Duration(milliseconds: 130),
      padding: widget.padding,
      decoration: BoxDecoration(
        gradient: useDefaultBevel && !(interactive && _hovered)
            ? glass.secondaryBtnGradient
            : null,
        color: (!useDefaultBevel || (interactive && _hovered)) ? bg : null,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: border, width: 1),
        boxShadow: useDefaultBevel && !glass.isDark
            ? const [
                BoxShadow(
                  color: Color.fromRGBO(15, 23, 42, 0.04),
                  blurRadius: 3,
                  offset: Offset(0, 1),
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.leading != null) ...[
            widget.leading!,
            const SizedBox(width: 6),
          ] else if (widget.icon != null) ...[
            Icon(
              widget.icon,
              size: widget.fontSize + 2,
              color: widget.iconColor ?? glass.textSecondary,
            ),
            const SizedBox(width: 6),
          ],
          Text(widget.label, style: labelStyle),
          if (widget.trailing != null) ...[
            const SizedBox(width: 6),
            widget.trailing!,
          ],
        ],
      ),
    );

    if (!interactive) return body;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: body,
      ),
    );
  }
}

/// Physical Apple frosted keycap (Light: pearlescent white + 1.5px bottom depth;
/// Dark / Cinema: obsidian keycap with hairline rim).
class VibeKeycap extends StatelessWidget {
  const VibeKeycap({
    super.key,
    required this.text,
  });

  final String text;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        gradient: glass.keycapGradient,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: glass.keycapBorder, width: 1),
        boxShadow: [
          BoxShadow(
            color: glass.keycapBottomShadow,
            blurRadius: 0,
            offset: const Offset(0, 1.5),
          ),
        ],
      ),
      child: Text(
        text,
        style: glass.monoStyle(
          fontSize: 11,
          color: glass.textPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Pure Liquid Glass V2.1 Apple-style toggle switch (Light: Smoked Obsidian
/// track + white thumb; Dark / Cinema: Frosted Silver track + dark thumb;
/// optional [activeTrackColor] e.g. coral for privacy shield).
class VibeGlassSwitch extends StatelessWidget {
  const VibeGlassSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.activeTrackColor,
    this.activeThumbColor,
    this.width = 40,
    this.height = 24,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? activeTrackColor;
  final Color? activeThumbColor;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final enabled = onChanged != null;
    final thumbSize = height - 4.0;
    final thumbColor = value
        ? (activeThumbColor ??
            (activeTrackColor != null ? Colors.white : glass.switchOnThumb))
        : (glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.85)
            : Colors.white);

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => onChanged!(!value) : null,
        child: Opacity(
          opacity: enabled ? 1.0 : 0.48,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            width: width,
            height: height,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              gradient: value && activeTrackColor == null
                  ? glass.switchOnGradient
                  : null,
              color: value
                  ? activeTrackColor
                  : glass.switchOffTrack,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: value
                    ? Colors.transparent
                    : glass.borderHairline,
                width: 0.75,
              ),
            ),
            child: AnimatedAlign(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                width: thumbSize,
                height: thumbSize,
                decoration: BoxDecoration(
                  color: thumbColor,
                  shape: BoxShape.circle,
                  boxShadow: const [
                    BoxShadow(
                      color: Color.fromRGBO(0, 0, 0, 0.22),
                      blurRadius: 3,
                      offset: Offset(0, 1),
                    ),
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

enum VibeBotMood { idle, warp, shield }

/// Obsidian V-Prism brand mark (zero external bitmap assets, zero purple/blue,
/// matching Figma `S00`).
class VibeBotBadge extends StatelessWidget {
  const VibeBotBadge({
    super.key,
    this.size = 28,
    this.mood = VibeBotMood.idle,
  });

  final double size;
  final VibeBotMood mood;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _VibeBotPainter(glass: glass, mood: mood),
      ),
    );
  }
}

class _VibeBotPainter extends CustomPainter {
  const _VibeBotPainter({required this.glass, required this.mood});

  final VibeGlassTheme glass;
  final VibeBotMood mood;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 128.0;
    final sy = size.height / 128.0;
    canvas.save();
    canvas.scale(sx, sy);

    // Continuous-curvature macOS squircle background (Obsidian V-Prism mark)
    final squircle = Path()
      ..moveTo(64, 4)
      ..cubicTo(92, 4, 106, 4, 115, 13)
      ..cubicTo(124, 22, 124, 36, 124, 64)
      ..cubicTo(124, 92, 124, 106, 115, 115)
      ..cubicTo(106, 124, 92, 124, 64, 124)
      ..cubicTo(36, 124, 22, 124, 13, 115)
      ..cubicTo(4, 106, 4, 92, 4, 64)
      ..cubicTo(4, 36, 4, 22, 13, 13)
      ..cubicTo(22, 4, 36, 4, 64, 4)
      ..close();

    final bgPaint = Paint()
      ..shader = const LinearGradient(
        colors: [Color(0xFF323640), Color(0xFF1B1E25), Color(0xFF101216)],
        stops: [0.0, 0.52, 1.0],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(const Rect.fromLTWH(4, 4, 120, 120));
    canvas.drawPath(squircle, bgPaint);

    // Subtle specular glass rim around the obsidian squircle
    canvas.drawPath(
      squircle,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..shader = const LinearGradient(
          colors: [
            Color.fromRGBO(255, 255, 255, 0.28),
            Color.fromRGBO(255, 255, 255, 0.04),
          ],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(const Rect.fromLTWH(4, 4, 120, 120)),
    );

    // Left translucent frosted silver wing
    final leftWing = Path()
      ..moveTo(31, 39)
      ..lineTo(47, 39)
      ..lineTo(71.5, 91)
      ..lineTo(55.5, 91)
      ..close();
    canvas.drawPath(
      leftWing,
      Paint()..color = const Color.fromRGBO(255, 255, 255, 0.58),
    );

    // Right bright crystal glass wing overlapping at the base
    final rightWing = Path()
      ..moveTo(81, 39)
      ..lineTo(97, 39)
      ..lineTo(71.5, 91)
      ..lineTo(55.5, 91)
      ..close();
    canvas.drawPath(
      rightWing,
      Paint()..color = const Color.fromRGBO(255, 255, 255, 0.95),
    );

    // Restrained semantic status dot (emerald by default, coral when privacy shield)
    final dotColor =
        mood == VibeBotMood.shield ? glass.coral : const Color(0xFF34D399);
    canvas.drawCircle(
      const Offset(96.5, 32.5),
      4.2,
      Paint()..color = dotColor,
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _VibeBotPainter oldDelegate) {
    return oldDelegate.glass.isDark != glass.isDark ||
        oldDelegate.mood != mood;
  }
}

enum VibeDeviceFormFactor { laptop, desktop, mobile, other }

/// Anodized titanium Apple hardware glyph (MacBook / Mac Studio / iOS) with
/// restrained emerald online badge.
class VibeDeviceGlyph extends StatelessWidget {
  const VibeDeviceGlyph({
    super.key,
    required this.formFactor,
    required this.online,
    this.size = 56,
  });

  final VibeDeviceFormFactor formFactor;
  final bool online;
  final double size;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: glass.isDark
                  ? const Color.fromRGBO(255, 255, 255, 0.05)
                  : glass.surfaceInset,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: online
                    ? glass.mint.withAlpha(glass.isDark ? 95 : 80)
                    : glass.divider,
                width: 1.2,
              ),
            ),
            child: CustomPaint(
              painter: _VibeDevicePainter(
                glass: glass,
                formFactor: formFactor,
                online: online,
              ),
            ),
          ),
          Positioned(
            right: -3,
            bottom: -3,
            child: Container(
              width: 15,
              height: 15,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: glass.isDark ? const Color(0xFF161922) : Colors.white,
                border: Border.all(
                  color: online ? glass.mint : glass.textMuted.withAlpha(120),
                  width: 2.2,
                ),
                boxShadow: online
                    ? [
                        BoxShadow(
                          color: glass.mint.withAlpha(100),
                          blurRadius: 6,
                        ),
                      ]
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _VibeDevicePainter extends CustomPainter {
  const _VibeDevicePainter({
    required this.glass,
    required this.formFactor,
    required this.online,
  });

  final VibeGlassTheme glass;
  final VibeDeviceFormFactor formFactor;
  final bool online;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final bodyLight =
        glass.isDark ? const Color(0xFFD1D5DB) : const Color(0xFFE5E7EB);
    final bodyShadow =
        glass.isDark ? const Color(0xFF9CA3AF) : const Color(0xFFD1D5DB);
    final outlinePaint = Paint()
      ..color = glass.isDark
          ? const Color(0xFF6B7280)
          : const Color(0xFF9CA3AF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    final screenOnlineGradient = LinearGradient(
      colors: glass.isDark
          ? const [Color(0xFF323642), Color(0xFF1B1E26)]
          : const [Color(0xFF2C2F36), Color(0xFF15171C)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    );
    const screenOfflineGradient = LinearGradient(
      colors: [Color(0xFF6B7280), Color(0xFF9CA3AF)],
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
    );

    switch (formFactor) {
      case VibeDeviceFormFactor.laptop:
        // Subtle monochrome ring
        final halo = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3
          ..color = (online ? glass.textPrimary : glass.textMuted)
              .withAlpha(glass.isDark ? 36 : 24);
        canvas.drawArc(
          Rect.fromCenter(
            center: Offset(w * 0.5, h * 0.50),
            width: w * 0.78,
            height: h * 0.58,
          ),
          math.pi * 0.85,
          math.pi * 1.30,
          false,
          halo,
        );

        // Lid / screen frame
        final screenOuter = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.21, h * 0.24, w * 0.58, h * 0.40),
          const Radius.circular(5),
        );
        canvas.drawRRect(screenOuter, Paint()..color = bodyLight);
        canvas.drawRRect(screenOuter, outlinePaint);

        // Obsidian IDE screen
        final screenInner = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.25, h * 0.28, w * 0.50, h * 0.32),
          const Radius.circular(3),
        );
        canvas.drawRRect(
          screenInner,
          Paint()
            ..shader = (online ? screenOnlineGradient : screenOfflineGradient)
                .createShader(screenInner.outerRect),
        );

        // Crisp silver code lines inside screen
        final codePaint = Paint()
          ..color = Colors.white.withAlpha(210)
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(
          Offset(w * 0.31, h * 0.36),
          Offset(w * 0.54, h * 0.36),
          codePaint,
        );
        canvas.drawLine(
          Offset(w * 0.31, h * 0.43),
          Offset(w * 0.64, h * 0.43),
          codePaint,
        );
        canvas.drawLine(
          Offset(w * 0.31, h * 0.50),
          Offset(w * 0.48, h * 0.50),
          codePaint,
        );

        // Base keyboard deck
        final baseRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.14, h * 0.66, w * 0.72, h * 0.09),
          const Radius.circular(3),
        );
        canvas.drawRRect(baseRect, Paint()..color = bodyShadow);
        canvas.drawRRect(baseRect, outlinePaint);
        break;

      case VibeDeviceFormFactor.desktop:
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(w * 0.5, h * 0.67),
            width: w * 0.66,
            height: h * 0.18,
          ),
          Paint()
            ..color = (online ? glass.mint : glass.textMuted).withAlpha(50)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8,
        );

        final cube = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.24, h * 0.31, w * 0.52, h * 0.34),
          const Radius.circular(8),
        );
        canvas.drawRRect(
          cube,
          Paint()
            ..shader = LinearGradient(
              colors: [bodyLight, bodyShadow],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ).createShader(cube.outerRect),
        );
        canvas.drawRRect(cube, outlinePaint);

        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(w * 0.28, h * 0.35, w * 0.44, h * 0.08),
            const Radius.circular(4),
          ),
          Paint()..color = Colors.white.withAlpha(glass.isDark ? 85 : 185),
        );

        final portPaint = Paint()..color = const Color(0xFF4B5563);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(w * 0.33, h * 0.53, w * 0.07, h * 0.03),
            const Radius.circular(1),
          ),
          portPaint,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(w * 0.44, h * 0.53, w * 0.07, h * 0.03),
            const Radius.circular(1),
          ),
          portPaint,
        );
        canvas.drawCircle(
          Offset(w * 0.65, h * 0.545),
          2.2,
          Paint()..color = online ? glass.mint : glass.textMuted,
        );
        break;

      case VibeDeviceFormFactor.mobile:
        final phone = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.32, h * 0.20, w * 0.36, h * 0.60),
          const Radius.circular(7),
        );
        canvas.drawRRect(phone, Paint()..color = bodyLight);
        canvas.drawRRect(phone, outlinePaint);
        final screen = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.36, h * 0.25, w * 0.28, h * 0.48),
          const Radius.circular(4),
        );
        canvas.drawRRect(
          screen,
          Paint()
            ..shader = (online ? screenOnlineGradient : screenOfflineGradient)
                .createShader(screen.outerRect),
        );
        break;

      case VibeDeviceFormFactor.other:
        final monitor = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.22, h * 0.24, w * 0.56, h * 0.38),
          const Radius.circular(6),
        );
        canvas.drawRRect(monitor, Paint()..color = bodyLight);
        canvas.drawRRect(monitor, outlinePaint);
        final screen = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.26, h * 0.28, w * 0.48, h * 0.30),
          const Radius.circular(3),
        );
        canvas.drawRRect(
          screen,
          Paint()
            ..shader = (online ? screenOnlineGradient : screenOfflineGradient)
                .createShader(screen.outerRect),
        );
        canvas.drawLine(
          Offset(w * 0.40, h * 0.72),
          Offset(w * 0.60, h * 0.72),
          Paint()
            ..color = bodyShadow
            ..strokeWidth = 3
            ..strokeCap = StrokeCap.round,
        );
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _VibeDevicePainter oldDelegate) {
    return oldDelegate.glass.isDark != glass.isDark ||
        oldDelegate.formFactor != formFactor ||
        oldDelegate.online != online;
  }
}

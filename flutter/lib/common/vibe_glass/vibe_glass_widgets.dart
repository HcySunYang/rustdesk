import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

import 'vibe_glass_theme.dart';

/// Full-canvas backdrop with Cloud Nebula Light / Deep Orbit Dark radial aurora glows.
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
    // Upper-left / top-center cool cyan-blue nebula glow
    drawGlow(
      Offset(size.width * 0.24, size.height * 0.10),
      longest * 0.56,
      glass.auroraPrimary,
      glass.isDark ? 0.90 : 0.95,
    );
    // Upper-center subtle mint glow matching M01 / M01-Dark header
    drawGlow(
      Offset(size.width * 0.58, size.height * 0.16),
      longest * 0.42,
      glass.auroraMint,
      glass.isDark ? 0.80 : 0.72,
    );
    // Bottom-right lavender / deep violet orbit glow
    drawGlow(
      Offset(size.width * 0.88, size.height * 0.88),
      longest * 0.56,
      glass.auroraSecondary,
      glass.isDark ? 0.92 : 0.90,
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
            (glass.isDark ? Colors.white : glass.brandOrbitStart)
                .withAlpha(glass.isDark ? 12 : 8),
            baseFill,
          )
        : baseFill;
    final innerBorder = widget.borderColor ??
        (widget.hoverable && _hovered
            ? Color.alphaBlend(
                glass.brandOrbitStart.withAlpha(glass.isDark ? 95 : 70),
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

/// Primary starlight gradient CTA button (e.g. "进入桌面").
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
              gradient: enabled ? glass.orbitGradient : null,
              color: enabled ? null : glass.glassSurface,
              borderRadius: BorderRadius.circular(radius),
              boxShadow: enabled
                  ? [
                      BoxShadow(
                        color: glass.brandOrbitStart
                            .withAlpha(_hovered ? 95 : 58),
                        blurRadius: _hovered ? 16 : 10,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.icon != null) ...[
                  Icon(
                    widget.icon,
                    size: 16,
                    color: enabled ? Colors.white : glass.textMuted,
                  ),
                  const SizedBox(width: 6),
                ],
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: enabled ? Colors.white : glass.textMuted,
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

/// Secondary frosted glass capsule button or status chip.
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
    final baseBg = widget.backgroundColor ?? glass.glassElevated;
    final bg = interactive && _hovered
        ? Color.alphaBlend(
            glass.brandOrbitStart.withAlpha(glass.isDark ? 34 : 18),
            baseBg,
          )
        : baseBg;
    final border = widget.borderColor ??
        (interactive && _hovered
            ? glass.brandOrbitStart.withAlpha(glass.isDark ? 120 : 85)
            : glass.glassBorderOuter);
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
        color: bg,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: border, width: 1),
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

/// Subtle macOS keyboard shortcut keycap (e.g. `⌘ 1 秒连`).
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
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.05)
            : const Color.fromRGBO(15, 23, 42, 0.04),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: glass.divider, width: 1),
      ),
      child: Text(
        text,
        style: glass.monoStyle(
          fontSize: 11,
          color: glass.textMuted,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

enum VibeBotMood { idle, warp, shield }

/// Crisp Cozy Sci-Fi vector mascot helmet badge (zero external bitmap assets).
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
    final w = size.width;
    final h = size.height;
    final center = Offset(w / 2, h * 0.54);

    // Subtle orbit ring
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.055
      ..shader = LinearGradient(
        colors: [glass.brandOrbitStart, glass.brandOrbitEnd],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(Rect.fromLTWH(0, 0, w, h));

    // Antenna nubs
    final antennaPaint = Paint()
      ..color = glass.brandOrbitStart
      ..strokeWidth = w * 0.075
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(w * 0.30, h * 0.24),
      Offset(w * 0.22, h * 0.12),
      antennaPaint,
    );
    canvas.drawLine(
      Offset(w * 0.70, h * 0.24),
      Offset(w * 0.78, h * 0.12),
      antennaPaint,
    );
    canvas.drawCircle(
      Offset(w * 0.78, h * 0.12),
      w * 0.055,
      Paint()..color = glass.mint,
    );

    // Helmet shell
    final helmetRect = Rect.fromCenter(
      center: center,
      width: w * 0.78,
      height: h * 0.68,
    );
    final helmetRRect =
        RRect.fromRectAndRadius(helmetRect, Radius.circular(w * 0.28));
    final shellPaint = Paint()
      ..shader = LinearGradient(
        colors: [
          glass.isDark ? const Color(0xFF3A4972) : const Color(0xFFFFFFFF),
          glass.isDark ? const Color(0xFF25304D) : const Color(0xFFE6EEFF),
        ],
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
      ).createShader(helmetRect);
    canvas.drawRRect(helmetRRect, shellPaint);
    canvas.drawRRect(helmetRRect, ringPaint);

    // Visor
    final visorRect = Rect.fromCenter(
      center: Offset(w / 2, h * 0.55),
      width: w * 0.56,
      height: h * 0.40,
    );
    final visorRRect =
        RRect.fromRectAndRadius(visorRect, Radius.circular(w * 0.17));
    canvas.drawRRect(
      visorRRect,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFF1E293B), Color(0xFF312E81)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(visorRect),
    );

    // Glowing eyes
    final eyeColor =
        mood == VibeBotMood.shield ? glass.coral : glass.brandOrbitEnd;
    final eyePaint = Paint()..color = eyeColor;
    canvas.drawCircle(Offset(w * 0.40, h * 0.53), w * 0.055, eyePaint);
    canvas.drawCircle(Offset(w * 0.60, h * 0.53), w * 0.055, eyePaint);

    // Friendly smile arc
    final smilePaint = Paint()
      ..color = Colors.white.withAlpha(220)
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.045
      ..strokeCap = StrokeCap.round;
    final smileRect = Rect.fromCenter(
      center: Offset(w * 0.50, h * 0.58),
      width: w * 0.20,
      height: h * 0.12,
    );
    canvas.drawArc(smileRect, 0.18 * math.pi, 0.64 * math.pi, false, smilePaint);
  }

  @override
  bool shouldRepaint(covariant _VibeBotPainter oldDelegate) {
    return oldDelegate.glass.isDark != glass.isDark ||
        oldDelegate.mood != mood;
  }
}

enum VibeDeviceFormFactor { laptop, desktop, mobile, other }

/// Crisp Cozy Sci-Fi Apple device glyph (MacBook / Mac Studio / iOS) with
/// mint online pulse badge.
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
                  : const Color.fromRGBO(248, 250, 255, 0.90),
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
                color: glass.isDark ? const Color(0xFF151E32) : Colors.white,
                border: Border.all(
                  color: online ? glass.mint : glass.textMuted.withAlpha(120),
                  width: 2.2,
                ),
                boxShadow: online
                    ? [
                        BoxShadow(
                          color: glass.mint.withAlpha(110),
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
        glass.isDark ? const Color(0xFFDCE6F9) : const Color(0xFFEAF0FA);
    final bodyShadow =
        glass.isDark ? const Color(0xFF9FB2D4) : const Color(0xFFCBD5E1);
    final outlinePaint = Paint()
      ..color = glass.isDark
          ? const Color(0xFF7D93BA)
          : const Color(0xFF94A3B8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    switch (formFactor) {
      case VibeDeviceFormFactor.laptop:
        // Soft orbit halo
        final halo = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..shader = glass.orbitGradient.createShader(
            Rect.fromLTWH(w * 0.1, h * 0.1, w * 0.8, h * 0.8),
          );
        canvas.drawArc(
          Rect.fromCenter(
              center: Offset(w * 0.5, h * 0.50),
              width: w * 0.78,
              height: h * 0.58),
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

        // Glowing IDE screen
        final screenInner = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.25, h * 0.28, w * 0.50, h * 0.32),
          const Radius.circular(3),
        );
        canvas.drawRRect(
          screenInner,
          Paint()
            ..shader = LinearGradient(
              colors: online
                  ? [glass.brandOrbitStart, glass.brandOrbitEnd]
                  : [const Color(0xFF64748B), const Color(0xFF94A3B8)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ).createShader(screenInner.outerRect),
        );

        // Tiny code lines inside screen
        final codePaint = Paint()
          ..color = Colors.white.withAlpha(215)
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(
            Offset(w * 0.31, h * 0.36), Offset(w * 0.54, h * 0.36), codePaint);
        canvas.drawLine(
            Offset(w * 0.31, h * 0.43), Offset(w * 0.64, h * 0.43), codePaint);
        canvas.drawLine(
            Offset(w * 0.31, h * 0.50), Offset(w * 0.48, h * 0.50), codePaint);

        // Base keyboard deck
        final baseRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.14, h * 0.66, w * 0.72, h * 0.09),
          const Radius.circular(3),
        );
        canvas.drawRRect(baseRect, Paint()..color = bodyShadow);
        canvas.drawRRect(baseRect, outlinePaint);
        break;

      case VibeDeviceFormFactor.desktop:
        // Mint/cyan base ring
        canvas.drawOval(
          Rect.fromCenter(
              center: Offset(w * 0.5, h * 0.67),
              width: w * 0.66,
              height: h * 0.18),
          Paint()
            ..color = (online ? glass.mint : glass.textMuted).withAlpha(55)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0,
        );

        // Mac Studio rounded aluminum cube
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

        // Top highlight strip
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(w * 0.28, h * 0.35, w * 0.44, h * 0.08),
            const Radius.circular(4),
          ),
          Paint()..color = Colors.white.withAlpha(glass.isDark ? 90 : 185),
        );

        // Front USB-C slots + LED dot
        final portPaint = Paint()..color = const Color(0xFF475569);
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
            ..shader = LinearGradient(
              colors: online
                  ? [glass.brandOrbitStart, glass.brandOrbitEnd]
                  : [const Color(0xFF64748B), const Color(0xFF94A3B8)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ).createShader(screen.outerRect),
        );
        break;

      case VibeDeviceFormFactor.other:
        final monitor = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.22, h * 0.24, w * 0.56, h * 0.38),
          const Radius.circular(6),
        );
        canvas.drawRRect(monitor, Paint()..color = bodyLight);
        canvas.drawRRect(monitor, outlinePaint);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(w * 0.26, h * 0.28, w * 0.48, h * 0.30),
            const Radius.circular(3),
          ),
          Paint()
            ..shader = LinearGradient(
              colors: online
                  ? [glass.brandOrbitStart, glass.brandOrbitEnd]
                  : [const Color(0xFF64748B), const Color(0xFF94A3B8)],
            ).createShader(monitor.outerRect),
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

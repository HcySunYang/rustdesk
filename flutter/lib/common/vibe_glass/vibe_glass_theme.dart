import 'dart:ui';

import 'package:flutter/material.dart';

/// Design tokens for VibeRemote's "Liquid Glass Cozy Sci-Fi" macOS theme.
///
/// Mirrors the Light ("Cloud Nebula Light") and Dark ("Deep Orbit Dark")
/// palettes defined in `docs/viberemote/design/macos-ui-spec.md` §2.1 & Figma `D01`.
class VibeGlassTheme extends ThemeExtension<VibeGlassTheme> {
  const VibeGlassTheme({
    required this.brightness,
    required this.windowBg,
    required this.auroraPrimary,
    required this.auroraSecondary,
    required this.auroraMint,
    required this.glassSurface,
    required this.glassElevated,
    required this.glassBorderInner,
    required this.glassBorderOuter,
    required this.glassShadow,
    required this.brandOrbitStart,
    required this.brandOrbitEnd,
    required this.brandSoft,
    required this.mint,
    required this.mintSoft,
    required this.coral,
    required this.coralSoft,
    required this.amber,
    required this.amberSoft,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.divider,
    this.windowRadius = 20.0,
    this.cardRadius = 22.0,
    this.panelRadius = 24.0,
    this.controlRadius = 12.0,
    this.pillRadius = 999.0,
    this.surfaceBlur = 24.0,
    this.elevatedBlur = 32.0,
  });

  final Brightness brightness;
  final Color windowBg;
  final Color auroraPrimary;
  final Color auroraSecondary;
  final Color auroraMint;
  final Color glassSurface;
  final Color glassElevated;
  final Color glassBorderInner;
  final Color glassBorderOuter;
  final Color glassShadow;
  final Color brandOrbitStart;
  final Color brandOrbitEnd;
  final Color brandSoft;
  final Color mint;
  final Color mintSoft;
  final Color coral;
  final Color coralSoft;
  final Color amber;
  final Color amberSoft;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color divider;

  final double windowRadius;
  final double cardRadius;
  final double panelRadius;
  final double controlRadius;
  final double pillRadius;
  final double surfaceBlur;
  final double elevatedBlur;

  bool get isDark => brightness == Brightness.dark;

  LinearGradient get orbitGradient => LinearGradient(
        colors: [brandOrbitStart, brandOrbitEnd],
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
      );

  TextStyle monoStyle({
    double fontSize = 12,
    Color? color,
    FontWeight fontWeight = FontWeight.w500,
    double? height,
  }) {
    return TextStyle(
      fontFamily: 'SF Mono',
      fontFamilyFallback: const [
        'JetBrains Mono',
        'Menlo',
        'Monaco',
        'monospace',
      ],
      fontSize: fontSize,
      fontWeight: fontWeight,
      height: height,
      color: color ?? textSecondary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }

  static const VibeGlassTheme light = VibeGlassTheme(
    brightness: Brightness.light,
    windowBg: Color(0xFFF3F6FC),
    auroraPrimary: Color(0xFFDDF4FF),
    auroraSecondary: Color(0xFFEDE7FF),
    auroraMint: Color(0xFFDFFBF2),
    glassSurface: Color.fromRGBO(255, 255, 255, 0.72),
    glassElevated: Color.fromRGBO(255, 255, 255, 0.86),
    glassBorderInner: Color.fromRGBO(255, 255, 255, 0.75),
    glassBorderOuter: Color.fromRGBO(15, 23, 42, 0.08),
    glassShadow: Color.fromRGBO(15, 23, 42, 0.06),
    brandOrbitStart: Color(0xFF6366F1),
    brandOrbitEnd: Color(0xFF38BDF8),
    brandSoft: Color.fromRGBO(99, 102, 241, 0.10),
    mint: Color(0xFF10B981),
    mintSoft: Color(0xFFE6FBF3),
    coral: Color(0xFFFB7185),
    coralSoft: Color(0xFFFFF1F2),
    amber: Color(0xFFF59E0B),
    amberSoft: Color(0xFFFFFBEB),
    textPrimary: Color(0xFF0F172A),
    textSecondary: Color(0xFF475569),
    textMuted: Color(0xFF94A3B8),
    divider: Color.fromRGBO(15, 23, 42, 0.07),
  );

  static const VibeGlassTheme dark = VibeGlassTheme(
    brightness: Brightness.dark,
    windowBg: Color(0xFF0E1320),
    auroraPrimary: Color(0xFF192B4D),
    auroraSecondary: Color(0xFF261C45),
    auroraMint: Color(0xFF102A34),
    glassSurface: Color.fromRGBO(28, 36, 56, 0.68),
    glassElevated: Color.fromRGBO(38, 49, 74, 0.80),
    glassBorderInner: Color.fromRGBO(255, 255, 255, 0.16),
    glassBorderOuter: Color.fromRGBO(2, 6, 23, 0.48),
    glassShadow: Color.fromRGBO(2, 6, 23, 0.38),
    brandOrbitStart: Color(0xFF818CF8),
    brandOrbitEnd: Color(0xFF2DD4BF),
    brandSoft: Color.fromRGBO(129, 140, 248, 0.18),
    mint: Color(0xFF34D399),
    mintSoft: Color.fromRGBO(52, 211, 153, 0.16),
    coral: Color(0xFFFDA4AF),
    coralSoft: Color.fromRGBO(251, 113, 133, 0.16),
    amber: Color(0xFFFBBF24),
    amberSoft: Color.fromRGBO(251, 191, 36, 0.16),
    textPrimary: Color(0xFFF1F5F9),
    textSecondary: Color(0xFF94A3B8),
    textMuted: Color(0xFF64748B),
    divider: Color.fromRGBO(255, 255, 255, 0.08),
  );

  /// Safely resolves the [VibeGlassTheme] from the nearest [Theme], falling
  /// back to [light] or [dark] by brightness when tests build a bare [ThemeData].
  static VibeGlassTheme of(BuildContext context) {
    final theme = Theme.of(context);
    final ext = theme.extension<VibeGlassTheme>();
    if (ext != null) return ext;
    return theme.brightness == Brightness.dark ? dark : light;
  }

  @override
  VibeGlassTheme copyWith({
    Brightness? brightness,
    Color? windowBg,
    Color? auroraPrimary,
    Color? auroraSecondary,
    Color? auroraMint,
    Color? glassSurface,
    Color? glassElevated,
    Color? glassBorderInner,
    Color? glassBorderOuter,
    Color? glassShadow,
    Color? brandOrbitStart,
    Color? brandOrbitEnd,
    Color? brandSoft,
    Color? mint,
    Color? mintSoft,
    Color? coral,
    Color? coralSoft,
    Color? amber,
    Color? amberSoft,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? divider,
    double? windowRadius,
    double? cardRadius,
    double? panelRadius,
    double? controlRadius,
    double? pillRadius,
    double? surfaceBlur,
    double? elevatedBlur,
  }) {
    return VibeGlassTheme(
      brightness: brightness ?? this.brightness,
      windowBg: windowBg ?? this.windowBg,
      auroraPrimary: auroraPrimary ?? this.auroraPrimary,
      auroraSecondary: auroraSecondary ?? this.auroraSecondary,
      auroraMint: auroraMint ?? this.auroraMint,
      glassSurface: glassSurface ?? this.glassSurface,
      glassElevated: glassElevated ?? this.glassElevated,
      glassBorderInner: glassBorderInner ?? this.glassBorderInner,
      glassBorderOuter: glassBorderOuter ?? this.glassBorderOuter,
      glassShadow: glassShadow ?? this.glassShadow,
      brandOrbitStart: brandOrbitStart ?? this.brandOrbitStart,
      brandOrbitEnd: brandOrbitEnd ?? this.brandOrbitEnd,
      brandSoft: brandSoft ?? this.brandSoft,
      mint: mint ?? this.mint,
      mintSoft: mintSoft ?? this.mintSoft,
      coral: coral ?? this.coral,
      coralSoft: coralSoft ?? this.coralSoft,
      amber: amber ?? this.amber,
      amberSoft: amberSoft ?? this.amberSoft,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      divider: divider ?? this.divider,
      windowRadius: windowRadius ?? this.windowRadius,
      cardRadius: cardRadius ?? this.cardRadius,
      panelRadius: panelRadius ?? this.panelRadius,
      controlRadius: controlRadius ?? this.controlRadius,
      pillRadius: pillRadius ?? this.pillRadius,
      surfaceBlur: surfaceBlur ?? this.surfaceBlur,
      elevatedBlur: elevatedBlur ?? this.elevatedBlur,
    );
  }

  @override
  VibeGlassTheme lerp(ThemeExtension<VibeGlassTheme>? other, double t) {
    if (other is! VibeGlassTheme) return this;
    return VibeGlassTheme(
      brightness: t < 0.5 ? brightness : other.brightness,
      windowBg: Color.lerp(windowBg, other.windowBg, t) ?? windowBg,
      auroraPrimary:
          Color.lerp(auroraPrimary, other.auroraPrimary, t) ?? auroraPrimary,
      auroraSecondary: Color.lerp(auroraSecondary, other.auroraSecondary, t) ??
          auroraSecondary,
      auroraMint: Color.lerp(auroraMint, other.auroraMint, t) ?? auroraMint,
      glassSurface:
          Color.lerp(glassSurface, other.glassSurface, t) ?? glassSurface,
      glassElevated:
          Color.lerp(glassElevated, other.glassElevated, t) ?? glassElevated,
      glassBorderInner:
          Color.lerp(glassBorderInner, other.glassBorderInner, t) ??
              glassBorderInner,
      glassBorderOuter:
          Color.lerp(glassBorderOuter, other.glassBorderOuter, t) ??
              glassBorderOuter,
      glassShadow:
          Color.lerp(glassShadow, other.glassShadow, t) ?? glassShadow,
      brandOrbitStart: Color.lerp(brandOrbitStart, other.brandOrbitStart, t) ??
          brandOrbitStart,
      brandOrbitEnd:
          Color.lerp(brandOrbitEnd, other.brandOrbitEnd, t) ?? brandOrbitEnd,
      brandSoft: Color.lerp(brandSoft, other.brandSoft, t) ?? brandSoft,
      mint: Color.lerp(mint, other.mint, t) ?? mint,
      mintSoft: Color.lerp(mintSoft, other.mintSoft, t) ?? mintSoft,
      coral: Color.lerp(coral, other.coral, t) ?? coral,
      coralSoft: Color.lerp(coralSoft, other.coralSoft, t) ?? coralSoft,
      amber: Color.lerp(amber, other.amber, t) ?? amber,
      amberSoft: Color.lerp(amberSoft, other.amberSoft, t) ?? amberSoft,
      textPrimary:
          Color.lerp(textPrimary, other.textPrimary, t) ?? textPrimary,
      textSecondary:
          Color.lerp(textSecondary, other.textSecondary, t) ?? textSecondary,
      textMuted: Color.lerp(textMuted, other.textMuted, t) ?? textMuted,
      divider: Color.lerp(divider, other.divider, t) ?? divider,
      windowRadius: lerpDouble(windowRadius, other.windowRadius, t) ??
          windowRadius,
      cardRadius: lerpDouble(cardRadius, other.cardRadius, t) ?? cardRadius,
      panelRadius: lerpDouble(panelRadius, other.panelRadius, t) ?? panelRadius,
      controlRadius:
          lerpDouble(controlRadius, other.controlRadius, t) ?? controlRadius,
      pillRadius: lerpDouble(pillRadius, other.pillRadius, t) ?? pillRadius,
      surfaceBlur: lerpDouble(surfaceBlur, other.surfaceBlur, t) ?? surfaceBlur,
      elevatedBlur:
          lerpDouble(elevatedBlur, other.elevatedBlur, t) ?? elevatedBlur,
    );
  }
}

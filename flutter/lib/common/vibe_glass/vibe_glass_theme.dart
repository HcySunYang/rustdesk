import 'dart:ui';

import 'package:flutter/material.dart';

/// Design tokens for VibeRemote's "Pure Apple Liquid Glass V2.1" theme
/// (Obsidian Crystal × Frosted Titanium Silver, zero purple / zero generic blue).
///
/// Mirrors the Light (Titanium Pearl), Dark (Deep Space Obsidian), and
/// Always-Dark Cinema (iOS remote darkroom) palettes specified in
/// `docs/viberemote/design/pure-liquid-glass-v2-spec.md` §1.3 & Figma `S00`.
class VibeGlassTheme extends ThemeExtension<VibeGlassTheme> {
  const VibeGlassTheme({
    required this.brightness,
    required this.windowBg,
    required this.surfaceCard,
    required this.surfaceInset,
    required this.glassSidebar,
    required this.glassDockStart,
    required this.glassDockEnd,
    required this.auroraPrimary,
    required this.auroraSecondary,
    required this.auroraMint,
    required this.glassSurface,
    required this.glassElevated,
    required this.glassBorderInner,
    required this.glassBorderOuter,
    required this.glassShadow,
    required this.primaryCtaStart,
    required this.primaryCtaEnd,
    required this.primaryCtaFg,
    required this.primaryCtaTopHighlight,
    required this.secondaryBtnStart,
    required this.secondaryBtnEnd,
    required this.secondaryBtnBorder,
    required this.switchOnTrackStart,
    required this.switchOnTrackEnd,
    required this.switchOnThumb,
    required this.switchOffTrack,
    required this.keycapBgStart,
    required this.keycapBgEnd,
    required this.keycapBorder,
    required this.keycapBottomShadow,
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
    this.toastSurface = const Color.fromRGBO(22, 25, 34, 0.92),
    this.toastBorder = const Color.fromRGBO(255, 255, 255, 0.14),
    this.toastText = const Color(0xFFF3F4F6),
    this.windowRadius = 20.0,
    this.cardRadius = 22.0,
    this.panelRadius = 24.0,
    this.controlRadius = 12.0,
    this.pillRadius = 999.0,
    this.surfaceBlur = 24.0,
    this.elevatedBlur = 32.0,
  });

  final Brightness brightness;

  /// Main window / page canvas background (`#F6F7FB` Light / `#0F1117` Dark /
  /// `#000000` Cinema). Also exposed via [canvasBg].
  final Color windowBg;

  /// Elevated content card, device card, and dialog primary surface.
  final Color surfaceCard;

  /// Recessed container fill for settings groups, input slots, and code wells.
  final Color surfaceInset;

  /// macOS Tahoe floating detached sidebar frosted glass fill.
  final Color glassSidebar;

  /// Floating Liquid Glass command dock gradient endpoints.
  final Color glassDockStart;
  final Color glassDockEnd;

  /// Subtle monochrome ambient backdrop tint stops (zero violet/cyan neon).
  final Color auroraPrimary;
  final Color auroraSecondary;
  final Color auroraMint;

  final Color glassSurface;
  final Color glassElevated;
  final Color glassBorderInner;
  final Color glassBorderOuter;
  final Color glassShadow;

  /// Primary CTA smoked obsidian (Light) / frosted white crystal (Dark/Cinema).
  final Color primaryCtaStart;
  final Color primaryCtaEnd;
  final Color primaryCtaFg;
  final Color primaryCtaTopHighlight;

  /// Secondary micro-beveled frosted titanium button tokens.
  final Color secondaryBtnStart;
  final Color secondaryBtnEnd;
  final Color secondaryBtnBorder;

  /// Apple-style toggle switch tokens (Obsidian track in Light, Frosted Silver in Dark).
  final Color switchOnTrackStart;
  final Color switchOnTrackEnd;
  final Color switchOnThumb;
  final Color switchOffTrack;

  /// Physical Apple frosted keycap tokens (Settings & Virtual Keyboard).
  final Color keycapBgStart;
  final Color keycapBgEnd;
  final Color keycapBorder;
  final Color keycapBottomShadow;

  /// Monochrome brand accent tokens (Obsidian in Light, Frosted Crystal in Dark).
  /// Kept with legacy property names for seamless cross-module compatibility.
  final Color brandOrbitStart;
  final Color brandOrbitEnd;
  final Color brandSoft;

  /// Restrained real-time semantic colors (§1.2).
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

  /// Unified Obsidian translucent toast capsule tokens (§4.1 / Figma S08a-b & I08b).
  final Color toastSurface;
  final Color toastBorder;
  final Color toastText;

  final double windowRadius;
  final double cardRadius;
  final double panelRadius;
  final double controlRadius;
  final double pillRadius;
  final double surfaceBlur;
  final double elevatedBlur;

  bool get isDark => brightness == Brightness.dark;

  /// Spec §1.3 alias for [windowBg].
  Color get canvasBg => windowBg;

  /// Spec §1.3 alias for [divider].
  Color get borderHairline => divider;

  /// Primary CTA vertical gradient (Smoked Obsidian in Light, Frosted Crystal in Dark).
  LinearGradient get primaryCtaGradient => LinearGradient(
        colors: [primaryCtaStart, primaryCtaEnd],
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
      );

  /// Backward-compatible alias for [primaryCtaGradient].
  LinearGradient get orbitGradient => primaryCtaGradient;

  /// Secondary micro-beveled frosted titanium button gradient.
  LinearGradient get secondaryBtnGradient => LinearGradient(
        colors: [secondaryBtnStart, secondaryBtnEnd],
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
      );

  /// Floating Liquid Glass dock gradient.
  LinearGradient get glassDockGradient => LinearGradient(
        colors: [glassDockStart, glassDockEnd],
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
      );

  /// Active toggle switch track gradient.
  LinearGradient get switchOnGradient => LinearGradient(
        colors: [switchOnTrackStart, switchOnTrackEnd],
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
      );

  /// Physical Apple keycap gradient.
  LinearGradient get keycapGradient => LinearGradient(
        colors: [keycapBgStart, keycapBgEnd],
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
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

  /// Light · Titanium Pearl Frosted Glass (§1.3).
  static const VibeGlassTheme light = VibeGlassTheme(
    brightness: Brightness.light,
    windowBg: Color(0xFFF6F7FB),
    surfaceCard: Color(0xFFFFFFFF),
    surfaceInset: Color(0xFFF3F4F8),
    glassSidebar: Color.fromRGBO(255, 255, 255, 0.78),
    glassDockStart: Color.fromRGBO(255, 255, 255, 0.84),
    glassDockEnd: Color.fromRGBO(243, 244, 248, 0.78),
    auroraPrimary: Color(0xFFEEF0F6),
    auroraSecondary: Color(0xFFE9ECF3),
    auroraMint: Color(0xFFEDF4F1),
    glassSurface: Color.fromRGBO(255, 255, 255, 0.80),
    glassElevated: Color.fromRGBO(255, 255, 255, 0.94),
    glassBorderInner: Color.fromRGBO(255, 255, 255, 0.82),
    glassBorderOuter: Color.fromRGBO(15, 23, 42, 0.08),
    glassShadow: Color.fromRGBO(15, 23, 42, 0.06),
    primaryCtaStart: Color(0xFF2C2F36),
    primaryCtaEnd: Color(0xFF15171C),
    primaryCtaFg: Color(0xFFFFFFFF),
    primaryCtaTopHighlight: Color.fromRGBO(255, 255, 255, 0.26),
    secondaryBtnStart: Color(0xFFFFFFFF),
    secondaryBtnEnd: Color(0xFFEFF1F5),
    secondaryBtnBorder: Color.fromRGBO(0, 0, 0, 0.10),
    switchOnTrackStart: Color(0xFF2B2E35),
    switchOnTrackEnd: Color(0xFF16181D),
    switchOnThumb: Color(0xFFFFFFFF),
    switchOffTrack: Color.fromRGBO(15, 23, 42, 0.16),
    keycapBgStart: Color(0xFFFFFFFF),
    keycapBgEnd: Color(0xFFF3F4F6),
    keycapBorder: Color.fromRGBO(15, 23, 42, 0.11),
    keycapBottomShadow: Color.fromRGBO(15, 23, 42, 0.16),
    brandOrbitStart: Color(0xFF1F2229),
    brandOrbitEnd: Color(0xFF15171C),
    brandSoft: Color.fromRGBO(17, 19, 24, 0.06),
    mint: Color(0xFF059669),
    mintSoft: Color(0xFFECFDF5),
    coral: Color(0xFFE11D48),
    coralSoft: Color(0xFFFFF1F2),
    amber: Color(0xFFB45309),
    amberSoft: Color(0xFFFFFBEB),
    textPrimary: Color(0xFF111318),
    textSecondary: Color(0xFF525866),
    textMuted: Color(0xFF7E8492),
    divider: Color.fromRGBO(15, 23, 42, 0.07),
  );

  /// Dark · Deep Space Obsidian Frosted Glass (§1.3).
  static const VibeGlassTheme dark = VibeGlassTheme(
    brightness: Brightness.dark,
    windowBg: Color(0xFF0F1117),
    surfaceCard: Color(0xFF161922),
    surfaceInset: Color(0xFF1B1F2B),
    glassSidebar: Color.fromRGBO(22, 25, 35, 0.90),
    glassDockStart: Color.fromRGBO(35, 38, 46, 0.78),
    glassDockEnd: Color.fromRGBO(22, 24, 30, 0.84),
    auroraPrimary: Color(0xFF171B24),
    auroraSecondary: Color(0xFF13161E),
    auroraMint: Color(0xFF111B1D),
    glassSurface: Color.fromRGBO(22, 25, 34, 0.84),
    glassElevated: Color.fromRGBO(28, 32, 43, 0.94),
    glassBorderInner: Color.fromRGBO(255, 255, 255, 0.12),
    glassBorderOuter: Color.fromRGBO(255, 255, 255, 0.09),
    glassShadow: Color.fromRGBO(0, 0, 0, 0.44),
    primaryCtaStart: Color.fromRGBO(255, 255, 255, 0.95),
    primaryCtaEnd: Color.fromRGBO(229, 231, 235, 0.90),
    primaryCtaFg: Color(0xFF111318),
    primaryCtaTopHighlight: Color.fromRGBO(255, 255, 255, 0.48),
    secondaryBtnStart: Color.fromRGBO(255, 255, 255, 0.11),
    secondaryBtnEnd: Color.fromRGBO(255, 255, 255, 0.08),
    secondaryBtnBorder: Color.fromRGBO(255, 255, 255, 0.16),
    switchOnTrackStart: Color(0xFFE5E7EB),
    switchOnTrackEnd: Color(0xFFD1D5DB),
    switchOnThumb: Color(0xFF141519),
    switchOffTrack: Color.fromRGBO(255, 255, 255, 0.16),
    keycapBgStart: Color(0xFF262A35),
    keycapBgEnd: Color(0xFF1F222C),
    keycapBorder: Color.fromRGBO(255, 255, 255, 0.09),
    keycapBottomShadow: Color.fromRGBO(0, 0, 0, 0.50),
    brandOrbitStart: Color(0xFFF3F4F6),
    brandOrbitEnd: Color(0xFFD1D5DB),
    brandSoft: Color.fromRGBO(255, 255, 255, 0.10),
    mint: Color(0xFF34D399),
    mintSoft: Color.fromRGBO(52, 211, 153, 0.15),
    coral: Color(0xFFFB7185),
    coralSoft: Color.fromRGBO(251, 113, 133, 0.15),
    amber: Color(0xFFFBBF24),
    amberSoft: Color.fromRGBO(251, 191, 36, 0.15),
    textPrimary: Color(0xFFF3F4F6),
    textSecondary: Color(0xFF9CA3AF),
    textMuted: Color(0xFF6B7280),
    divider: Color.fromRGBO(255, 255, 255, 0.09),
  );

  /// Always-Dark Cinema · Pure OLED Darkroom for iOS / iPadOS remote sessions (§1.3).
  static const VibeGlassTheme cinema = VibeGlassTheme(
    brightness: Brightness.dark,
    windowBg: Color(0xFF000000),
    surfaceCard: Color.fromRGBO(26, 29, 36, 0.97),
    surfaceInset: Color(0xFF232630),
    glassSidebar: Color.fromRGBO(18, 20, 26, 0.94),
    glassDockStart: Color(0xFF0C0E12),
    glassDockEnd: Color(0xFF0C0E12),
    auroraPrimary: Color(0xFF000000),
    auroraSecondary: Color(0xFF000000),
    auroraMint: Color(0xFF000000),
    glassSurface: Color.fromRGBO(26, 29, 36, 0.94),
    glassElevated: Color.fromRGBO(35, 38, 48, 0.97),
    glassBorderInner: Color.fromRGBO(255, 255, 255, 0.12),
    glassBorderOuter: Color.fromRGBO(255, 255, 255, 0.10),
    glassShadow: Color.fromRGBO(0, 0, 0, 0.65),
    primaryCtaStart: Color.fromRGBO(255, 255, 255, 0.95),
    primaryCtaEnd: Color.fromRGBO(229, 231, 235, 0.90),
    primaryCtaFg: Color(0xFF111318),
    primaryCtaTopHighlight: Color.fromRGBO(255, 255, 255, 0.48),
    secondaryBtnStart: Color.fromRGBO(255, 255, 255, 0.09),
    secondaryBtnEnd: Color.fromRGBO(255, 255, 255, 0.07),
    secondaryBtnBorder: Color.fromRGBO(255, 255, 255, 0.12),
    switchOnTrackStart: Color(0xFFE5E7EB),
    switchOnTrackEnd: Color(0xFFD1D5DB),
    switchOnThumb: Color(0xFF111318),
    switchOffTrack: Color.fromRGBO(255, 255, 255, 0.14),
    keycapBgStart: Color(0xFF262934),
    keycapBgEnd: Color(0xFF20232D),
    keycapBorder: Color.fromRGBO(255, 255, 255, 0.10),
    keycapBottomShadow: Color.fromRGBO(0, 0, 0, 0.58),
    brandOrbitStart: Color(0xFFFFFFFF),
    brandOrbitEnd: Color(0xFFE5E7EB),
    brandSoft: Color.fromRGBO(255, 255, 255, 0.10),
    mint: Color(0xFF34D399),
    mintSoft: Color.fromRGBO(52, 211, 153, 0.16),
    coral: Color(0xFFFB7185),
    coralSoft: Color.fromRGBO(251, 113, 133, 0.16),
    amber: Color(0xFFFBBF24),
    amberSoft: Color.fromRGBO(251, 191, 36, 0.16),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xFF9CA3AF),
    textMuted: Color(0xFF6B7280),
    divider: Color.fromRGBO(255, 255, 255, 0.10),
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
    Color? surfaceCard,
    Color? surfaceInset,
    Color? glassSidebar,
    Color? glassDockStart,
    Color? glassDockEnd,
    Color? auroraPrimary,
    Color? auroraSecondary,
    Color? auroraMint,
    Color? glassSurface,
    Color? glassElevated,
    Color? glassBorderInner,
    Color? glassBorderOuter,
    Color? glassShadow,
    Color? primaryCtaStart,
    Color? primaryCtaEnd,
    Color? primaryCtaFg,
    Color? primaryCtaTopHighlight,
    Color? secondaryBtnStart,
    Color? secondaryBtnEnd,
    Color? secondaryBtnBorder,
    Color? switchOnTrackStart,
    Color? switchOnTrackEnd,
    Color? switchOnThumb,
    Color? switchOffTrack,
    Color? keycapBgStart,
    Color? keycapBgEnd,
    Color? keycapBorder,
    Color? keycapBottomShadow,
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
    Color? toastSurface,
    Color? toastBorder,
    Color? toastText,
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
      surfaceCard: surfaceCard ?? this.surfaceCard,
      surfaceInset: surfaceInset ?? this.surfaceInset,
      glassSidebar: glassSidebar ?? this.glassSidebar,
      glassDockStart: glassDockStart ?? this.glassDockStart,
      glassDockEnd: glassDockEnd ?? this.glassDockEnd,
      auroraPrimary: auroraPrimary ?? this.auroraPrimary,
      auroraSecondary: auroraSecondary ?? this.auroraSecondary,
      auroraMint: auroraMint ?? this.auroraMint,
      glassSurface: glassSurface ?? this.glassSurface,
      glassElevated: glassElevated ?? this.glassElevated,
      glassBorderInner: glassBorderInner ?? this.glassBorderInner,
      glassBorderOuter: glassBorderOuter ?? this.glassBorderOuter,
      glassShadow: glassShadow ?? this.glassShadow,
      primaryCtaStart: primaryCtaStart ?? this.primaryCtaStart,
      primaryCtaEnd: primaryCtaEnd ?? this.primaryCtaEnd,
      primaryCtaFg: primaryCtaFg ?? this.primaryCtaFg,
      primaryCtaTopHighlight:
          primaryCtaTopHighlight ?? this.primaryCtaTopHighlight,
      secondaryBtnStart: secondaryBtnStart ?? this.secondaryBtnStart,
      secondaryBtnEnd: secondaryBtnEnd ?? this.secondaryBtnEnd,
      secondaryBtnBorder: secondaryBtnBorder ?? this.secondaryBtnBorder,
      switchOnTrackStart: switchOnTrackStart ?? this.switchOnTrackStart,
      switchOnTrackEnd: switchOnTrackEnd ?? this.switchOnTrackEnd,
      switchOnThumb: switchOnThumb ?? this.switchOnThumb,
      switchOffTrack: switchOffTrack ?? this.switchOffTrack,
      keycapBgStart: keycapBgStart ?? this.keycapBgStart,
      keycapBgEnd: keycapBgEnd ?? this.keycapBgEnd,
      keycapBorder: keycapBorder ?? this.keycapBorder,
      keycapBottomShadow: keycapBottomShadow ?? this.keycapBottomShadow,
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
      toastSurface: toastSurface ?? this.toastSurface,
      toastBorder: toastBorder ?? this.toastBorder,
      toastText: toastText ?? this.toastText,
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
      surfaceCard: Color.lerp(surfaceCard, other.surfaceCard, t) ?? surfaceCard,
      surfaceInset:
          Color.lerp(surfaceInset, other.surfaceInset, t) ?? surfaceInset,
      glassSidebar:
          Color.lerp(glassSidebar, other.glassSidebar, t) ?? glassSidebar,
      glassDockStart:
          Color.lerp(glassDockStart, other.glassDockStart, t) ?? glassDockStart,
      glassDockEnd:
          Color.lerp(glassDockEnd, other.glassDockEnd, t) ?? glassDockEnd,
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
      primaryCtaStart: Color.lerp(primaryCtaStart, other.primaryCtaStart, t) ??
          primaryCtaStart,
      primaryCtaEnd:
          Color.lerp(primaryCtaEnd, other.primaryCtaEnd, t) ?? primaryCtaEnd,
      primaryCtaFg:
          Color.lerp(primaryCtaFg, other.primaryCtaFg, t) ?? primaryCtaFg,
      primaryCtaTopHighlight:
          Color.lerp(primaryCtaTopHighlight, other.primaryCtaTopHighlight, t) ??
              primaryCtaTopHighlight,
      secondaryBtnStart:
          Color.lerp(secondaryBtnStart, other.secondaryBtnStart, t) ??
              secondaryBtnStart,
      secondaryBtnEnd: Color.lerp(secondaryBtnEnd, other.secondaryBtnEnd, t) ??
          secondaryBtnEnd,
      secondaryBtnBorder:
          Color.lerp(secondaryBtnBorder, other.secondaryBtnBorder, t) ??
              secondaryBtnBorder,
      switchOnTrackStart:
          Color.lerp(switchOnTrackStart, other.switchOnTrackStart, t) ??
              switchOnTrackStart,
      switchOnTrackEnd:
          Color.lerp(switchOnTrackEnd, other.switchOnTrackEnd, t) ??
              switchOnTrackEnd,
      switchOnThumb:
          Color.lerp(switchOnThumb, other.switchOnThumb, t) ?? switchOnThumb,
      switchOffTrack:
          Color.lerp(switchOffTrack, other.switchOffTrack, t) ?? switchOffTrack,
      keycapBgStart:
          Color.lerp(keycapBgStart, other.keycapBgStart, t) ?? keycapBgStart,
      keycapBgEnd: Color.lerp(keycapBgEnd, other.keycapBgEnd, t) ?? keycapBgEnd,
      keycapBorder:
          Color.lerp(keycapBorder, other.keycapBorder, t) ?? keycapBorder,
      keycapBottomShadow:
          Color.lerp(keycapBottomShadow, other.keycapBottomShadow, t) ??
              keycapBottomShadow,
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
      toastSurface:
          Color.lerp(toastSurface, other.toastSurface, t) ?? toastSurface,
      toastBorder: Color.lerp(toastBorder, other.toastBorder, t) ?? toastBorder,
      toastText: Color.lerp(toastText, other.toastText, t) ?? toastText,
      windowRadius:
          lerpDouble(windowRadius, other.windowRadius, t) ?? windowRadius,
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

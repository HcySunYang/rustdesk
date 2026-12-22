import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_quality_panel.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000120');

class _FakeFfiModel extends FfiModel {
  _FakeFfiModel(super.parent);
}

class _FakeFFI implements FFI {
  @override
  UuidValue get sessionId => _testSessionId;

  @override
  late final _FakeFfiModel ffiModel = _FakeFfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockTargetFpsBridge implements VibeQualitySessionBridge {
  final Map<String, String> peerOptions = {};
  final List<String> callLog = [];
  String? imageQuality;
  int? customFps;
  int changePreferCodecCalls = 0;
  bool showQualityMonitor = false;

  @override
  Future<String> getPeerOption(String name) async => peerOptions[name] ?? '';

  @override
  Future<void> setPeerOption(String name, String value) async {
    peerOptions[name] = value;
    callLog.add('peerOption:$name=$value');
  }

  @override
  Future<String?> getImageQuality() async => imageQuality;

  @override
  Future<void> setImageQuality(String value) async {
    imageQuality = value;
    callLog.add('imageQuality:$value');
  }

  @override
  Future<void> setCustomFps(int fps) async {
    customFps = fps;
    peerOptions[kOptionCustomFps] = '$fps';
    callLog.add('customFps:$fps');
  }

  @override
  Future<void> changePreferCodec() async {
    changePreferCodecCalls++;
    callLog.add('changePreferCodec');
  }

  @override
  Future<void> toggleShowQualityMonitor() async {
    showQualityMonitor = !showQualityMonitor;
    callLog.add('toggleHud:$showQualityMonitor');
  }

  @override
  bool getShowQualityMonitorSync() => showQualityMonitor;
}

void main() {
  group('VibeTargetFps enum, resolution & bridge helpers', () {
    test('parses exact and nearby valid FPS tiers and falls back on empty/invalid', () {
      expect(kVibePromotionMinBitrateMbps, 25);
      expect(VibeTargetFps.fps30.fps, 30);
      expect(VibeTargetFps.fps60.fps, 60);
      expect(VibeTargetFps.fps120.fps, 120);

      // Exact values
      expect(VibeTargetFps.tryParse('30'), VibeTargetFps.fps30);
      expect(VibeTargetFps.tryParse('60'), VibeTargetFps.fps60);
      expect(VibeTargetFps.tryParse('120'), VibeTargetFps.fps120);
      expect(VibeTargetFps.tryParse('  120  '), VibeTargetFps.fps120);

      // Nearby valid values classified to nearest tier
      expect(VibeTargetFps.tryParse('24'), VibeTargetFps.fps30);
      expect(VibeTargetFps.tryParse('44'), VibeTargetFps.fps30);
      expect(VibeTargetFps.tryParse('45'), VibeTargetFps.fps60);
      expect(VibeTargetFps.tryParse('75'), VibeTargetFps.fps60);
      expect(VibeTargetFps.tryParse('90'), VibeTargetFps.fps120);
      expect(VibeTargetFps.tryParse('144'), VibeTargetFps.fps120);

      // Invalid / empty values
      expect(VibeTargetFps.tryParse(null), isNull);
      expect(VibeTargetFps.tryParse(''), isNull);
      expect(VibeTargetFps.tryParse('   '), isNull);
      expect(VibeTargetFps.tryParse('0'), isNull);
      expect(VibeTargetFps.tryParse('-60'), isNull);
      expect(VibeTargetFps.tryParse('abc'), isNull);
      expect(VibeTargetFps.tryParse('999'), isNull);

      // resolve falls back to preset default FPS
      expect(
        VibeTargetFps.resolve(
          savedCustomFps: '120',
          fallbackPreset: VibeQualityPreset.lowBandwidth,
        ),
        VibeTargetFps.fps120,
      );
      expect(
        VibeTargetFps.resolve(
          savedCustomFps: '',
          fallbackPreset: VibeQualityPreset.lowBandwidth,
        ),
        VibeTargetFps.fps30,
      );
      expect(
        VibeTargetFps.resolve(
          savedCustomFps: null,
          fallbackPreset: VibeQualityPreset.balanced,
        ),
        VibeTargetFps.fps60,
      );
      expect(
        VibeTargetFps.resolve(
          savedCustomFps: 'invalid',
          fallbackPreset: VibeQualityPreset.codeClarity,
        ),
        VibeTargetFps.fps60,
      );

      // Localized short titles
      expect(VibeTargetFps.fps30.localizedShortTitle(VibeL10n.zhCn), '30 fps');
      expect(VibeTargetFps.fps60.localizedShortTitle(VibeL10n.zhCn), '60 fps');
      expect(
        VibeTargetFps.fps120.localizedShortTitle(VibeL10n.zhCn),
        '120 fps',
      );
      expect(VibeTargetFps.fps30.localizedShortTitle(VibeL10n.en), '30 fps');
      expect(VibeTargetFps.fps60.localizedShortTitle(VibeL10n.en), '60 fps');
      expect(VibeTargetFps.fps120.localizedShortTitle(VibeL10n.en), '120 fps');
    });

    test('applyVibeTargetFps bumps low bitrate (<20 Mbps) to 25 Mbps on 120 fps and preserves >=20 Mbps', () async {
      final bridge = _MockTargetFpsBridge();
      bridge.peerOptions[kOptionMaxBitrateMbps] = '12';

      // Selecting 120 fps with 12 Mbps auto-raises bitrate ceiling to 25 Mbps.
      final bumped = await applyVibeTargetFps(
        bridge: bridge,
        targetFps: VibeTargetFps.fps120,
        currentMaxBitrateMbps: 12,
      );
      expect(bumped, 25);
      expect(bridge.customFps, 120);
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '25');
      expect(
        bridge.callLog,
        ['customFps:120', 'peerOption:$kOptionMaxBitrateMbps=25'],
      );

      // Boundary: 19 Mbps also auto-raises to 25 Mbps.
      bridge.callLog.clear();
      bridge.peerOptions[kOptionMaxBitrateMbps] = '19';
      expect(
        await applyVibeTargetFps(
          bridge: bridge,
          targetFps: VibeTargetFps.fps120,
          currentMaxBitrateMbps: 19,
        ),
        25,
      );
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '25');

      // High bitrate (40 Mbps) stays untouched.
      bridge.callLog.clear();
      bridge.peerOptions[kOptionMaxBitrateMbps] = '40';
      final unchanged40 = await applyVibeTargetFps(
        bridge: bridge,
        targetFps: VibeTargetFps.fps120,
        currentMaxBitrateMbps: 40,
      );
      expect(unchanged40, isNull);
      expect(bridge.customFps, 120);
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '40');
      expect(bridge.callLog, ['customFps:120']);

      // Exact threshold (20 Mbps) stays untouched.
      bridge.callLog.clear();
      bridge.peerOptions[kOptionMaxBitrateMbps] = '20';
      expect(
        await applyVibeTargetFps(
          bridge: bridge,
          targetFps: VibeTargetFps.fps120,
          currentMaxBitrateMbps: 20,
        ),
        isNull,
      );
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '20');

      // Null currentMaxBitrateMbps leaves bitrate untouched.
      bridge.callLog.clear();
      expect(
        await applyVibeTargetFps(
          bridge: bridge,
          targetFps: VibeTargetFps.fps120,
        ),
        isNull,
      );
      expect(bridge.callLog, ['customFps:120']);

      // Selecting 30 fps or 60 fps never raises bitrate even when <20 Mbps.
      bridge.callLog.clear();
      bridge.peerOptions[kOptionMaxBitrateMbps] = '6';
      expect(
        await applyVibeTargetFps(
          bridge: bridge,
          targetFps: VibeTargetFps.fps60,
          currentMaxBitrateMbps: 6,
        ),
        isNull,
      );
      expect(bridge.customFps, 60);
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '6');
      expect(bridge.callLog, ['customFps:60']);

      // loadVibeQualitySettings reads custom-fps from peer options.
      bridge.peerOptions[kOptionVibeQualityPreset] = 'balanced';
      bridge.peerOptions[kOptionCustomFps] = '120';
      bridge.peerOptions[kOptionMaxBitrateMbps] = '25';
      final loaded = await loadVibeQualitySettings(bridge: bridge);
      expect(loaded.preset, VibeQualityPreset.balanced);
      expect(loaded.targetFps, VibeTargetFps.fps120);
      expect(loaded.maxBitrateMbps, 25);
    });

    test('isVibePromotion120FpsEligibleClientSide enforces non-codeClarity + native Metal', () {
      expect(
        isVibePromotion120FpsEligibleClientSide(
          preset: VibeQualityPreset.balanced,
          nativeMetalCanvasEnabled: true,
        ),
        isTrue,
      );
      expect(
        isVibePromotion120FpsEligibleClientSide(
          preset: VibeQualityPreset.lowBandwidth,
          nativeMetalCanvasEnabled: true,
        ),
        isTrue,
      );
      expect(
        isVibePromotion120FpsEligibleClientSide(
          preset: VibeQualityPreset.codeClarity,
          nativeMetalCanvasEnabled: true,
        ),
        isFalse,
      );
      expect(
        isVibePromotion120FpsEligibleClientSide(
          preset: VibeQualityPreset.balanced,
          nativeMetalCanvasEnabled: false,
        ),
        isFalse,
      );
      expect(
        isVibePromotion120FpsEligibleClientSide(
          preset: VibeQualityPreset.codeClarity,
          nativeMetalCanvasEnabled: false,
        ),
        isFalse,
      );
    });
  });

  group('VibeQualityPanel ProMotion 120 fps widget tests', () {
    testWidgets(
        'switches target FPS segments, bumps low bitrate slider on 120 fps, syncs on preset change, and shows all 3 bilingual hint states',
        (tester) async {
      final ffi = _FakeFFI();
      final model = ffi.qualityMonitorModel;
      final selectedFps = <VibeTargetFps>[];

      Future<void> pumpPanel({
        Key? panelKey,
        required bool showTargetFps,
        required VibeQualityPreset initialPreset,
        required int initialBitrate,
        required VibeTargetFps initialTargetFps,
        required bool nativeMetalEnabled,
        required ThemeData theme,
        required VibeLocale locale,
      }) async {
        await tester.pumpWidget(
          VibeL10nScope(
            locale: locale,
            child: MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Center(
                  child: SingleChildScrollView(
                    child: SizedBox(
                      width: 316,
                      child: VibeQualityPanel(
                        key: panelKey,
                        qualityMonitorModel: model,
                        initialPreset: initialPreset,
                        initialMaxBitrateMbps: initialBitrate,
                        onSelectPreset: (_, __) {},
                        onCommitMaxBitrateMbps: (_) {},
                        onToggleHud: (_) {},
                        showTargetFpsSelector: showTargetFps,
                        initialTargetFps: initialTargetFps,
                        onSelectTargetFps: selectedFps.add,
                        nativeMetalCanvasEnabled: nativeMetalEnabled,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Semantics semanticsOf(VibeTargetFps fps) => tester.widget<Semantics>(
            find
                .descendant(
                  of: find.byKey(VibeQualityPanel.targetFpsKey(fps)),
                  matching: find.byType(Semantics),
                )
                .first,
          );

      // Hidden when showTargetFpsSelector == false.
      await pumpPanel(
        showTargetFps: false,
        initialPreset: VibeQualityPreset.balanced,
        initialBitrate: 12,
        initialTargetFps: VibeTargetFps.fps60,
        nativeMetalEnabled: true,
        theme: MyTheme.lightTheme,
        locale: VibeLocale.zhCn,
      );
      expect(find.byKey(VibeQualityPanel.targetFpsSectionKey), findsNothing);

      // Visible at 60 fps -> ProMotion badge and 120 fps hint stay hidden.
      await pumpPanel(
        showTargetFps: true,
        initialPreset: VibeQualityPreset.balanced,
        initialBitrate: 12,
        initialTargetFps: VibeTargetFps.fps60,
        nativeMetalEnabled: true,
        theme: MyTheme.lightTheme,
        locale: VibeLocale.zhCn,
      );
      expect(find.byKey(VibeQualityPanel.targetFpsSectionKey), findsOneWidget);
      expect(find.text(VibeL10n.zhCn.qualityTargetFpsTitle), findsOneWidget);
      expect(
        find.byKey(VibeQualityPanel.targetFpsPromotionBadgeKey),
        findsNothing,
      );
      expect(find.byKey(VibeQualityPanel.targetFpsHintKey), findsNothing);
      expect(semanticsOf(VibeTargetFps.fps60).properties.selected, isTrue);

      // Tap 120 fps from 12 Mbps -> bumps slider UI to 25 Mbps & shows normal ProMotion hint.
      await tester.tap(find.byKey(VibeQualityPanel.targetFpsKey(VibeTargetFps.fps120)));
      await tester.pumpAndSettle();
      expect(selectedFps, [VibeTargetFps.fps120]);
      expect(semanticsOf(VibeTargetFps.fps120).properties.selected, isTrue);
      expect(
        find.byKey(VibeQualityPanel.targetFpsPromotionBadgeKey),
        findsOneWidget,
      );
      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey)).data,
        '25 Mbps',
      );
      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.targetFpsHintKey)).data,
        VibeL10n.zhCn.qualityTargetFps120Hint,
      );

      // Switch preset to lowBandwidth -> target FPS syncs to 30 fps and hides 120 fps hint/badge.
      await tester.tap(
        find.byKey(VibeQualityPanel.presetKey(VibeQualityPreset.lowBandwidth)),
      );
      await tester.pumpAndSettle();
      expect(semanticsOf(VibeTargetFps.fps30).properties.selected, isTrue);
      expect(
        find.byKey(VibeQualityPanel.targetFpsPromotionBadgeKey),
        findsNothing,
      );
      expect(find.byKey(VibeQualityPanel.targetFpsHintKey), findsNothing);

      // Switch preset to codeClarity -> target FPS syncs to 60 fps.
      await tester.tap(
        find.byKey(VibeQualityPanel.presetKey(VibeQualityPreset.codeClarity)),
      );
      await tester.pumpAndSettle();
      expect(semanticsOf(VibeTargetFps.fps60).properties.selected, isTrue);
      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey)).data,
        '30 Mbps',
      );

      // Tap 120 fps while on codeClarity (30 Mbps) -> keeps 30 Mbps & shows VP9 4:4:4 fallback hint.
      await tester.tap(find.byKey(VibeQualityPanel.targetFpsKey(VibeTargetFps.fps120)));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey)).data,
        '30 Mbps',
      );
      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.targetFpsHintKey)).data,
        VibeL10n.zhCn.qualityTargetFps120CodeClarityHint,
      );

      // All 3 hint states across Light/Dark & zh/en without overflow.
      final cases = <(VibeQualityPreset, bool, String Function(VibeStrings))>[
        (
          VibeQualityPreset.balanced,
          true,
          (s) => s.qualityTargetFps120Hint,
        ),
        (
          VibeQualityPreset.codeClarity,
          true,
          (s) => s.qualityTargetFps120CodeClarityHint,
        ),
        (
          VibeQualityPreset.balanced,
          false,
          (s) => s.qualityTargetFps120MetalDisabledHint,
        ),
      ];
      for (final (theme, locale) in [
        (MyTheme.lightTheme, VibeLocale.zhCn),
        (MyTheme.darkTheme, VibeLocale.zhCn),
        (MyTheme.lightTheme, VibeLocale.en),
        (MyTheme.darkTheme, VibeLocale.en),
      ]) {
        final l10n = VibeL10n.stringsFor(locale);
        final glass = theme.extension<VibeGlassTheme>()!;
        for (final (preset, metalEnabled, expectedHint) in cases) {
          await pumpPanel(
            panelKey: UniqueKey(),
            showTargetFps: true,
            initialPreset: preset,
            initialBitrate: 40,
            initialTargetFps: VibeTargetFps.fps120,
            nativeMetalEnabled: metalEnabled,
            theme: theme,
            locale: locale,
          );
          final hintWidget = tester.widget<Text>(
            find.byKey(VibeQualityPanel.targetFpsHintKey),
          );
          expect(hintWidget.data, expectedHint(l10n));
          final eligible = isVibePromotion120FpsEligibleClientSide(
            preset: preset,
            nativeMetalCanvasEnabled: metalEnabled,
          );
          expect(
            hintWidget.style?.color,
            eligible ? glass.textMuted : glass.amber,
          );
          expect(
            find.byKey(VibeQualityPanel.targetFpsPromotionBadgeKey),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        }
      }
    });

    testWidgets(
        'forSession loads custom-fps, atomically raises bitrate on 120 fps, preserves high bitrate, and reflects Metal disabled fallback',
        (tester) async {
      final ffi = _FakeFFI();
      final bridge = _MockTargetFpsBridge();
      bridge.peerOptions[kOptionVibeQualityPreset] = 'balanced';
      bridge.peerOptions[kOptionMaxBitrateMbps] = '12';
      bridge.peerOptions[kOptionCustomFps] = '60';

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: Scaffold(
            body: Center(
              child: SingleChildScrollView(
                child: SizedBox(
                  width: 316,
                  child: VibeQualityPanel.forSession(
                    ffi: ffi,
                    compact: true,
                    showTargetFpsSelector: true,
                    nativeMetalCanvasEnabled: true,
                    bridge: bridge,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(VibeQualityPanel.targetFpsSectionKey), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey)).data,
        '12 Mbps',
      );

      // Tap 120 fps -> atomically writes custom-fps=120 and raises max-bitrate-mbps to 25.
      await tester.tap(
        find.byKey(VibeQualityPanel.targetFpsKey(VibeTargetFps.fps120)),
      );
      await tester.pumpAndSettle();
      expect(bridge.customFps, 120);
      expect(bridge.peerOptions[kOptionCustomFps], '120');
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '25');
      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey)).data,
        '25 Mbps',
      );
      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.targetFpsHintKey)).data,
        VibeL10n.zhCn.qualityTargetFps120Hint,
      );

      // Tap lowBandwidth preset -> writes custom-fps=30 and resets UI to 30 fps / 6 Mbps.
      await tester.tap(
        find.byKey(VibeQualityPanel.presetKey(VibeQualityPreset.lowBandwidth)),
      );
      await tester.pumpAndSettle();
      expect(bridge.customFps, 30);
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '6');
      expect(find.byKey(VibeQualityPanel.targetFpsHintKey), findsNothing);

      // Re-mount with persisted 60 fps + 40 Mbps + nativeMetalCanvasEnabled=false,
      // then switch to 120 fps: keeps 40 Mbps intact and shows Metal disabled hint.
      bridge.peerOptions[kOptionVibeQualityPreset] = 'balanced';
      bridge.peerOptions[kOptionCustomFps] = '60';
      bridge.peerOptions[kOptionMaxBitrateMbps] = '40';

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.darkTheme,
          home: Scaffold(
            body: Center(
              child: SingleChildScrollView(
                child: SizedBox(
                  width: 316,
                  child: VibeQualityPanel.forSession(
                    key: UniqueKey(),
                    ffi: ffi,
                    compact: true,
                    showTargetFpsSelector: true,
                    nativeMetalCanvasEnabled: false,
                    bridge: bridge,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey)).data,
        '40 Mbps',
      );
      await tester.tap(
        find.byKey(VibeQualityPanel.targetFpsKey(VibeTargetFps.fps120)),
      );
      await tester.pumpAndSettle();
      expect(bridge.customFps, 120);
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '40');
      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey)).data,
        '40 Mbps',
      );
      expect(
        tester.widget<Text>(find.byKey(VibeQualityPanel.targetFpsHintKey)).data,
        VibeL10n.zhCn.qualityTargetFps120MetalDisabledHint,
      );
      expect(tester.takeException(), isNull);
    });
  });
}

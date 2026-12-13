import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_display_tab_bar.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-0000000000c7');

class _FakeFFI implements FFI {
  @override
  ConnType connType = ConnType.defaultConn;

  @override
  UuidValue get sessionId => _testSessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Display _makeDisplay({
  double x = 0,
  double y = 0,
  required int width,
  required int height,
  String name = '',
  int? scaledWidth,
}) {
  final fakeFfi = _FakeFFI();
  return fakeFfi.ffiModel.evtToDisplay({
    'x': x,
    'y': y,
    'width': width,
    'height': height,
    if (name.isNotEmpty) 'name': name,
    if (scaledWidth != null) 'scaled_width': scaledWidth,
  });
}

Widget _wrapWithThemeAndLocale({
  required Widget child,
  required VibeGlassTheme glass,
  VibeLocale locale = VibeLocale.zhCn,
}) {
  return VibeL10nScope(
    locale: locale,
    child: MaterialApp(
      theme: ThemeData(
        brightness: glass.brightness,
        extensions: [glass],
      ),
      home: Scaffold(
        body: Column(
          children: [
            child,
            const Expanded(child: SizedBox.expand()),
          ],
        ),
      ),
    ),
  );
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('C7 · pure macOS virtual display utilities', () {
    test('parseMacosVirtualDisplays parses, filters, and sorts entries safely',
        () {
      expect(parseMacosVirtualDisplays(null), isEmpty);
      expect(parseMacosVirtualDisplays(const {}), isEmpty);
      expect(
        parseMacosVirtualDisplays({
          kPlatformAdditionsMacosVirtualDisplays: 'not-a-list',
        }),
        isEmpty,
      );

      final parsed = parseMacosVirtualDisplays({
        kPlatformAdditionsMacosVirtualDisplays: [
          {
            'slot': 2,
            'display_id': 7,
            'name': '7',
            'headless': false,
            'width': 1920,
            'height': 1080,
            'hidpi': true,
          },
          {
            'slot': 0,
            'display_id': 4,
            'name': '4',
            'headless': true,
            'width': 1512,
            'height': 982,
            'hidpi': true,
          },
          {
            'slot': 1,
            'display_id': 5,
            'name': '',
            'headless': false,
            'width': 2560,
            'height': 1440,
            'hidpi': false,
          },
          // Invalid entries must be skipped cleanly
          {'slot': -1, 'display_id': 9, 'name': '9'},
          {'slot': 3, 'display_id': 0, 'name': ''},
          'malformed-entry',
        ],
      });

      expect(parsed, hasLength(3));
      expect(parsed[0].slot, 0);
      expect(parsed[0].headless, isTrue);
      expect(parsed[0].displayId, 4);
      expect(parsed[0].name, '4');

      expect(parsed[1].slot, 1);
      expect(parsed[1].displayId, 5);
      expect(parsed[1].name, '5'); // falls back to displayId when name empty
      expect(parsed[1].hidpi, isFalse);

      expect(parsed[2].slot, 2);
      expect(parsed[2].width, 1920);
      expect(parsed[2].height, 1080);
      expect(parsed[2].hidpi, isTrue);
    });

    test('parseMacosVirtualDisplayMaxCount defaults to 3 and clamps safely',
        () {
      expect(parseMacosVirtualDisplayMaxCount(null), 3);
      expect(parseMacosVirtualDisplayMaxCount(const {}), 3);
      expect(
        parseMacosVirtualDisplayMaxCount({
          kPlatformAdditionsMacosVirtualDisplayMaxCount: 0,
        }),
        3,
      );
      expect(
        parseMacosVirtualDisplayMaxCount({
          kPlatformAdditionsMacosVirtualDisplayMaxCount: -2,
        }),
        3,
      );
      expect(
        parseMacosVirtualDisplayMaxCount({
          kPlatformAdditionsMacosVirtualDisplayMaxCount: 2,
        }),
        2,
      );
      expect(
        parseMacosVirtualDisplayMaxCount({
          kPlatformAdditionsMacosVirtualDisplayMaxCount: 99,
        }),
        8,
      );
    });

    test('findVirtualDisplayForDisplay matches by name or displayId', () {
      const v1 = VibeMacosVirtualDisplayInfo(
        slot: 1,
        displayId: 5,
        name: '5',
        headless: false,
        width: 1512,
        height: 982,
        hidpi: true,
      );
      const v2 = VibeMacosVirtualDisplayInfo(
        slot: 2,
        displayId: 12,
        name: 'virtual-12',
        headless: false,
        width: 1920,
        height: 1080,
        hidpi: true,
      );
      final virtuals = [v1, v2];

      final physical = _makeDisplay(width: 2880, height: 1800, name: '1');
      final byName = _makeDisplay(width: 3024, height: 1964, name: 'virtual-12');
      final byId = _makeDisplay(width: 3024, height: 1964, name: '12');
      final exact = _makeDisplay(width: 3024, height: 1964, name: '5');
      final unnamed = _makeDisplay(width: 1920, height: 1080);

      expect(findVirtualDisplayForDisplay(physical, virtuals), isNull);
      expect(findVirtualDisplayForDisplay(unnamed, virtuals), isNull);
      expect(findVirtualDisplayForDisplay(exact, virtuals), v1);
      expect(findVirtualDisplayForDisplay(byName, virtuals), v2);
      expect(findVirtualDisplayForDisplay(byId, virtuals), v2);
    });

    test(
        'buildMacosVirtualDisplayPresets applies even rounding, deduplication, and minimum size guard',
        () {
      // Odd height 1728x1117 -> even-rounded 1728x1116 first, followed by 3 standards
      final oddLocal = buildMacosVirtualDisplayPresets(Resolution(1728, 1117));
      expect(oddLocal, [
        const VibeVirtualDisplayPreset(
          width: 1728,
          height: 1116,
          hidpi: true,
          isMatchLocal: true,
        ),
        const VibeVirtualDisplayPreset(width: 1920, height: 1080),
        const VibeVirtualDisplayPreset(width: 2560, height: 1440),
        const VibeVirtualDisplayPreset(width: 1440, height: 900),
      ]);

      // Local equals 1440x900 -> deduplicated (3 total instead of 4)
      final dupLocal = buildMacosVirtualDisplayPresets(Resolution(1440, 900));
      expect(dupLocal, hasLength(3));
      expect(dupLocal.first.isMatchLocal, isTrue);
      expect(dupLocal.first.width, 1440);
      expect(dupLocal.first.height, 900);

      // Null or too small local resolution -> standard presets only
      final noLocal = buildMacosVirtualDisplayPresets(null);
      expect(noLocal, hasLength(3));
      expect(noLocal.every((p) => !p.isMatchLocal), isTrue);

      final tinyLocal = buildMacosVirtualDisplayPresets(Resolution(640, 480));
      expect(tinyLocal, hasLength(3));
      expect(tinyLocal.every((p) => !p.isMatchLocal), isTrue);
    });

    test('encodeCreateVirtualDisplayPayload matches locked JSON contract', () {
      final raw = encodeCreateVirtualDisplayPayload(
        width: 1512,
        height: 982,
        hidpi: true,
      );
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      expect(decoded, {
        'display': 0,
        'width': 1512,
        'height': 982,
        'hidpi': true,
      });

      final explicit = encodeCreateVirtualDisplayPayload(
        slot: 2,
        width: 1920,
        height: 1080,
        hidpi: false,
      );
      expect(jsonDecode(explicit), {
        'display': 2,
        'width': 1920,
        'height': 1080,
        'hidpi': false,
      });
    });

    test(
        'pickFallbackDisplayAfterVirtualRemove switches safely to primary physical or surviving display',
        () {
      final leftSecondary =
          _makeDisplay(x: -1920, y: 0, width: 1920, height: 1080, name: '2');
      final primaryPhysical =
          _makeDisplay(x: 0, y: 0, width: 2880, height: 1800, name: '1');
      final virtual1 =
          _makeDisplay(x: 1440, y: 0, width: 3024, height: 1964, name: '5');
      final virtual2 =
          _makeDisplay(x: 2952, y: 0, width: 3840, height: 2160, name: '6');
      final displays = [leftSecondary, primaryPhysical, virtual1, virtual2];
      const virtuals = [
        VibeMacosVirtualDisplayInfo(
          slot: 1,
          displayId: 5,
          name: '5',
          headless: false,
          width: 1512,
          height: 982,
          hidpi: true,
        ),
        VibeMacosVirtualDisplayInfo(
          slot: 2,
          displayId: 6,
          name: '6',
          headless: false,
          width: 1920,
          height: 1080,
          hidpi: true,
        ),
      ];

      // Removing active virtual display 1 -> switches to primary physical (index 1)
      expect(
        pickFallbackDisplayAfterVirtualRemove(
          removingSlot: 1,
          currentDisplay: 2,
          displays: displays,
          virtualDisplays: virtuals,
        ),
        1,
      );

      // Removing inactive virtual display 2 while viewing primary physical -> null
      expect(
        pickFallbackDisplayAfterVirtualRemove(
          removingSlot: 2,
          currentDisplay: 1,
          displays: displays,
          virtualDisplays: virtuals,
        ),
        isNull,
      );

      // Removing inactive virtual display 2 while viewing virtual display 1 -> null
      expect(
        pickFallbackDisplayAfterVirtualRemove(
          removingSlot: 2,
          currentDisplay: 2,
          displays: displays,
          virtualDisplays: virtuals,
        ),
        isNull,
      );

      // Remove-all while viewing virtual display 2 -> switches to primary physical (index 1)
      expect(
        pickFallbackDisplayAfterVirtualRemove(
          removingSlot: null,
          currentDisplay: 3,
          displays: displays,
          virtualDisplays: virtuals,
          removeAll: true,
        ),
        1,
      );

      // Remove-all while viewing kAllDisplayValue -> null
      expect(
        pickFallbackDisplayAfterVirtualRemove(
          removingSlot: null,
          currentDisplay: kAllDisplayValue,
          displays: displays,
          virtualDisplays: virtuals,
          removeAll: true,
        ),
        isNull,
      );

      // Clamshell/headless + manual virtual: removing manual falls back to headless (index 0)
      final headlessDisplay =
          _makeDisplay(x: 0, y: 0, width: 3024, height: 1964, name: '4');
      const headlessVirtuals = [
        VibeMacosVirtualDisplayInfo(
          slot: 0,
          displayId: 4,
          name: '4',
          headless: true,
          width: 1512,
          height: 982,
          hidpi: true,
        ),
        VibeMacosVirtualDisplayInfo(
          slot: 1,
          displayId: 5,
          name: '5',
          headless: false,
          width: 1920,
          height: 1080,
          hidpi: true,
        ),
      ];
      expect(
        pickFallbackDisplayAfterVirtualRemove(
          removingSlot: 1,
          currentDisplay: 1,
          displays: [headlessDisplay, virtual1],
          virtualDisplays: headlessVirtuals,
        ),
        0,
      );
    });

    test('findNewlyAddedVirtualDisplayIndex locates newly created virtual tab',
        () {
      final physical =
          _makeDisplay(x: 0, y: 0, width: 2880, height: 1800, name: '1');
      final virtual1 =
          _makeDisplay(x: 1440, y: 0, width: 3024, height: 1964, name: '5');
      final virtual2 =
          _makeDisplay(x: 2952, y: 0, width: 3840, height: 2160, name: '8');

      const v1 = VibeMacosVirtualDisplayInfo(
        slot: 1,
        displayId: 5,
        name: '5',
        headless: false,
        width: 1512,
        height: 982,
        hidpi: true,
      );
      const v2 = VibeMacosVirtualDisplayInfo(
        slot: 2,
        displayId: 8,
        name: '8',
        headless: false,
        width: 1920,
        height: 1080,
        hidpi: true,
      );

      expect(
        findNewlyAddedVirtualDisplayIndex(
          displays: [physical, virtual1, virtual2],
          virtualDisplays: const [v1, v2],
          previousVirtualKeys: collectVirtualDisplayKeys(const [v1]),
        ),
        2,
      );

      expect(
        findNewlyAddedVirtualDisplayIndex(
          displays: [physical, virtual1],
          virtualDisplays: const [v1],
          previousVirtualKeys: collectVirtualDisplayKeys(const [v1]),
        ),
        isNull,
      );
    });

    test(
        'remapDisplayIndexByName tracks active display across preceding virtual display removal',
        () {
      final phys =
          _makeDisplay(x: 0, y: 0, width: 2880, height: 1800, name: '1');
      final v1 =
          _makeDisplay(x: 1440, y: 0, width: 3024, height: 1964, name: '5');
      final v2 =
          _makeDisplay(x: 2952, y: 0, width: 3840, height: 2160, name: '6');
      final v3 =
          _makeDisplay(x: 4872, y: 0, width: 2880, height: 1800, name: '7');

      // [Phys(0), V1(1), V2(2)] viewing V2(2), remove V1(1) -> [Phys(0), V2(1)] remaps 2 -> 1
      expect(
        remapDisplayIndexByName(
          currentDisplay: 2,
          oldDisplays: [phys, v1, v2],
          newDisplays: [phys, v2],
        ),
        1,
      );

      // [Phys(0), V1(1), V2(2), V3(3)] viewing V2(2), remove V1(1) -> [Phys(0), V2(1), V3(2)] remaps 2 -> 1 (stays on V2, does not jump to V3)
      expect(
        remapDisplayIndexByName(
          currentDisplay: 2,
          oldDisplays: [phys, v1, v2, v3],
          newDisplays: [phys, v2, v3],
        ),
        1,
      );

      // [V1(0), Phys(1)] viewing Phys(1), remove V1(0) -> [Phys(0)] remaps 1 -> 0
      expect(
        remapDisplayIndexByName(
          currentDisplay: 1,
          oldDisplays: [v1, phys],
          newDisplays: [phys],
        ),
        0,
      );

      // Active display itself removed -> returns null
      expect(
        remapDisplayIndexByName(
          currentDisplay: 1,
          oldDisplays: [phys, v1, v2],
          newDisplays: [phys, v2],
        ),
        isNull,
      );

      // kAllDisplayValue or nameless legacy displays -> returns null (legacy fallback)
      expect(
        remapDisplayIndexByName(
          currentDisplay: kAllDisplayValue,
          oldDisplays: [phys, v1, v2],
          newDisplays: [phys, v2],
        ),
        isNull,
      );
      final legacyA = _makeDisplay(x: 0, y: 0, width: 1920, height: 1080);
      final legacyB = _makeDisplay(x: 1920, y: 0, width: 1920, height: 1080);
      expect(
        remapDisplayIndexByName(
          currentDisplay: 1,
          oldDisplays: [legacyA, legacyB],
          newDisplays: [legacyA],
        ),
        isNull,
      );
    });

    test(
        'FfiModel.handleSwitchDisplay preserves Display.name instead of overwriting with switch_display event route key',
        () {
      final fake = _FakeFFI();
      final pi = fake.ffiModel.pi;
      pi.isSupportMultiUiSession = true;
      pi.currentDisplay = kAllDisplayValue;
      final phys =
          _makeDisplay(x: 0, y: 0, width: 2880, height: 1800, name: '1');
      final virt = _makeDisplay(
        x: 1440,
        y: 0,
        width: 3024,
        height: 1964,
        scaledWidth: 1512,
        name: '42',
      );
      pi.displays.value = [phys, virt];

      // Real Rust `push_event_` payload always sets `evt['name'] = 'switch_display'`.
      fake.ffiModel.handleSwitchDisplay(
        {
          'name': 'switch_display',
          'display': '1',
          'x': '1440',
          'y': '0',
          'width': '3024',
          'height': '1964',
          'cursor_embedded': '0',
          'original_width': '0',
          'original_height': '0',
          'resolutions': '[]',
        },
        _testSessionId,
        'peer-c7',
      );

      expect(pi.displays[1].name, '42');
      const virtuals = [
        VibeMacosVirtualDisplayInfo(
          slot: 1,
          displayId: 42,
          name: '42',
          headless: false,
          width: 1512,
          height: 982,
          hidpi: true,
        ),
      ];
      expect(findVirtualDisplayForDisplay(pi.displays[1], virtuals),
          virtuals.first);
      expect(
        pickFallbackDisplayAfterVirtualRemove(
          removingSlot: 1,
          currentDisplay: 1,
          displays: pi.displays.toList(growable: false),
          virtualDisplays: virtuals,
        ),
        0,
      );
      expect(
        remapDisplayIndexByName(
          currentDisplay: 1,
          oldDisplays: pi.displays.toList(growable: false),
          newDisplays: [pi.displays[1]],
        ),
        0,
      );
    });

    test(
        'FfiModel.evtToDisplay stores name and handlePlatformAdditions clears macos_virtual_displays on empty update',
        () async {
      final fake = _FakeFFI();
      final d = fake.ffiModel.evtToDisplay({
        'x': 0,
        'y': 0,
        'width': 3024,
        'height': 1964,
        'name': '5',
        'scaled_width': 1512,
      });
      expect(d.name, '5');

      await fake.ffiModel.handlePlatformAdditions(
        {
          'platform_additions': jsonEncode({
            kPlatformAdditionsSupportVirtualDisplay: true,
            kPlatformAdditionsMacosVirtualDisplays: [
              {
                'slot': 1,
                'display_id': 5,
                'name': '5',
                'headless': false,
                'width': 1512,
                'height': 982,
                'hidpi': true,
              }
            ],
            kPlatformAdditionsMacosVirtualDisplayMaxCount: 3,
          }),
        },
        _testSessionId,
        'peer-c7',
      );
      expect(
        parseMacosVirtualDisplays(fake.ffiModel.pi.platformAdditions),
        hasLength(1),
      );

      // Partial update without macos_virtual_displays preserves existing list
      await fake.ffiModel.handlePlatformAdditions(
        {
          'platform_additions': jsonEncode({
            kPlatformAdditionsHasRetinaDisplay: true,
          }),
        },
        _testSessionId,
        'peer-c7',
      );
      expect(
        parseMacosVirtualDisplays(fake.ffiModel.pi.platformAdditions),
        hasLength(1),
      );

      // Empty update clears macos_virtual_displays
      await fake.ffiModel.handlePlatformAdditions(
        {'platform_additions': ''},
        _testSessionId,
        'peer-c7',
      );
      expect(
        parseMacosVirtualDisplays(fake.ffiModel.pi.platformAdditions),
        isEmpty,
      );
    });
  });

  group('C7 · VibeDisplayTabBar virtual display UI interactions', () {
    testWidgets(
        'hides + button when unsupported and opens creation menu when supported',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final created = <(int, int, bool)>[];
      final displays = [
        _makeDisplay(
          width: 2880,
          height: 1800,
          scaledWidth: 1440,
          name: '1',
        ),
      ];

      await tester.pumpWidget(
        _wrapWithThemeAndLocale(
          glass: VibeGlassTheme.light,
          child: VibeDisplayTabBar(
            displays: displays,
            currentDisplay: 0,
            showVirtualDisplayButton: false,
            onCreateVirtualDisplay: (w, h, hi) => created.add((w, h, hi)),
          ),
        ),
      );
      expect(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey), findsNothing);

      await tester.pumpWidget(
        _wrapWithThemeAndLocale(
          glass: VibeGlassTheme.light,
          child: VibeDisplayTabBar(
            displays: displays,
            currentDisplay: 0,
            localLogicalResolution: Resolution(1512, 982),
            showVirtualDisplayButton: true,
            onCreateVirtualDisplay: (w, h, hi) => created.add((w, h, hi)),
          ),
        ),
      );
      expect(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey), findsOneWidget);

      await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey));
      await tester.pumpAndSettle();

      // Zero BackdropFilter anywhere in the popup menu tree
      expect(find.byType(BackdropFilter), findsNothing);

      expect(find.byKey(VibeDisplayTabBar.addVirtualLocalKey), findsOneWidget);
      expect(
        find.byKey(VibeDisplayTabBar.addVirtualPresetKey(1920, 1080)),
        findsOneWidget,
      );
      expect(
        find.byKey(VibeDisplayTabBar.addVirtualPresetKey(2560, 1440)),
        findsOneWidget,
      );
      expect(
        find.byKey(VibeDisplayTabBar.addVirtualPresetKey(1440, 900)),
        findsOneWidget,
      );

      await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualLocalKey));
      await tester.pumpAndSettle();
      expect(created, [(1512, 982, true)]);

      // Also verify standard preset creation
      await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(VibeDisplayTabBar.addVirtualPresetKey(1920, 1080)),
      );
      await tester.pumpAndSettle();
      expect(created, [(1512, 982, true), (1920, 1080, true)]);
    });

    testWidgets(
        'disables creation and displays limit message when maxVirtualDisplays reached',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final created = <(int, int, bool)>[];
      final removedSlots = <int>[];
      var removeAllCount = 0;

      const virtuals = [
        VibeMacosVirtualDisplayInfo(
          slot: 1,
          displayId: 5,
          name: '5',
          headless: false,
          width: 1512,
          height: 982,
          hidpi: true,
        ),
        VibeMacosVirtualDisplayInfo(
          slot: 2,
          displayId: 6,
          name: '6',
          headless: false,
          width: 1920,
          height: 1080,
          hidpi: true,
        ),
        VibeMacosVirtualDisplayInfo(
          slot: 3,
          displayId: 7,
          name: '7',
          headless: false,
          width: 2560,
          height: 1440,
          hidpi: true,
        ),
      ];
      final displays = [
        _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440, name: '1'),
        _makeDisplay(
            x: 1440, width: 3024, height: 1964, scaledWidth: 1512, name: '5'),
        _makeDisplay(
            x: 2952, width: 3840, height: 2160, scaledWidth: 1920, name: '6'),
        _makeDisplay(
            x: 4872, width: 5120, height: 2880, scaledWidth: 2560, name: '7'),
      ];

      await tester.pumpWidget(
        _wrapWithThemeAndLocale(
          glass: VibeGlassTheme.dark,
          locale: VibeLocale.zhCn,
          child: VibeDisplayTabBar(
            displays: displays,
            currentDisplay: 1,
            localLogicalResolution: Resolution(1512, 982),
            showVirtualDisplayButton: true,
            macosVirtualDisplays: virtuals,
            maxVirtualDisplays: 3,
            onCreateVirtualDisplay: (w, h, hi) => created.add((w, h, hi)),
            onRemoveVirtualDisplay: removedSlots.add,
            onRemoveAllVirtualDisplays: () => removeAllCount++,
          ),
        ),
      );

      await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey));
      await tester.pumpAndSettle();

      expect(find.byKey(VibeDisplayTabBar.virtualLimitReachedKey), findsOneWidget);
      expect(find.text('已达上限（最多 3 块扩展屏）'), findsOneWidget);
      expect(find.text('当前虚拟扩展屏 (3/3)'), findsOneWidget);

      // Creation item is disabled -> tapping must NOT invoke onCreateVirtualDisplay
      await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualLocalKey));
      await tester.pumpAndSettle();
      expect(created, isEmpty);

      // Remove specific slot 2
      expect(find.byKey(VibeDisplayTabBar.removeVirtualSlotKey(2)), findsOneWidget);
      await tester.tap(find.byKey(VibeDisplayTabBar.removeVirtualSlotKey(2)));
      await tester.pumpAndSettle();
      expect(removedSlots, [2]);

      // Re-open menu and tap Remove All
      await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeDisplayTabBar.removeAllVirtualKey), findsOneWidget);
      await tester.tap(find.byKey(VibeDisplayTabBar.removeAllVirtualKey));
      await tester.pumpAndSettle();
      expect(removeAllCount, 1);
    });

    testWidgets(
        'renders virtual badge and close button on manual virtual tab, hides destructive close on sole headless display',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final switched = <int>[];
      final removedSlots = <int>[];

      final physical =
          _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440, name: '1');
      final manualVirtual = _makeDisplay(
        x: 1440,
        width: 3024,
        height: 1964,
        scaledWidth: 1512,
        name: '5',
      );
      const manualInfo = VibeMacosVirtualDisplayInfo(
        slot: 1,
        displayId: 5,
        name: '5',
        headless: false,
        width: 1512,
        height: 982,
        hidpi: true,
      );

      await tester.pumpWidget(
        _wrapWithThemeAndLocale(
          glass: VibeGlassTheme.light,
          locale: VibeLocale.zhCn,
          child: VibeDisplayTabBar(
            displays: [physical, manualVirtual],
            currentDisplay: 1,
            showVirtualDisplayButton: true,
            macosVirtualDisplays: const [manualInfo],
            onSwitchDisplay: switched.add,
            onCreateVirtualDisplay: (_, __, ___) {},
            onRemoveVirtualDisplay: removedSlots.add,
          ),
        ),
      );

      // Physical tab 0 has no virtual badge or remove button
      expect(find.byKey(VibeDisplayTabBar.virtualTabBadgeKey(0)), findsNothing);
      // Selected manual virtual tab 1 has badge and close × button
      expect(find.byKey(VibeDisplayTabBar.virtualTabBadgeKey(1)), findsOneWidget);
      expect(find.text('虚拟'), findsOneWidget);
      expect(find.byKey(VibeDisplayTabBar.removeVirtualTabKey(1)), findsOneWidget);

      await tester.tap(find.byKey(VibeDisplayTabBar.removeVirtualTabKey(1)));
      await tester.pump();
      expect(removedSlots, [1]);
      expect(switched, isEmpty);

      // Sole headless virtual display: shows Headless badge & menu hint, hides close button
      final headlessDisplay = _makeDisplay(
        width: 3024,
        height: 1964,
        scaledWidth: 1512,
        name: '4',
      );
      const headlessInfo = VibeMacosVirtualDisplayInfo(
        slot: 0,
        displayId: 4,
        name: '4',
        headless: true,
        width: 1512,
        height: 982,
        hidpi: true,
      );

      await tester.pumpWidget(
        _wrapWithThemeAndLocale(
          glass: VibeGlassTheme.dark,
          locale: VibeLocale.en,
          child: VibeDisplayTabBar(
            displays: [headlessDisplay],
            currentDisplay: 0,
            showVirtualDisplayButton: true,
            macosVirtualDisplays: const [headlessInfo],
            onCreateVirtualDisplay: (_, __, ___) {},
            onRemoveVirtualDisplay: removedSlots.add,
          ),
        ),
      );

      expect(find.byKey(VibeDisplayTabBar.virtualTabBadgeKey(0)), findsOneWidget);
      expect(find.text('Headless'), findsOneWidget);
      expect(find.byKey(VibeDisplayTabBar.removeVirtualTabKey(0)), findsNothing);

      await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeDisplayTabBar.virtualHeadlessHintKey), findsOneWidget);
      expect(
        find.text('Auto headless virtual display · destroyed on disconnect'),
        findsOneWidget,
      );
    });

    testWidgets(
        'disables virtual creation and removal actions when canManageVirtualDisplays is false',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final created = <(int, int, bool)>[];
      final removed = <int>[];
      var removeAllCount = 0;

      final physical =
          _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440, name: '1');
      final manualVirtual = _makeDisplay(
        x: 1440,
        width: 3024,
        height: 1964,
        scaledWidth: 1512,
        name: '5',
      );
      const manualInfo = VibeMacosVirtualDisplayInfo(
        slot: 1,
        displayId: 5,
        name: '5',
        headless: false,
        width: 1512,
        height: 982,
        hidpi: true,
      );

      await tester.pumpWidget(
        _wrapWithThemeAndLocale(
          glass: VibeGlassTheme.light,
          locale: VibeLocale.en,
          child: VibeDisplayTabBar(
            displays: [physical, manualVirtual],
            currentDisplay: 1,
            localLogicalResolution: Resolution(1512, 982),
            showVirtualDisplayButton: true,
            macosVirtualDisplays: const [manualInfo],
            canManageVirtualDisplays: false,
            onCreateVirtualDisplay: (w, h, hi) => created.add((w, h, hi)),
            onRemoveVirtualDisplay: removed.add,
            onRemoveAllVirtualDisplays: () => removeAllCount++,
          ),
        ),
      );

      // Tab close button must be hidden in view-only mode
      expect(find.byKey(VibeDisplayTabBar.removeVirtualTabKey(1)), findsNothing);

      await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualLocalKey));
      await tester.tap(find.byKey(VibeDisplayTabBar.removeVirtualSlotKey(1)));
      await tester.tap(find.byKey(VibeDisplayTabBar.removeAllVirtualKey));
      await tester.pumpAndSettle();

      expect(created, isEmpty);
      expect(removed, isEmpty);
      expect(removeAllCount, 0);
    });

    testWidgets(
        'renders cleanly across Light & Dark themes and EN & ZH locales without overflow',
        (tester) async {
      final displays = [
        _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440, name: '1'),
        _makeDisplay(
          x: 1440,
          width: 3024,
          height: 1964,
          scaledWidth: 1512,
          name: '5',
        ),
      ];
      const virtuals = [
        VibeMacosVirtualDisplayInfo(
          slot: 1,
          displayId: 5,
          name: '5',
          headless: false,
          width: 1512,
          height: 982,
          hidpi: true,
        ),
      ];

      for (final glass in [VibeGlassTheme.light, VibeGlassTheme.dark]) {
        for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
          tester.view.physicalSize = const Size(760, 540);
          tester.view.devicePixelRatio = 1.0;

          await tester.pumpWidget(
            _wrapWithThemeAndLocale(
              glass: glass,
              locale: locale,
              child: VibeDisplayTabBar(
                displays: displays,
                currentDisplay: 1,
                localLogicalResolution: Resolution(1512, 982),
                showVirtualDisplayButton: true,
                macosVirtualDisplays: virtuals,
                maxVirtualDisplays: 3,
                onCreateVirtualDisplay: (_, __, ___) {},
                onRemoveVirtualDisplay: (_) {},
                onRemoveAllVirtualDisplays: () {},
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(
            find.text(locale == VibeLocale.zhCn ? '虚拟' : 'Virtual'),
            findsOneWidget,
          );

          // Scroll '+' pill into view in narrow 760px viewport, then open menu
          await tester.ensureVisible(
            find.byKey(VibeDisplayTabBar.addVirtualDisplayKey),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(BackdropFilter), findsNothing);
          expect(
            find.text(
              locale == VibeLocale.zhCn
                  ? '扩展虚拟屏'
                  : 'Virtual Extended Displays',
            ),
            findsOneWidget,
          );
          expect(
            find.text(
              locale == VibeLocale.zhCn
                  ? '移除全部虚拟扩展屏'
                  : 'Remove All Extended Displays',
            ),
            findsOneWidget,
          );

          // Dismiss popup before next iteration
          await tester.tapAt(const Offset(10, 400));
          await tester.pumpAndSettle();
        }
      }

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  });
}

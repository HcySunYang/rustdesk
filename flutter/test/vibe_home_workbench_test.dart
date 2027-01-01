import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';

VibeDeviceItem _sampleDevice({
  required String id,
  required String alias,
  bool online = true,
  String os = 'macOS 15.3',
  String cpu = 'Apple M3 Max',
  String memory = '64 GB',
  int lastHeartbeatAt = 1700000060,
}) {
  return VibeDeviceItem(
    id: id,
    alias: alias,
    hostname: 'host-$id',
    username: 'dev',
    platform: 'Mac OS',
    os: os,
    cpu: cpu,
    memory: memory,
    version: '1.5.3',
    inAddressBook: true,
    online: online,
    lastHeartbeatAt: lastHeartbeatAt,
    presenceSource: VibePresenceSource.vrApi,
    vrApiBacked: true,
  );
}

void main() {
  group('VibeGlassTheme registration', () {
    test('MyTheme.lightTheme and MyTheme.darkTheme register distinct VibeGlassTheme extensions',
        () {
      final lightGlass = MyTheme.lightTheme.extension<VibeGlassTheme>();
      final darkGlass = MyTheme.darkTheme.extension<VibeGlassTheme>();

      expect(lightGlass, isNotNull);
      expect(darkGlass, isNotNull);
      expect(lightGlass!.windowBg, const Color(0xFFF6F7FB));
      expect(darkGlass!.windowBg, const Color(0xFF0F1117));
      expect(lightGlass.brandOrbitStart, const Color(0xFF1F2229));
      expect(darkGlass.brandOrbitStart, const Color(0xFFF3F4F6));
      expect(lightGlass.primaryCtaFg, const Color(0xFFFFFFFF));
      expect(darkGlass.primaryCtaFg, const Color(0xFF111318));
      expect(lightGlass.textPrimary, isNot(equals(darkGlass.textPrimary)));

      // Existing upstream theme extensions remain intact.
      expect(MyTheme.lightTheme.extension<ColorThemeExtension>(), isNotNull);
      expect(MyTheme.darkTheme.extension<ColorThemeExtension>(), isNotNull);
      expect(MyTheme.lightTheme.extension<TabbarTheme>(), isNotNull);
      expect(MyTheme.darkTheme.extension<TabbarTheme>(), isNotNull);
    });
  });

  group('VibeHomeWorkbenchView', () {
    Future<void> pumpWorkbench(
      WidgetTester tester, {
      required ThemeData theme,
      required List<VibeDeviceItem> devices,
      required VibePermissionSnapshot permissions,
      bool svcStopped = false,
      VibeHomeNavTab activeNav = VibeHomeNavTab.devices,
      ValueChanged<VibeHomeNavTab>? onSelectNav,
      ValueChanged<bool>? onToggleService,
      void Function(String peerId, VibeConnectAction action)? onConnect,
      ValueChanged<VibePermissionKind>? onRequestPermission,
    }) async {
      tester.view.physicalSize = const Size(1120, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: VibeHomeWorkbenchView(
            devices: devices,
            serverTime: 1700000080,
            isLoading: false,
            isRefreshing: false,
            myId: '999888777',
            gatewayHost: 'vr.example.test:9443',
            svcStatus: SvcStatus.ready,
            svcStopped: svcStopped,
            wssEnabled: true,
            isLoggedIn: true,
            userName: 'tester',
            apiServerConfigured: true,
            hasWhitelist: true,
            hasPermanentPassword: true,
            permissions: permissions,
            activeNav: activeNav,
            themeMode: theme.brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            onSelectNav: onSelectNav ?? (_) {},
            onToggleService: onToggleService ?? (_) {},
            onRefreshDevices: () {},
            onConnect: onConnect ?? (_, __) {},
            onCopyMyId: () {},
            onLogin: () {},
            onLogout: () {},
            onRequestPermission: onRequestPermission ?? (_) {},
            onCycleThemeMode: () {},
            settingsBuilder: (_) => const Center(
              child: Text('SETTINGS_BODY_STUB'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
        'renders Light theme device card metadata and dispatches all 4 connect actions',
        (tester) async {
      final calls = <(String, VibeConnectAction)>[];
      final devices = [
        _sampleDevice(id: '111222333', alias: '公司 MacBook Pro', online: true),
        _sampleDevice(
          id: '444555666',
          alias: '家里 Mac Studio',
          online: false,
          cpu: 'Apple M2 Ultra',
        ),
        // Self device must never appear as a connectable card or inflate online count.
        _sampleDevice(id: '999888777', alias: '本机测试 Mac', online: true),
      ];

      await pumpWorkbench(
        tester,
        theme: MyTheme.lightTheme,
        devices: devices,
        permissions: const VibePermissionSnapshot(
          screenRecording: true,
          accessibility: true,
          inputMonitoring: true,
        ),
        onConnect: (id, action) => calls.add((id, action)),
      );

      expect(find.text('公司 MacBook Pro'), findsOneWidget);
      expect(find.text('本机测试 Mac'), findsNothing);
      expect(find.text('Apple M3 Max'), findsOneWidget);
      expect(find.text('macOS 15.3 · 64 GB · ID 111 222 333'), findsOneWidget);
      expect(find.text('在线'), findsOneWidget);
      expect(find.text('离线'), findsOneWidget);
      expect(find.text('1 在线'), findsOneWidget);
      expect(find.text('3/3 就绪'), findsOneWidget);
      expect(find.text('⌘ 1 秒连'), findsOneWidget);
      expect(find.text('⌘ 2 秒连'), findsOneWidget);

      await tester
          .tap(find.byKey(const ValueKey('vibe-action-desktop-111222333')));
      await tester
          .tap(find.byKey(const ValueKey('vibe-action-file-111222333')));
      await tester
          .tap(find.byKey(const ValueKey('vibe-action-terminal-111222333')));
      await tester
          .tap(find.byKey(const ValueKey('vibe-action-port-111222333')));
      await tester.pump();

      expect(calls, [
        ('111222333', VibeConnectAction.desktop),
        ('111222333', VibeConnectAction.fileTransfer),
        ('111222333', VibeConnectAction.terminal),
        ('111222333', VibeConnectAction.portForward),
      ]);
    });

    testWidgets(
        'renders Dark theme, triggers service toggle, and handles 2/3 missing permission request',
        (tester) async {
      bool? toggledValue;
      final requestedPerms = <VibePermissionKind>[];

      await pumpWorkbench(
        tester,
        theme: MyTheme.darkTheme,
        devices: [
          _sampleDevice(id: '111222333', alias: '公司 MacBook Pro'),
        ],
        permissions: const VibePermissionSnapshot(
          screenRecording: true,
          accessibility: false,
          inputMonitoring: true,
        ),
        svcStopped: false,
        onToggleService: (v) => toggledValue = v,
        onRequestPermission: requestedPerms.add,
      );

      expect(find.text('2/3 就绪'), findsOneWidget);
      expect(find.text('去授权'), findsOneWidget);
      // Ready online state keeps the title bar clean (no redundant status capsule).
      expect(
        find.byKey(const ValueKey('vibe-titlebar-status-pill')),
        findsNothing,
      );
      expect(find.text('服务正常'), findsNothing);
      expect(find.text('WSS'), findsNothing);

      // Abnormal / paused incoming states surface a concise status capsule with zero gateway host.
      await pumpWorkbench(
        tester,
        theme: MyTheme.darkTheme,
        devices: const [],
        permissions: const VibePermissionSnapshot.none(),
        svcStopped: true,
      );
      expect(
        find.byKey(const ValueKey('vibe-titlebar-status-pill')),
        findsOneWidget,
      );
      expect(find.text('被控已关闭'), findsOneWidget);
      expect(find.textContaining('example.com'), findsNothing);

      // Restore ready state for remaining assertions.
      await pumpWorkbench(
        tester,
        theme: MyTheme.darkTheme,
        devices: const [
          VibeDeviceItem(
            id: '222333444',
            alias: '家里 Mac Studio',
            hostname: 'MacStudio.local',
            platform: 'Mac OS',
            os: 'macOS 15.3',
            cpu: 'Apple M2 Ultra',
            memory: '128 GB',
            online: false,
            inAddressBook: true,
          ),
        ],
        permissions: const VibePermissionSnapshot(
          screenRecording: true,
          accessibility: false,
          inputMonitoring: true,
        ),
        svcStopped: false,
        onToggleService: (v) => toggledValue = v,
        onRequestPermission: requestedPerms.add,
      );

      // Tapping top-right allow-incoming switch disables service (true -> false).
      await tester
          .tap(find.byKey(const ValueKey('vibe-allow-incoming-switch')));
      await tester.pump();
      expect(toggledValue, isFalse);

      // Tapping granted permission does nothing; tapping missing accessibility triggers callback.
      await tester
          .tap(find.byKey(const ValueKey('vibe-perm-screen-recording')));
      await tester.tap(find.byKey(const ValueKey('vibe-perm-accessibility')));
      await tester.pump();

      expect(requestedPerms, [VibePermissionKind.accessibility]);
    });

    testWidgets('switches cleanly between 我的设备 and 本机设置 panes',
        (tester) async {
      var activeNav = VibeHomeNavTab.devices;

      tester.view.physicalSize = const Size(1120, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: StatefulBuilder(
            builder: (context, setState) {
              return VibeHomeWorkbenchView(
                devices: [
                  _sampleDevice(id: '111222333', alias: '公司 MacBook Pro'),
                ],
                serverTime: 1700000080,
                isLoading: false,
                isRefreshing: false,
                myId: '999888777',
                gatewayHost: 'vr.example.test:9443',
                svcStatus: SvcStatus.ready,
                svcStopped: false,
                wssEnabled: false,
                isLoggedIn: false,
                userName: '',
                apiServerConfigured: true,
                hasWhitelist: false,
                hasPermanentPassword: false,
                permissions: const VibePermissionSnapshot(
                  screenRecording: true,
                  accessibility: true,
                  inputMonitoring: true,
                ),
                activeNav: activeNav,
                themeMode: ThemeMode.light,
                onSelectNav: (tab) => setState(() => activeNav = tab),
                onToggleService: (_) {},
                onRefreshDevices: () {},
                onConnect: (_, __) {},
                onCopyMyId: () {},
                onLogin: () {},
                onLogout: () {},
                onRequestPermission: (_) {},
                onCycleThemeMode: () {},
                settingsBuilder: (_) => const Center(
                  child: Text('SETTINGS_BODY_STUB'),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('公司 MacBook Pro'), findsOneWidget);
      expect(find.text('SETTINGS_BODY_STUB'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('vibe-nav-settings')));
      await tester.pumpAndSettle();
      expect(find.text('SETTINGS_BODY_STUB'), findsOneWidget);
      expect(find.text('公司 MacBook Pro'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('vibe-back-to-devices')));
      await tester.pumpAndSettle();
      expect(find.text('公司 MacBook Pro'), findsOneWidget);
      expect(find.text('SETTINGS_BODY_STUB'), findsNothing);
    });
  });

  group('DesktopHomePage remote-input block policy', () {
    test('disables gray remote-block overlay for macOS VibeHomeWorkbench', () {
      expect(
        shouldBlockDesktopHomeRemoteInput(
          isMacOSPlatform: true,
          isIncomingOnly: false,
        ),
        isFalse,
      );
      expect(
        shouldBlockDesktopHomeRemoteInput(
          isMacOSPlatform: true,
          isIncomingOnly: true,
        ),
        isTrue,
      );
      expect(
        shouldBlockDesktopHomeRemoteInput(
          isMacOSPlatform: false,
          isIncomingOnly: false,
        ),
        isTrue,
      );
    });
  });
}

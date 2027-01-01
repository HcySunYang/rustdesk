import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_update_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_workbench_glass_views.dart';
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
        'renders Light theme detached sidebar, S01 cover stage & floating dock, and dispatches all 4 connect actions',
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

      expect(find.byKey(VibeDetachedGlassSidebar.sidebarKey), findsOneWidget);
      expect(find.byKey(VibeDeviceHeroStageView.stageKey), findsOneWidget);
      expect(find.byKey(VibeDeviceHeroStageView.dockKey), findsOneWidget);
      expect(find.byKey(VibeDeviceHeroStageView.infoBarKey), findsOneWidget);
      expect(find.text('公司 MacBook Pro'), findsWidgets);
      expect(find.text('本机测试 Mac'), findsNothing);
      expect(find.text('Apple M3 Max'), findsOneWidget);
      expect(find.text('111 222 333'), findsOneWidget);
      expect(find.text('在线'), findsOneWidget);
      expect(find.text('1 在线'), findsOneWidget);
      expect(find.text('3/3 就绪'), findsOneWidget);
      expect(find.text('⌘1'), findsOneWidget);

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

      // Switch to S02b All Devices cover grid
      await tester.tap(find.byKey(VibeDetachedGlassSidebar.allDevicesNavKey));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeAllDevicesCoverGridView.gridViewKey), findsOneWidget);
      expect(find.text('离线'), findsOneWidget);

      // Switch to S02 Remote Help asymmetric dual-column view
      await tester.tap(find.byKey(VibeDetachedGlassSidebar.remoteHelpNavKey));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeRemoteHelpView.viewKey), findsOneWidget);
      expect(find.text('本机连接身份'), findsOneWidget);
      expect(find.text('发起远程连接'), findsOneWidget);
    });

    testWidgets(
        'renders Dark theme, triggers service toggle, opens S03a quick tools (no customize button) & handles 2/3 missing permission request',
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
      expect(find.text('WSS'), findsNothing);
      expect(find.textContaining('example.com'), findsNothing);

      // Open S03a Quick Tools frosted sheet: no redundant "自定义顺序" button
      await tester.tap(find.byKey(VibeDeviceHeroStageView.moreToolsBtnKey));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('vibe_s03a_quick_tools_sheet')), findsOneWidget);
      expect(find.text('自定义顺序'), findsNothing);
      expect(find.text('调整顺序'), findsNothing);
      expect(find.text('长按右侧把手拖动排序'), findsOneWidget);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();

      // Tapping top-right allow-incoming switch disables service (true -> false).
      await tester
          .tap(find.byKey(const ValueKey('vibe-allow-incoming-switch')));
      await tester.pump();
      expect(toggledValue, isFalse);

      // Open permissions dialog from sidebar shield and grant missing accessibility.
      await tester.tap(find.byIcon(Icons.gpp_maybe_outlined));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('vibe_permissions_dialog')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('vibe-perm-grant-accessibility')));
      await tester.pumpAndSettle();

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

      expect(find.byKey(VibeDeviceHeroStageView.stageKey), findsOneWidget);
      expect(find.text('SETTINGS_BODY_STUB'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('vibe-topbar-settings-btn')));
      await tester.pumpAndSettle();
      expect(find.text('SETTINGS_BODY_STUB'), findsOneWidget);
      expect(find.byKey(VibeDeviceHeroStageView.stageKey), findsNothing);

      await tester.tap(find.byKey(const ValueKey('vibe-back-to-devices')));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeDeviceHeroStageView.stageKey), findsOneWidget);
      expect(find.text('SETTINGS_BODY_STUB'), findsNothing);
    });

    testWidgets(
        'opens S03b top-bar refractive menu with Change Cover and dispatches onChangeDeviceCover',
        (tester) async {
      VibeDeviceItem? coverTarget;
      tester.view.physicalSize = const Size(1120, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final device = _sampleDevice(id: '111222333', alias: 'HOME Mac Mini');
      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: VibeHomeWorkbenchView(
            devices: [device],
            serverTime: 1700000080,
            isLoading: false,
            isRefreshing: false,
            myId: '999888777',
            gatewayHost: 'vr.example.test:9443',
            svcStatus: SvcStatus.ready,
            svcStopped: false,
            wssEnabled: true,
            isLoggedIn: true,
            userName: 'tester',
            apiServerConfigured: true,
            hasWhitelist: true,
            hasPermanentPassword: true,
            permissions: const VibePermissionSnapshot(
              screenRecording: true,
              accessibility: true,
              inputMonitoring: true,
            ),
            activeNav: VibeHomeNavTab.devices,
            themeMode: ThemeMode.light,
            onSelectNav: (_) {},
            onToggleService: (_) {},
            onRefreshDevices: () {},
            onConnect: (_, __) {},
            onCopyMyId: () {},
            onLogin: () {},
            onLogout: () {},
            onRequestPermission: (_) {},
            onCycleThemeMode: () {},
            onChangeDeviceCover: (d) => coverTarget = d,
            settingsBuilder: (_) => const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('更换设备封面'), findsOneWidget);
      await tester.tap(find.text('更换设备封面'));
      await tester.pumpAndSettle();
      expect(coverTarget?.id, '111222333');
    });

    testWidgets(
        'PG-3 R1 regression: top-bar menu Switch to Dark/Light Glass dispatches direct binary toggle from ThemeMode.system on first click',
        (tester) async {
      final toggledFromDark = <bool>[];
      tester.view.physicalSize = const Size(1120, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      Widget buildApp(ThemeData theme) => MaterialApp(
            theme: theme,
            home: VibeHomeWorkbenchView(
              devices: [_sampleDevice(id: '111222333', alias: 'HOME Mac Mini')],
              serverTime: 1700000080,
              isLoading: false,
              isRefreshing: false,
              myId: '999888777',
              gatewayHost: 'vr.example.test:9443',
              svcStatus: SvcStatus.ready,
              svcStopped: false,
              wssEnabled: true,
              isLoggedIn: true,
              userName: 'tester',
              apiServerConfigured: true,
              hasWhitelist: true,
              hasPermanentPassword: true,
              permissions: const VibePermissionSnapshot(
                screenRecording: true,
                accessibility: true,
                inputMonitoring: true,
              ),
              activeNav: VibeHomeNavTab.devices,
              themeMode: ThemeMode.system,
              onSelectNav: (_) {},
              onToggleService: (_) {},
              onRefreshDevices: () {},
              onConnect: (_, __) {},
              onCopyMyId: () {},
              onLogin: () {},
              onLogout: () {},
              onRequestPermission: (_) {},
              onCycleThemeMode: () => fail('must not cycle 3-way from menu'),
              onToggleDarkGlass: toggledFromDark.add,
              settingsBuilder: (_) => const SizedBox.shrink(),
            ),
          );

      // Under Light appearance (ThemeMode.system), clicking "切换深色玻璃" passes currentlyDark=false.
      await tester.pumpWidget(buildApp(MyTheme.lightTheme));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('切换深色玻璃'));
      await tester.pumpAndSettle();
      expect(toggledFromDark, [false]);

      // Under Dark appearance (ThemeMode.system), clicking "切换浅色玻璃" passes currentlyDark=true.
      await tester.pumpWidget(buildApp(MyTheme.darkTheme));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('切换浅色玻璃'));
      await tester.pumpAndSettle();
      expect(toggledFromDark, [false, true]);
    });

    testWidgets(
      'PG-3 R2 regression: Cmd+1..9 and Cmd+, are suppressed while a modal DialogRoute is active on top of VibeHomeWorkbenchView',
      (tester) async {
        tester.view.physicalSize = const Size(1120, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final connectedIds = <String>[];
        var settingsOpenCount = 0;
        late BuildContext workbenchContext;

        await tester.pumpWidget(
          MaterialApp(
            theme: MyTheme.lightTheme,
            home: Builder(
              builder: (ctx) {
                workbenchContext = ctx;
                return VibeHomeWorkbenchView(
                  devices: [
                    _sampleDevice(id: '111222333', alias: 'HOME Mac Mini'),
                    _sampleDevice(id: '444555666', alias: 'OFFICE Studio'),
                  ],
                  serverTime: 1700000080,
                  isLoading: false,
                  isRefreshing: false,
                  myId: '999888777',
                  gatewayHost: 'vr.example.test:9443',
                  svcStatus: SvcStatus.ready,
                  svcStopped: false,
                  wssEnabled: true,
                  isLoggedIn: true,
                  userName: 'tester',
                  apiServerConfigured: true,
                  hasWhitelist: true,
                  hasPermanentPassword: true,
                  permissions: const VibePermissionSnapshot(
                    screenRecording: true,
                    accessibility: true,
                    inputMonitoring: true,
                  ),
                  activeNav: VibeHomeNavTab.devices,
                  themeMode: ThemeMode.light,
                  onSelectNav: (_) {},
                  onToggleService: (_) {},
                  onRefreshDevices: () {},
                  onConnect: (id, _) => connectedIds.add(id),
                  onCopyMyId: () {},
                  onLogin: () {},
                  onLogout: () {},
                  onRequestPermission: (_) {},
                  onCycleThemeMode: () {},
                  onOpenSettingsModal: (_) {
                    settingsOpenCount++;
                    showVibeLocalSettingsModal(
                      ctx,
                      builder: (dialogCtx) => Material(
                        key: const Key('test_active_settings_modal'),
                        child: Center(
                          child: TextButton(
                            key: const Key('close_test_settings_modal'),
                            onPressed: () => Navigator.of(dialogCtx).pop(),
                            child: const Text('Close'),
                          ),
                        ),
                      ),
                    );
                  },
                  settingsBuilder: (_) => const SizedBox.shrink(),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. With no modal open, Cmd+1 dispatches connect normally.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.digit1);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.digit1);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        expect(connectedIds, ['111222333']);

        // 2. Cmd+, opens the Settings modal.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(settingsOpenCount, 1);
        expect(find.byKey(const Key('test_active_settings_modal')), findsOneWidget);

        // 3. While modal is active on top, Cmd+1 and Cmd+, MUST NOT fire behind it.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.digit1);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.digit1);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        expect(connectedIds, ['111222333']);
        expect(settingsOpenCount, 1);

        // 4. Dismiss modal -> Cmd+1 works again.
        Navigator.of(workbenchContext).pop();
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.digit1);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.digit1);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        expect(connectedIds, ['111222333', '111222333']);
      },
    );

    testWidgets(
      'PG-3 R3 regression: Cmd+1 and Cmd+, are ignored while S02 Remote Help ID TextField has focus',
      (tester) async {
        tester.view.physicalSize = const Size(1120, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final connectedIds = <String>[];
        var settingsOpens = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: MyTheme.lightTheme,
            home: VibeHomeWorkbenchView(
              devices: [
                _sampleDevice(id: '111222333', alias: 'HOME Mac Mini'),
              ],
              serverTime: 1700000080,
              isLoading: false,
              isRefreshing: false,
              myId: '999888777',
              gatewayHost: 'vr.example.test:9443',
              svcStatus: SvcStatus.ready,
              svcStopped: false,
              wssEnabled: true,
              isLoggedIn: true,
              userName: 'tester',
              apiServerConfigured: true,
              hasWhitelist: true,
              hasPermanentPassword: true,
              permissions: const VibePermissionSnapshot(
                screenRecording: true,
                accessibility: true,
                inputMonitoring: true,
              ),
              activeNav: VibeHomeNavTab.devices,
              themeMode: ThemeMode.light,
              onSelectNav: (_) {},
              onToggleService: (_) {},
              onRefreshDevices: () {},
              onConnect: (id, _) => connectedIds.add(id),
              onCopyMyId: () {},
              onLogin: () {},
              onLogout: () {},
              onRequestPermission: (_) {},
              onCycleThemeMode: () {},
              onOpenSettingsModal: (_) => settingsOpens++,
              settingsBuilder: (_) => const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch to S02 Remote Help and focus the target device ID TextField.
        await tester.tap(find.byKey(VibeDetachedGlassSidebar.remoteHelpNavKey));
        await tester.pumpAndSettle();
        final idInput = find.byKey(VibeRemoteHelpView.idInputKey);
        expect(idInput, findsOneWidget);
        await tester.tap(idInput);
        await tester.pump();

        // Cmd+1 and Cmd+, MUST be ignored while TextField has focus.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.digit1);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.digit1);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();

        expect(connectedIds, isEmpty);
        expect(settingsOpens, 0);
      },
    );

    testWidgets(
      'PG-3 R3 regression: S03b top-bar More Menu Check for Updates starts a network check when idle/upToDate and opens dialog when update is available',
      (tester) async {
        tester.view.physicalSize = const Size(1120, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        var checkCalls = 0;
        var openDialogCalls = 0;

        Widget buildWithPhase(VibeUpdatePhase phase) => MaterialApp(
              theme: MyTheme.lightTheme,
              home: VibeHomeWorkbenchView(
                devices: [_sampleDevice(id: '111222333', alias: 'HOME Mac Mini')],
                serverTime: 1700000080,
                isLoading: false,
                isRefreshing: false,
                myId: '999888777',
                gatewayHost: 'vr.example.test:9443',
                svcStatus: SvcStatus.ready,
                svcStopped: false,
                wssEnabled: true,
                isLoggedIn: true,
                userName: 'tester',
                apiServerConfigured: true,
                hasWhitelist: true,
                hasPermanentPassword: true,
                permissions: const VibePermissionSnapshot(
                  screenRecording: true,
                  accessibility: true,
                  inputMonitoring: true,
                ),
                activeNav: VibeHomeNavTab.devices,
                themeMode: ThemeMode.light,
                updateState: VibeUpdateState(
                  phase: phase,
                  currentVersion: '1.5.40',
                ),
                onCheckForUpdates: () => checkCalls++,
                onOpenUpdateDialog: () => openDialogCalls++,
                onSelectNav: (_) {},
                onToggleService: (_) {},
                onRefreshDevices: () {},
                onConnect: (_, __) {},
                onCopyMyId: () {},
                onLogin: () {},
                onLogout: () {},
                onRequestPermission: (_) {},
                onCycleThemeMode: () {},
                settingsBuilder: (_) => const SizedBox.shrink(),
              ),
            );

        // 1. In idle phase, S03b menu "检查更新" calls onCheckForUpdates (not onOpenUpdateDialog).
        await tester.pumpWidget(buildWithPhase(VibeUpdatePhase.idle));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('检查更新'));
        await tester.pumpAndSettle();
        expect(checkCalls, 1);
        expect(openDialogCalls, 0);

        // 2. In upToDate phase, S03b menu "检查更新" also starts a fresh check.
        await tester.pumpWidget(buildWithPhase(VibeUpdatePhase.upToDate));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('检查更新'));
        await tester.pumpAndSettle();
        expect(checkCalls, 2);
        expect(openDialogCalls, 0);

        // 3. In available phase, S03b menu "检查更新" opens the update dialog directly.
        await tester.pumpWidget(buildWithPhase(VibeUpdatePhase.available));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('检查更新'));
        await tester.pumpAndSettle();
        expect(checkCalls, 2);
        expect(openDialogCalls, 1);
      },
    );

    testWidgets(
      'PG-3 R4 regression: top-bar More Menu shows device cover actions only on S01 deviceDetail and omits them on S02 Remote Help & S02b All Devices',
      (tester) async {
        tester.view.physicalSize = const Size(1120, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final customCoverMac = VibeDeviceItem(
          id: '111222333',
          alias: 'HOME Mac Mini',
          hostname: 'host-111222333',
          username: 'dev',
          platform: 'Mac OS',
          os: 'macOS 15.3',
          cpu: 'Apple M3 Max',
          memory: '64 GB',
          version: '1.5.3',
          inAddressBook: true,
          online: true,
          lastHeartbeatAt: 1700000060,
          presenceSource: VibePresenceSource.vrApi,
          vrApiBacked: true,
          coverSource: 'custom',
          coverHash: 'abc12345',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: MyTheme.lightTheme,
            home: VibeHomeWorkbenchView(
              devices: [customCoverMac],
              serverTime: 1700000080,
              isLoading: false,
              isRefreshing: false,
              myId: '999888777',
              gatewayHost: 'vr.example.test:9443',
              svcStatus: SvcStatus.ready,
              svcStopped: false,
              wssEnabled: true,
              isLoggedIn: true,
              userName: 'tester',
              apiServerConfigured: true,
              hasWhitelist: true,
              hasPermanentPassword: true,
              permissions: const VibePermissionSnapshot(
                screenRecording: true,
                accessibility: true,
                inputMonitoring: true,
              ),
              activeNav: VibeHomeNavTab.devices,
              themeMode: ThemeMode.light,
              onSelectNav: (_) {},
              onToggleService: (_) {},
              onRefreshDevices: () {},
              onConnect: (_, __) {},
              onCopyMyId: () {},
              onLogin: () {},
              onLogout: () {},
              onRequestPermission: (_) {},
              onCycleThemeMode: () {},
              onChangeDeviceCover: (_) {},
              onRestoreDefaultDeviceCover: (_) {},
              settingsBuilder: (_) => const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. On S01 (deviceDetail), both Change Cover and Restore Default Cover appear.
        await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
        await tester.pumpAndSettle();
        expect(find.text('更换设备封面'), findsOneWidget);
        expect(find.text('恢复默认封面'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // 2. Switch to S02 Remote Help -> top-bar "..." menu omits device cover actions.
        await tester.tap(find.byKey(VibeDetachedGlassSidebar.remoteHelpNavKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
        await tester.pumpAndSettle();
        expect(find.text('更换设备封面'), findsNothing);
        expect(find.text('恢复默认封面'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // 3. Switch to S02b All Devices -> top-bar "..." menu also omits device cover actions.
        await tester.tap(find.byKey(VibeDetachedGlassSidebar.allDevicesNavKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
        await tester.pumpAndSettle();
        expect(find.text('更换设备封面'), findsNothing);
        expect(find.text('恢复默认封面'), findsNothing);
      },
    );

    testWidgets(
      'PG-3 R5 regressions: Light-mode dark HUD cover badges use high-contrast dark-theme mint/amber, S02 Remote Help distinguishes connecting/notReady from paused, and unauthenticated/local devices hide cover actions',
      (tester) async {
        tester.view.physicalSize = const Size(1180, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final occupiedMac = VibeDeviceItem(
          id: '111222333',
          alias: 'Office Mac',
          hostname: 'office-mac',
          username: 'dev',
          platform: 'Mac OS',
          os: 'macOS 15.3',
          cpu: 'Apple M3 Max',
          memory: '64 GB',
          version: '1.5.4',
          inAddressBook: true,
          online: true,
          lastHeartbeatAt: 1700000060,
          presenceSource: VibePresenceSource.vrApi,
          vrApiBacked: true,
          remoteSessions: const [
            VibeRemoteSessionInfo(
              connId: 42,
              peerId: '777888999',
              peerName: 'iPad Pro',
              platform: 'iOS',
            ),
          ],
        );
        final onlineLocalMac = VibeDeviceItem(
          id: '444555666',
          alias: 'Local Unbound Mac',
          hostname: 'local-mac',
          username: 'dev',
          platform: 'Mac OS',
          os: 'macOS 15.3',
          cpu: 'Apple M2',
          memory: '16 GB',
          version: '1.5.4',
          inAddressBook: true,
          online: true,
          lastHeartbeatAt: 1700000060,
          presenceSource: VibePresenceSource.hbbs,
          vrApiBacked: false,
          coverSource: 'custom',
          coverHash: 'deadbeef',
        );

        Widget buildWorkbench({
          required List<VibeDeviceItem> devices,
          required bool isLoggedIn,
          required SvcStatus svcStatus,
          required bool svcStopped,
        }) =>
            VibeL10nScope(
              locale: VibeLocale.zhCn,
              strings: VibeL10n.zhCn,
              child: MaterialApp(
                theme: MyTheme.lightTheme,
                home: VibeHomeWorkbenchView(
                  devices: devices,
                  serverTime: 1700000080,
                  isLoading: false,
                  isRefreshing: false,
                  myId: '999888777',
                  gatewayHost: 'vr.example.test:9443',
                  svcStatus: svcStatus,
                  svcStopped: svcStopped,
                  wssEnabled: true,
                  isLoggedIn: isLoggedIn,
                  userName: isLoggedIn ? 'tester' : '',
                  apiServerConfigured: true,
                  hasWhitelist: true,
                  hasPermanentPassword: true,
                  permissions: const VibePermissionSnapshot(
                    screenRecording: true,
                    accessibility: true,
                    inputMonitoring: true,
                  ),
                  activeNav: VibeHomeNavTab.devices,
                  themeMode: ThemeMode.light,
                  onSelectNav: (_) {},
                  onToggleService: (_) {},
                  onRefreshDevices: () {},
                  onConnect: (_, __) {},
                  onCopyMyId: () {},
                  onLogin: () {},
                  onLogout: () {},
                  onRequestPermission: (_) {},
                  onCycleThemeMode: () {},
                  onChangeDeviceCover: (_) {},
                  onRestoreDefaultDeviceCover: (_) {},
                  settingsBuilder: (_) => const SizedBox.shrink(),
                ),
              ),
            );

        // 1. P1 #4: Light theme S01 "In Use" & S02b "Online" dark HUD badges use high-contrast VibeGlassTheme.dark.amber / mint.
        await tester.pumpWidget(
          buildWorkbench(
            devices: [occupiedMac, onlineLocalMac],
            isLoggedIn: true,
            svcStatus: SvcStatus.connecting,
            svcStopped: false,
          ),
        );
        await tester.pumpAndSettle();

        final s01BadgeText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('vibe-s01-in-use-badge')),
            matching: find.byType(Text),
          ),
        );
        expect(s01BadgeText.style?.color, equals(VibeGlassTheme.dark.amber));

        await tester.tap(find.byKey(VibeDetachedGlassSidebar.allDevicesNavKey));
        await tester.pumpAndSettle();
        final s02bOnlineText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(ValueKey('vibe-all-device-status-${onlineLocalMac.id}')),
            matching: find.byType(Text),
          ),
        );
        expect(s02bOnlineText.style?.color, equals(VibeGlassTheme.dark.mint));

        // 2. P2 #6 (S02b card context menu): non-vrApiBacked device hides cover actions.
        await tester.tap(
          find.byKey(ValueKey('vibe-all-device-card-${onlineLocalMac.id}')),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        expect(find.text('更换设备封面'), findsNothing);
        expect(find.text('恢复默认封面'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // 3. P2 #5: S02 Remote Help distinguishes connecting & notReady from paused.
        await tester.tap(find.byKey(VibeDetachedGlassSidebar.remoteHelpNavKey));
        await tester.pumpAndSettle();
        expect(find.text(VibeL10n.zhCn.workbenchSvcConnecting), findsOneWidget);
        expect(find.text(VibeL10n.zhCn.workbenchSvcIncomingOff), findsNothing);

        await tester.pumpWidget(
          buildWorkbench(
            devices: [onlineLocalMac],
            isLoggedIn: true,
            svcStatus: SvcStatus.notReady,
            svcStopped: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(VibeL10n.zhCn.settingsSvcNotReady), findsOneWidget);
        expect(find.text(VibeL10n.zhCn.workbenchSvcIncomingOff), findsNothing);

        // 4. P2 #6 (S01 top-bar "..." menu & S03a Quick Tools): non-vrApiBacked or logged-out device hides cover actions.
        await tester.tap(
          find.byKey(VibeDetachedGlassSidebar.deviceNavKey(onlineLocalMac.id)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
        await tester.pumpAndSettle();
        expect(find.text('更换设备封面'), findsNothing);
        expect(find.text('恢复默认封面'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(VibeDeviceHeroStageView.moreToolsBtnKey));
        await tester.pumpAndSettle();
        expect(find.text('更换设备封面'), findsNothing);
        expect(find.text('恢复默认封面'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Even for a vrApiBacked device, when isLoggedIn == false, cover actions are hidden.
        await tester.pumpWidget(
          buildWorkbench(
            devices: [occupiedMac],
            isLoggedIn: false,
            svcStatus: SvcStatus.ready,
            svcStopped: false,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
        await tester.pumpAndSettle();
        expect(find.text('更换设备封面'), findsNothing);
      },
    );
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

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_port_forward_controller.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_port_forward_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_account_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_auth_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_modal_sheet.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrapIosApp({required Widget home}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      platform: TargetPlatform.iOS,
      useMaterial3: true,
      extensions: const [VibeGlassTheme.light],
    ),
    home: home,
  );
}

class _StubPersistence implements VibeAuthPersistence {
  _StubPersistence({this.token = 'tok_test', this.user});

  String token;
  VibeUserProfile? user;

  @override
  Future<void> clearSession() async {
    token = '';
    user = null;
  }

  @override
  String getAccessToken() => token;

  @override
  Future<String> getDeviceId() async => '901234567';

  @override
  Future<Map<String, dynamic>> getDeviceInfo() async => {
        'os': 'iOS 18.2',
        'type': 'mobile',
        'name': 'iPhone',
      };

  @override
  Future<String> getDeviceUuid() async => 'uuid-test';

  @override
  VibeUserProfile? getLocalUser() => user;

  @override
  Future<void> saveSession({
    required String accessToken,
    required VibeUserProfile user,
  }) async {
    token = accessToken;
    this.user = user;
  }

  @override
  Future<void> saveUser(VibeUserProfile user) async {
    this.user = user;
  }

  @override
  Future<void> syncOtherModels() async {}
}

class _StubAuthClient implements VibeAuthClient {
  _StubAuthClient({required this.user, required this.devices});

  VibeUserProfile user;
  List<VibeAccountDevice> devices;

  @override
  Future<VibeAuthConfig> getAuthConfig() async => const VibeAuthConfig(
        smsEnabled: true,
        registrationMode: 'invite',
        inviteRequiredForSignup: true,
        codeLength: 6,
        cooldownSeconds: 60,
      );

  @override
  Future<VibeAccountDevicesResponse> getMyDevices() async {
    return VibeAccountDevicesResponse(
      devices: devices,
      maxDevices: user.maxDevices,
      boundCount: devices.length,
      serverTime: 1700000100,
    );
  }

  @override
  Future<List<VibeInviteItem>> listInvites() async => const [
        VibeInviteItem(
          code: '79MMJ5AW',
          maxUses: 5,
          usedCount: 1,
          note: '',
          createdAt: 1700000000,
        ),
      ];

  @override
  Future<List<VibeAccessPassItem>> listAccessPasses() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('Unexpected call: ${invocation.memberName}');
}

class _StubPortForwardAdapter implements VibePortForwardSessionAdapter {
  @override
  List<VibePortForwardEntry> loadSavedEntries(String peerId) => const [];

  @override
  bool isMuxEnabled() => false;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('Unexpected call: ${invocation.memberName}');
}

void main() {
  group('VibeIosModalSheet interactive drag-to-dismiss coordination', () {
    void configurePhoneViewport(WidgetTester tester) {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
    }

    testWidgets(
      'dragging down inside scrollable content at scroll offset 0 moves sheet down and dismisses it',
      (tester) async {
        configurePhoneViewport(tester);
        var sheetDismissed = false;

        await tester.pumpWidget(
          _wrapIosApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-sheet'),
                    onPressed: () async {
                      await showVibeIosModalSheet<void>(
                        context: ctx,
                        builder: (sheetCtx, scrollController) => Container(
                          key: const ValueKey('test-sheet'),
                          height: 700,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.vertical(
                              top: Radius.circular(28),
                            ),
                          ),
                          child: Column(
                            children: [
                              const VibeIosSheetGrabber(
                                pillKey: ValueKey('test-grabber'),
                              ),
                              Expanded(
                                child: ListView.builder(
                                  controller: scrollController,
                                  itemCount: 30,
                                  itemBuilder: (_, i) => SizedBox(
                                    height: 56,
                                    child: Center(child: Text('Row $i')),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                      sheetDismissed = true;
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-sheet')));
        await tester.pumpAndSettle();

        final sheetFinder = find.byKey(const ValueKey('test-sheet'));
        expect(sheetFinder, findsOneWidget);
        final initialTop = tester.getTopLeft(sheetFinder).dy;

        // Drag down starting directly inside the scrollable content (Row 2).
        final gesture = await tester.startGesture(
          tester.getCenter(find.text('Row 2')),
        );
        // Break touch slop (first move starts drag), then drag 120pt down.
        await gesture.moveBy(const Offset(0, 24));
        await tester.pump();
        await gesture.moveBy(const Offset(0, 120));
        await tester.pump();

        // The whole sheet container must actually move down 1:1 (not rubber-band
        // content inside a stationary sheet).
        final midDragTop = tester.getTopLeft(sheetFinder).dy;
        expect(midDragTop, greaterThan(initialTop + 80));

        // Continue past 30% of 700pt height and release slowly -> must dismiss.
        await gesture.moveBy(const Offset(0, 160));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        expect(sheetDismissed, isTrue);
        expect(sheetFinder, findsNothing);
      },
    );

    testWidgets(
      'scrolling down first then dragging back up scrolls to top before seamlessly dragging sheet to dismiss',
      (tester) async {
        configurePhoneViewport(tester);

        await tester.pumpWidget(
          _wrapIosApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-sheet'),
                    onPressed: () {
                      showVibeIosModalSheet<void>(
                        context: ctx,
                        builder: (sheetCtx, scrollController) => Container(
                          key: const ValueKey('test-sheet'),
                          height: 600,
                          color: Colors.white,
                          child: ListView.builder(
                            controller: scrollController,
                            itemCount: 30,
                            itemBuilder: (_, i) => SizedBox(
                              height: 56,
                              child: Center(child: Text('Item $i')),
                            ),
                          ),
                        ),
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-sheet')));
        await tester.pumpAndSettle();

        final sheetFinder = find.byKey(const ValueKey('test-sheet'));
        final initialTop = tester.getTopLeft(sheetFinder).dy;

        // Scroll content down by ~200pt.
        await tester.drag(sheetFinder, const Offset(0, -200));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(sheetFinder).dy, closeTo(initialTop, 1.0));

        // Drag down by 120pt (< 200pt scrolled): should scroll list back toward
        // top without pulling the sheet down or dismissing it.
        await tester.drag(sheetFinder, const Offset(0, 120));
        await tester.pumpAndSettle();
        expect(sheetFinder, findsOneWidget);
        expect(tester.getTopLeft(sheetFinder).dy, closeTo(initialTop, 1.0));

        // Now drag down in one continuous gesture across the remaining scroll
        // offset (~80pt) plus > 30% of sheet height (~240pt) -> dismisses.
        final gesture = await tester.startGesture(
          tester.getCenter(sheetFinder),
        );
        for (var i = 0; i < 8; i++) {
          await gesture.moveBy(const Offset(0, 48));
          await tester.pump();
        }
        await gesture.up();
        await tester.pumpAndSettle();

        expect(sheetFinder, findsNothing);
      },
    );

    testWidgets(
      'small slow downward drag snaps sheet back open; quick downward fling dismisses it',
      (tester) async {
        configurePhoneViewport(tester);

        await tester.pumpWidget(
          _wrapIosApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-sheet'),
                    onPressed: () {
                      showVibeIosModalSheet<void>(
                        context: ctx,
                        builder: (sheetCtx, scrollController) => Container(
                          key: const ValueKey('test-sheet'),
                          height: 600,
                          color: Colors.white,
                          child: SingleChildScrollView(
                            controller: scrollController,
                            child: const SizedBox(
                              height: 900,
                              child: Align(
                                alignment: Alignment.topCenter,
                                child: Padding(
                                  padding: EdgeInsets.all(24),
                                  child: Text('Top content'),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-sheet')));
        await tester.pumpAndSettle();

        final sheetFinder = find.byKey(const ValueKey('test-sheet'));
        final initialTop = tester.getTopLeft(sheetFinder).dy;

        // Small slow drag (80pt < 30% of 600pt) -> snaps back open.
        final slowDrag = await tester.startGesture(
          tester.getCenter(find.text('Top content')),
        );
        await slowDrag.moveBy(const Offset(0, 24));
        await tester.pump();
        await slowDrag.moveBy(const Offset(0, 80));
        await tester.pump();
        expect(tester.getTopLeft(sheetFinder).dy, greaterThan(initialTop + 40));
        await slowDrag.up();
        await tester.pumpAndSettle();

        expect(sheetFinder, findsOneWidget);
        expect(tester.getTopLeft(sheetFinder).dy, closeTo(initialTop, 1.0));

        // Quick downward fling (100pt at 1200 px/s) -> dismisses immediately.
        await tester.fling(
          find.text('Top content'),
          const Offset(0, 100),
          1200,
        );
        await tester.pumpAndSettle();

        expect(sheetFinder, findsNothing);
      },
    );

    testWidgets(
      'reversing a downward drag back up closes the sheet gap and resumes scrolling',
      (tester) async {
        configurePhoneViewport(tester);
        ScrollController? attachedController;

        await tester.pumpWidget(
          _wrapIosApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-sheet'),
                    onPressed: () {
                      showVibeIosModalSheet<void>(
                        context: ctx,
                        builder: (sheetCtx, scrollController) {
                          attachedController = scrollController;
                          return Container(
                            key: const ValueKey('test-sheet'),
                            height: 600,
                            color: Colors.white,
                            child: ListView.builder(
                              controller: scrollController,
                              itemCount: 30,
                              itemBuilder: (_, i) => SizedBox(
                                height: 56,
                                child: Center(child: Text('Entry $i')),
                              ),
                            ),
                          );
                        },
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-sheet')));
        await tester.pumpAndSettle();

        final sheetFinder = find.byKey(const ValueKey('test-sheet'));
        final initialTop = tester.getTopLeft(sheetFinder).dy;

        final gesture = await tester.startGesture(
          tester.getCenter(find.text('Entry 2')),
        );
        // Break touch slop, then pull sheet down 100pt.
        await gesture.moveBy(const Offset(0, 24));
        await tester.pump();
        await gesture.moveBy(const Offset(0, 100));
        await tester.pump();
        expect(tester.getTopLeft(sheetFinder).dy, greaterThan(initialTop + 60));

        // Reverse upward by 180pt: first 100pt closes sheet gap back to 0,
        // remaining ~80pt seamlessly scrolls the inner list down.
        await gesture.moveBy(const Offset(0, -180));
        await tester.pump();
        expect(tester.getTopLeft(sheetFinder).dy, closeTo(initialTop, 1.5));
        expect(attachedController!.offset, greaterThan(40));

        await gesture.up();
        await tester.pumpAndSettle();
        expect(sheetFinder, findsOneWidget);
      },
    );

    testWidgets(
      'showVibeIosAccountSheet (iPhone) keeps grabber pinned and dismisses on downward drag from content or grabber',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        configurePhoneViewport(tester);

        const adminUser = VibeUserProfile(
          uid: 'u_owner',
          name: 'owner',
          displayName: '霍总',
          maskedPhone: '152****3400',
          role: 'admin',
          isAdmin: true,
          maxDevices: 32,
          boundDevicesCount: 4,
          allowPasswordless: true,
        );
        final devices = [
          const VibeAccountDevice(
            deviceId: '1001',
            alias: 'localhost',
            hostname: 'localhost',
            platform: 'iOS',
            online: true,
            isCurrent: true,
            lastHeartbeatAt: 1700000095,
          ),
          const VibeAccountDevice(
            deviceId: '1002',
            alias: '192.168.124.15',
            hostname: '192.168.124.15',
            platform: 'macOS',
            online: true,
            isCurrent: false,
            lastHeartbeatAt: 1700000095,
          ),
          const VibeAccountDevice(
            deviceId: '1003',
            alias: 'Chunyangs-MacBook-Pro.local',
            hostname: 'Chunyangs-MacBook-Pro.local',
            platform: 'macOS',
            online: true,
            isCurrent: false,
            lastHeartbeatAt: 1700000095,
          ),
          const VibeAccountDevice(
            deviceId: '1004',
            alias: 'chunyanhuosmini.guest.corp',
            hostname: 'chunyanhuosmini.guest.corp',
            platform: 'macOS',
            online: true,
            isCurrent: false,
            lastHeartbeatAt: 1700000095,
          ),
        ];
        final auth = VibeAuthService(
          client: _StubAuthClient(user: adminUser, devices: devices),
          persistence: _StubPersistence(user: adminUser),
          initialUser: adminUser,
        );

        await tester.pumpWidget(
          _wrapIosApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-account'),
                    onPressed: () => showVibeIosAccountSheet(
                      ctx,
                      authService: auth,
                    ),
                    child: const Text('Account'),
                  ),
                ),
              ),
            ),
          ),
        );

        // 1. Open and verify grabber stays pinned when scrolling content up.
        await tester.tap(find.byKey(const ValueKey('open-account')));
        await tester.pumpAndSettle();

        final sheetFinder = find.byKey(const ValueKey('vibe-ios-account-sheet'));
        final grabberFinder =
            find.byKey(const ValueKey('vibe-ios-account-grabber'));
        expect(sheetFinder, findsOneWidget);
        expect(grabberFinder, findsOneWidget);

        final grabberTopBeforeScroll = tester.getTopLeft(grabberFinder).dy;
        await tester.drag(sheetFinder, const Offset(0, -180));
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(grabberFinder).dy,
          closeTo(grabberTopBeforeScroll, 1.0),
        );

        // Scroll back to top, then drag down from content area -> dismisses!
        await tester.drag(sheetFinder, const Offset(0, 180));
        await tester.pumpAndSettle();
        expect(sheetFinder, findsOneWidget);

        final initialSheetTop = tester.getTopLeft(sheetFinder).dy;
        final contentDrag = await tester.startGesture(
          tester.getCenter(find.text('192.168.124.15')),
        );
        await contentDrag.moveBy(const Offset(0, 24));
        await tester.pump();
        await contentDrag.moveBy(const Offset(0, 140));
        await tester.pump();
        expect(
          tester.getTopLeft(sheetFinder).dy,
          greaterThan(initialSheetTop + 100),
        );
        await contentDrag.moveBy(const Offset(0, 220));
        await tester.pump();
        await contentDrag.up();
        await tester.pumpAndSettle();
        expect(sheetFinder, findsNothing);

        // 2. Re-open, scroll down deep into the list, and verify dragging the
        //    pinned grabber still dismisses the sheet immediately even when
        //    the inner list is scrolled away from the top.
        await tester.tap(find.byKey(const ValueKey('open-account')));
        await tester.pumpAndSettle();
        expect(sheetFinder, findsOneWidget);

        await tester.drag(sheetFinder, const Offset(0, -180));
        await tester.pumpAndSettle();
        expect(sheetFinder, findsOneWidget);

        await tester.fling(grabberFinder, const Offset(0, 180), 1000);
        await tester.pumpAndSettle();
        expect(sheetFinder, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'showVibeIosAuthSheet (iPhone) dismisses cleanly when dragged down from content',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        configurePhoneViewport(tester);

        const stubUser = VibeUserProfile(
          uid: 'u_guest',
          name: 'guest',
          displayName: 'Guest',
          maskedPhone: '138****0000',
          role: 'user',
          isAdmin: false,
          maxDevices: 5,
          boundDevicesCount: 0,
        );
        final auth = VibeAuthService(
          client: _StubAuthClient(user: stubUser, devices: const []),
          persistence: _StubPersistence(token: '', user: null),
        );

        await tester.pumpWidget(
          _wrapIosApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-auth'),
                    onPressed: () => showVibeIosAuthSheet(
                      ctx,
                      authService: auth,
                    ),
                    child: const Text('Sign In'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-auth')));
        await tester.pumpAndSettle();

        final sheetFinder = find.byKey(const ValueKey('vibe-ios-auth-sheet'));
        expect(sheetFinder, findsOneWidget);

        await tester.fling(sheetFinder, const Offset(0, 260), 1100);
        await tester.pumpAndSettle();

        expect(sheetFinder, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'showVibeIosPortForwardSheet (iPhone) dismisses cleanly when dragged down from content or tapping barrier',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        configurePhoneViewport(tester);

        final pfController = VibePortForwardTunnelController(
          peerId: '128490317',
          adapter: _StubPortForwardAdapter(),
        );
        addTearDown(pfController.dispose);

        await tester.pumpWidget(
          _wrapIosApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-pf'),
                    onPressed: () => showVibeIosPortForwardSheet(
                      context: ctx,
                      controller: pfController,
                      deviceTitle: 'Work MacBook Pro',
                    ),
                    child: const Text('Port Forward'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-pf')));
        await tester.pumpAndSettle();
        expect(find.byKey(VibeIosPortForwardSheet.sheetKey), findsOneWidget);

        // Dismiss by dragging down inside scrollable list area.
        await tester.fling(
          find.byKey(VibeIosPortForwardSheet.statusBannerKey),
          const Offset(0, 240),
          1100,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(VibeIosPortForwardSheet.sheetKey), findsNothing);

        // Re-open and verify barrier tap also dismisses.
        await tester.tap(find.byKey(const ValueKey('open-pf')));
        await tester.pumpAndSettle();
        expect(find.byKey(VibeIosPortForwardSheet.sheetKey), findsOneWidget);

        await tester.tapAt(const Offset(196, 20));
        await tester.pumpAndSettle();
        expect(find.byKey(VibeIosPortForwardSheet.sheetKey), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'P1-a regression: nudging down at top then scrolling deep and flinging downward mid-list does not dismiss sheet',
      (tester) async {
        configurePhoneViewport(tester);
        ScrollController? attachedController;

        await tester.pumpWidget(
          _wrapIosApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-sheet'),
                    onPressed: () {
                      showVibeIosModalSheet<void>(
                        context: ctx,
                        builder: (sheetCtx, scrollController) {
                          attachedController = scrollController;
                          return Container(
                            key: const ValueKey('test-sheet'),
                            height: 600,
                            color: Colors.white,
                            child: ListView.builder(
                              controller: scrollController,
                              itemCount: 40,
                              itemBuilder: (_, i) => SizedBox(
                                height: 56,
                                child: Center(child: Text('Row $i')),
                              ),
                            ),
                          );
                        },
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-sheet')));
        await tester.pumpAndSettle();

        final sheetFinder = find.byKey(const ValueKey('test-sheet'));
        expect(sheetFinder, findsOneWidget);

        // 1. Start at top (pixels == 0), break touch slop & pull sheet down 25pt.
        final gesture = await tester.startGesture(const Offset(200, 420));
        await gesture.moveBy(
          const Offset(0, 24),
          timeStamp: const Duration(milliseconds: 16),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.moveBy(
          const Offset(0, 25),
          timeStamp: const Duration(milliseconds: 32),
        );
        await tester.pump(const Duration(milliseconds: 16));

        // 2. Without lifting finger, reverse upward deeply into the list
        //    (past the 25pt sheet gap -> pixels > 300).
        var ts = 48;
        for (var i = 0; i < 10; i++) {
          await gesture.moveBy(
            const Offset(0, -38),
            timeStamp: Duration(milliseconds: ts),
          );
          await tester.pump(const Duration(milliseconds: 16));
          ts += 16;
        }
        expect(attachedController!.offset, greaterThan(300));

        // 3. Still mid-list (pixels > 300), quickly flick downward (> 700 px/s)
        //    and release: must only scroll the list, NEVER dismiss the sheet.
        await gesture.moveBy(
          const Offset(0, 24),
          timeStamp: Duration(milliseconds: ts),
        );
        await tester.pump(const Duration(milliseconds: 16));
        ts += 16;
        await gesture.moveBy(
          const Offset(0, 24),
          timeStamp: Duration(milliseconds: ts),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.up(timeStamp: Duration(milliseconds: ts + 8));
        await tester.pumpAndSettle();

        expect(sheetFinder, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'P1-b regression: nudging down at top then flinging upward preserves inner list ballistic momentum',
      (tester) async {
        configurePhoneViewport(tester);
        ScrollController? attachedController;

        await tester.pumpWidget(
          _wrapIosApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-sheet'),
                    onPressed: () {
                      showVibeIosModalSheet<void>(
                        context: ctx,
                        builder: (sheetCtx, scrollController) {
                          attachedController = scrollController;
                          return Container(
                            key: const ValueKey('test-sheet'),
                            height: 600,
                            color: Colors.white,
                            child: ListView.builder(
                              controller: scrollController,
                              itemCount: 40,
                              itemBuilder: (_, i) => SizedBox(
                                height: 56,
                                child: Center(child: Text('Row $i')),
                              ),
                            ),
                          );
                        },
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-sheet')));
        await tester.pumpAndSettle();

        final sheetFinder = find.byKey(const ValueKey('test-sheet'));
        expect(sheetFinder, findsOneWidget);

        // Nudge sheet down 25pt at top, then reverse upward with high speed.
        final gesture = await tester.startGesture(const Offset(200, 500));
        await gesture.moveBy(
          const Offset(0, 24),
          timeStamp: const Duration(milliseconds: 16),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.moveBy(
          const Offset(0, 25),
          timeStamp: const Duration(milliseconds: 32),
        );
        await tester.pump(const Duration(milliseconds: 16));

        var ts = 48;
        for (var i = 0; i < 6; i++) {
          await gesture.moveBy(
            const Offset(0, -32),
            timeStamp: Duration(milliseconds: ts),
          );
          await tester.pump(const Duration(milliseconds: 16));
          ts += 16;
        }

        final offsetAtUp = attachedController!.offset;
        expect(offsetAtUp, greaterThan(100));

        await gesture.up(timeStamp: Duration(milliseconds: ts + 8));
        await tester.pumpAndSettle();

        // Inner list must continue coasting forward under ballistic momentum.
        expect(attachedController!.offset, greaterThan(offsetAtUp + 50));
        expect(sheetFinder, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'P2 regression: dragging sheet to within 0.001pt of bottom and flinging down exits without duplicate finalizeRoute crash',
      (tester) async {
        configurePhoneViewport(tester);

        await tester.pumpWidget(
          _wrapIosApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-sheet'),
                    onPressed: () {
                      showVibeIosModalSheet<void>(
                        context: ctx,
                        builder: (sheetCtx, scrollController) => Container(
                          key: const ValueKey('test-sheet'),
                          height: 600,
                          color: Colors.white,
                          child: SingleChildScrollView(
                            controller: scrollController,
                            child: const SizedBox(
                              height: 900,
                              child: Align(
                                alignment: Alignment.topCenter,
                                child: Text('Boundary content'),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-sheet')));
        await tester.pumpAndSettle();

        final sheetFinder = find.byKey(const ValueKey('test-sheet'));
        expect(sheetFinder, findsOneWidget);

        // Drag a 600pt sheet down by exactly 599.999pt (leaving controller.value
        // ~ 1.67e-6, where pop()'s reverse() completes synchronously) and fling
        // downward at > 700 px/s.
        final gesture = await tester.startGesture(const Offset(200, 300));
        await gesture.moveBy(
          const Offset(0, 20),
          timeStamp: const Duration(milliseconds: 16),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.moveBy(
          const Offset(0, 560.0),
          timeStamp: const Duration(milliseconds: 32),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.moveBy(
          const Offset(0, 39.999),
          timeStamp: const Duration(milliseconds: 48),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.up(timeStamp: const Duration(milliseconds: 56));
        await tester.pumpAndSettle();

        expect(sheetFinder, findsNothing);
        expect(tester.takeException(), isNull);

        // Navigator must remain healthy and unlocked: reopening works cleanly.
        await tester.tap(find.byKey(const ValueKey('open-sheet')));
        await tester.pumpAndSettle();
        expect(sheetFinder, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}

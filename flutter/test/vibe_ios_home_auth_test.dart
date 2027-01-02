import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_device_cover_store.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_form_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/pages/terminal_page.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_home_page.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_settings_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_account_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_auth_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_bottom_action_bar.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_device_detail_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_keyboard_dock.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_pass_dialog.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_virtual_mac_keyboard.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart' hide isMacOS;
import 'package:image/image.dart' as img;

class _MemoryIosPersistence implements VibeAuthPersistence {
  _MemoryIosPersistence({this.token = '', this.user});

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
        'name': 'Test-iPhone',
      };

  @override
  Future<String> getDeviceUuid() async => 'test-ios-uuid';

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

class _FakeIosAuthClient implements VibeAuthClient {
  _FakeIosAuthClient({
    this.user,
    List<VibeAccountDevice>? initialDevices,
    List<VibeInviteItem>? initialInvites,
    List<VibeAccessPassItem>? initialPasses,
  })  : devices = initialDevices ??
            [
              const VibeAccountDevice(
                deviceId: '901234567',
                alias: 'My iPhone',
                hostname: 'my-iphone',
                platform: 'iOS',
                online: true,
                isCurrent: true,
                lastHeartbeatAt: 1700000090,
              ),
              const VibeAccountDevice(
                deviceId: '128490317',
                alias: 'Office MacBook Pro',
                hostname: 'office-mbp',
                platform: 'macOS',
                online: true,
                isCurrent: false,
                lastHeartbeatAt: 1700000095,
              ),
            ],
        invites = initialInvites ?? [],
        passes = initialPasses ?? [];

  VibeUserProfile? user;
  List<VibeAccountDevice> devices;
  List<VibeInviteItem> invites;
  List<VibeAccessPassItem> passes;

  bool requireInviteOnFirstSend = false;
  bool requireCaptchaOnFirstSend = false;
  int sendSmsCalls = 0;
  int captchaCreateCalls = 0;
  int passLoginCalls = 0;
  String? lastPassCode;
  String? lastSmsInviteCode;
  VibeCaptchaSubmission? lastCaptchaSubmission;
  String? lastRemovedDeviceId;
  bool? lastPasswordlessValue;
  bool logoutCalled = false;

  @override
  Future<VibeAuthConfig> getAuthConfig() async => const VibeAuthConfig(
        smsEnabled: true,
        registrationMode: 'invite',
        inviteRequiredForSignup: true,
        codeLength: 6,
        cooldownSeconds: 60,
      );

  @override
  Future<VibeCaptchaChallenge> createCaptcha() async {
    captchaCreateCalls += 1;
    return const VibeCaptchaChallenge(
      challengeId: 'cap_ios_1',
      targetRatio: 0.50,
      expiresIn: 120,
    );
  }

  @override
  Future<VibeSmsSendResult> sendSms({
    required String phone,
    required String scene,
    required String deviceUuid,
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  }) async {
    sendSmsCalls += 1;
    lastSmsInviteCode = inviteCode;
    lastCaptchaSubmission = captcha;

    if (requireCaptchaOnFirstSend && captcha == null) {
      throw const VibeAuthException(
        statusCode: 428,
        errorCode: 'CAPTCHA_REQUIRED',
        message: 'Captcha required',
      );
    }
    if (requireInviteOnFirstSend &&
        (inviteCode == null || inviteCode.trim().isEmpty)) {
      throw const VibeAuthException(
        statusCode: 403,
        errorCode: 'INVITE_REQUIRED',
        message: 'Invite required',
      );
    }
    return VibeSmsSendResult(
      ok: true,
      maskedPhone: maskChinaPhone(phone),
      cooldownSeconds: 60,
      validSeconds: 300,
    );
  }

  @override
  Future<VibeLoginResult> smsLogin({
    required String phone,
    required String code,
    String? inviteCode,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  }) async {
    const signedIn = VibeUserProfile(
      uid: 'u_ios_1',
      name: 'ios_user',
      displayName: 'Alex',
      maskedPhone: '138****8000',
      role: 'user',
      isAdmin: false,
      maxDevices: 5,
      boundDevicesCount: 2,
      onboardingDone: true,
    );
    user = signedIn;
    return const VibeLoginResult(
      accessToken: 'tok_ios_sms',
      isNewUser: false,
      deviceBound: true,
      deviceQuotaExceeded: false,
      user: signedIn,
    );
  }

  @override
  Future<VibeLoginResult> passLogin({
    required String code,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  }) async {
    passLoginCalls += 1;
    lastPassCode = code;
    const vipUser = VibeUserProfile(
      uid: 'u_vip_ios',
      name: 'vip_guest',
      displayName: 'VIP Guest',
      maskedPhone: '',
      role: 'user',
      isAdmin: false,
      maxDevices: 10,
      boundDevicesCount: 1,
      onboardingDone: true,
    );
    user = vipUser;
    return const VibeLoginResult(
      accessToken: 'tok_ios_pass',
      isNewUser: false,
      deviceBound: true,
      deviceQuotaExceeded: false,
      user: vipUser,
    );
  }

  @override
  Future<VibeMeResponse> getMe() async => VibeMeResponse(
        user: user!,
        currentDeviceId: '901234567',
      );

  @override
  Future<VibeMeResponse> updateMe({
    String? displayName,
    bool? allowPasswordless,
    bool? onboardingDone,
    String? deviceAlias,
  }) async {
    if (allowPasswordless != null) {
      lastPasswordlessValue = allowPasswordless;
    }
    user = user!.copyWith(
      displayName: displayName ?? user!.displayName,
      allowPasswordless: allowPasswordless ?? user!.allowPasswordless,
      onboardingDone: onboardingDone ?? user!.onboardingDone,
    );
    return VibeMeResponse(user: user!, currentDeviceId: '901234567');
  }

  @override
  Future<VibeAccountDevicesResponse> getMyDevices() async =>
      VibeAccountDevicesResponse(
        devices: List.of(devices),
        maxDevices: user?.maxDevices ?? 5,
        boundCount: devices.length,
        serverTime: 1700000100,
      );

  @override
  Future<void> bindCurrentDevice({String? alias}) async {}

  @override
  Future<void> removeDevice(String deviceId) async {
    lastRemovedDeviceId = deviceId;
    devices = devices.where((d) => d.deviceId != deviceId).toList();
  }

  @override
  Future<void> revokeOtherSessions() async {}

  @override
  Future<String> verifyOldPhone(String code) async => 'ticket_1';

  @override
  Future<VibeUserProfile> changePhone({
    required String rebindTicket,
    required String newPhone,
    required String code,
    bool revokeOthers = false,
  }) async =>
      user!;

  @override
  Future<void> deleteAccount({required String code}) async {}

  @override
  Future<List<VibeInviteItem>> listInvites() async => List.of(invites);

  @override
  Future<VibeInviteItem> createInvite({
    required int maxUses,
    required String note,
    required int expiresInDays,
  }) async {
    final created = VibeInviteItem(
      code: 'VR26K8M9',
      maxUses: maxUses,
      usedCount: 0,
      note: note,
      createdAt: 1700000000,
    );
    invites = [created, ...invites];
    return created;
  }

  @override
  Future<VibeInviteItem?> revokeInvite(String code) async => null;

  @override
  Future<List<VibeAccessPassItem>> listAccessPasses() async => List.of(passes);

  @override
  Future<VibeIssuedAccessPass> createAccessPass({
    required String displayName,
    required int maxUses,
    required int expiresInDays,
    String note = '',
    int? maxDevices,
  }) async {
    final item = VibeAccessPassItem(
      id: 'pass_ios_1',
      userId: 'u_vip_1',
      displayName: displayName,
      codeHint: 'A7K9',
      maxUses: maxUses,
      usedCount: 0,
      remainingUses: maxUses,
      maxDevices: maxDevices ?? 10,
      boundDevicesCount: 0,
      activeSessionsCount: 0,
      userStatus: 'active',
      note: note,
    );
    passes = [item, ...passes];
    return VibeIssuedAccessPass(
      pass: item,
      code: 'A7K9M2P4X8N3Q5W6',
      formattedCode: 'A7K9-M2P4-X8N3-Q5W6',
      activateUrl: 'viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6',
    );
  }

  @override
  Future<VibeIssuedAccessPass> reissueAccessPass({
    required String passId,
    int? maxUses,
    int? expiresInDays,
    String? note,
    bool revokePrevious = true,
    bool reactivateUser = false,
  }) =>
      throw UnimplementedError();

  @override
  Future<int> revokeAccessPass(
    String passId, {
    bool revokeSessions = false,
  }) async =>
      1;

  @override
  Future<void> logout({
    required String deviceId,
    required String deviceUuid,
  }) async {
    logoutCalled = true;
  }
}

VibeDevicesController _buildTestDevicesController({
  required List<VibeDeviceItem> devices,
  VibeReleaseHint? latestRelease,
  int serverTime = 1700000100,
  VoidCallback? onFetchCalled,
}) {
  return VibeDevicesController(
    fetchVrDevices: () async {
      onFetchCalled?.call();
      return VrDevicesResponse(
        devices: devices,
        ttlSeconds: 30,
        serverTime: serverTime,
        latestRelease: latestRelease,
      );
    },
    queryHbbsOnlines: (_) async {},
    loadLocalPeers: () {},
    getWssEnabled: () async => true,
    getIsLoggedIn: () => true,
    getMyId: () => '901234567',
    getAbPeers: () => const <Peer>[],
    getFavPeers: () => const <Peer>[],
    getRecentPeers: () => const <Peer>[],
  );
}

Widget _wrapApp({
  required Widget child,
  VibeLocale locale = VibeLocale.zhCn,
  ThemeMode themeMode = ThemeMode.light,
}) {
  return VibeL10nScope(
    locale: locale,
    child: MaterialApp(
      theme: MyTheme.lightTheme,
      darkTheme: MyTheme.darkTheme,
      themeMode: themeMode,
      home: child,
    ),
  );
}

const _sampleDevices = <VibeDeviceItem>[
  VibeDeviceItem(
    id: '128490317',
    alias: 'Office MacBook Pro',
    hostname: 'office-mbp',
    platform: 'macOS',
    os: 'macOS 15.3',
    cpu: 'Apple M3 Max',
    memory: '64 GB',
    online: true,
    lastHeartbeatAt: 1700000080,
    vrApiBacked: true,
    presenceSource: VibePresenceSource.vrApi,
  ),
  VibeDeviceItem(
    id: '245678901',
    alias: 'Home Mac Studio',
    hostname: 'home-studio',
    platform: 'macOS',
    os: 'macOS 15.3',
    cpu: 'Apple M2 Ultra',
    memory: '128 GB',
    online: false,
    lastHeartbeatAt: 1699996000,
    vrApiBacked: true,
    presenceSource: VibePresenceSource.vrApi,
  ),
];

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
    VibePassLinkCoordinator.instance.clearPendingCode();
  });

  group('iPhone (393x852) & iPad (1194x834) responsive bilingual zero-overflow', () {
    for (final (label, size, isTablet) in [
      ('iPhone 393x852', const Size(393, 852), false),
      ('iPad 1194x834', const Size(1194, 834), true),
    ]) {
      for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
        for (final mode in [ThemeMode.light, ThemeMode.dark]) {
          testWidgets(
            '$label renders cleanly in ${locale.configCode} / ${mode.name}',
            (tester) async {
              VibeL10n.setTestLocale(locale);
              tester.view.physicalSize = size;
              tester.view.devicePixelRatio = 1.0;
              addTearDown(() {
                tester.view.resetPhysicalSize();
                tester.view.resetDevicePixelRatio();
              });

              final persistence = _MemoryIosPersistence(
                token: 'tok_live',
                user: const VibeUserProfile(
                  uid: 'u_1',
                  name: 'dev',
                  displayName: 'Chunyang',
                  maskedPhone: '138****8000',
                  role: 'admin',
                  isAdmin: true,
                ),
              );
              final auth = VibeAuthService(
                client: _FakeIosAuthClient(user: persistence.user),
                persistence: persistence,
                initialUser: persistence.user,
              );
              final controller = _buildTestDevicesController(
                devices: _sampleDevices,
                latestRelease: const VibeReleaseHint(
                  version: '2.1.0',
                  buildNumber: 210,
                ),
              );
              addTearDown(controller.dispose);
              await controller.refresh();

              await tester.pumpWidget(
                _wrapApp(
                  locale: locale,
                  themeMode: mode,
                  child: VibeIosHomePage(
                    authService: auth,
                    devicesController: controller,
                    passLinkCoordinator: VibePassLinkCoordinator(),
                    enableLiveRuntime: false,
                    initialSvcStatus: SvcStatus.ready,
                    currentAppVersion: '1.5.46',
                    themeModeOverride: mode,
                    currentLangOverride: locale.configCode,
                  ),
                ),
              );
              await tester.pumpAndSettle();

              expect(tester.takeException(), isNull);
              expect(find.text('Office MacBook Pro'), findsOneWidget);
              expect(find.text('Home Mac Studio'), findsOneWidget);
              expect(find.text('Apple M3 Max'), findsOneWidget);
              // Production iOS UI must never render TestFlight, local network
              // nagging banners, or private gateway domain pills when online.
              expect(find.byKey(const ValueKey('vibe-ios-testflight-banner')),
                  findsNothing);
              expect(
                  find.byKey(const ValueKey('vibe-ios-local-network-banner')),
                  findsNothing);
              expect(find.byKey(const ValueKey('vibe-ios-gateway-pill')),
                  findsNothing);
              expect(
                  find.byKey(const ValueKey('vibe-ios-connection-status-pill')),
                  findsNothing);

              if (isTablet) {
                expect(find.byKey(const ValueKey('vibe-ios-tablet-layout')),
                    findsOneWidget);
                expect(
                    find.byKey(const ValueKey('vibe-ios-tablet-device-grid')),
                    findsOneWidget);
              } else {
                expect(find.byKey(const ValueKey('vibe-ios-bottom-nav')),
                    findsOneWidget);
              }

              // Switch to Settings tab and verify zero overflow too
              await tester.tap(find.byKey(const ValueKey('vibe-ios-nav-settings')));
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
              expect(find.byKey(const ValueKey('vibe-ios-settings-list')),
                  findsOneWidget);
            },
          );
        }
      }
    }
  });

  group('Workbench interactions: 4 quick actions, quick connect & production cleanliness', () {
    testWidgets('device card triggers desktop/file/terminal/portForward without beta/nag banners',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final persistence = _MemoryIosPersistence(
        token: 'tok_live',
        user: const VibeUserProfile(
          uid: 'u_1',
          name: 'dev',
          displayName: 'Alex',
          maskedPhone: '138****8000',
        ),
      );
      final auth = VibeAuthService(
        client: _FakeIosAuthClient(user: persistence.user),
        persistence: persistence,
        initialUser: persistence.user,
      );
      final controller = _buildTestDevicesController(
        devices: _sampleDevices,
        latestRelease: const VibeReleaseHint(
          version: '2.0.0',
          buildNumber: 200,
        ),
      );
      addTearDown(controller.dispose);
      await controller.refresh();

      final triggered = <(String, VibeIosConnectAction)>[];
      var openedAppSettings = false;

      await tester.pumpWidget(
        _wrapApp(
          child: VibeIosHomePage(
            authService: auth,
            devicesController: controller,
            passLinkCoordinator: VibePassLinkCoordinator(),
            enableLiveRuntime: false,
            initialSvcStatus: SvcStatus.ready,
            currentAppVersion: '1.5.46',
            onConnectAction: (id, action, {device}) async {
              triggered.add((id, action));
            },
            onOpenAppSettings: () async => openedAppSettings = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Zero TestFlight or local network banners on production home page.
      expect(find.byKey(const ValueKey('vibe-ios-testflight-banner')),
          findsNothing);
      expect(find.byKey(const ValueKey('vibe-ios-local-network-banner')),
          findsNothing);
      expect(find.textContaining('TestFlight'), findsNothing);

      // Navigate to Remote Assist tab via header pill or 3-slot bottom nav & submit
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-quick-connect-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vibe-ios-remote-help-view')),
          findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('vibe-ios-quick-connect-input')),
        '888999000',
      );
      await tester.pump();
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-quick-connect-submit')));
      await tester.pump();
      expect(triggered, contains(('888999000', VibeIosConnectAction.desktop)));

      // Switch back to My Devices tab
      await tester.tap(find.byKey(const ValueKey('vibe-ios-nav-devices')));
      await tester.pumpAndSettle();

      // Primary Hero card one-tap Enter Desktop
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-device-desktop-128490317')));
      await tester.pump();
      expect(triggered, contains(('128490317', VibeIosConnectAction.desktop)));

      // Open full-bleed Device Detail page (I02) and trigger File / Terminal / Port Bento tiles
      await tester.tap(find.text('Office MacBook Pro'));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeIosDeviceDetailPage.pageKey), findsOneWidget);

      for (final (toolKey, expectedAction) in [
        (VibeIosDeviceDetailPage.toolTileKey('file'), VibeIosConnectAction.fileTransfer),
        (VibeIosDeviceDetailPage.toolTileKey('terminal'), VibeIosConnectAction.terminal),
        (VibeIosDeviceDetailPage.toolTileKey('port'), VibeIosConnectAction.portForward),
      ]) {
        final finder = find.byKey(toolKey);
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pump();
        expect(triggered, contains(('128490317', expectedAction)));
      }

      await tester.tap(find.byKey(VibeIosDeviceDetailPage.backButtonKey));
      await tester.pumpAndSettle();

      // Open Me tab and verify Bento System Permissions card works
      await tester.tap(find.byKey(const ValueKey('vibe-ios-nav-settings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vibe-ios-me-bento-row')), findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-settings-local-net-btn')));
      await tester.pump();
      expect(openedAppSettings, isTrue);
      expect(find.textContaining('TestFlight'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('port forward shows VibeGlass sheet when no handler is injected',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final persistence = _MemoryIosPersistence(
        token: 'tok_live',
        user: const VibeUserProfile(
          uid: 'u_1',
          name: 'dev',
          displayName: 'Alex',
          maskedPhone: '138****8000',
        ),
      );
      final auth = VibeAuthService(
        client: _FakeIosAuthClient(user: persistence.user),
        persistence: persistence,
        initialUser: persistence.user,
      );
      final controller = _buildTestDevicesController(devices: _sampleDevices);
      addTearDown(controller.dispose);
      await controller.refresh();

      await tester.pumpWidget(
        _wrapApp(
          locale: VibeLocale.en,
          child: VibeIosHomePage(
            authService: auth,
            devicesController: controller,
            passLinkCoordinator: VibePassLinkCoordinator(),
            enableLiveRuntime: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Device Detail -> tap Port Forwarding Bento card
      await tester.tap(find.text('Office MacBook Pro'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(VibeIosDeviceDetailPage.toolTileKey('port')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('vibe_ios_pf_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('vibe_ios_pf_close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('vibe_ios_pf_sheet')), findsNothing);
    });
  });

  group('VibeIosAuthSheet (P01): +86 3-4-4, invite gate, 428 captcha, oneTimeCode OTP & pass entry', () {
    testWidgets('formats +86 3-4-4 phone, expands invite gate, configures AutofillHints.oneTimeCode OTP',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final client = _FakeIosAuthClient()..requireInviteOnFirstSend = true;
      final persistence = _MemoryIosPersistence();
      final auth = VibeAuthService(client: client, persistence: persistence);

      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: VibeIosAuthSheet(authService: auth),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Enter 11-digit phone -> 3-4-4 formatted
      final phoneField =
          find.byKey(const ValueKey('vibe-ios-auth-phone-input'));
      await tester.enterText(phoneField, '13800138000');
      await tester.pump();
      expect(
        tester.widget<TextField>(phoneField).controller?.text,
        '138 0013 8000',
      );

      // Agree terms & send SMS -> triggers INVITE_REQUIRED gate
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-auth-agree-checkbox')));
      await tester.pump();
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-auth-send-code-btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vibe-ios-auth-step-invite')),
          findsOneWidget);

      // Enter invite code (XXXX-XXXX) and submit -> transitions to 6-box OTP
      final inviteField =
          find.byKey(const ValueKey('vibe-ios-auth-invite-input'));
      await tester.enterText(inviteField, 'vr26k8m9');
      await tester.pump();
      expect(
        tester.widget<TextField>(inviteField).controller?.text,
        'VR26-K8M9',
      );
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-auth-invite-submit')));
      await tester.pumpAndSettle();

      expect(client.lastSmsInviteCode, 'VR26K8M9');
      expect(
          find.byKey(const ValueKey('vibe-ios-auth-step-otp')), findsOneWidget);

      // Verify iOS SMS AutoFill hint & numeric keyboard on OTP input
      final otpTextField = tester.widget<TextField>(
        find.byKey(const ValueKey('vibe-ios-otp-field')),
      );
      expect(otpTextField.autofillHints, contains(AutofillHints.oneTimeCode));
      expect(otpTextField.keyboardType, TextInputType.number);
      expect(tester.takeException(), isNull);
    });

    testWidgets('handles 428 CAPTCHA_REQUIRED slider and switch-to-pass callback',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final client = _FakeIosAuthClient()..requireCaptchaOnFirstSend = true;
      final persistence = _MemoryIosPersistence();
      final auth = VibeAuthService(client: client, persistence: persistence);
      var switchedToPass = false;

      await tester.pumpWidget(
        _wrapApp(
          locale: VibeLocale.en,
          child: Scaffold(
            body: VibeIosAuthSheet(
              authService: auth,
              onSwitchToPassCode: () => switchedToPass = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('vibe-ios-auth-phone-input')),
        '13900139000',
      );
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-auth-agree-checkbox')));
      await tester.pump();
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-auth-send-code-btn')));
      await tester.pumpAndSettle();

      expect(client.captchaCreateCalls, 1);
      expect(find.byKey(const ValueKey('vibe-ios-captcha-card')), findsOneWidget);

      // Drag slider thumb to complete captcha and re-send SMS
      await tester.drag(
        find.byKey(const ValueKey('vibe-ios-captcha-thumb')),
        const Offset(130, 0),
      );
      await tester.pumpAndSettle();
      expect(client.lastCaptchaSubmission, isNotNull);
      expect(client.lastCaptchaSubmission!.challengeId, 'cap_ios_1');
      expect(
          find.byKey(const ValueKey('vibe-ios-auth-step-otp')), findsOneWidget);

      // Back to phone & tap exclusive access pass button
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-auth-change-phone')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-auth-pass-entry-btn')));
      await tester.pumpAndSettle();
      expect(switchedToPass, isTrue);
    });
  });

  group('VibeIosAccountSheet (P06): profile, kick device, passwordless, admin invites & passes', () {
    testWidgets('admin can edit nickname, kick device, toggle passwordless, create invite & pass',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const adminUser = VibeUserProfile(
        uid: 'u_admin',
        name: 'owner',
        displayName: 'Station Owner',
        maskedPhone: '138****8000',
        role: 'admin',
        isAdmin: true,
        maxDevices: 10,
        boundDevicesCount: 2,
        allowPasswordless: true,
      );
      final client = _FakeIosAuthClient(user: adminUser);
      final persistence = _MemoryIosPersistence(
        token: 'tok_admin',
        user: adminUser,
      );
      final auth = VibeAuthService(
        client: client,
        persistence: persistence,
        initialUser: adminUser,
      );

      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: VibeIosAccountSheet(authService: auth),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Station Owner'), findsOneWidget);
      expect(find.text('+86 138****8000'), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-ios-admin-invites-section')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-ios-admin-passes-section')),
          findsOneWidget);

      // Edit nickname
      await tester.tap(
          find.byKey(const ValueKey('vibe-ios-account-edit-nickname-btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('vibe-ios-account-nickname-input')),
        'Captain',
      );
      await tester.tap(
          find.byKey(const ValueKey('vibe-ios-account-save-nickname-btn')));
      await tester.pumpAndSettle();
      expect(auth.currentUser?.displayName, 'Captain');

      // Kick non-current device with confirmation
      final removeBtn = find.byKey(
        const ValueKey('vibe-ios-account-remove-device-128490317'),
      );
      await tester.ensureVisible(removeBtn);
      await tester.tap(removeBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('vibe-ios-confirm-dialog-ok')));
      await tester.pumpAndSettle();
      expect(client.lastRemovedDeviceId, '128490317');

      // Toggle passwordless access
      final pwdSwitch = find
          .byKey(const ValueKey('vibe-ios-account-passwordless-switch'));
      await tester.ensureVisible(pwdSwitch);
      await tester.tap(pwdSwitch);
      await tester.pumpAndSettle();
      expect(client.lastPasswordlessValue, isFalse);

      // Create admin invite
      final toggleInvite =
          find.byKey(const ValueKey('vibe-ios-admin-toggle-invite-btn'));
      await tester.ensureVisible(toggleInvite);
      await tester.tap(toggleInvite);
      await tester.pumpAndSettle();
      final submitInvite =
          find.byKey(const ValueKey('vibe-ios-admin-create-invite-submit'));
      await tester.ensureVisible(submitInvite);
      await tester.tap(submitInvite);
      await tester.pumpAndSettle();
      expect(find.text('VR26-K8M9'), findsOneWidget);

      // Create admin VIP direct access pass
      final togglePass =
          find.byKey(const ValueKey('vibe-ios-admin-toggle-pass-btn'));
      await tester.ensureVisible(togglePass);
      await tester.tap(togglePass);
      await tester.pumpAndSettle();
      final passNameInput =
          find.byKey(const ValueKey('vibe-ios-admin-pass-name-input'));
      await tester.ensureVisible(passNameInput);
      await tester.enterText(passNameInput, 'Partner iPad');
      final submitPass =
          find.byKey(const ValueKey('vibe-ios-admin-create-pass-submit'));
      await tester.ensureVisible(submitPass);
      await tester.tap(submitPass);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vibe-ios-admin-issued-pass-card')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('non-admin user does not see admin invite/pass management',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const normalUser = VibeUserProfile(
        uid: 'u_std',
        name: 'std',
        displayName: 'Guest',
        maskedPhone: '139****0000',
        role: 'user',
        isAdmin: false,
      );
      final auth = VibeAuthService(
        client: _FakeIosAuthClient(user: normalUser),
        persistence: _MemoryIosPersistence(token: 'tok_std', user: normalUser),
        initialUser: normalUser,
      );

      await tester.pumpWidget(
        _wrapApp(
          locale: VibeLocale.en,
          child: Scaffold(body: VibeIosAccountSheet(authService: auth)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vibe-ios-admin-invites-section')),
          findsNothing);
      expect(find.byKey(const ValueKey('vibe-ios-admin-passes-section')),
          findsNothing);
    });
  });

  group('viberemote://activate Deep Link redaction & pass activation flows (P01b)', () {
    test('redactSensitiveUriForLog redacts activate code and handleUriLink queues coordinator', () {
      const rawUrl = 'viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6';
      final redacted = redactSensitiveUriForLog(rawUrl);
      expect(redacted, isNot(contains('A7K9')));
      expect(redacted, contains('REDACTED'));

      expect(maskAccessPassCodeForUi('A7K9-M2P4-X8N3-Q5W6'),
          'A7K9-••••-••••-Q5W6');

      final handled = handleUriLink(uriString: rawUrl);
      expect(handled, isFalse);
      expect(
        VibePassLinkCoordinator.instance.peekPendingCode(),
        'A7K9M2P4X8N3Q5W6',
      );
    });

    testWidgets('unauthenticated Deep Link triggers confirmation dialog and refreshes devices',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final client = _FakeIosAuthClient();
      final persistence = _MemoryIosPersistence();
      final auth = VibeAuthService(client: client, persistence: persistence);
      final coordinator = VibePassLinkCoordinator();
      var refreshCount = 0;
      final controller = _buildTestDevicesController(
        devices: _sampleDevices,
        onFetchCalled: () => refreshCount += 1,
      );
      addTearDown(controller.dispose);

      // Simulate cold-start pending pass link before page mounts
      expect(
        coordinator.submitUri(
          Uri.parse('viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6'),
        ),
        isTrue,
      );

      String? toastNotice;
      await tester.pumpWidget(
        _wrapApp(
          child: VibeIosHomePage(
            authService: auth,
            devicesController: controller,
            passLinkCoordinator: coordinator,
            enableLiveRuntime: false,
            onNotice: (m) => toastNotice = m,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Confirmation dialog should be shown with masked code and NO switch warning
      expect(find.byKey(const ValueKey('vibe-ios-pass-dialog')), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-ios-pass-masked-pill')),
          findsOneWidget);
      expect(find.textContaining('A7K9-••••-••••-Q5W6'), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-ios-pass-switch-warning')),
          findsNothing);

      // Confirm activation
      await tester.tap(find.byKey(const ValueKey('vibe-ios-pass-confirm-btn')));
      await tester.pumpAndSettle();

      expect(client.passLoginCalls, 1);
      expect(client.lastPassCode, 'A7K9M2P4X8N3Q5W6');
      expect(auth.isLoggedIn, isTrue);
      expect(refreshCount, greaterThanOrEqualTo(1));
      expect(toastNotice, isNotNull);
      expect(coordinator.hasPendingCode, isFalse);
    });

    testWidgets('authenticated warm-start Deep Link shows switch-account warning',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const currentUser = VibeUserProfile(
        uid: 'u_existing',
        name: 'existing',
        displayName: 'Existing User',
        maskedPhone: '138****8000',
      );
      final client = _FakeIosAuthClient(user: currentUser);
      final persistence =
          _MemoryIosPersistence(token: 'tok_old', user: currentUser);
      final auth = VibeAuthService(
        client: client,
        persistence: persistence,
        initialUser: currentUser,
      );
      final coordinator = VibePassLinkCoordinator();
      final controller = _buildTestDevicesController(devices: _sampleDevices);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrapApp(
          locale: VibeLocale.en,
          child: VibeIosHomePage(
            authService: auth,
            devicesController: controller,
            passLinkCoordinator: coordinator,
            enableLiveRuntime: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Warm-start Deep Link arrives
      coordinator.submitUri(
        Uri.parse('viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6'),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vibe-ios-pass-dialog')), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-ios-pass-switch-warning')),
          findsOneWidget);
      expect(find.textContaining('Existing User'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('vibe-ios-pass-confirm-btn')));
      await tester.pumpAndSettle();
      expect(client.passLoginCalls, 1);
      expect(auth.currentUser?.displayName, 'VIP Guest');
    });
  });

  group('VibeIosSettingsPage & VibeGlass iOS dialog/toast/theme narrow-screen guards', () {
    testWidgets('settings page switches theme & language cleanly without clutter',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final auth = VibeAuthService(
        client: _FakeIosAuthClient(),
        persistence: _MemoryIosPersistence(),
      );
      ThemeMode? selectedTheme;
      String? selectedLang;

      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: VibeIosSettingsPage(
              authService: auth,
              currentVersion: '1.5.46',
              onOpenAccount: () {},
              onOpenAuth: () {},
              onOpenPassDialog: () {},
              onOpenAppSettings: () async {},
              themeModeOverride: ThemeMode.system,
              onThemeModeChanged: (m) async => selectedTheme = m,
              currentLangOverride: 'zh-cn',
              onLanguageChanged: (l) async => selectedLang = l,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('vibe-ios-theme-dark')));
      await tester.pump();
      expect(selectedTheme, ThemeMode.dark);

      await tester.tap(find.byKey(const ValueKey('vibe-ios-lang-en')));
      await tester.pump();
      expect(selectedLang, 'en');
      expect(
        find.byKey(const ValueKey('vibe-ios-settings-version-label')),
        findsOneWidget,
      );
      expect(find.textContaining('TestFlight'), findsNothing);
      expect(find.textContaining('私有网关'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('VibeGlass dialogs/loading/waiting/toast render cleanly on 393x852 iPhone',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      expect(useVibeGlassUi, isMacOS || isIOS || isAndroid);

      for (final widgetUnderTest in <Widget>[
        VibeGlassLoadingCard(
          title: 'Connecting to Mac Studio...',
          subtitle: 'Negotiating P2P direct channel',
          onCancel: () {},
        ),
        VibeGlassWaitingFrameCard(
          message: 'Waiting for first hardware-decoded frame...',
          onCancel: () {},
        ),
        VibeGlassConfirmDialog(
          title: 'Confirm Action',
          message: 'Verify responsive layout on narrow iPhone screens.',
          cancelLabel: 'Cancel',
          confirmLabel: 'Confirm',
          onCancel: () {},
          onConfirm: () {},
        ),
        const Center(
          child: VibeGlassToastBanner(
            text: 'Connected via private P2P tunnel (18 ms)',
            tone: VibeToastTone.success,
          ),
        ),
      ]) {
        await tester.pumpWidget(
          _wrapApp(
            locale: VibeLocale.en,
            child: Scaffold(body: widgetUnderTest),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
      }
    });

    test('new iOS mobile UI files contain zero BackdropFilter or legacy UI patterns', () {
      final root = Directory('lib').existsSync()
          ? Directory('lib')
          : Directory('flutter/lib');
      const newFiles = [
        'mobile/pages/vibe_ios_home_page.dart',
        'mobile/pages/vibe_ios_settings_page.dart',
        'mobile/widgets/vibe_ios_auth_sheet.dart',
        'mobile/widgets/vibe_ios_account_sheet.dart',
        'mobile/widgets/vibe_ios_device_detail_page.dart',
        'mobile/widgets/vibe_ios_pass_dialog.dart',
        'common/vibe_devices_controller.dart',
      ];
      final forbidden = <RegExp>[
        RegExp(r'\bBackdropFilter\b'),
        RegExp(r'\bAlertDialog\b'),
        RegExp(r'\bCustomAlertDialog\b'),
        RegExp(r'\bMyTheme\.accent\b'),
        RegExp(r'0[xX][fF]{2}0071[fF]{2}|#0071[fF]{2}'),
      ];

      for (final rel in newFiles) {
        final file = File('${root.path}/$rel');
        expect(file.existsSync(), isTrue, reason: 'Missing $rel');
        // Strip // line comments before scanning code tokens.
        final codeOnly = file
            .readAsStringSync()
            .split('\n')
            .where((line) => !line.trimLeft().startsWith('//'))
            .join('\n');
        for (final re in forbidden) {
          expect(
            re.hasMatch(codeOnly),
            isFalse,
            reason: '$rel matched forbidden pattern ${re.pattern}',
          );
        }
      }
    });

    test('IOS-15: formatVibeIosDeviceMetadataLine cleans redundant macos / MacOS prefixes', () {
      const dev = VibeDeviceItem(
        id: '261100200',
        platform: 'Mac OS',
        os: 'macos / MacOS 15.7.9',
        memory: '32GB',
      );
      expect(
        formatVibeIosDeviceMetadataLine(dev),
        'macOS 15.7.9 · 32GB · ID 261 100 200',
      );
    });

    test('IOS-15: production iOS UI files contain zero TestFlight, itms-beta, or gateway host leakage', () {
      final root = Directory('lib').existsSync()
          ? Directory('lib')
          : Directory('flutter/lib');
      const iosUiFiles = [
        'mobile/pages/vibe_ios_home_page.dart',
        'mobile/pages/vibe_ios_settings_page.dart',
        'mobile/widgets/vibe_ios_action_sheet.dart',
        'mobile/widgets/vibe_ios_diagnostics_sheet.dart',
        'common/vibe_l10n/vibe_strings_ios.dart',
      ];
      final forbidden = <RegExp>[
        RegExp(r'TestFlight', caseSensitive: false),
        RegExp(r'itms-beta://', caseSensitive: false),
        RegExp(r'\b_gatewayHost\b|\bgatewayHost\b'),
        RegExp(r'VideoToolbox', caseSensitive: false),
        RegExp(r'故障逃生'),
        RegExp(r'私有网关'),
      ];

      for (final rel in iosUiFiles) {
        final file = File('${root.path}/$rel');
        expect(file.existsSync(), isTrue, reason: 'Missing $rel');
        final codeOnly = file
            .readAsStringSync()
            .split('\n')
            .where((line) => !line.trimLeft().startsWith('//'))
            .join('\n');
        for (final re in forbidden) {
          expect(
            re.hasMatch(codeOnly),
            isFalse,
            reason: '$rel matched forbidden production leak pattern ${re.pattern}',
          );
        }
      }
    });

    testWidgets(
        'IOS-15: VibeIosHomePage shows offline status pill without domain when disconnected, and hides it when online',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final auth = VibeAuthService(
        client: _FakeIosAuthClient(),
        persistence: _MemoryIosPersistence(),
      );
      final controller = _buildTestDevicesController(
        devices: _sampleDevices,
        latestRelease: const VibeReleaseHint(
          version: '1.5.99',
          buildNumber: 999,
        ),
      );
      addTearDown(controller.dispose);
      await controller.refresh();

      await tester.pumpWidget(
        _wrapApp(
          child: VibeIosHomePage(
            authService: auth,
            devicesController: controller,
            enableLiveRuntime: false,
            initialSvcStatus: SvcStatus.notReady,
            currentAppVersion: '1.5.46',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('vibe-ios-connection-status-pill')),
        findsOneWidget,
      );
      expect(find.text('网络未连接'), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-ios-testflight-banner')),
          findsNothing);
      expect(find.byKey(const ValueKey('vibe-ios-local-network-banner')),
          findsNothing);
      expect(tester.takeException(), isNull);
    });

    test('P1-2 / P1-3 / P2-1: iOS deep-link, VibeGlass gate & non-desktop language reload guards hold', () {
      final flutterRoot =
          Directory('lib').existsSync() ? Directory('.') : Directory('flutter');

      // P1-2: AppDelegate only falls back to pendingLaunchUrl when plugins did not handle URL,
      // and common.dart does not cache raw plaintext initial URLs in global state.
      final appDelegate =
          File('${flutterRoot.path}/ios/Runner/AppDelegate.swift')
              .readAsStringSync();
      expect(
        appDelegate,
        contains('let handled = super.application(UIApplication.shared, didFinishLaunchingWithOptions: launchOptions)'),
      );
      expect(
        appDelegate,
        contains('if !handled, let launchURL = launchURL'),
      );
      final commonDart =
          File('${flutterRoot.path}/lib/common.dart').readAsStringSync();
      expect(commonDart, isNot(contains('_lastHandledInitialUniLink')));

      // P1-3: Session dialogs and toasts use useVibeGlassUi rather than macOS-only isMacOS.
      final modelDart =
          File('${flutterRoot.path}/lib/models/model.dart').readAsStringSync();
      expect(
        RegExp(r'if\s*\(\s*isMacOS\s*\)\s*\{\s*(?:showVibeGlass|final resolvedTitle)').hasMatch(modelDart),
        isFalse,
      );
      expect(
        RegExp(r'isMacOS\s*\?\s*VibeGlassWaitingFrameCard').hasMatch(modelDart),
        isFalse,
      );
      final dialogDart =
          File('${flutterRoot.path}/lib/common/widgets/dialog.dart')
              .readAsStringSync();
      expect(
        RegExp(r'\bisMacOS\b').hasMatch(dialogDart),
        isFalse,
        reason: 'All VibeGlass UI branches in dialog.dart must use useVibeGlassUi.',
      );

      // P2-1: Non-desktop language change never invokes DesktopMultiWindow.
      final l10nDart =
          File('${flutterRoot.path}/lib/common/vibe_l10n/vibe_l10n.dart')
              .readAsStringSync();
      expect(l10nDart, contains('if (isWeb || !isDesktop)'));
      expect(
        RegExp(r'Future<void>\s+reloadAllWindows\(\)\s+async\s*\{\s*reloadCurrentWindow\(\);\s*if\s*\(!isDesktop\)\s*return;')
            .hasMatch(commonDart),
        isTrue,
      );
    });

    test('Round-2 P1-1: VibeDevicesController resolves local ID fallback when serverId is placeholder so iOS self device is filtered out',
        () async {
      final controller = VibeDevicesController(
        fetchVrDevices: () async => VrDevicesResponse(
          devices: [
            ..._sampleDevices,
            const VibeDeviceItem(
              id: '999888777',
              alias: 'My iPhone',
              platform: 'iOS',
              os: 'iOS 18',
              online: false,
              inAddressBook: true,
              presenceSource: VibePresenceSource.vrApi,
              vrApiBacked: true,
            ),
          ],
          ttlSeconds: 60,
          serverTime: 1700000000,
        ),
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => false,
        getIsLoggedIn: () => true,
        getMyId: () => 'Generating ...',
        resolveMyId: () async => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
      );
      addTearDown(controller.dispose);

      await controller.refresh();

      expect(controller.devices.map((d) => d.id), isNot(contains('999888777')));
      expect(controller.devices.length, _sampleDevices.length);
    });

    test('Round-2 P1-2: resolveVibeIosGatewayStatus maps unconfigured, connecting, online, and offline states accurately', () {
      expect(
        resolveVibeIosGatewayStatus(
          hasConfiguredGateway: false,
          vrApiActive: false,
          healthProbeOk: null,
        ),
        SvcStatus.notReady,
      );
      expect(
        resolveVibeIosGatewayStatus(
          hasConfiguredGateway: true,
          vrApiActive: false,
          healthProbeOk: null,
        ),
        SvcStatus.connecting,
      );
      expect(
        resolveVibeIosGatewayStatus(
          hasConfiguredGateway: true,
          vrApiActive: true,
          healthProbeOk: null,
        ),
        SvcStatus.ready,
      );
      expect(
        resolveVibeIosGatewayStatus(
          hasConfiguredGateway: true,
          vrApiActive: false,
          healthProbeOk: true,
        ),
        SvcStatus.ready,
      );
      expect(
        resolveVibeIosGatewayStatus(
          hasConfiguredGateway: true,
          vrApiActive: false,
          healthProbeOk: false,
        ),
        SvcStatus.notReady,
      );

      final flutterRoot =
          Directory('lib').existsSync() ? Directory('.') : Directory('flutter');
      final homeDart =
          File('${flutterRoot.path}/lib/mobile/pages/vibe_ios_home_page.dart')
              .readAsStringSync();
      expect(homeDart, contains('gFFI.serverModel.fetchID()'));
      expect(homeDart, isNot(contains('mainGetConnectStatus')));
    });
  });

  group('PG-4: Pure Liquid Glass V2.1 iOS / iPadOS redesign & cover pipeline', () {
    testWidgets(
        'I01/I02/I03: renders 3-slot nav, primary hero card, 2-col online cover Bento grid, offline dim row, full-bleed detail, cover upload/restore, and drag-reorder persistence',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final coverClient = _FakeIosCoverApiClient();
      final coverStore = VibeDeviceCoverStore(
        apiClient: coverClient,
        coverDirectoryProvider: () async => null,
        resolveBaseUrl: () async => 'https://vr.example.com',
        resolveAccessToken: () => 'tok_live',
        getIsLoggedIn: () => true,
        customImageProcessor: (bytes) async =>
            VibeDeviceCoverProcessor.processCustomCoverBytes(bytes),
      );
      addTearDown(coverStore.dispose);

      const multiDevices = <VibeDeviceItem>[
        VibeDeviceItem(
          id: '128490317',
          alias: 'Office MacBook Pro',
          hostname: 'office-mbp',
          platform: 'macOS',
          os: 'macOS 15.3',
          cpu: 'Apple M3 Max',
          memory: '64 GB',
          online: true,
          lastHeartbeatAt: 1700000090,
          vrApiBacked: true,
          presenceSource: VibePresenceSource.vrApi,
        ),
        VibeDeviceItem(
          id: '334455667',
          alias: 'Lab Mac Mini',
          hostname: 'lab-mini',
          platform: 'macOS',
          os: 'macOS 15.3',
          cpu: 'Apple M4 Pro',
          memory: '48 GB',
          online: true,
          lastHeartbeatAt: 1700000088,
          vrApiBacked: true,
          presenceSource: VibePresenceSource.vrApi,
        ),
        VibeDeviceItem(
          id: '245678901',
          alias: 'Home Mac Studio',
          hostname: 'home-studio',
          platform: 'macOS',
          os: 'macOS 15.3',
          cpu: 'Apple M2 Ultra',
          memory: '128 GB',
          online: false,
          lastHeartbeatAt: 1699996000,
          vrApiBacked: true,
          presenceSource: VibePresenceSource.vrApi,
        ),
      ];

      final persistence = _MemoryIosPersistence(
        token: 'tok_live',
        user: const VibeUserProfile(
          uid: 'u_pg4',
          name: 'dev',
          displayName: 'Alex',
          maskedPhone: '138****8000',
          maxDevices: 32,
          boundDevicesCount: 4,
        ),
      );
      final auth = VibeAuthService(
        client: _FakeIosAuthClient(user: persistence.user),
        persistence: persistence,
        initialUser: persistence.user,
      );
      final controller = _buildTestDevicesController(devices: multiDevices);
      addTearDown(controller.dispose);
      await controller.refresh();

      List<String>? persistedOrder;
      final tinyImg = img.Image(width: 64, height: 36);
      img.fill(tinyImg, color: img.ColorRgb8(42, 48, 60));
      final sampleJpg = Uint8List.fromList(img.encodeJpg(tinyImg, quality: 80));

      final notices = <String>[];
      await tester.pumpWidget(
        _wrapApp(
          child: VibeIosHomePage(
            authService: auth,
            devicesController: controller,
            coverStore: coverStore,
            passLinkCoordinator: VibePassLinkCoordinator(),
            enableLiveRuntime: false,
            initialSvcStatus: SvcStatus.ready,
            currentAppVersion: '1.5.56',
            onSaveQuickToolsOrder: (order) async => persistedOrder = order,
            onPickCoverBytes: () async => sampleJpg,
            onNotice: notices.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 3-slot floating bottom nav: My Devices / Remote Assist / Me
      expect(find.byKey(const ValueKey('vibe-ios-nav-devices')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('vibe-ios-nav-remote-help')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('vibe-ios-nav-settings')), findsOneWidget);

      // I01 differentiated layout: Hero full-width card + 2-col Bento grid + Offline compact row with 45% dim veil
      final heroId = controller.devices.firstWhere((d) => d.online).id;
      expect(
        find.byKey(ValueKey('vibe-ios-hero-device-card-$heroId')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('vibe-ios-bento-online-grid')),
        findsOneWidget,
      );
      expect(find.text('Lab Mac Mini'), findsOneWidget);
      expect(find.text('Office MacBook Pro'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('vibe-ios-offline-section')),
        findsOneWidget,
      );
      expect(find.byKey(VibeDeviceCoverView.offlineDimVeilKey), findsOneWidget);

      // Tap Hero card -> Full-bleed Device Detail (I02)
      await tester.tap(find.text('Office MacBook Pro'));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeIosDeviceDetailPage.pageKey), findsOneWidget);
      expect(
        find.byKey(VibeIosDeviceDetailPage.enterDesktopButtonKey),
        findsOneWidget,
      );
      expect(find.byKey(VibeIosDeviceDetailPage.bentoGridKey), findsOneWidget);

      // Overflow menu -> Change Device Cover (L2 upload) & Restore Default Cover (DELETE)
      await tester.tap(find.byKey(VibeIosDeviceDetailPage.moreMenuButtonKey));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const Key('vibe-ios-detail-change-cover-action')));
      await tester.pumpAndSettle();
      expect(coverClient.uploadCalls, 1);
      expect(coverClient.lastUploadSource, 'custom');

      await tester.tap(find.byKey(VibeIosDeviceDetailPage.moreMenuButtonKey));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const Key('vibe-ios-detail-restore-cover-action')));
      await tester.pumpAndSettle();
      expect(coverClient.deleteCalls, 1);

      // Open More Tools Sheet (I03): verify NO redundant "调整顺序" button and direct drag reorder persists
      final moreToolsTile = find.byKey(VibeIosDeviceDetailPage.moreToolsTileKey);
      await tester.ensureVisible(moreToolsTile);
      await tester.tap(moreToolsTile);
      await tester.pumpAndSettle();
      expect(find.byKey(VibeIosMoreToolsSheet.sheetKey), findsOneWidget);
      expect(find.text('调整顺序'), findsNothing);
      expect(find.text('自定义顺序'), findsNothing);

      final reorderList = tester.widget<ReorderableListView>(
        find.byKey(VibeIosMoreToolsSheet.reorderListKey),
      );
      expect(reorderList.onReorderItem, isNotNull);
      reorderList.onReorderItem!(2, 0); // Move 'port' ahead of 'file'
      await tester.pumpAndSettle();
      expect(persistedOrder, ['port', 'file', 'terminal', 'copy_id']);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'I04/I05a: Remote Assist segmented modes, pass code pill, recent covers & Me Bento status cards',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final persistence = _MemoryIosPersistence(
        token: 'tok_live',
        user: const VibeUserProfile(
          uid: 'u_pg4_2',
          name: 'dev',
          displayName: 'Alex',
          maskedPhone: '138****8000',
          maxDevices: 32,
          boundDevicesCount: 4,
        ),
      );
      final auth = VibeAuthService(
        client: _FakeIosAuthClient(user: persistence.user),
        persistence: persistence,
        initialUser: persistence.user,
      );
      final controller = _buildTestDevicesController(devices: _sampleDevices);
      addTearDown(controller.dispose);
      await controller.refresh();

      final triggered = <(String, VibeIosConnectAction)>[];
      await tester.pumpWidget(
        _wrapApp(
          child: VibeIosHomePage(
            authService: auth,
            devicesController: controller,
            passLinkCoordinator: VibePassLinkCoordinator(),
            enableLiveRuntime: false,
            initialSvcStatus: SvcStatus.ready,
            onConnectAction: (id, action, {device}) async {
              triggered.add((id, action));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Remote Assist tab via 3-slot bottom nav
      await tester.tap(find.byKey(const ValueKey('vibe-ios-nav-remote-help')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vibe-ios-remote-help-view')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-ios-remote-help-pass-btn')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-ios-remote-help-recent')),
          findsOneWidget);

      // Select Terminal mode & submit 9-digit ID
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-remote-help-mode-terminal')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('vibe-ios-quick-connect-input')),
        '777888999',
      );
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-quick-connect-submit')));
      await tester.pump();
      expect(triggered, contains(('777888999', VibeIosConnectAction.terminal)));

      // Switch to Me tab (I05a) and verify 2-column Bento status cards
      await tester.tap(find.byKey(const ValueKey('vibe-ios-nav-settings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vibe-ios-me-bento-row')), findsOneWidget);
      expect(find.text('4/32 台'), findsOneWidget);
      expect(find.text('已就绪'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('PG-4: Always-Dark Cinema chrome & OLED terminal enforce zero purple/blue tokens', () {
      expect(VibeIosBottomActionBar.kAccentActive, const Color(0xFFFFFFFF));
      expect(VibeIosKeyboardDock.kAccent, const Color(0xFFFFFFFF));
      expect(VibeIosVirtualMacKeyboard.kAccent, const Color(0xFFFFFFFF));
      expect(VibeIosVirtualMacKeyboard.kAccentOnColor, const Color(0xFF111318));
      expect(kVibeIosTerminalBackgroundColor, const Color(0xFF000000));
    });

    testWidgets(
        'PG-4 R1 (P2): Remote Assist immediately refreshes Recent list on submit with 0 bound devices',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final auth = VibeAuthService(
        client: _FakeIosAuthClient(),
        persistence: _MemoryIosPersistence(),
      );
      final controller = _buildTestDevicesController(devices: const []);
      addTearDown(controller.dispose);
      await controller.refresh();

      final triggered = <(String, VibeIosConnectAction)>[];
      await tester.pumpWidget(
        _wrapApp(
          child: VibeIosHomePage(
            authService: auth,
            devicesController: controller,
            passLinkCoordinator: VibePassLinkCoordinator(),
            enableLiveRuntime: false,
            initialSvcStatus: SvcStatus.ready,
            onConnectAction: (id, action, {device}) async {
              triggered.add((id, action));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('vibe-ios-nav-remote-help')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('vibe-ios-remote-help-recent-empty')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey('vibe-ios-quick-connect-input')),
        '555666777',
      );
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-quick-connect-submit')));
      await tester.pump();

      expect(triggered, contains(('555666777', VibeIosConnectAction.desktop)));
      // Without switching tabs, recent row must appear immediately.
      expect(
        find.byKey(const ValueKey('vibe-ios-recent-row-555666777')),
        findsOneWidget,
      );
    });

    testWidgets(
        'PG-4 R1 (P1): Dark mode captcha slider & combo editor add CTA use primaryCtaFg (not white-on-white)',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final client = _FakeIosAuthClient()..requireCaptchaOnFirstSend = true;
      final auth = VibeAuthService(
        client: client,
        persistence: _MemoryIosPersistence(),
      );

      await tester.pumpWidget(
        _wrapApp(
          locale: VibeLocale.en,
          themeMode: ThemeMode.dark,
          child: Scaffold(body: VibeIosAuthSheet(authService: auth)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('vibe-ios-auth-phone-input')),
        '13900139000',
      );
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-auth-agree-checkbox')));
      await tester.pump();
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-auth-send-code-btn')));
      await tester.pumpAndSettle();

      final sliderArrow = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const ValueKey('vibe-ios-captcha-thumb')),
          matching: find.byIcon(Icons.double_arrow_rounded),
        ),
      );
      expect(sliderArrow.color, VibeGlassTheme.dark.primaryCtaFg);
      expect(sliderArrow.color, isNot(Colors.white));

      // Verify VibeIosComboEditorSheet add button uses primaryCtaFg under Always-Dark Cinema
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            extensions: const [VibeGlassTheme.cinema],
          ),
          home: Scaffold(
            body: VibeIosComboEditorSheet(
              customCombos: const [],
              onCombosChanged: (_) {},
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final addText = tester.widget<Text>(
        find.descendant(
          of: find.byKey(VibeIosComboEditorSheet.addButtonKey),
          matching: find.byType(Text),
        ),
      );
      expect(addText.style?.color, VibeGlassTheme.cinema.primaryCtaFg);
      expect(addText.style?.color, isNot(Colors.white));
    });

    testWidgets(
        'PG-4 R2 (P1-1): VIP Pass account switch A->B and 401 expiry clear disk+memory covers & recent assist IDs without race',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final tempDir = Directory.systemTemp.createTempSync('vibe_ios_r2_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      // Seed a valid JPEG cover file on disk for Account A's device.
      final tinyImg = img.Image(width: 32, height: 18);
      img.fill(tinyImg, color: img.ColorRgb8(28, 32, 40));
      final sampleJpg = Uint8List.fromList(img.encodeJpg(tinyImg, quality: 80));
      final accountACoverFile = File(
        '${tempDir.path}/${VibeDeviceCoverStore.buildCoverFileName('128490317', 'aabbccdd11223344')}',
      );
      accountACoverFile.writeAsBytesSync(sampleJpg);
      expect(accountACoverFile.existsSync(), isTrue);

      const userA = VibeUserProfile(
        uid: 'u_account_a',
        name: 'user_a',
        displayName: 'Account A',
        maskedPhone: '138****1111',
      );
      final client = _FakeIosAuthClient(user: userA);
      final persistence = _MemoryIosPersistence(token: 'tok_a', user: userA);
      final auth = VibeAuthService(
        client: client,
        persistence: persistence,
        initialUser: userA,
      );
      final coverClient = _FakeIosCoverApiClient();
      final coverStore = VibeDeviceCoverStore(
        apiClient: coverClient,
        coverDirectoryProvider: () async => tempDir,
        resolveBaseUrl: () async => 'https://vr.example.com',
        resolveAccessToken: () => persistence.token,
        getIsLoggedIn: () => auth.isLoggedIn,
      );
      addTearDown(coverStore.dispose);

      // Hydrate Account A's cover into memory from disk first.
      await tester.runAsync(
        () => coverStore.ensureCover(
          deviceId: '128490317',
          coverHash: 'aabbccdd11223344',
        ),
      );
      expect(coverStore.memoryEntryCount, 1);

      final coordinator = VibePassLinkCoordinator();
      final controller = _buildTestDevicesController(devices: const []);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrapApp(
          child: VibeIosHomePage(
            authService: auth,
            devicesController: controller,
            coverStore: coverStore,
            passLinkCoordinator: coordinator,
            enableLiveRuntime: false,
            initialSvcStatus: SvcStatus.ready,
            onNotice: (_) {},
            onConnectAction: (_, __, {device}) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Record a recent assist ID under Account A.
      await tester.tap(find.byKey(const ValueKey('vibe-ios-nav-remote-help')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('vibe-ios-quick-connect-input')),
        '555666777',
      );
      await tester
          .tap(find.byKey(const ValueKey('vibe-ios-quick-connect-submit')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('vibe-ios-recent-row-555666777')),
        findsOneWidget,
      );

      // Switch directly from Account A -> Account B (u_vip_ios) via VIP Pass Deep Link.
      coordinator.submitUri(
        Uri.parse('viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6'),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vibe-ios-pass-dialog')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('vibe-ios-pass-confirm-btn')));
      await tester.pumpAndSettle();

      expect(auth.currentUser?.uid, 'u_vip_ios');
      expect(coverStore.memoryEntryCount, 0);
      expect(accountACoverFile.existsSync(), isFalse);
      expect(
        find.byKey(const ValueKey('vibe-ios-recent-row-555666777')),
        findsNothing,
      );

      // Seed another cover under Account B and trigger 401 session expiration.
      final accountBCoverFile = File(
        '${tempDir.path}/${VibeDeviceCoverStore.buildCoverFileName('999111222', '11223344aabbccdd')}',
      );
      accountBCoverFile.writeAsBytesSync(sampleJpg);
      await tester.runAsync(
        () => coverStore.ensureCover(
          deviceId: '999111222',
          coverHash: '11223344aabbccdd',
        ),
      );
      expect(coverStore.memoryEntryCount, 1);
      expect(accountBCoverFile.existsSync(), isTrue);

      await auth.handleSessionExpired();
      await tester.pumpAndSettle();

      expect(auth.isLoggedIn, isFalse);
      expect(coverStore.memoryEntryCount, 0);
      expect(accountBCoverFile.existsSync(), isFalse);
    });

    testWidgets(
        'PG-4 R2 (P1-2): VibeDeferredCoverNotifier stays alive while Overlay VibeGlassLoadingCard unmounts, preventing used-after-disposed crash',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      final notifier = VibeDeferredCoverNotifier(null);
      final showOverlay = ValueNotifier<bool>(true);
      addTearDown(showOverlay.dispose);

      await tester.pumpWidget(
        _wrapApp(
          child: ValueListenableBuilder<bool>(
            valueListenable: showOverlay,
            builder: (_, visible, __) {
              if (!visible) return const SizedBox.shrink();
              return Scaffold(
                body: VibeGlassLoadingCard(
                  title: '连接中…',
                  coverBytesListenable: notifier,
                  onCancel: () {},
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();

      // Host page disposes while global Overlay VibeGlassLoadingCard is still mounted.
      notifier.disposeWhenUnobserved();
      expect(notifier.isDisposePending, isTrue);
      expect(notifier.isDisposed, isFalse);

      // Late async disk cover write after dispose request must be silently ignored.
      notifier.value = Uint8List.fromList([0xFF, 0xD8, 0xFF]);
      expect(notifier.value, isNull);

      // Now unmount the Overlay loading card (ValueListenableBuilder removes its listener).
      showOverlay.value = false;
      await tester.pump();

      // Zero FlutterError ("used after being disposed"), and notifier deterministically disposed.
      expect(tester.takeException(), isNull);
      expect(notifier.isDisposed, isTrue);
    });

    testWidgets(
        'D9 & D10: I01 2-col Bento cards stay exact equal pixel height when one is remotely controlled, and connecting promotes device to Last Used Hero',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final auth = VibeAuthService(
        client: _FakeIosAuthClient(),
        persistence: _MemoryIosPersistence(),
      );
      await auth.refreshProfile(quiet: true);

      final devices = <VibeDeviceItem>[
        const VibeDeviceItem(
          id: '111111111',
          alias: 'HOME Mac Mini',
          hostname: 'home-mini',
          platform: 'Mac OS',
          cpu: 'Apple M4 Pro',
          inAddressBook: true,
          online: true,
          vrApiBacked: true,
          lastHeartbeatAt: 1767300000,
        ),
        const VibeDeviceItem(
          id: '222222222',
          alias: "Chunyang's MBP",
          hostname: 'mbp-m3',
          platform: 'Mac OS',
          cpu: 'Apple M3 Max',
          inAddressBook: true,
          online: true,
          vrApiBacked: true,
          lastHeartbeatAt: 1767300000,
        ),
        const VibeDeviceItem(
          id: '333333333',
          alias: '公司 Mac Studio',
          hostname: 'studio-m2',
          platform: 'Mac OS',
          cpu: 'Apple M2 Ultra',
          inAddressBook: true,
          online: true,
          vrApiBacked: true,
          lastHeartbeatAt: 1767300000,
          remoteSessions: [
            VibeRemoteSessionInfo(
              connId: 7,
              peerId: '999000111',
              peerName: '霍总',
            ),
          ],
        ),
      ];

      final controller = VibeDevicesController(
        fetchVrDevices: () async => VrDevicesResponse(
          ttlSeconds: 90,
          serverTime: 1767300005,
          devices: devices,
        ),
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
      );
      await controller.refresh();
      addTearDown(controller.dispose);

      // Promote HOME Mac Mini initially so MBP & Studio sit side-by-side in the 2-column Bento row.
      controller.markDeviceUsed('111111111');

      await tester.pumpWidget(
        _wrapApp(
          locale: VibeLocale.zhCn,
          child: VibeIosHomePage(
            authService: auth,
            devicesController: controller,
            passLinkCoordinator: VibePassLinkCoordinator(),
            enableLiveRuntime: false,
            initialSvcStatus: SvcStatus.ready,
            onConnectWithTakeover: (
              id,
              action, {
              device,
              takeoverActiveSession = false,
            }) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Header inline online mint pill (`3 在线`)
      expect(
        find.byKey(const ValueKey('vibe-ios-online-count-pill')),
        findsOneWidget,
      );
      expect(find.text('3 在线'), findsOneWidget);

      // 2) Hero card shows Last Used subtitle and zero outer controlled strip.
      expect(
        find.byKey(const ValueKey('vibe-ios-hero-device-card-111111111')),
        findsOneWidget,
      );
      expect(find.text('上次使用 · 点击卡片看全部工具'), findsOneWidget);

      // 3) Secondary 2-col row: idle MBP (left) vs controlled Studio (right)
      //    MUST share exact identical pixel height!
      final leftCardFinder =
          find.byKey(const ValueKey('vibe-ios-device-card-222222222'));
      final rightCardFinder =
          find.byKey(const ValueKey('vibe-ios-device-card-333333333'));
      expect(leftCardFinder, findsOneWidget);
      expect(rightCardFinder, findsOneWidget);
      expect(find.text('点按进入'), findsOneWidget);
      expect(find.text('被控中'), findsOneWidget);
      expect(find.text('霍总控制中'), findsOneWidget);
      expect(find.text('断开'), findsOneWidget);

      final leftSize = tester.getSize(leftCardFinder);
      final rightSize = tester.getSize(rightCardFinder);
      expect(leftSize.height, equals(rightSize.height));

      // 4) Connecting to Chunyang's MBP promotes it immediately to the top Hero slot!
      await tester.tap(leftCardFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('vibe-ios-detail-desktop-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('vibe-ios-detail-back-btn')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('vibe-ios-hero-device-card-222222222')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}

class _FakeIosCoverApiClient implements VibeCoverApiClient {
  int uploadCalls = 0;
  int deleteCalls = 0;
  String lastUploadSource = '';

  @override
  Future<VibeCoverFetchResponse> fetchCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
    String? ifNoneMatch,
  }) async {
    return const VibeCoverFetchResponse(statusCode: 404);
  }

  @override
  Future<VibeCoverUploadResult> uploadCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
    required Uint8List bytes,
    required String contentType,
    required String source,
  }) async {
    uploadCalls += 1;
    lastUploadSource = source;
    return VibeCoverUploadResult(
      ok: true,
      status: 'ok',
      coverHash: 'a1b2c3d4e5f60708',
      coverSource: source,
      updatedAt: 1700000200,
      statusCode: 200,
    );
  }

  @override
  Future<bool> deleteCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
  }) async {
    deleteCalls += 1;
    return true;
  }
}

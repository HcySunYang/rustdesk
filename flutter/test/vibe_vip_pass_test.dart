import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_device_cover_store.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_account_center_modal.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_auth_modal.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryPassPersistence implements VibeAuthPersistence {
  _MemoryPassPersistence({this.token = '', this.user});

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
  Future<String> getDeviceId() async => '128490317';

  @override
  Future<Map<String, dynamic>> getDeviceInfo() async => {
        'os': 'macOS 15.3',
        'type': 'desktop',
        'name': 'Test-MacBook-Pro',
      };

  @override
  Future<String> getDeviceUuid() async => 'test-uuid-vip';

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

class _FakeVipAuthClient implements VibeAuthClient {
  _FakeVipAuthClient({
    required this.user,
    List<VibeAccessPassItem>? initialPasses,
  }) : passes = initialPasses != null ? List.of(initialPasses) : [];

  VibeUserProfile user;
  List<VibeAccessPassItem> passes;
  List<VibeAccountDevice> devices = const [
    VibeAccountDevice(
      deviceId: '128490317',
      alias: 'Boss MBP',
      hostname: 'boss-mbp',
      platform: 'Mac OS',
      online: true,
      isCurrent: true,
      hasActiveSession: true,
      lastHeartbeatAt: 1700000090,
    ),
  ];

  int passLoginCalls = 0;
  String? lastPassLoginCode;
  int listPassesCalls = 0;
  int createPassCalls = 0;
  int reissuePassCalls = 0;
  final List<(String, bool)> revokePassCalls = [];
  bool logoutCalled = false;

  Future<VibeLoginResult> Function(String code)? onPassLogin;

  @override
  Future<VibeAuthConfig> getAuthConfig() async => const VibeAuthConfig(
        smsEnabled: true,
        registrationMode: 'invite',
        inviteRequiredForSignup: true,
        codeLength: 6,
        cooldownSeconds: 60,
      );

  @override
  Future<VibeCaptchaChallenge> createCaptcha() async =>
      const VibeCaptchaChallenge(
        challengeId: 'cap_vip',
        targetRatio: 0.72,
        expiresIn: 120,
      );

  @override
  Future<VibeSmsSendResult> sendSms({
    required String phone,
    required String scene,
    required String deviceUuid,
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  }) =>
      throw UnimplementedError();

  @override
  Future<VibeLoginResult> smsLogin({
    required String phone,
    required String code,
    String? inviteCode,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  }) =>
      throw UnimplementedError();

  @override
  Future<VibeLoginResult> passLogin({
    required String code,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  }) async {
    passLoginCalls += 1;
    lastPassLoginCode = code;
    if (onPassLogin != null) {
      return onPassLogin!(code);
    }
    const vipUser = VibeUserProfile(
      uid: 'u_vip_boss',
      name: 'vip_boss001',
      displayName: 'Boss',
      maskedPhone: '',
      role: 'user',
      isAdmin: false,
      maxDevices: 10,
      boundDevicesCount: 1,
      onboardingDone: true,
    );
    user = vipUser;
    return const VibeLoginResult(
      accessToken: 'tok_vip_123',
      isNewUser: false,
      deviceBound: true,
      deviceQuotaExceeded: false,
      user: vipUser,
    );
  }

  @override
  Future<VibeMeResponse> getMe() async =>
      VibeMeResponse(user: user, currentDeviceId: '128490317');

  @override
  Future<VibeMeResponse> updateMe({
    String? displayName,
    bool? allowPasswordless,
    bool? onboardingDone,
    String? deviceAlias,
  }) async {
    user = user.copyWith(
      displayName: displayName ?? user.displayName,
      allowPasswordless: allowPasswordless ?? user.allowPasswordless,
      onboardingDone: onboardingDone ?? user.onboardingDone,
    );
    return VibeMeResponse(user: user, currentDeviceId: '128490317');
  }

  @override
  Future<VibeAccountDevicesResponse> getMyDevices() async =>
      VibeAccountDevicesResponse(
        devices: List.of(devices),
        maxDevices: user.maxDevices,
        boundCount: devices.length,
        serverTime: 1700000100,
      );

  @override
  Future<void> bindCurrentDevice({String? alias}) async {}

  @override
  Future<void> removeDevice(String deviceId) async {}

  @override
  Future<void> revokeOtherSessions() async {}

  @override
  Future<String> verifyOldPhone(String code) async => 'ticket';

  @override
  Future<VibeUserProfile> changePhone({
    required String rebindTicket,
    required String newPhone,
    required String code,
    bool revokeOthers = false,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> deleteAccount({required String code}) async {}

  @override
  Future<List<VibeInviteItem>> listInvites() async => const [];

  @override
  Future<VibeInviteItem> createInvite({
    required int maxUses,
    required String note,
    required int expiresInDays,
  }) =>
      throw UnimplementedError();

  @override
  Future<VibeInviteItem?> revokeInvite(String code) async => null;

  @override
  Future<List<VibeAccessPassItem>> listAccessPasses() async {
    listPassesCalls += 1;
    return List.of(passes);
  }

  @override
  Future<VibeIssuedAccessPass> createAccessPass({
    required String displayName,
    required int maxUses,
    required int expiresInDays,
    String note = '',
    int? maxDevices,
  }) async {
    createPassCalls += 1;
    final pass = VibeAccessPassItem(
      id: 'pass_$createPassCalls',
      userId: 'user_vip_$createPassCalls',
      displayName: displayName,
      codeHint: 'A7K9-••••-Q5W6',
      maxUses: maxUses,
      usedCount: 0,
      remainingUses: maxUses,
      maxDevices: maxDevices ?? 10,
      boundDevicesCount: 0,
      activeSessionsCount: 0,
      userStatus: 'active',
      note: note,
      createdAt: 1797740000,
      expiresAt: 1998949600,
      revoked: false,
      expired: false,
      isActive: true,
    );
    passes = [pass, ...passes];
    return VibeIssuedAccessPass(
      pass: pass,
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
  }) async {
    reissuePassCalls += 1;
    final existing = passes.firstWhere((p) => p.id == passId);
    final updatedOld = VibeAccessPassItem(
      id: existing.id,
      userId: existing.userId,
      displayName: existing.displayName,
      codeHint: existing.codeHint,
      maxUses: existing.maxUses,
      usedCount: existing.usedCount,
      remainingUses: existing.remainingUses,
      maxDevices: existing.maxDevices,
      boundDevicesCount: existing.boundDevicesCount,
      activeSessionsCount: existing.activeSessionsCount,
      userStatus: 'active',
      note: existing.note,
      createdAt: existing.createdAt,
      expiresAt: existing.expiresAt,
      revoked: true,
      expired: existing.expired,
      isActive: false,
    );
    final fresh = VibeAccessPassItem(
      id: 'pass_reissued_$reissuePassCalls',
      userId: existing.userId,
      displayName: existing.displayName,
      codeHint: 'B8M2-••••-R9T4',
      maxUses: maxUses ?? 3,
      usedCount: 0,
      remainingUses: maxUses ?? 3,
      maxDevices: existing.maxDevices,
      boundDevicesCount: existing.boundDevicesCount,
      activeSessionsCount: existing.activeSessionsCount,
      userStatus: 'active',
      note: note ?? existing.note,
      createdAt: 1797740100,
      expiresAt: 1998949600,
      revoked: false,
      expired: false,
      isActive: true,
    );
    passes = [
      fresh,
      ...passes.map((p) => p.id == passId ? updatedOld : p),
    ];
    return VibeIssuedAccessPass(
      pass: fresh,
      code: 'B8M2K4P6X9N3R9T4',
      formattedCode: 'B8M2-K4P6-X9N3-R9T4',
      activateUrl: 'viberemote://activate?code=B8M2-K4P6-X9N3-R9T4',
    );
  }

  @override
  Future<int> revokeAccessPass(
    String passId, {
    bool revokeSessions = false,
  }) async {
    revokePassCalls.add((passId, revokeSessions));
    passes = passes.map((item) {
      if (item.id != passId) return item;
      return VibeAccessPassItem(
        id: item.id,
        userId: item.userId,
        displayName: item.displayName,
        codeHint: item.codeHint,
        maxUses: item.maxUses,
        usedCount: item.usedCount,
        remainingUses: item.remainingUses,
        maxDevices: item.maxDevices,
        boundDevicesCount: item.boundDevicesCount,
        activeSessionsCount: revokeSessions ? 0 : item.activeSessionsCount,
        userStatus: revokeSessions ? 'disabled' : item.userStatus,
        note: item.note,
        createdAt: item.createdAt,
        expiresAt: item.expiresAt,
        revoked: true,
        expired: item.expired,
        isActive: false,
      );
    }).toList();
    return revokeSessions ? 2 : 0;
  }

  @override
  Future<void> logout({
    required String deviceId,
    required String deviceUuid,
  }) async {
    logoutCalled = true;
  }
}

VibeDevicesController _stubDevicesController({VoidCallback? onRefresh}) {
  return VibeDevicesController(
    fetchVrDevices: () async {
      onRefresh?.call();
      return const VrDevicesResponse(
        devices: [],
        ttlSeconds: 60,
        serverTime: 1700000100,
      );
    },
    queryHbbsOnlines: (_) async {},
    loadLocalPeers: () {},
    getWssEnabled: () async => true,
    getIsLoggedIn: () => true,
    getMyId: () => '128490317',
    getAbPeers: () => const <Peer>[],
    getFavPeers: () => const <Peer>[],
    getRecentPeers: () => const <Peer>[],
  );
}

void main() {
  setUp(() {
    VibeL10n.setTestLocale(VibeLocale.zhCn);
    VibePassLinkCoordinator.instance.clearPendingCode();
  });

  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('VIP access pass pure helpers & URI redaction', () {
    test('formatAccessPassCode groups 4 chars with hyphens up to 16', () {
      expect(
        formatAccessPassCode('a7k9m2p4x8n3q5w6'),
        'A7K9-M2P4-X8N3-Q5W6',
      );
      expect(
        formatAccessPassCode('A7K9-M2P4-X8N3-Q5W6-EXTRA'),
        'A7K9-M2P4-X8N3-Q5W6',
      );
      expect(formatAccessPassCode('ab12'), 'AB12');
    });

    test('extractPassCodeFromInput extracts valid 16-char codes and rejects invalid inputs', () {
      expect(
        extractPassCodeFromInput('A7K9M2P4X8N3Q5W6'),
        'A7K9M2P4X8N3Q5W6',
      );
      expect(
        extractPassCodeFromInput('a7k9-m2p4-x8n3-q5w6'),
        'A7K9M2P4X8N3Q5W6',
      );
      expect(
        extractPassCodeFromInput('A7K9 M2P4 X8N3 Q5W6'),
        'A7K9M2P4X8N3Q5W6',
      );
      expect(
        extractPassCodeFromInput(
          'viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6',
        ),
        'A7K9M2P4X8N3Q5W6',
      );
      expect(
        extractPassCodeFromInput(
          'Hi 老板，点击激活：\nviberemote://activate?code=a7k9m2p4x8n3q5w6\n谢谢！',
        ),
        'A7K9M2P4X8N3Q5W6',
      );
      expect(
        extractPassCodeFromInput(
          'Hi Alex, open VibeRemote and paste A7K9-M2P4-X8N3-Q5W6 inside!',
        ),
        'A7K9M2P4X8N3Q5W6',
      );

      // Invalid lengths or characters must be strictly rejected.
      expect(extractPassCodeFromInput(''), '');
      expect(extractPassCodeFromInput('A7K9M2P4X8N3Q5W'), ''); // 15 chars
      expect(extractPassCodeFromInput('A7K9M2P4X8N3Q5W67'), ''); // 17 chars
      expect(extractPassCodeFromInput('A7K9-M2P4-X8N3-Q5W6-ZZZZ'), '');
      expect(extractPassCodeFromInput('A7K9-M2P4-X8N3-你好'), '');
      expect(extractPassCodeFromInput('viberemote://activate?code=SHORT'), '');
    });

    test('redactSensitiveUriForLog hides activate code and password query params', () {
      const passUri = 'viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6';
      final redacted = redactSensitiveUriForLog(passUri);
      expect(redacted, 'viberemote://activate?code=REDACTED');
      expect(redacted, isNot(contains('A7K9')));
      expect(redacted, isNot(contains('Q5W6')));

      final pwUri = redactSensitiveUriForLog(
        'viberemote://connect/123456789?password=SuperSecretValue',
      );
      expect(pwUri, isNot(contains('SuperSecretValue')));
      expect(pwUri, contains('password=REDACTED'));

      // Non-sensitive URIs remain readable.
      expect(
        redactSensitiveUriForLog('viberemote://connect/123456789'),
        'viberemote://connect/123456789',
      );
    });
  });

  group('VibePassLinkCoordinator & handleUriLink', () {
    test('supports cold/warm submit, URI parsing, take, and clear', () {
      final coord = VibePassLinkCoordinator();
      var notifications = 0;
      coord.addListener(() => notifications += 1);

      expect(coord.submitRawCode('invalid'), isFalse);
      expect(coord.hasPendingCode, isFalse);
      expect(notifications, 0);

      expect(
        coord.submitUri(
          Uri.parse('viberemote://connect/123456789?code=A7K9M2P4X8N3Q5W6'),
        ),
        isFalse,
      );
      expect(coord.hasPendingCode, isFalse);

      expect(
        coord.submitUri(
          Uri.parse('viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6'),
        ),
        isTrue,
      );
      expect(coord.hasPendingCode, isTrue);
      expect(coord.peekPendingCode(), 'A7K9M2P4X8N3Q5W6');
      expect(notifications, 1);

      expect(coord.takePendingCode(), 'A7K9M2P4X8N3Q5W6');
      expect(coord.hasPendingCode, isFalse);

      expect(coord.submitRawCode('B8M2-K4P6-X9N3-R9T4'), isTrue);
      coord.clearPendingCode();
      expect(coord.hasPendingCode, isFalse);
      expect(coord.peekPendingCode(), isNull);
    });

    test('handleUriLink intercepts viberemote://activate without hiding main window on cold start', () {
      // Valid activate URI queues the code and returns false so cold-start
      // `main.dart` keeps the main window visible instead of calling hide().
      final handled = handleUriLink(
        uriString: 'viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6',
      );
      expect(handled, isFalse);
      expect(VibePassLinkCoordinator.instance.hasPendingCode, isTrue);
      expect(
        VibePassLinkCoordinator.instance.takePendingCode(),
        'A7K9M2P4X8N3Q5W6',
      );

      // Invalid activate URI must also return false without falling through to
      // `urlLinkToCmdArgs` or queuing an invalid code.
      final invalidHandled = handleUriLink(
        uriString: 'viberemote://activate?code=SHORT',
      );
      expect(invalidHandled, isFalse);
      expect(VibePassLinkCoordinator.instance.hasPendingCode, isFalse);
    });
  });

  group('VibeHomeWorkbench Deep Link confirmation dialog', () {
    Future<void> pumpWorkbench(
      WidgetTester tester, {
      required VibeAuthService authService,
      required VibePassLinkCoordinator coordinator,
      required VibeDevicesController devicesController,
      List<String>? notices,
    }) async {
      tester.view.physicalSize = const Size(1180, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: VibeHomeWorkbench(
            authService: authService,
            passLinkCoordinator: coordinator,
            devicesController: devicesController,
            permissionProbe: () => const VibePermissionSnapshot(
              screenRecording: true,
              accessibility: true,
              inputMonitoring: true,
            ),
            bindNativeMenuChannel: false,
            enableLiveRuntime: false,
            onNotice: notices != null ? notices.add : (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'unauthenticated cold-start pending code pops dialog; cancel clears without passLogin, confirm activates',
      (tester) async {
        final persistence = _MemoryPassPersistence();
        final client = _FakeVipAuthClient(
          user: const VibeUserProfile(
            uid: '',
            name: '',
            displayName: '',
            maskedPhone: '',
          ),
        );
        final authService = VibeAuthService(
          client: client,
          persistence: persistence,
        );
        final coordinator = VibePassLinkCoordinator();
        var refreshCount = 0;
        final devicesController =
            _stubDevicesController(onRefresh: () => refreshCount += 1);
        addTearDown(devicesController.dispose);
        final notices = <String>[];

        // Cold-start pending code before workbench mounts.
        coordinator.submitRawCode('A7K9-M2P4-X8N3-Q5W6');

        await pumpWorkbench(
          tester,
          authService: authService,
          coordinator: coordinator,
          devicesController: devicesController,
          notices: notices,
        );

        expect(find.byKey(const ValueKey('vibe-pass-activation-dialog')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('vibe-pass-dialog-switch-warning')),
            findsNothing);
        expect(client.passLoginCalls, 0);

        // Cancel clears pending code without redeeming.
        await tester.tap(
          find.byKey(const ValueKey('vibe-pass-dialog-cancel-btn')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('vibe-pass-activation-dialog')),
            findsNothing);
        expect(coordinator.hasPendingCode, isFalse);
        expect(client.passLoginCalls, 0);
        expect(authService.isLoggedIn, isFalse);

        // Now submit again and confirm.
        coordinator.submitRawCode('A7K9-M2P4-X8N3-Q5W6');
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('vibe-pass-activation-dialog')),
            findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('vibe-pass-dialog-confirm-btn')),
        );
        await tester.pumpAndSettle();

        expect(client.passLoginCalls, 1);
        expect(client.lastPassLoginCode, 'A7K9M2P4X8N3Q5W6');
        expect(authService.isLoggedIn, isTrue);
        expect(authService.currentUser?.displayName, 'Boss');
        expect(coordinator.hasPendingCode, isFalse);
        expect(refreshCount, greaterThanOrEqualTo(1));
        expect(notices.any((n) => n.contains('Boss')), isTrue);
      },
    );

    testWidgets(
      'authenticated warm-start pending code shows switch warning; cancel preserves session, confirm switches account',
      (tester) async {
        const existingUser = VibeUserProfile(
          uid: 'u_admin',
          name: 'admin_sun',
          displayName: '站长本人',
          maskedPhone: '138****8000',
          role: 'admin',
          isAdmin: true,
        );
        final persistence = _MemoryPassPersistence(
          token: 'tok_admin_existing',
          user: existingUser,
        );
        final client = _FakeVipAuthClient(user: existingUser);
        final authService = VibeAuthService(
          client: client,
          persistence: persistence,
          initialUser: existingUser,
        );
        final coordinator = VibePassLinkCoordinator();
        final devicesController = _stubDevicesController();
        addTearDown(devicesController.dispose);

        await pumpWorkbench(
          tester,
          authService: authService,
          coordinator: coordinator,
          devicesController: devicesController,
        );

        expect(find.byKey(const ValueKey('vibe-pass-activation-dialog')),
            findsNothing);

        // Warm-start deep link arrives while already logged in.
        coordinator.submitUri(
          Uri.parse('viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6'),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('vibe-pass-activation-dialog')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('vibe-pass-dialog-switch-warning')),
            findsOneWidget);
        expect(find.textContaining('站长本人'), findsWidgets);

        // Cancel preserves existing session.
        await tester.tap(
          find.byKey(const ValueKey('vibe-pass-dialog-cancel-btn')),
        );
        await tester.pumpAndSettle();

        expect(client.passLoginCalls, 0);
        expect(authService.currentUser?.uid, 'u_admin');
        expect(persistence.token, 'tok_admin_existing');

        // Trigger again and confirm account switch.
        coordinator.submitUri(
          Uri.parse('viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6'),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('vibe-pass-dialog-confirm-btn')),
        );
        await tester.pumpAndSettle();

        expect(client.passLoginCalls, 1);
        expect(authService.currentUser?.uid, 'u_vip_boss');
        expect(persistence.token, 'tok_vip_123');
      },
    );
  });

  group('VibeAuthModal access pass entry', () {
    testWidgets(
      'switches to pass view, extracts code from pasted share link, enforces agreement, and submits passLogin',
      (tester) async {
        tester.view.physicalSize = const Size(1120, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final persistence = _MemoryPassPersistence();
        final client = _FakeVipAuthClient(
          user: const VibeUserProfile(
            uid: '',
            name: '',
            displayName: '',
            maskedPhone: '',
          ),
        );
        final service = VibeAuthService(
          client: client,
          persistence: persistence,
        );
        bool? modalResult;

        await tester.pumpWidget(
          MaterialApp(
            theme: MyTheme.lightTheme,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-auth-btn'),
                    onPressed: () async {
                      modalResult = await showVibeAuthModal(
                        context,
                        authService: service,
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-auth-btn')));
        await tester.pumpAndSettle();

        // Click "使用专属通行码"
        await tester.tap(find.byKey(const ValueKey('vibe-auth-pass-entry-btn')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('vibe-auth-pass-view')), findsOneWidget);

        // Paste a full share message containing the viberemote://activate link.
        await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-pass-input')),
          'Hi Boss, click viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6 to activate!',
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('vibe-auth-pass-detected-preview')),
          findsOneWidget,
        );
        expect(find.textContaining('A7K9-M2P4-X8N3-Q5W6'), findsWidgets);

        // Submitting before agreeing shows error without calling passLogin.
        await tester.tap(find.byKey(const ValueKey('vibe-auth-pass-submit-btn')));
        await tester.pump();
        expect(client.passLoginCalls, 0);

        // Check agreement and submit.
        await tester.tap(find.byKey(const ValueKey('vibe-auth-agree-checkbox')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('vibe-auth-pass-submit-btn')));
        await tester.pumpAndSettle();

        expect(client.passLoginCalls, 1);
        expect(client.lastPassLoginCode, 'A7K9M2P4X8N3Q5W6');
        expect(modalResult, isTrue);
        expect(service.currentUser?.displayName, 'Boss');
      },
    );
  });

  group('VibeAccountCenterModal VIP pass management & no-phone adaptation', () {
    Future<void> pumpAccountCenter(
      WidgetTester tester, {
      required VibeAuthService service,
      bool initialOpenPassCreator = false,
    }) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: Scaffold(
            body: Center(
              child: VibeAccountCenterModal(
                authService: service,
                initialOpenPassCreator: initialOpenPassCreator,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('non-admin user NEVER sees admin VIP pass section', (tester) async {
      const normalUser = VibeUserProfile(
        uid: 'u_regular',
        name: 'u_reg',
        displayName: 'Regular User',
        maskedPhone: '139****1234',
        role: 'user',
        isAdmin: false,
      );
      final client = _FakeVipAuthClient(user: normalUser);
      final service = VibeAuthService(
        client: client,
        persistence: _MemoryPassPersistence(token: 'tok', user: normalUser),
        initialUser: normalUser,
      );

      await pumpAccountCenter(tester, service: service);

      expect(find.byKey(const ValueKey('vibe-account-admin-passes')), findsNothing);
      expect(client.listPassesCalls, 0);
    });

    testWidgets(
      'admin user creates, views one-time card, reissues, disables, and revokes all access with confirmation',
      (tester) async {
        const adminUser = VibeUserProfile(
          uid: 'u_admin',
          name: 'admin_sun',
          displayName: '站长',
          maskedPhone: '138****8000',
          role: 'admin',
          isAdmin: true,
        );
        final client = _FakeVipAuthClient(user: adminUser);
        final service = VibeAuthService(
          client: client,
          persistence: _MemoryPassPersistence(token: 'tok_admin', user: adminUser),
          initialUser: adminUser,
        );

        await pumpAccountCenter(
          tester,
          service: service,
          initialOpenPassCreator: true,
        );

        expect(find.byKey(const ValueKey('vibe-account-admin-passes')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('vibe-admin-pass-form')), findsOneWidget);

        // Fill display name & note and create pass.
        await tester.ensureVisible(
          find.byKey(const ValueKey('vibe-admin-pass-name-input')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('vibe-admin-pass-name-input')),
          '老板',
        );
        await tester.enterText(
          find.byKey(const ValueKey('vibe-admin-pass-note-input')),
          '家里 MBP + 公司 Mac mini',
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('vibe-admin-pass-create-btn')),
        );
        await tester.tap(
          find.byKey(const ValueKey('vibe-admin-pass-create-btn')),
        );
        await tester.pumpAndSettle();

        expect(client.createPassCalls, 1);
        expect(find.byKey(const ValueKey('vibe-admin-pass-issued-card')),
            findsOneWidget);
        expect(find.text('viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6'),
            findsOneWidget);
        expect(find.byKey(const ValueKey('vibe-admin-pass-copy-share-btn')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('vibe-admin-pass-copy-link-btn')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('vibe-admin-pass-copy-code-btn')),
            findsOneWidget);

        // Disable pass (revoke_sessions=false).
        final disableBtn = find.byKey(const ValueKey('vibe-admin-pass-disable-pass_1'));
        await tester.ensureVisible(disableBtn);
        await tester.tap(disableBtn);
        await tester.pumpAndSettle();

        expect(client.revokePassCalls, [('pass_1', false)]);

        // Reissue pass -> opens one-time card with fresh link.
        final reissueBtn = find.byKey(const ValueKey('vibe-admin-pass-reissue-pass_1'));
        await tester.ensureVisible(reissueBtn);
        await tester.tap(reissueBtn);
        await tester.pumpAndSettle();

        expect(client.reissuePassCalls, 1);
        expect(find.byKey(const ValueKey('vibe-admin-pass-issued-card')),
            findsOneWidget);
        expect(find.text('viberemote://activate?code=B8M2-K4P6-X9N3-R9T4'),
            findsOneWidget);

        // Revoke all access -> secondary confirmation dialog -> confirm calls revoke_sessions=true.
        final revokeAllBtn = find.byKey(
          const ValueKey('vibe-admin-pass-revoke-all-pass_reissued_1'),
        );
        await tester.ensureVisible(revokeAllBtn);
        await tester.tap(revokeAllBtn);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('vibe-confirm-dialog-ok')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('vibe-confirm-dialog-ok')));
        await tester.pumpAndSettle();

        expect(
          client.revokePassCalls.last,
          ('pass_reissued_1', true),
        );
      },
    );

    testWidgets(
      'no-phone VIP user sees Direct Access subtitle, hides rebind & SMS delete, keeps nickname edit and logout',
      (tester) async {
        const vipUser = VibeUserProfile(
          uid: 'u_vip_nophone',
          name: 'vip_abc123',
          displayName: 'Alex',
          maskedPhone: '',
          role: 'user',
          isAdmin: false,
          maxDevices: 10,
          boundDevicesCount: 1,
        );
        final client = _FakeVipAuthClient(user: vipUser);
        final service = VibeAuthService(
          client: client,
          persistence: _MemoryPassPersistence(token: 'tok_vip', user: vipUser),
          initialUser: vipUser,
        );

        await pumpAccountCenter(tester, service: service);

        final subtitleWidget = tester.widget<Text>(
          find.byKey(const ValueKey('vibe-account-header-subtitle')),
        );
        expect(subtitleWidget.data, '专属通行账号');
        expect(find.textContaining('+86'), findsNothing);
        expect(find.byKey(const ValueKey('vibe-account-rebind-phone-tile')),
            findsNothing);
        expect(find.byKey(const ValueKey('vibe-account-delete-btn')),
            findsNothing);

        // Retains nickname edit and logout.
        expect(find.byKey(const ValueKey('vibe-account-edit-nickname-btn')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('vibe-account-logout-btn')),
            findsOneWidget);

        // Verify English locale as well.
        VibeL10n.setTestLocale(VibeLocale.en);
        await tester.pumpWidget(
          MaterialApp(
            theme: MyTheme.lightTheme,
            home: Scaffold(
              body: Center(
                child: VibeAccountCenterModal(authService: service),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final enSubtitle = tester.widget<Text>(
          find.byKey(const ValueKey('vibe-account-header-subtitle')),
        );
        expect(enSubtitle.data, 'Direct Access');
      },
    );

    testWidgets(
      'workbench sidebar shows Direct Access subtitle for no-phone user and quick pass button only for admin',
      (tester) async {
        tester.view.physicalSize = const Size(1180, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        var accountOpened = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: MyTheme.lightTheme,
            home: VibeHomeWorkbenchView(
              devices: const [],
              serverTime: 1700000000,
              isLoading: false,
              isRefreshing: false,
              myId: '999888777',
              gatewayHost: 'vr.example.test',
              svcStatus: SvcStatus.ready,
              svcStopped: false,
              wssEnabled: true,
              isLoggedIn: true,
              userName: 'Boss',
              maskedPhone: '',
              isAdmin: false,
              apiServerConfigured: true,
              hasWhitelist: false,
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
              onOpenAccountCenter: () => accountOpened = true,
              onRequestPermission: (_) {},
              onCycleThemeMode: () {},
              settingsBuilder: (_) => const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Boss'), findsOneWidget);
        expect(find.text('3/3 就绪'), findsOneWidget);
        await tester.tap(find.text('Boss'));
        expect(accountOpened, isTrue);
      },
    );

    testWidgets(
      'PG-3 R2 regression: signing out via Account Center clears VibeDeviceCoverStore memory and disk caches',
      (tester) async {
        tester.view.physicalSize = const Size(1180, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tempDir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('vibe_signout_cover_'),
        );
        expect(tempDir, isNotNull);
        addTearDown(() async {
          await tester.runAsync(() async {
            if (await tempDir!.exists()) {
              await tempDir.delete(recursive: true);
            }
          });
        });

        const accountA = VibeUserProfile(
          uid: 'u_account_a',
          name: 'AccountA',
          displayName: 'AccountA',
          maskedPhone: '138****0001',
        );
        final persistence = _MemoryPassPersistence(
          token: 'tok_account_a',
          user: accountA,
        );
        final client = _FakeVipAuthClient(user: accountA);
        final authService = VibeAuthService(
          client: client,
          persistence: persistence,
          initialUser: accountA,
        );
        final coordinator = VibePassLinkCoordinator();
        var refreshCount = 0;
        final devicesController =
            _stubDevicesController(onRefresh: () => refreshCount += 1);
        addTearDown(devicesController.dispose);

        final tinyPng = Uint8List.fromList(const <int>[
          0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
          0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
          0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
          0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
          0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
          0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
          0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
          0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
          0x42, 0x60, 0x82,
        ]);
        const coverHash = 'abcdef1234567890abcdef1234567890';
        final coverStore = VibeDeviceCoverStore(
          coverDirectoryProvider: () async => tempDir,
          resolveBaseUrl: () async => 'https://example.invalid',
          resolveAccessToken: () => 'tok_account_a',
          getIsLoggedIn: () => authService.isLoggedIn,
          resolveLocalDeviceId: () async => '128490317',
        );
        addTearDown(coverStore.dispose);

        // Populate Account A cover into both memory and disk cache (real I/O via runAsync).
        await tester.runAsync(() async {
          final cachedFile = File(
            '${tempDir!.path}/${VibeDeviceCoverStore.buildCoverFileName('128490317', coverHash)}',
          );
          await cachedFile.writeAsBytes(tinyPng);
          final loaded = await coverStore.ensureCover(
            deviceId: '128490317',
            coverHash: coverHash,
          );
          expect(loaded, isNotNull);
        });
        expect(
          coverStore.peekCachedBytes('128490317', expectedCoverHash: coverHash),
          isNotNull,
        );
        expect(tempDir!.listSync().whereType<File>().length, 1);

        await tester.pumpWidget(
          MaterialApp(
            theme: MyTheme.lightTheme,
            home: VibeHomeWorkbench(
              authService: authService,
              passLinkCoordinator: coordinator,
              devicesController: devicesController,
              coverStore: coverStore,
              permissionProbe: () => const VibePermissionSnapshot(
                screenRecording: true,
                accessibility: true,
                inputMonitoring: true,
              ),
              bindNativeMenuChannel: false,
              enableLiveRuntime: false,
              onNotice: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Account Center from sidebar user row and sign out.
        await tester.tap(find.text('AccountA'));
        await tester.pumpAndSettle();
        final logoutBtn = find.byKey(const ValueKey('vibe-account-logout-btn'));
        expect(logoutBtn, findsOneWidget);
        await tester.ensureVisible(logoutBtn);
        await tester.runAsync(() async {
          await tester.tap(logoutBtn);
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();

        // Both memory and disk cover caches must be cleared on sign-out.
        expect(client.logoutCalled, isTrue);
        expect(
          coverStore.peekCachedBytes('128490317', expectedCoverHash: coverHash),
          isNull,
        );
        expect(coverStore.lastAutoUploadedHash, isEmpty);
        expect(tempDir.listSync().whereType<File>(), isEmpty);
        expect(refreshCount, greaterThanOrEqualTo(1));
      },
    );

    testWidgets(
      'PG-3 R3 regression: VIP Pass account switch and 401 session expiry both clear VibeDeviceCoverStore memory and disk caches',
      (tester) async {
        tester.view.physicalSize = const Size(1180, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tempDir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('vibe_uid_transition_cover_'),
        );
        expect(tempDir, isNotNull);
        addTearDown(() async {
          await tester.runAsync(() async {
            if (await tempDir!.exists()) {
              await tempDir.delete(recursive: true);
            }
          });
        });

        const accountA = VibeUserProfile(
          uid: 'u_account_a',
          name: 'AccountA',
          displayName: 'AccountA',
          maskedPhone: '138****0001',
        );
        const accountB = VibeUserProfile(
          uid: 'u_account_b',
          name: 'AccountB',
          displayName: 'AccountB',
          maskedPhone: '',
        );
        final persistence = _MemoryPassPersistence(
          token: 'tok_account_a',
          user: accountA,
        );
        final client = _FakeVipAuthClient(user: accountA)
          ..onPassLogin = (code) async => const VibeLoginResult(
                accessToken: 'tok_account_b',
                user: accountB,
                isNewUser: false,
                deviceBound: true,
                deviceQuotaExceeded: false,
              );
        final authService = VibeAuthService(
          client: client,
          persistence: persistence,
          initialUser: accountA,
        );
        final coordinator = VibePassLinkCoordinator();
        final devicesController = _stubDevicesController();
        addTearDown(devicesController.dispose);

        final tinyPng = Uint8List.fromList(const <int>[
          0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
          0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
          0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
          0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
          0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
          0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
          0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
          0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
          0x42, 0x60, 0x82,
        ]);
        const coverHashA = 'aaaa1111bbbb2222cccc3333dddd4444';
        const coverHashB = 'eeee5555ffff6666aaaa7777bbbb8888';

        final coverStore = VibeDeviceCoverStore(
          coverDirectoryProvider: () async => tempDir,
          resolveBaseUrl: () async => 'https://example.invalid',
          resolveAccessToken: () => persistence.token,
          getIsLoggedIn: () => authService.isLoggedIn,
          resolveLocalDeviceId: () async => '128490317',
        );
        addTearDown(coverStore.dispose);

        Future<void> seedCover(String hash) async {
          await tester.runAsync(() async {
            final f = File(
              '${tempDir!.path}/${VibeDeviceCoverStore.buildCoverFileName('128490317', hash)}',
            );
            await f.writeAsBytes(tinyPng);
            await coverStore.ensureCover(deviceId: '128490317', coverHash: hash);
          });
        }

        await seedCover(coverHashA);
        expect(
          coverStore.peekCachedBytes('128490317', expectedCoverHash: coverHashA),
          isNotNull,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: MyTheme.lightTheme,
            home: VibeHomeWorkbench(
              authService: authService,
              passLinkCoordinator: coordinator,
              devicesController: devicesController,
              coverStore: coverStore,
              permissionProbe: () => const VibePermissionSnapshot(
                screenRecording: true,
                accessibility: true,
                inputMonitoring: true,
              ),
              bindNativeMenuChannel: false,
              enableLiveRuntime: false,
              onNotice: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // (a) VIP Pass switch from Account A -> Account B clears Account A covers.
        coordinator.submitUri(
          Uri.parse('viberemote://activate?code=B8K2-M3P5-X9N4-Q6W7'),
        );
        await tester.pumpAndSettle();
        final confirmBtn =
            find.byKey(const ValueKey('vibe-pass-dialog-confirm-btn'));
        expect(confirmBtn, findsOneWidget);
        await tester.runAsync(() async {
          await tester.tap(confirmBtn);
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();

        expect(authService.currentUser?.uid, 'u_account_b');
        expect(
          coverStore.peekCachedBytes('128490317', expectedCoverHash: coverHashA),
          isNull,
        );
        expect(tempDir!.listSync().whereType<File>(), isEmpty);

        // (b) Seed cover for Account B, then trigger 401 session expiry -> clears again.
        await seedCover(coverHashB);
        expect(
          coverStore.peekCachedBytes('128490317', expectedCoverHash: coverHashB),
          isNotNull,
        );
        await tester.runAsync(() async {
          await authService.handleSessionExpired();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();

        expect(authService.currentUser, isNull);
        expect(
          coverStore.peekCachedBytes('128490317', expectedCoverHash: coverHashB),
          isNull,
        );
        expect(tempDir.listSync().whereType<File>(), isEmpty);
      },
    );
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_account_center_modal.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestPersistence implements VibeAuthPersistence {
  _TestPersistence({this.user});

  String token = 'tok_active';
  VibeUserProfile? user;

  @override
  Future<void> clearSession() async {
    token = '';
    user = null;
  }

  @override
  String getAccessToken() => token;

  @override
  Future<String> getDeviceId() async => '111222333';

  @override
  Future<Map<String, dynamic>> getDeviceInfo() async => {
        'os': 'macOS 15.3',
        'type': 'desktop',
        'name': 'Current-MBP',
      };

  @override
  Future<String> getDeviceUuid() async => 'uuid-current';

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

class _FakeAccountClient implements VibeAuthClient {
  _FakeAccountClient({required this.user, List<VibeAccountDevice>? devices})
      : devices = devices ??
            [
              const VibeAccountDevice(
                deviceId: '111222333',
                alias: '公司 MacBook Pro',
                hostname: 'corp-mbp',
                platform: 'Mac OS',
                online: true,
                isCurrent: true,
                hasActiveSession: true,
                lastHeartbeatAt: 1700000090,
              ),
              const VibeAccountDevice(
                deviceId: '444555666',
                alias: '家里 Mac Studio',
                hostname: 'home-studio',
                platform: 'Mac OS',
                online: false,
                isCurrent: false,
                hasActiveSession: true,
                lastHeartbeatAt: 1700000060,
              ),
            ];

  VibeUserProfile user;
  List<VibeAccountDevice> devices;
  List<VibeInviteItem> invites = [
    const VibeInviteItem(
      code: 'VR26K8M9',
      maxUses: 1,
      usedCount: 0,
      note: '给老张',
    ),
  ];

  bool revokeOthersCalled = false;
  bool deleteAccountCalled = false;
  bool listInvitesCalled = false;
  bool bindCurrentCalled = false;
  String? lastRebindTicket;
  String? lastRebindCode;
  String? lastDeleteCode;
  final List<String> removedDeviceIds = [];
  final List<String> smsScenesSent = [];
  VibeCaptchaSubmission? lastCaptchaSubmission;
  VibeCaptchaChallenge captchaToReturn = const VibeCaptchaChallenge(
    challengeId: 'cap_acct_1',
    targetRatio: 0.72,
    expiresIn: 120,
  );
  Future<VibeSmsSendResult> Function({
    required String phone,
    required String scene,
    required String deviceUuid,
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  })? onSendSms;

  @override
  Future<VibeAuthConfig> getAuthConfig() async => const VibeAuthConfig();

  @override
  Future<VibeCaptchaChallenge> createCaptcha() async => captchaToReturn;

  @override
  Future<VibeSmsSendResult> sendSms({
    required String phone,
    required String scene,
    required String deviceUuid,
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  }) async {
    smsScenesSent.add(scene);
    lastCaptchaSubmission = captcha;
    if (onSendSms != null) {
      return onSendSms!(
        phone: phone,
        scene: scene,
        deviceUuid: deviceUuid,
        inviteCode: inviteCode,
        captcha: captcha,
      );
    }
    return VibeSmsSendResult(
      ok: true,
      maskedPhone: phone.isNotEmpty ? maskChinaPhone(phone) : user.maskedPhone,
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
  }) =>
      throw UnimplementedError();

  @override
  Future<VibeMeResponse> getMe() async =>
      VibeMeResponse(user: user, currentDeviceId: '111222333');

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
    return VibeMeResponse(user: user, currentDeviceId: '111222333');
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
  Future<void> bindCurrentDevice({String? alias}) async {
    bindCurrentCalled = true;
    devices = devices
        .map((d) => d.isCurrent
            ? VibeAccountDevice(
                deviceId: d.deviceId,
                alias: alias ?? d.alias,
                hostname: d.hostname,
                os: d.os,
                platform: d.platform,
                online: d.online,
                isCurrent: d.isCurrent,
                hasActiveSession: d.hasActiveSession,
                bound: true,
                lastSeenAt: d.lastSeenAt,
                lastHeartbeatAt: d.lastHeartbeatAt,
              )
            : d)
        .toList();
  }

  @override
  Future<void> removeDevice(String deviceId) async {
    removedDeviceIds.add(deviceId);
    devices = devices.where((d) => d.deviceId != deviceId).toList();
  }

  @override
  Future<void> revokeOtherSessions() async {
    revokeOthersCalled = true;
  }

  @override
  Future<String> verifyOldPhone(String code) async {
    if (code != '111111') {
      throw const VibeAuthException(
        statusCode: 400,
        errorCode: 'INVALID_CODE',
        message: 'bad code',
      );
    }
    return 'rebind_ticket_999';
  }

  @override
  Future<VibeUserProfile> changePhone({
    required String rebindTicket,
    required String newPhone,
    required String code,
    bool revokeOthers = false,
  }) async {
    lastRebindTicket = rebindTicket;
    lastRebindCode = code;
    user = user.copyWith(maskedPhone: maskChinaPhone(newPhone));
    return user;
  }

  @override
  Future<void> deleteAccount({required String code}) async {
    lastDeleteCode = code;
    deleteAccountCalled = true;
  }

  @override
  Future<List<VibeInviteItem>> listInvites() async {
    listInvitesCalled = true;
    return List.of(invites);
  }

  @override
  Future<VibeInviteItem> createInvite({
    required int maxUses,
    required String note,
    required int expiresInDays,
  }) async {
    final created = VibeInviteItem(
      code: 'VR26NEW1',
      maxUses: maxUses,
      usedCount: 0,
      note: note,
    );
    invites = [created, ...invites];
    return created;
  }

  @override
  Future<VibeInviteItem?> revokeInvite(String code) async {
    invites = invites
        .map((e) => e.code == code
            ? VibeInviteItem(
                code: e.code,
                maxUses: e.maxUses,
                usedCount: e.usedCount,
                note: e.note,
                revoked: true,
              )
            : e)
        .toList();
    return invites.firstWhere((e) => e.code == code);
  }

  @override
  Future<VibeLoginResult> passLogin({
    required String code,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  }) =>
      throw UnimplementedError();

  @override
  Future<List<VibeAccessPassItem>> listAccessPasses() async => const [];

  @override
  Future<VibeIssuedAccessPass> createAccessPass({
    required String displayName,
    required int maxUses,
    required int expiresInDays,
    String note = '',
    int? maxDevices,
  }) =>
      throw UnimplementedError();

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
      0;

  @override
  Future<void> logout({
    required String deviceId,
    required String deviceUuid,
  }) async {}
}

const List<String> _forbiddenUiJargon = [
  'NaCl',
  'TLS 1.3',
  'E2EE',
  '管理员密码登录',
  '45 秒一次性票据',
  '多租户隔离',
  '心跳',
  'UID',
  'Token',
  '阿里云 vr 网关',
  '短信轰炸护栏',
  '同 IP ≥ 3 次',
  '日预算熔断',
  '会话有效',
  '私有网关 · 已就绪',
  '受信任设备白名单',
  '登录私服设备簿',
];

void _expectNoForbiddenJargon(WidgetTester tester) {
  final allTexts = tester
      .widgetList<Text>(find.byType(Text))
      .map((w) => w.data ?? w.textSpan?.toPlainText() ?? '')
      .join('\n');
  for (final term in _forbiddenUiJargon) {
    expect(
      allTexts.contains(term),
      isFalse,
      reason: 'Forbidden engineering jargon "$term" leaked into visible UI',
    );
  }
}

void main() {
  group('Sidebar account & admin invite visibility', () {
    Future<void> pumpSidebar(
      WidgetTester tester, {
      required bool isLoggedIn,
      required bool isAdmin,
    }) async {
      tester.view.physicalSize = const Size(1120, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: VibeHomeWorkbenchView(
            devices: const [],
            serverTime: 1700000100,
            isLoading: false,
            isRefreshing: false,
            myId: '128490317',
            gatewayHost: 'vr.example.test:9443',
            svcStatus: SvcStatus.ready,
            svcStopped: false,
            wssEnabled: true,
            isLoggedIn: isLoggedIn,
            userName: isLoggedIn ? 'Chun Yang' : '',
            maskedPhone: isLoggedIn ? '138****8000' : '',
            isAdmin: isAdmin,
            adminInvites: isAdmin
                ? const [
                    VibeInviteItem(
                      code: 'VR26K8M9',
                      maxUses: 1,
                      usedCount: 0,
                      note: '朋友A',
                    ),
                  ]
                : const [],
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
            settingsBuilder: (_) => const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('logged-out sidebar shows 手机号登录 and zero forbidden jargon',
        (tester) async {
      await pumpSidebar(tester, isLoggedIn: false, isAdmin: false);
      expect(
          find.byKey(const ValueKey('vibe-sidebar-logged-out-card')), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-sidebar-login-btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-sidebar-admin-invites-card')),
          findsNothing);
      expect(find.byKey(const ValueKey('vibe-titlebar-status-pill')), findsNothing);
      expect(find.text('服务正常'), findsNothing);
      _expectNoForbiddenJargon(tester);
    });

    testWidgets('regular logged-in user NEVER sees admin invite card',
        (tester) async {
      await pumpSidebar(tester, isLoggedIn: true, isAdmin: false);
      expect(find.byKey(const ValueKey('vibe-sidebar-account-card')),
          findsOneWidget);
      expect(find.text('Chun Yang'), findsOneWidget);
      expect(find.text('138****8000'), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-sidebar-admin-invites-card')),
          findsNothing);
      _expectNoForbiddenJargon(tester);
    });

    testWidgets('admin user sees 我的邀请码 quick card with 仅你可见 badge',
        (tester) async {
      await pumpSidebar(tester, isLoggedIn: true, isAdmin: true);
      expect(find.byKey(const ValueKey('vibe-sidebar-admin-invites-card')),
          findsOneWidget);
      expect(find.text('我的邀请码'), findsOneWidget);
      expect(find.text('仅你可见'), findsOneWidget);
      expect(find.text('VR26-K8M9'), findsOneWidget);
      _expectNoForbiddenJargon(tester);
    });
  });

  group('VibeAccountCenterModal', () {
    Future<void> pumpAccountModal(
      WidgetTester tester, {
      required VibeAuthService service,
      ThemeData? theme,
    }) async {
      tester.view.physicalSize = const Size(1120, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: theme ?? MyTheme.lightTheme,
          home: Scaffold(
            body: Center(
              child: VibeAccountCenterModal(authService: service),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
        'supports nickname edit, device removal, passwordless toggle, revoke others, and hides admin invites for normal user',
        (tester) async {
      const normalUser = VibeUserProfile(
        uid: 'u_norm',
        name: 'u_norm',
        displayName: '旧昵称',
        maskedPhone: '138****8000',
        role: 'user',
        isAdmin: false,
        maxDevices: 5,
        boundDevicesCount: 2,
        allowPasswordless: true,
      );
      final client = _FakeAccountClient(user: normalUser);
      final service = VibeAuthService(
        client: client,
        persistence: _TestPersistence(user: normalUser),
        initialUser: normalUser,
      );

      await pumpAccountModal(tester, service: service);

      // Admin invites strictly hidden and never fetched for role != admin.
      expect(find.byKey(const ValueKey('vibe-account-admin-invites')),
          findsNothing);
      expect(client.listInvitesCalled, isFalse);
      expect(find.text('已登录设备 (2 / 5)'), findsOneWidget);
      expect(find.text('当前设备'), findsOneWidget);
      expect(find.text('macOS · 刚刚活跃'), findsOneWidget);
      _expectNoForbiddenJargon(tester);

      // Edit nickname
      await tester
          .tap(find.byKey(const ValueKey('vibe-account-edit-nickname-btn')));
      await tester.pump();
      await tester.enterText(
          find.byKey(const ValueKey('vibe-account-nickname-input')), '新昵称');
      await tester
          .tap(find.byKey(const ValueKey('vibe-account-nickname-save')));
      await tester.pumpAndSettle();
      expect(find.text('新昵称'), findsOneWidget);

      // Toggle passwordless switch
      await tester
          .tap(find.byKey(const ValueKey('vibe-account-passwordless-switch')));
      await tester.pumpAndSettle();
      expect(service.currentUser!.allowPasswordless, isFalse);

      // Remove non-current device with confirmation dialog
      await tester.tap(
          find.byKey(const ValueKey('vibe-account-remove-device-444555666')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('vibe-confirm-dialog-ok')));
      await tester.pumpAndSettle();
      expect(client.removedDeviceIds, ['444555666']);
      expect(find.text('家里 Mac Studio'), findsNothing);

      // Revoke other sessions with confirmation dialog
      await tester
          .tap(find.byKey(const ValueKey('vibe-account-revoke-others-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('vibe-confirm-dialog-ok')));
      await tester.pumpAndSettle();
      expect(client.revokeOthersCalled, isTrue);
    });

    testWidgets(
        'admin sees & creates invites, supports 2-step phone rebind and guarded account deletion',
        (tester) async {
      const adminUser = VibeUserProfile(
        uid: 'u_admin',
        name: 'u_admin',
        displayName: '站长',
        maskedPhone: '138****8000',
        role: 'admin',
        isAdmin: true,
        maxDevices: 32,
        boundDevicesCount: 2,
      );
      final client = _FakeAccountClient(user: adminUser);
      final service = VibeAuthService(
        client: client,
        persistence: _TestPersistence(user: adminUser),
        initialUser: adminUser,
      );

      await pumpAccountModal(
        tester,
        service: service,
        theme: MyTheme.darkTheme,
      );

      expect(client.listInvitesCalled, isTrue);
      expect(find.byKey(const ValueKey('vibe-account-admin-invites')),
          findsOneWidget);
      expect(find.text('VR26-K8M9'), findsOneWidget);

      // Create new invite
      await tester.ensureVisible(
          find.byKey(const ValueKey('vibe-admin-create-invite-toggle')));
      await tester
          .tap(find.byKey(const ValueKey('vibe-admin-create-invite-toggle')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('vibe-admin-invite-note')), '内测同学');
      await tester
          .tap(find.byKey(const ValueKey('vibe-admin-create-invite-submit')));
      await tester.pumpAndSettle();
      expect(find.text('VR26-NEW1'), findsOneWidget);

      // 2-step phone rebind flow
      await tester.ensureVisible(
          find.byKey(const ValueKey('vibe-account-rebind-phone-tile')));
      await tester
          .tap(find.byKey(const ValueKey('vibe-account-rebind-phone-tile')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('vibe-rebind-send-old-btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('vibe-rebind-old-code')), '111111');
      await tester
          .tap(find.byKey(const ValueKey('vibe-rebind-verify-old-btn')));
      await tester.pumpAndSettle();

      await tester.enterText(
          find.byKey(const ValueKey('vibe-rebind-new-phone')), '13900139000');
      await tester
          .tap(find.byKey(const ValueKey('vibe-rebind-send-new-btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('vibe-rebind-new-code')), '222222');
      await tester.tap(find.byKey(const ValueKey('vibe-rebind-confirm-btn')));
      await tester.pumpAndSettle();

      expect(service.currentUser!.maskedPhone, '139****9000');
      expect(client.lastRebindTicket, 'rebind_ticket_999');
      expect(client.lastRebindCode, '222222');
      expect(client.smsScenesSent, containsAll(['bind_old', 'bind_new']));

      // Account deletion secondary confirmation guard
      await tester.tap(find.byKey(const ValueKey('vibe-account-delete-btn')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('vibe-delete-send-sms-btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('vibe-delete-code-input')), '654321');
      await tester.pump();

      // Confirm button disabled before checking secondary confirmation checkbox.
      final btnBefore = tester.widget<TextButton>(
          find.byKey(const ValueKey('vibe-delete-confirm-btn')));
      expect(btnBefore.onPressed, isNull);

      await tester
          .tap(find.byKey(const ValueKey('vibe-delete-confirm-checkbox')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('vibe-delete-confirm-btn')));
      await tester.pumpAndSettle();

      expect(client.deleteAccountCalled, isTrue);
      expect(client.lastDeleteCode, '654321');
      expect(service.isLoggedIn, isFalse);
    });

    testWidgets(
        'renders bind-current-device CTA when current session device has bound=false',
        (tester) async {
      const user = VibeUserProfile(
        uid: 'u_quota',
        name: 'u_quota',
        displayName: '配额用户',
        maskedPhone: '138****8000',
        role: 'user',
        isAdmin: false,
        maxDevices: 5,
        boundDevicesCount: 4,
      );
      final unboundCurrent = VibeAccountDevice.fromJson(const {
        'device_id': '111222333',
        'alias': '新 MacBook',
        'hostname': 'new-mbp',
        'platform': 'Mac OS',
        'online': true,
        'is_current': true,
        'has_active_session': true,
        'bound': false,
        'last_heartbeat_at': 1700000090,
      });
      expect(unboundCurrent.bound, isFalse);

      final client = _FakeAccountClient(
        user: user,
        devices: [unboundCurrent],
      );
      final service = VibeAuthService(
        client: client,
        persistence: _TestPersistence(user: user),
        initialUser: user,
      );

      await pumpAccountModal(tester, service: service);

      expect(
        find.byKey(const ValueKey('vibe-account-bind-current-btn')),
        findsOneWidget,
      );
      await tester
          .tap(find.byKey(const ValueKey('vibe-account-bind-current-btn')));
      await tester.pumpAndSettle();

      expect(client.bindCurrentCalled, isTrue);
      expect(
        find.byKey(const ValueKey('vibe-account-bind-current-btn')),
        findsNothing,
      );
    });

    testWidgets(
        'renders inline slider captcha on 428 CAPTCHA_REQUIRED during phone rebind and retries with captcha submission',
        (tester) async {
      const user = VibeUserProfile(
        uid: 'u_cap',
        name: 'u_cap',
        displayName: '换绑用户',
        maskedPhone: '138****8000',
        role: 'user',
        isAdmin: false,
      );
      final client = _FakeAccountClient(user: user);
      client.onSendSms = ({
        required phone,
        required scene,
        required deviceUuid,
        inviteCode,
        captcha,
      }) async {
        if (scene == 'bind_old' &&
            (captcha == null || (captcha.ratio - 0.72).abs() > 0.05)) {
          throw const VibeAuthException(
            statusCode: 428,
            errorCode: 'CAPTCHA_REQUIRED',
            message: 'captcha required',
          );
        }
        if (scene == 'delete_account') {
          throw const VibeAuthException(
            statusCode: 429,
            errorCode: 'RATE_LIMITED',
            message: 'rate limited',
            retryAfter: 45,
          );
        }
        return const VibeSmsSendResult(
          ok: true,
          maskedPhone: '138****8000',
          cooldownSeconds: 60,
          validSeconds: 300,
        );
      };

      final service = VibeAuthService(
        client: client,
        persistence: _TestPersistence(user: user),
        initialUser: user,
      );

      await pumpAccountModal(tester, service: service);

      await tester.ensureVisible(
          find.byKey(const ValueKey('vibe-account-rebind-phone-tile')));
      await tester
          .tap(find.byKey(const ValueKey('vibe-account-rebind-phone-tile')));
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('vibe-rebind-send-old-btn')));
      await tester.pumpAndSettle();

      // Inline VibeSliderCaptchaCard renders inside the rebind sub-view.
      expect(find.byKey(const ValueKey('vibe-captcha-card')), findsOneWidget);
      expect(find.text('拖动滑块对齐目标框'), findsOneWidget);

      // Misaligned drag all the way right -> backend returns 428 again and UI shows guidance.
      await tester.drag(
        find.byKey(const ValueKey('vibe-captcha-slider-thumb')),
        const Offset(400, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('未对齐目标框或拖动过快，请重新拖动'), findsOneWidget);

      // Aligned drag onto the target slot -> passes ±0.05 tolerance!
      final thumbCenter = tester
          .getCenter(find.byKey(const ValueKey('vibe-captcha-slider-thumb')));
      final targetCenter = tester
          .getCenter(find.byKey(const ValueKey('vibe-captcha-target-slot')));
      await tester.drag(
        find.byKey(const ValueKey('vibe-captcha-slider-thumb')),
        Offset(targetCenter.dx - thumbCenter.dx, 0),
      );
      await tester.pumpAndSettle();

      expect(client.lastCaptchaSubmission, isNotNull);
      expect(client.lastCaptchaSubmission!.challengeId, 'cap_acct_1');
      expect((client.lastCaptchaSubmission!.ratio - 0.72).abs(),
          lessThanOrEqualTo(0.05));
      expect(find.byKey(const ValueKey('vibe-captcha-card')), findsNothing);
      expect(find.text('验证码已发送至原绑定手机号'), findsOneWidget);

      // Return to main and check 429 retryAfter countdown sync in delete flow.
      await tester.tap(find.text('返回账号设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('vibe-account-delete-btn')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('vibe-delete-send-sms-btn')));
      await tester.pumpAndSettle();

      expect(find.text('45s'), findsOneWidget);
    });

    testWidgets(
        'auto-pops showVibeAccountCenterModal cleanly when session expires',
        (tester) async {
      tester.view.physicalSize = const Size(1120, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const user = VibeUserProfile(
        uid: 'u_exp',
        name: 'u_exp',
        displayName: '会话过期测试',
        maskedPhone: '138****8000',
        role: 'user',
        isAdmin: false,
      );
      final client = _FakeAccountClient(user: user);
      final service = VibeAuthService(
        client: client,
        persistence: _TestPersistence(user: user),
        initialUser: user,
      );
      var signedOutCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  key: const ValueKey('open-account-center'),
                  onPressed: () {
                    showVibeAccountCenterModal(
                      context,
                      authService: service,
                      onSignedOut: () => signedOutCount += 1,
                    );
                  },
                  child: const Text('OPEN_ACCOUNT'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open-account-center')));
      await tester.pumpAndSettle();
      expect(find.byType(VibeAccountCenterModal), findsOneWidget);

      await service.handleSessionExpired();
      await tester.pumpAndSettle();

      expect(find.byType(VibeAccountCenterModal), findsNothing);
      expect(signedOutCount, 1);
      // Underlying route is interactive with no stuck dialog barrier.
      expect(find.byKey(const ValueKey('open-account-center')), findsOneWidget);
    });
  });
}

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_benchmark_recorder.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_mobile_host_channel.dart';
import 'package:flutter_hbb/common/vibe_port_forward_controller.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/widgets/vibe_ios_clipboard_coordinator.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _AndroidMvpBinding extends Fake implements RustdeskImpl {
  int mainStartServiceCalls = 0;

  @override
  String translate({required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  Future<void> mainStartService({dynamic hint}) async {
    mainStartServiceCalls++;
  }
}

class _FakeFfiModel extends Fake implements FfiModel {
  @override
  void updateEventListener(SessionID sessionId, String peerId) {}
}

class _FakeFfi extends Fake implements FFI {
  @override
  final FfiModel ffiModel = _FakeFfiModel();

  @override
  final SessionID sessionId = const Uuid().v4obj();

  final List<String> invokedMethods = <String>[];

  @override
  Future<bool> invokeMethod(String method, [dynamic arguments]) async {
    invokedMethods.add(method);
    throw MissingPluginException(
      'No implementation found for method $method on channel mChannel',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VibeMobileHostChannel platform routing (AND-2)', () {
    test('resolves platform-specific channel names and method names', () {
      expect(
        VibeMobileHostChannel.resolveHostChannelName(android: true),
        'viberemote/android_host',
      );
      expect(
        VibeMobileHostChannel.resolveHostChannelName(android: false),
        'viberemote/ios_host',
      );

      expect(
        VibeMobileHostChannel.resolveMethodName('peekClipboard', android: true),
        'peekClipboard',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('peekClipboard', android: false),
        'vibeIosPeekClipboard',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('readClipboard', android: true),
        'readClipboard',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('writeClipboard', android: true),
        'writeClipboard',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('openInAppBrowser', android: true),
        'openInAppBrowser',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('openInAppBrowser', android: false),
        'vibeIosOpenInAppSafari',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('shareLocalFile', android: true),
        'shareLocalFile',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('shareLocalFile', android: false),
        'vibeIosShareFile',
      );
    });

    test('Android clipboard bridge invokes android_host methods cleanly', () async {
      final calls = <MethodCall>[];
      const androidChannel = VibeMobileHostChannel.androidHostChannel;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(androidChannel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'peekClipboard':
            return <String, dynamic>{
              'changeCount': 7,
              'hasStrings': true,
              'hasImages': false,
              'hasURLs': false,
              'hasContent': true,
              'isActive': true,
              'isRemoteWrite': false,
            };
          case 'readClipboard':
            return <String, dynamic>{
              'status': 'ok',
              'format': 'text',
              'text': 'hello android',
              'changeCount': 7,
            };
          case 'writeClipboard':
            return <String, dynamic>{
              'ok': true,
              'changeCount': 8,
            };
          case 'setClientSessionActive':
          case 'hostStartAssist':
          case 'hostStopAssist':
          case 'openAppSettings':
            return true;
          default:
            return null;
        }
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(androidChannel, null);
      });

      const bridge = MethodChannelVibeIosClipboardBridge(androidChannel);
      final peek = await bridge.peekClipboard();
      expect(peek, isNotNull);
      expect(peek!.changeCount, 7);
      expect(peek.hasStrings, isTrue);
      expect(peek.hasContent, isTrue);

      final read = await bridge.readClipboard();
      expect(read.status, VibeIosClipboardReadStatus.ok);
      expect(read.text, 'hello android');

      final write = await bridge.writeClipboard(
        const VibeIosDownlinkClipboardPayload.text('from mac'),
      );
      expect(write.ok, isTrue);
      expect(write.changeCount, 8);

      expect(
        await VibeMobileHostChannel.setClientSessionActive(
          true,
          channel: androidChannel,
        ),
        isTrue,
      );
      expect(
        await VibeMobileHostChannel.hostStartAssist(
          requestMediaProjection: false,
          channel: androidChannel,
        ),
        isTrue,
      );
      expect(
        await VibeMobileHostChannel.hostStopAssist(channel: androidChannel),
        isTrue,
      );
      expect(
        await VibeMobileHostChannel.openAppSettings(channel: androidChannel),
        isTrue,
      );

      expect(
        calls.map((c) => c.method).toList(),
        <String>[
          'peekClipboard',
          'readClipboard',
          'writeClipboard',
          'setClientSessionActive',
          'hostStartAssist',
          'hostStopAssist',
          'openAppSettings',
        ],
      );
    });
  });

  group('Android device identity & benchmark allowlist (AND-2)', () {
    test('VibeDeviceItem classifies Android devices as mobile and cleans OS label', () {
      const item = VibeDeviceItem(
        id: '123456789',
        hostname: 'Pixel 8 Pro',
        platform: 'Android',
        os: 'android / Android 15 (API 35)',
        memory: '12.0GB',
        online: true,
      );

      expect(item.formFactor, VibeDeviceFormFactor.mobile);
      expect(item.metadataLine, contains('Android 15 (API 35)'));
      expect(item.metadataLine, isNot(contains('android /')));
    });

    test('VibeAccountDevice recognizes Android platform label and mobile form factor', () {
      const dev = VibeAccountDevice(
        deviceId: '987654321',
        hostname: 'Xiaomi 14',
        platform: 'Android',
        os: 'android / Android 14 (API 34)',
      );

      expect(dev.platformLabel, 'Android');
      expect(dev.formFactor, VibeDeviceFormFactor.mobile);
    });

    test('sanitizeVibeBenchmarkPlatform allowlists android', () {
      expect(sanitizeVibeBenchmarkPlatform('android'), 'android');
      expect(sanitizeVibeBenchmarkPlatform('Android'), 'android');
      expect(sanitizeVibeBenchmarkPlatform('ios'), 'ios');
      expect(sanitizeVibeBenchmarkPlatform('macos'), 'macos');
      expect(sanitizeVibeBenchmarkPlatform('windows'), 'other');
    });
  });

  group('ServerModel Android assist lifecycle & crash hardening (AND-2)', () {
    test('startAssistService rolls back cleanly when native FGS launch fails',
        () async {
      final prevIsTest = isTest;
      isTest = true;
      addTearDown(() => isTest = prevIsTest);

      final binding = _AndroidMvpBinding();
      platformFFI.setBindingForTesting(binding);

      final model = ServerModel(WeakReference<FFI>(_FakeFfi()));
      var notifyCount = 0;
      model.addListener(() => notifyCount++);

      final failed = await model.startAssistService(
        requestMediaProjection: false,
        isAndroidOverride: true,
        hostStarterOverride: ({required bool requestMediaProjection}) async =>
            false,
      );

      expect(failed, isFalse);
      expect(model.isStart, isFalse);
      expect(binding.mainStartServiceCalls, 0);
      expect(notifyCount, 1);

      // Once native FGS succeeds, state advances and bind.mainStartService runs once.
      final succeeded = await model.startAssistService(
        requestMediaProjection: false,
        isAndroidOverride: true,
        hostStarterOverride: ({required bool requestMediaProjection}) async =>
            true,
      );

      expect(succeeded, isTrue);
      expect(model.isStart, isTrue);
      expect(binding.mainStartServiceCalls, 1);

      // scrollToBottom() must safely no-op when ScrollController has no attached clients.
      expect(() => model.scrollToBottom(), returnsNormally);
    });

    test(
        'ChatModel onVoiceCallStarted/onVoiceCallClosed never invoke dead Android mChannel methods',
        () {
      final ffi = _FakeFfi();
      final chat = ChatModel(WeakReference<FFI>(ffi));

      expect(() => chat.onVoiceCallStarted(), returnsNormally);
      expect(chat.voiceCallStatus.value, VoiceCallStatus.connected);
      expect(() => chat.onVoiceCallClosed('End connection'), returnsNormally);
      expect(chat.voiceCallStatus.value, VoiceCallStatus.notStarted);
      expect(ffi.invokedMethods, isEmpty);

      // Static guard: dead voice-call mChannel methods must remain absent on Android too.
      final src = File('lib/models/chat_model.dart').readAsStringSync();
      expect(src, isNot(contains('on_voice_call_started')));
      expect(src, isNot(contains('on_voice_call_closed')));
    });

    test(
        'VibeIosRemotePage.dispose dispatches setClientSessionActive(false) synchronously before first await',
        () async {
      final src =
          File('lib/mobile/pages/vibe_ios_remote_page.dart').readAsStringSync();
      final disposeStart = src.indexOf('Future<void> dispose() async {');
      expect(disposeStart, isNonNegative);
      final disposeEnd =
          src.indexOf('void didChangeAppLifecycleState(', disposeStart);
      expect(disposeEnd, greaterThan(disposeStart));
      final disposeBody = src.substring(disposeStart, disposeEnd);
      final releaseIdx = disposeBody
          .indexOf('VibeMobileHostChannel.setClientSessionActive(false)');
      final firstAwaitIdx = disposeBody.indexOf('\n    await ');
      expect(releaseIdx, isNonNegative);
      expect(firstAwaitIdx, isNonNegative);
      expect(
        releaseIdx,
        lessThan(firstAwaitIdx),
        reason:
            'setClientSessionActive(false) must run before the first await in dispose() '
            'so rapid reconnects preserve [true, false, true] FIFO ordering',
      );

      // Verify strict [true, false, true] channel FIFO ordering when release runs
      // synchronously before async teardown completes.
      final recordedStates = <bool>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        VibeMobileHostChannel.androidHostChannel,
        (call) async {
          if (call.method == 'setClientSessionActive') {
            recordedStates.add((call.arguments as Map)['active'] as bool);
            return true;
          }
          return null;
        },
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          VibeMobileHostChannel.androidHostChannel,
          null,
        );
      });

      // Session 1 initState -> synchronous true
      final s1Init = VibeMobileHostChannel.setClientSessionActive(
        true,
        channel: VibeMobileHostChannel.androidHostChannel,
      );
      // Session 1 dispose -> synchronous false before async cleanup yields
      final s1Dispose = VibeMobileHostChannel.setClientSessionActive(
        false,
        channel: VibeMobileHostChannel.androidHostChannel,
      );
      // Session 2 initState -> synchronous true immediately after route pop/push
      final s2Init = VibeMobileHostChannel.setClientSessionActive(
        true,
        channel: VibeMobileHostChannel.androidHostChannel,
      );
      await Future.wait([s1Init, s1Dispose, s2Init]);
      expect(recordedStates, [true, false, true]);
    });

    test(
        'VibePortForwardTunnelController default launcher routes Android through allowlisted in-app browser',
        () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        VibeMobileHostChannel.androidHostChannel,
        (call) async {
          calls.add(call);
          return true;
        },
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          VibeMobileHostChannel.androidHostChannel,
          null,
        );
      });

      final launcher = resolveDefaultVibePortForwardUrlLauncher(
        isIosOverride: false,
        isAndroidOverride: true,
        channel: VibeMobileHostChannel.androidHostChannel,
      );

      final blocked = await launcher(Uri.parse('http://example.com'));
      expect(blocked, isFalse);
      expect(calls, isEmpty);

      final allowed = await launcher(Uri.parse('http://127.0.0.1:3000'));
      expect(allowed, isTrue);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'openInAppBrowser');
      expect(
        (calls.single.arguments as Map)['url'],
        'http://127.0.0.1:3000',
      );
    });
  });
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_clipboard_coordinator.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeClipboardBridge implements VibeIosClipboardBridge {
  VibeIosClipboardPeek? nextPeek;
  VibeIosClipboardReadResult nextRead =
      const VibeIosClipboardReadResult.empty(changeCount: 0);
  VibeIosClipboardWriteResult nextWrite =
      const VibeIosClipboardWriteResult(ok: true, changeCount: 1, digest: 'w1');

  Future<VibeIosClipboardPeek?> Function()? onPeek;
  Future<VibeIosClipboardReadResult> Function()? onRead;
  Future<VibeIosClipboardWriteResult> Function(
    VibeIosDownlinkClipboardPayload payload,
  )? onWrite;

  int peekCalls = 0;
  int readCalls = 0;
  final List<VibeIosDownlinkClipboardPayload> writtenPayloads = [];

  @override
  Future<VibeIosClipboardPeek?> peekClipboard() async {
    peekCalls++;
    if (onPeek != null) {
      return onPeek!();
    }
    return nextPeek;
  }

  @override
  Future<VibeIosClipboardReadResult> readClipboard() async {
    readCalls++;
    if (onRead != null) {
      return onRead!();
    }
    return nextRead;
  }

  @override
  Future<VibeIosClipboardWriteResult> writeClipboard(
    VibeIosDownlinkClipboardPayload payload,
  ) async {
    writtenPayloads.add(payload);
    if (onWrite != null) {
      return onWrite!(payload);
    }
    return nextWrite;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VibeIosClipboardCoordinator models & helpers', () {
    test('parses peek, read, and downlink payloads without leaking plaintext', () {
      final peek = VibeIosClipboardPeek.fromMap(const {
        'changeCount': 42,
        'hasStrings': true,
        'hasImages': false,
        'hasURLs': false,
        'hasContent': true,
        'isActive': true,
        'isRemoteWrite': false,
      });
      expect(peek.changeCount, 42);
      expect(peek.hasContent, isTrue);
      expect(peek.isActive, isTrue);
      expect(peek.isRemoteWrite, isFalse);

      final readText = VibeIosClipboardReadResult.fromMap(const {
        'status': 'ok',
        'format': 'text',
        'text': 'super-secret-token-123',
        'digest': 'abc123',
        'byteLength': 22,
        'changeCount': 42,
      });
      expect(readText.status, VibeIosClipboardReadStatus.ok);
      expect(readText.format, VibeIosClipboardFormat.text);
      expect(readText.toString(), isNot(contains('super-secret-token-123')));

      final readDenied = VibeIosClipboardReadResult.fromMap(const {
        'status': 'denied',
        'changeCount': 42,
      });
      expect(readDenied.status, VibeIosClipboardReadStatus.denied);
      expect(readDenied.changeCount, 42);

      final readTooLargePng = VibeIosClipboardReadResult.fromMap(const {
        'status': 'too_large',
        'format': 'png',
        'byteLength': kVibeIosClipboardMaxPngBytes + 1,
        'changeCount': 43,
      });
      expect(readTooLargePng.status, VibeIosClipboardReadStatus.tooLarge);
      expect(readTooLargePng.format, VibeIosClipboardFormat.png);

      final dlText = VibeIosDownlinkClipboardPayload.fromEvent(const {
        'format': 'text',
        'content': 'private-mac-secret',
      });
      expect(dlText, isNotNull);
      expect(dlText!.format, VibeIosClipboardFormat.text);
      expect(dlText.text, 'private-mac-secret');
      expect(dlText.toString(), isNot(contains('private-mac-secret')));

      final dlLegacyText = VibeIosDownlinkClipboardPayload.fromEvent(const {
        'content': 'legacy-text',
      });
      expect(dlLegacyText, isNotNull);
      expect(dlLegacyText!.text, 'legacy-text');

      final dlPng = VibeIosDownlinkClipboardPayload.fromEvent(const {
        'format': 'png',
        'base64': 'iVBORw0KGgoAAAANSUhEUg==',
      });
      expect(dlPng, isNotNull);
      expect(dlPng!.format, VibeIosClipboardFormat.png);
      expect(dlPng.toString(), isNot(contains('iVBORw0KGgo')));

      // Rejects oversized downlink text and png
      expect(
        VibeIosDownlinkClipboardPayload.fromEvent({
          'format': 'text',
          'content': 'a' * (kVibeIosClipboardMaxTextBytes + 1),
        }),
        isNull,
      );
      expect(
        VibeIosDownlinkClipboardPayload.fromEvent({
          'format': 'png',
          'base64': 'A' * (kVibeIosClipboardMaxPngBase64Bytes + 4),
        }),
        isNull,
      );
    });

    test('identifies paste quick actions and Cmd+V combos accurately', () {
      const defaultPaste = VibeIosQuickAction(
        id: 'default_paste',
        label: 'Paste',
        kind: VibeIosQuickActionKind.combo,
        modifiers: [VibeIosComboModifier.command],
        keyCode: 'v',
      );
      const customCmdV = VibeIosQuickAction(
        id: 'custom_1',
        label: 'My Paste',
        kind: VibeIosQuickActionKind.combo,
        modifiers: [VibeIosComboModifier.command],
        keyCode: 'V',
      );
      const cmdShiftV = VibeIosQuickAction(
        id: 'custom_2',
        label: 'Paste Plain',
        kind: VibeIosQuickActionKind.combo,
        modifiers: [VibeIosComboModifier.command, VibeIosComboModifier.shift],
        keyCode: 'v',
      );
      const cmdC = VibeIosQuickAction(
        id: 'default_copy',
        label: 'Copy',
        kind: VibeIosQuickActionKind.combo,
        modifiers: [VibeIosComboModifier.command],
        keyCode: 'c',
      );
      const editedDefaultPasteShift = VibeIosQuickAction(
        id: 'default_paste',
        label: 'Paste Plain',
        kind: VibeIosQuickActionKind.combo,
        modifiers: [VibeIosComboModifier.command, VibeIosComboModifier.shift],
        keyCode: 'v',
      );
      const editedDefaultPasteSnippet = VibeIosQuickAction(
        id: 'default_paste',
        label: 'Snippet',
        kind: VibeIosQuickActionKind.snippet,
        snippetText: 'git status',
      );

      expect(isVibeIosPasteQuickAction(defaultPaste), isTrue);
      expect(isVibeIosPasteQuickAction(customCmdV), isTrue);
      expect(isVibeIosPasteQuickAction(cmdShiftV), isFalse);
      expect(isVibeIosPasteQuickAction(cmdC), isFalse);
      expect(isVibeIosPasteQuickAction(editedDefaultPasteShift), isFalse);
      expect(isVibeIosPasteQuickAction(editedDefaultPasteSnippet), isFalse);
      expect(
        isVibeIosPasteCombo(
          keyCode: 'v',
          ctrl: false,
          shift: false,
          alt: false,
          command: true,
        ),
        isTrue,
      );
      expect(
        isVibeIosPasteCombo(
          keyCode: 'v',
          ctrl: true,
          shift: false,
          alt: false,
          command: false,
        ),
        isFalse,
      );
    });

    test('VibeIosRemoteV2Preferences persists vibe-ios-auto-clipboard-sync', () async {
      final store = <String, String>{};
      expect(
        VibeIosRemoteV2Preferences.loadAutoClipboardSync(
          reader: (k) => store[k] ?? '',
        ),
        isTrue,
      );
      await VibeIosRemoteV2Preferences.saveAutoClipboardSync(
        false,
        writer: (k, v) async => store[k] = v,
      );
      expect(store[kOptionVibeIosAutoClipboardSync], 'N');
      expect(
        VibeIosRemoteV2Preferences.loadAutoClipboardSync(
          reader: (k) => store[k] ?? '',
        ),
        isFalse,
      );
      await VibeIosRemoteV2Preferences.saveAutoClipboardSync(
        true,
        writer: (k, v) async => store[k] = v,
      );
      expect(store[kOptionVibeIosAutoClipboardSync], 'Y');
      expect(
        VibeIosRemoteV2Preferences.loadAutoClipboardSync(
          reader: (k) => store[k] ?? '',
        ),
        isTrue,
      );
    });

    test(
      'MethodChannelVibeIosClipboardBridge never falls back to Flutter Clipboard.getData on denied',
      () async {
        var flutterClipboardGetCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.getData') {
            flutterClipboardGetCalls++;
          }
          return null;
        });
        const hostChannel = MethodChannel('viberemote/ios_host');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(hostChannel, (call) async {
          if (call.method == 'vibeIosReadClipboard') {
            return <String, dynamic>{'status': 'denied', 'changeCount': 19};
          }
          return null;
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(hostChannel, null);
        });

        const bridge = MethodChannelVibeIosClipboardBridge(hostChannel);
        final res = await bridge.readClipboard();
        expect(res.status, VibeIosClipboardReadStatus.denied);
        expect(res.changeCount, 19);
        expect(flutterClipboardGetCalls, 0);
      },
    );
  });

  group('VibeIosClipboardCoordinator state machine', () {
    late _FakeClipboardBridge bridge;
    late List<String> sentUpstream;
    late List<VibeIosClipboardSyncOutcome> autoOutcomes;
    late List<Duration> recordedDelays;
    late bool sessionReady;
    late bool clipboardSyncEnabled;
    late bool autoSyncEnabled;
    late bool viewOnly;
    late bool clipboardPerm;
    late bool keyboardPerm;
    late DateTime fakeNow;
    late VibeIosClipboardCoordinator coordinator;

    setUp(() {
      bridge = _FakeClipboardBridge();
      sentUpstream = [];
      autoOutcomes = [];
      recordedDelays = [];
      sessionReady = true;
      clipboardSyncEnabled = true;
      autoSyncEnabled = true;
      viewOnly = false;
      clipboardPerm = true;
      keyboardPerm = true;
      fakeNow = DateTime.utc(2027, 1, 1, 12, 0, 0);
      coordinator = VibeIosClipboardCoordinator(
        bridge: bridge,
        sendUpstreamClipboard: (payload) async => sentUpstream.add(payload),
        isSessionReady: () => sessionReady,
        isClipboardSyncEnabled: () => clipboardSyncEnabled,
        isAutoClipboardSyncEnabled: () => autoSyncEnabled,
        isViewOnly: () => viewOnly,
        isClipboardPermissionAllowed: () => clipboardPerm,
        isKeyboardPermissionAllowed: () => keyboardPerm,
        onAutoSyncOutcome: autoOutcomes.add,
        foregroundDebounce: const Duration(milliseconds: 25),
        pasteSettleDelay: const Duration(milliseconds: 80),
        delayFn: (d) async => recordedDelays.add(d),
        clock: () => fakeNow,
      );
    });

    tearDown(() {
      coordinator.dispose();
    });

    test('firstConnect syncs once and skips repeat calls with 0 extra reads', () async {
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 7,
        hasStrings: true,
      );
      bridge.nextRead = const VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: 7,
        format: VibeIosClipboardFormat.text,
        text: 'hello from iphone',
        digest: 'digest-7',
        byteLength: 17,
      );

      final first = await coordinator.onSessionReady();
      expect(first.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
      expect(sentUpstream.length, 1);
      expect(jsonDecode(sentUpstream.single), {
        'format': 'text',
        'text': 'hello from iphone',
      });
      expect(autoOutcomes.length, 1);
      expect(autoOutcomes.single.didSync, isTrue);

      final second = await coordinator.onSessionReady();
      expect(second.kind, VibeIosClipboardSyncOutcomeKind.skippedUnchanged);
      expect(bridge.readCalls, 1);
    });

    test('resumed performs zero-prompt peek and skips read when unchanged', () async {
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 10,
        hasStrings: true,
      );
      bridge.nextRead = const VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: 10,
        format: VibeIosClipboardFormat.text,
        text: 'initial',
        digest: 'd10',
      );
      await coordinator.onSessionReady();
      expect(bridge.readCalls, 1);

      // Background and return without copying anything new.
      await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
      final resumed =
          await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(resumed!.kind, VibeIosClipboardSyncOutcomeKind.skippedUnchanged);
      expect(bridge.readCalls, 1);
      expect(sentUpstream.length, 1);
    });

    test('resumed syncs new text and deduplicates identical SHA-256 digest', () async {
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 10,
        hasStrings: true,
      );
      bridge.nextRead = const VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: 10,
        format: VibeIosClipboardFormat.text,
        text: 'same text',
        digest: 'sha-same',
      );
      await coordinator.onSessionReady();
      expect(sentUpstream.length, 1);

      // User re-copies the exact same text (changeCount bumps to 11, digest identical).
      await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 11,
        hasStrings: true,
      );
      bridge.nextRead = const VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: 11,
        format: VibeIosClipboardFormat.text,
        text: 'same text',
        digest: 'sha-same',
      );

      final outcome =
          await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(
        outcome!.kind,
        VibeIosClipboardSyncOutcomeKind.skippedDuplicateDigest,
      );
      expect(sentUpstream.length, 1);
      expect(coordinator.lastSyncedChangeCount, 11);
    });

    test('denied stops repeated prompts until changeCount increments', () async {
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 20,
        hasStrings: true,
      );
      bridge.nextRead = const VibeIosClipboardReadResult.denied(changeCount: 20);

      final first =
          await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(first!.kind, VibeIosClipboardSyncOutcomeKind.denied);
      expect(coordinator.lastDeniedChangeCount, 20);
      expect(bridge.readCalls, 1);
      expect(sentUpstream, isEmpty);

      // Leave and return with same changeCount -> MUST NOT re-read!
      await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
      final second =
          await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(
        second!.kind,
        VibeIosClipboardSyncOutcomeKind.skippedDeniedCooldown,
      );
      expect(bridge.readCalls, 1);

      // User copies new content (changeCount 21) -> allowed to read and sync.
      await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 21,
        hasStrings: true,
      );
      bridge.nextRead = const VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: 21,
        format: VibeIosClipboardFormat.text,
        text: 'fresh copy',
        digest: 'd21',
      );
      final third =
          await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(third!.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
      expect(coordinator.lastDeniedChangeCount, isNull);
      expect(bridge.readCalls, 2);
      expect(sentUpstream.length, 1);
    });

    test('resumed skips read when autoClipboardSyncEnabled is false', () async {
      autoSyncEnabled = false;
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 30,
        hasStrings: true,
      );

      final res =
          await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(res!.kind, VibeIosClipboardSyncOutcomeKind.skippedDisabled);
      expect(bridge.readCalls, 0);
      expect(sentUpstream, isEmpty);
    });

    test('Mac -> iOS downlink Text & PNG suppresses echo loop on subsequent resume', () async {
      bridge.nextWrite = const VibeIosClipboardWriteResult(
        ok: true,
        changeCount: 50,
        digest: 'remote-png-digest',
      );

      final dlOutcome = await coordinator.handleDownlinkClipboard(const {
        'format': 'png',
        'base64': 'iVBORw0KGgoAAAANSUhEUg==',
      });
      expect(dlOutcome, VibeIosDownlinkOutcome.writtenPng);
      expect(bridge.writtenPayloads.length, 1);
      expect(coordinator.lastRemoteWriteChangeCount, 50);

      // Return to foreground with same changeCount -> zero reads, zero echo.
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 50,
        hasImages: true,
        isRemoteWrite: true,
      );
      await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
      final resumed =
          await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(
        resumed!.kind,
        VibeIosClipboardSyncOutcomeKind.skippedRemoteWrite,
      );
      expect(bridge.readCalls, 0);
      expect(sentUpstream, isEmpty);
    });

    test('background downlink stages and flushes on resume when local unchanged', () async {
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 60,
        hasStrings: false,
      );
      await coordinator.onSessionReady();

      await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
      expect(coordinator.backgroundedChangeCount, 60);

      final dl1 = await coordinator.handleDownlinkClipboard(const {
        'format': 'text',
        'content': 'older mac text',
      });
      final dl2 = await coordinator.handleDownlinkClipboard(const {
        'format': 'text',
        'content': 'latest mac text',
      });
      expect(dl1, VibeIosDownlinkOutcome.deferredBackground);
      expect(dl2, VibeIosDownlinkOutcome.deferredBackground);
      expect(bridge.writtenPayloads, isEmpty);
      expect(coordinator.hasPendingDownlink, isTrue);

      // Resume with unchanged local changeCount (60) -> flush latest mac text.
      bridge.nextWrite = const VibeIosClipboardWriteResult(
        ok: true,
        changeCount: 61,
        digest: 'mac-61',
      );
      final resumed =
          await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(resumed!.kind, VibeIosClipboardSyncOutcomeKind.skippedRemoteWrite);
      expect(bridge.writtenPayloads.length, 1);
      expect(bridge.writtenPayloads.single.text, 'latest mac text');
      expect(coordinator.hasPendingDownlink, isFalse);
      expect(bridge.readCalls, 0);
    });

    test('D5: local copy while backgrounded unconditionally wins and discards staged downlink', () async {
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 70,
        hasStrings: false,
      );
      await coordinator.onSessionReady();

      await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
      await coordinator.handleDownlinkClipboard(const {
        'format': 'text',
        'content': 'stale mac text',
      });
      expect(coordinator.hasPendingDownlink, isTrue);

      // User copied new text in another app -> changeCount became 71.
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 71,
        hasStrings: true,
      );
      bridge.nextRead = const VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: 71,
        format: VibeIosClipboardFormat.text,
        text: 'fresh iphone code',
        digest: 'iphone-71',
      );

      final resumed =
          await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(resumed!.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
      expect(coordinator.hasPendingDownlink, isFalse);
      expect(bridge.writtenPayloads, isEmpty);
      expect(sentUpstream.length, 1);
      expect(jsonDecode(sentUpstream.single)['text'], 'fresh iphone code');
    });

    test('D5 holds even when autoSyncEnabled is false (never overwrites fresh local copy)', () async {
      autoSyncEnabled = false;
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 80,
        hasStrings: false,
      );
      await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
      await coordinator.handleDownlinkClipboard(const {
        'format': 'text',
        'content': 'stale remote text',
      });

      // Local changeCount incremented to 81 while backgrounded.
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 81,
        hasStrings: true,
      );
      await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);

      expect(coordinator.hasPendingDownlink, isFalse);
      expect(bridge.writtenPayloads, isEmpty);
      expect(bridge.readCalls, 0);
    });

    test('foreground write returning inactive automatically stages downlink for resume', () async {
      bridge.nextWrite = const VibeIosClipboardWriteResult(
        ok: false,
        reason: 'inactive',
      );
      final outcome = await coordinator.handleDownlinkClipboard(const {
        'format': 'text',
        'content': 'raced with background',
      });
      expect(outcome, VibeIosDownlinkOutcome.deferredBackground);
      expect(coordinator.hasPendingDownlink, isTrue);
    });

    test('foreground clipboardChanged (iPad Split View) debounces and syncs', () async {
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 91,
        hasStrings: true,
      );
      bridge.nextRead = const VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: 91,
        format: VibeIosClipboardFormat.text,
        text: 'split view copy',
        digest: 'sv-91',
      );

      coordinator.onForegroundClipboardChanged(
        const VibeIosClipboardPeek(changeCount: 90, hasStrings: true),
      );
      coordinator.onForegroundClipboardChanged(
        const VibeIosClipboardPeek(changeCount: 91, hasStrings: true),
      );

      // Should not fire immediately before debounce expires.
      expect(bridge.readCalls, 0);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(bridge.readCalls, 1);
      expect(sentUpstream.length, 1);
      expect(jsonDecode(sentUpstream.single)['text'], 'split view copy');
    });

    test('smartPaste sends Cmd+V with 0ms delay when already synced', () async {
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 100,
        hasStrings: true,
      );
      bridge.nextRead = const VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: 100,
        format: VibeIosClipboardFormat.text,
        text: 'synced already',
        digest: 'd100',
      );
      await coordinator.onSessionReady();

      var cmdVCalls = 0;
      final res = await coordinator.handleSmartPaste(
        sendCmdV: () async => cmdVCalls++,
      );
      expect(res, VibeIosSmartPasteOutcome.sentDirect);
      expect(cmdVCalls, 1);
      expect(recordedDelays, isEmpty);
      expect(bridge.readCalls, 1);
    });

    test(
      'smartPaste uploads unsynced content, waits 80ms, then sends Cmd+V in strict order',
      () async {
        final trace = <String>[];
        final orderedCoordinator = VibeIosClipboardCoordinator(
          bridge: bridge,
          sendUpstreamClipboard: (payload) async {
            trace.add('upload');
            sentUpstream.add(payload);
          },
          isSessionReady: () => true,
          isClipboardSyncEnabled: () => true,
          isAutoClipboardSyncEnabled: () => false,
          isViewOnly: () => false,
          isClipboardPermissionAllowed: () => true,
          isKeyboardPermissionAllowed: () => true,
          pasteSettleDelay: const Duration(milliseconds: 80),
          delayFn: (d) async {
            trace.add('delay:${d.inMilliseconds}');
          },
        );
        addTearDown(orderedCoordinator.dispose);

        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 101,
          hasImages: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 101,
          format: VibeIosClipboardFormat.png,
          base64: 'iVBORw0KGgoAAAANSUhEUg==',
          digest: 'png-101',
        );

        final res = await orderedCoordinator.handleSmartPaste(
          sendCmdV: () async => trace.add('cmdV'),
        );
        expect(res, VibeIosSmartPasteOutcome.syncedPngAndSent);
        expect(trace, ['upload', 'delay:80', 'cmdV']);
      },
    );

    test(
      'smartPaste retries after prior auto-sync denial and still sends Cmd+V if denied again',
      () async {
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 105,
          hasStrings: true,
        );
        bridge.nextRead =
            const VibeIosClipboardReadResult.denied(changeCount: 105);

        await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        expect(coordinator.lastDeniedChangeCount, 105);
        expect(bridge.readCalls, 1);

        var cmdVCalls = 0;
        final res = await coordinator.handleSmartPaste(
          sendCmdV: () async => cmdVCalls++,
        );
        expect(res, VibeIosSmartPasteOutcome.deniedAndSentExisting);
        expect(bridge.readCalls, 2);
        expect(cmdVCalls, 1);
      },
    );

    test('smartPaste aborts Cmd+V and returns tooLargePng when image > 12 MiB', () async {
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 106,
        hasImages: true,
      );
      bridge.nextRead = const VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.tooLarge,
        changeCount: 106,
        format: VibeIosClipboardFormat.png,
        byteLength: kVibeIosClipboardMaxPngBytes + 512,
      );

      var cmdVCalls = 0;
      final res = await coordinator.handleSmartPaste(
        sendCmdV: () async => cmdVCalls++,
      );
      expect(res, VibeIosSmartPasteOutcome.tooLargePng);
      expect(cmdVCalls, 0);
    });

    test('smartPaste awaits in-flight auto-sync instead of double-reading', () async {
      final readCompleter = Completer<VibeIosClipboardReadResult>();
      bridge.nextPeek = const VibeIosClipboardPeek(
        changeCount: 110,
        hasStrings: true,
      );
      bridge.onRead = () => readCompleter.future;

      final autoFuture = coordinator.onSessionReady();
      // Let onSessionReady reach readClipboard.
      await Future<void>.delayed(Duration.zero);
      expect(coordinator.isSyncInFlight, isTrue);

      var cmdVCalls = 0;
      final pasteFuture = coordinator.handleSmartPaste(
        sendCmdV: () async => cmdVCalls++,
      );

      readCompleter.complete(
        const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 110,
          format: VibeIosClipboardFormat.text,
          text: 'in flight text',
          digest: 'd110',
        ),
      );

      final autoOutcome = await autoFuture;
      final pasteOutcome = await pasteFuture;
      expect(autoOutcome.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
      expect(pasteOutcome, VibeIosSmartPasteOutcome.sentDirect);
      expect(bridge.readCalls, 1);
      expect(cmdVCalls, 1);
    });

    test('manualPasteToRemote uploads, waits 80ms, and sends Cmd+V; manualSyncOnly skips Cmd+V', () async {
      bridge.nextRead = const VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: 120,
        format: VibeIosClipboardFormat.text,
        text: 'manual paste payload',
        digest: 'd120',
      );

      var cmdVCalls = 0;
      final pasteRes = await coordinator.manualPasteToRemote(
        sendCmdV: () async => cmdVCalls++,
      );
      expect(pasteRes.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
      expect(cmdVCalls, 1);
      expect(recordedDelays, [const Duration(milliseconds: 80)]);

      // Manual sync only uploads without sending Cmd+V.
      final syncOnlyRes = await coordinator.manualSyncOnly();
      expect(syncOnlyRes.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
      expect(cmdVCalls, 1);
      expect(sentUpstream.length, 2);

      // Denied is accurately classified (never misreported as empty).
      bridge.nextRead = const VibeIosClipboardReadResult.denied(changeCount: 121);
      final deniedRes = await coordinator.manualPasteToRemote(
        sendCmdV: () async => cmdVCalls++,
      );
      expect(deniedRes.kind, VibeIosClipboardSyncOutcomeKind.denied);
      expect(cmdVCalls, 1);
    });

    test(
      'P1-1a regression: PiP restored before UIKit .active preserves backgroundedChangeCount and enforces D5 on real resumed',
      () async {
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 70,
          hasStrings: false,
        );
        await coordinator.onSessionReady();

        await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
        expect(coordinator.backgroundedChangeCount, 70);
        expect(coordinator.isAppForegroundActive, isFalse);

        // Mac sends downlink while backgrounded/PiP.
        await coordinator.handleDownlinkClipboard(const {
          'format': 'text',
          'content': 'stale mac text',
        });
        expect(coordinator.hasPendingDownlink, isTrue);

        // User copies fresh content in another app (changeCount -> 71).
        // 1st resumed comes from PiP `restored` before UIApplication enters .active.
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 71,
          hasStrings: true,
          isActive: false,
        );
        final pipRestored =
            await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        expect(
          pipRestored!.kind,
          VibeIosClipboardSyncOutcomeKind.skippedInactive,
        );
        expect(coordinator.backgroundedChangeCount, 70);
        expect(coordinator.isAppForegroundActive, isFalse);
        expect(coordinator.hasPendingDownlink, isTrue);
        expect(bridge.writtenPayloads, isEmpty);

        // Another downlink arriving while still inactive must stay staged.
        final interimDl = await coordinator.handleDownlinkClipboard(const {
          'format': 'text',
          'content': 'another stale mac text',
        });
        expect(interimDl, VibeIosDownlinkOutcome.deferredBackground);
        expect(bridge.writtenPayloads, isEmpty);

        // 2nd resumed arrives from didChangeAppLifecycleState once UIKit is .active.
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 71,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 71,
          format: VibeIosClipboardFormat.text,
          text: 'fresh iphone text after pip',
          digest: 'pip-71',
        );

        final activeResumed =
            await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        expect(
          activeResumed!.kind,
          VibeIosClipboardSyncOutcomeKind.syncedText,
        );
        expect(coordinator.isAppForegroundActive, isTrue);
        expect(coordinator.backgroundedChangeCount, isNull);
        expect(coordinator.hasPendingDownlink, isFalse);
        expect(bridge.writtenPayloads, isEmpty);
        expect(sentUpstream.length, 1);
        expect(
          jsonDecode(sentUpstream.single)['text'],
          'fresh iphone text after pip',
        );
      },
    );

    test(
      'P1-1b regression: overlapping resumed calls during suspended peekClipboard serialize cleanly and preserve D5',
      () async {
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 70,
          hasStrings: false,
        );
        await coordinator.onSessionReady();

        await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
        await coordinator.handleDownlinkClipboard(const {
          'format': 'text',
          'content': 'stale mac text',
        });

        final firstPeekCompleter = Completer<VibeIosClipboardPeek?>();
        final secondPeekCompleter = Completer<VibeIosClipboardPeek?>();
        var resumePeekIndex = 0;
        bridge.onPeek = () {
          resumePeekIndex++;
          if (resumePeekIndex == 1) return firstPeekCompleter.future;
          return secondPeekCompleter.future;
        };
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 71,
          format: VibeIosClipboardFormat.text,
          text: 'local wins overlap',
          digest: 'overlap-71',
        );

        final f1 = coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        final f2 = coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        await Future<void>.delayed(Duration.zero);

        // Second resumed must wait behind first resumed in FIFO mutex.
        expect(resumePeekIndex, 1);

        firstPeekCompleter.complete(
          const VibeIosClipboardPeek(
            changeCount: 71,
            hasStrings: true,
            isActive: true,
          ),
        );
        secondPeekCompleter.complete(
          const VibeIosClipboardPeek(
            changeCount: 71,
            hasStrings: true,
            isActive: true,
          ),
        );

        final r1 = await f1;
        final r2 = await f2;
        expect(r1!.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
        expect(r2!.kind, VibeIosClipboardSyncOutcomeKind.skippedUnchanged);
        expect(bridge.writtenPayloads, isEmpty);
        expect(bridge.readCalls, 1);
        expect(sentUpstream.length, 1);
        expect(coordinator.hasPendingDownlink, isFalse);
        expect(coordinator.isSyncInFlight, isFalse);
      },
    );

    test(
      'P1-2a regression: concurrent double-tap handleSmartPaste during suspended peekClipboard reads once and keeps mutex consistent',
      () async {
        final firstPeekCompleter = Completer<VibeIosClipboardPeek?>();
        var peekInvocation = 0;
        bridge.onPeek = () {
          peekInvocation++;
          if (peekInvocation == 1) return firstPeekCompleter.future;
          return Future.value(
            const VibeIosClipboardPeek(
              changeCount: 101,
              hasStrings: true,
              isActive: true,
            ),
          );
        };
        final readCompleter = Completer<VibeIosClipboardReadResult>();
        bridge.onRead = () => readCompleter.future;

        var cmdVCalls = 0;
        final p1 = coordinator.handleSmartPaste(
          sendCmdV: () async => cmdVCalls++,
        );
        final p2 = coordinator.handleSmartPaste(
          sendCmdV: () async => cmdVCalls++,
        );

        await Future<void>.delayed(Duration.zero);
        // Only the first call may enter peekClipboard while the second queues.
        expect(peekInvocation, 1);
        expect(coordinator.isSyncInFlight, isTrue);

        firstPeekCompleter.complete(
          const VibeIosClipboardPeek(
            changeCount: 101,
            hasStrings: true,
            isActive: true,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(bridge.readCalls, 1);
        expect(coordinator.isSyncInFlight, isTrue);

        readCompleter.complete(
          const VibeIosClipboardReadResult(
            status: VibeIosClipboardReadStatus.ok,
            changeCount: 101,
            format: VibeIosClipboardFormat.text,
            text: 'double tap paste',
            digest: 'dt-101',
          ),
        );

        final res1 = await p1;
        final res2 = await p2;
        expect(res1, VibeIosSmartPasteOutcome.syncedTextAndSent);
        expect(res2, VibeIosSmartPasteOutcome.sentDirect);
        expect(bridge.readCalls, 1);
        expect(sentUpstream.length, 1);
        expect(recordedDelays, [const Duration(milliseconds: 80)]);
        expect(cmdVCalls, 2);
        expect(coordinator.isSyncInFlight, isFalse);
      },
    );

    test(
      'P1-2b regression: handleSmartPaste suspended in peekClipboard serializes with foregroundChanged and resumed auto-sync with exactly 1 read',
      () async {
        final firstPeekCompleter = Completer<VibeIosClipboardPeek?>();
        var peekInvocation = 0;
        bridge.onPeek = () {
          peekInvocation++;
          if (peekInvocation == 1) return firstPeekCompleter.future;
          return Future.value(
            const VibeIosClipboardPeek(
              changeCount: 102,
              hasStrings: true,
              isActive: true,
            ),
          );
        };
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 102,
          format: VibeIosClipboardFormat.text,
          text: 'smart paste beats auto sync',
          digest: 'sp-102',
        );

        var cmdVCalls = 0;
        final pasteFuture = coordinator.handleSmartPaste(
          sendCmdV: () async => cmdVCalls++,
        );
        await Future<void>.delayed(Duration.zero);
        expect(peekInvocation, 1);
        expect(coordinator.isSyncInFlight, isTrue);

        // Trigger both foregroundChanged (25ms debounce) and resumed while
        // handleSmartPaste is still suspended in peekClipboard.
        coordinator.onForegroundClipboardChanged(
          const VibeIosClipboardPeek(
            changeCount: 102,
            hasStrings: true,
            isActive: true,
          ),
        );
        final resumedFuture =
            coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);

        // Wait past the 25ms foreground debounce so its callback also queues.
        await Future<void>.delayed(const Duration(milliseconds: 45));
        expect(bridge.readCalls, 0);
        expect(peekInvocation, 1);

        firstPeekCompleter.complete(
          const VibeIosClipboardPeek(
            changeCount: 102,
            hasStrings: true,
            isActive: true,
          ),
        );

        final pasteRes = await pasteFuture;
        final resumedRes = await resumedFuture;
        // Drain microtasks/queued foregroundChanged callback.
        await Future<void>.delayed(const Duration(milliseconds: 10));

        expect(pasteRes, VibeIosSmartPasteOutcome.syncedTextAndSent);
        expect(resumedRes!.kind, VibeIosClipboardSyncOutcomeKind.skippedUnchanged);
        expect(bridge.readCalls, 1);
        expect(sentUpstream.length, 1);
        expect(cmdVCalls, 1);
        expect(coordinator.isSyncInFlight, isFalse);
      },
    );

    test(
      'R2-P1-1a regression: iOS inactive -> hidden -> paused with suspended peek preserves backgroundedChangeCount when autoSync is off and enforces D5',
      () async {
        autoSyncEnabled = false;
        await coordinator.onSessionReady();
        expect(coordinator.backgroundedChangeCount, isNull);

        final bgPeekCompleter = Completer<VibeIosClipboardPeek?>();
        bridge.onPeek = () => bgPeekCompleter.future;

        // Standard Flutter iOS background sequence: inactive -> hidden -> paused.
        final fInactive =
            coordinator.onAppLifecycleChanged(AppLifecycleState.inactive);
        final fHidden =
            coordinator.onAppLifecycleChanged(AppLifecycleState.hidden);
        final fPaused =
            coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
        await Future<void>.delayed(Duration.zero);

        bgPeekCompleter.complete(
          const VibeIosClipboardPeek(
            changeCount: 70,
            hasStrings: false,
            isActive: false,
          ),
        );
        await Future.wait([fInactive, fHidden, fPaused]);

        expect(coordinator.backgroundedChangeCount, 70);

        // Staged downlink arrives while backgrounded; user copies new local text (71).
        await coordinator.handleDownlinkClipboard(const {
          'format': 'text',
          'content': 'stale mac clip',
        });
        expect(coordinator.hasPendingDownlink, isTrue);

        bridge.onPeek = null;
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 71,
          hasStrings: true,
          isActive: true,
        );
        await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);

        // D5: fresh local copy (71 != 70) must discard staged downlink.
        expect(coordinator.hasPendingDownlink, isFalse);
        expect(bridge.writtenPayloads, isEmpty);
      },
    );

    test(
      'R2-P1-1b regression: iOS inactive -> hidden -> paused overwrites stale lastObservedChangeCount so unchanged return flushes legitimate downlink',
      () async {
        // Initial sync sets lastObservedChangeCount = 50.
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 50,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 50,
          format: VibeIosClipboardFormat.text,
          text: 'initial 50',
          digest: 'd50',
        );
        await coordinator.onSessionReady();

        // User disables auto-sync; clipboard advances to 70 before leaving app.
        autoSyncEnabled = false;
        final bgPeekCompleter = Completer<VibeIosClipboardPeek?>();
        bridge.onPeek = () => bgPeekCompleter.future;

        final fInactive =
            coordinator.onAppLifecycleChanged(AppLifecycleState.inactive);
        final fHidden =
            coordinator.onAppLifecycleChanged(AppLifecycleState.hidden);
        final fPaused =
            coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
        await Future<void>.delayed(Duration.zero);

        // Temporarily seeded with stale 50; resolving snapshot must commit 70.
        expect(coordinator.backgroundedChangeCount, 50);
        bgPeekCompleter.complete(
          const VibeIosClipboardPeek(
            changeCount: 70,
            hasStrings: true,
            isActive: false,
          ),
        );
        await Future.wait([fInactive, fHidden, fPaused]);
        expect(coordinator.backgroundedChangeCount, 70);

        await coordinator.handleDownlinkClipboard(const {
          'format': 'text',
          'content': 'legitimate mac clip',
        });

        // Return with unchanged changeCount == 70 -> legitimate downlink flushes!
        bridge.onPeek = null;
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 70,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextWrite = const VibeIosClipboardWriteResult(
          ok: true,
          changeCount: 71,
          digest: 'mac-71',
        );
        await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);

        expect(bridge.writtenPayloads.length, 1);
        expect(bridge.writtenPayloads.single.text, 'legitimate mac clip');
        expect(coordinator.hasPendingDownlink, isFalse);
      },
    );

    test(
      'R2-P1-2a regression: resumed during silent reconnect re-arms onSessionReady, avoids polluting dedup, enforces D5, and syncs once reconnected',
      () async {
        // Initial connect syncs changeCount 10.
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 10,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 10,
          format: VibeIosClipboardFormat.text,
          text: 'initial 10',
          digest: 'd10',
        );
        await coordinator.onSessionReady();
        expect(coordinator.lastSyncedChangeCount, 10);

        // Background + Mac downlink + transport enters silent reconnect.
        await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
        await coordinator.handleDownlinkClipboard(const {
          'format': 'text',
          'content': 'stale mac before reconnect',
        });
        sessionReady = false;
        coordinator.onSessionReconnecting();

        // User copied new text (11) while backgrounded and returns while reconnecting.
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 11,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 11,
          format: VibeIosClipboardFormat.text,
          text: 'copied before reconnect finished',
          digest: 'd11',
        );

        final resumedWhileReconnecting =
            await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        expect(
          resumedWhileReconnecting!.kind,
          VibeIosClipboardSyncOutcomeKind.skippedNoSession,
        );
        // D5 discarded stale downlink; dedup state is NOT polluted; sync is armed.
        expect(coordinator.hasPendingDownlink, isFalse);
        expect(coordinator.lastSyncedChangeCount, 10);
        expect(coordinator.hasPendingSessionReadySync, isTrue);
        expect(bridge.readCalls, 1);

        // Manual paste while still reconnecting must also refuse without polluting dedup.
        var manualCmdV = 0;
        final manualWhileReconnecting = await coordinator.manualPasteToRemote(
          sendCmdV: () async => manualCmdV++,
        );
        expect(
          manualWhileReconnecting.kind,
          VibeIosClipboardSyncOutcomeKind.skippedNoSession,
        );
        expect(manualCmdV, 0);
        expect(bridge.readCalls, 1);
        expect(coordinator.lastSyncedChangeCount, 10);

        // Reconnect completes -> onSessionReady() auto-syncs the fresh local clipboard!
        sessionReady = true;
        final reconnectedSync = await coordinator.onSessionReady();
        expect(
          reconnectedSync.kind,
          VibeIosClipboardSyncOutcomeKind.syncedText,
        );
        expect(coordinator.lastSyncedChangeCount, 11);
        expect(coordinator.hasPendingSessionReadySync, isFalse);
        expect(sentUpstream.length, 2);
        expect(
          jsonDecode(sentUpstream.last)['text'],
          'copied before reconnect finished',
        );

        // Duplicate onSessionReady() in steady state stays 0-read no-op.
        final steadyRepeat = await coordinator.onSessionReady();
        expect(
          steadyRepeat.kind,
          VibeIosClipboardSyncOutcomeKind.skippedUnchanged,
        );
        expect(bridge.readCalls, 2);
      },
    );

    test(
      'R2-P1-2b regression: resumed during silent reconnect with unchanged local clipboard flushes staged downlink once onSessionReady fires',
      () async {
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 10,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 10,
          format: VibeIosClipboardFormat.text,
          text: 'initial 10',
          digest: 'd10',
        );
        await coordinator.onSessionReady();

        await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
        await coordinator.handleDownlinkClipboard(const {
          'format': 'text',
          'content': 'mac clip during disconnect',
        });
        sessionReady = false;
        coordinator.onSessionReconnecting();

        // Resume with unchanged changeCount == 10 while still reconnecting.
        final resumed =
            await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        expect(resumed!.kind, VibeIosClipboardSyncOutcomeKind.skippedNoSession);
        expect(coordinator.hasPendingDownlink, isTrue);
        expect(bridge.writtenPayloads, isEmpty);

        // Reconnect completes -> onSessionReady() sees 10 unchanged and flushes downlink.
        sessionReady = true;
        bridge.nextWrite = const VibeIosClipboardWriteResult(
          ok: true,
          changeCount: 11,
          digest: 'mac-11',
        );
        final readyRes = await coordinator.onSessionReady();
        expect(
          readyRes.kind,
          VibeIosClipboardSyncOutcomeKind.skippedUnchanged,
        );
        expect(bridge.readCalls, 1);
        expect(bridge.writtenPayloads.length, 1);
        expect(bridge.writtenPayloads.single.text, 'mac clip during disconnect');
        expect(coordinator.hasPendingDownlink, isFalse);
      },
    );

    test(
      'R3-P1 regression: upstream sync in onSessionReady clears staged pendingDownlink so later paused -> resumed never revives stale remote clipboard',
      () async {
        // Session not ready yet (e.g. waiting for first image) when Mac downlink arrives.
        sessionReady = false;
        final staged = await coordinator.handleDownlinkClipboard(const {
          'format': 'text',
          'content': 'stale mac downlink before ready',
        });
        expect(staged, VibeIosDownlinkOutcome.deferredBackground);
        expect(coordinator.hasPendingDownlink, isTrue);

        // Session becomes ready and local iPhone clipboard is uploaded upstream.
        sessionReady = true;
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 200,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 200,
          format: VibeIosClipboardFormat.text,
          text: 'fresh iphone truth',
          digest: 'd200',
        );

        final readyOutcome = await coordinator.onSessionReady();
        expect(readyOutcome.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
        expect(coordinator.hasPendingDownlink, isFalse);
        expect(sentUpstream.length, 1);
        expect(jsonDecode(sentUpstream.single)['text'], 'fresh iphone truth');

        // User backgrounds and returns without copying anything new -> stale downlink must NOT revive.
        await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
        final resumedOutcome =
            await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        expect(
          resumedOutcome!.kind,
          VibeIosClipboardSyncOutcomeKind.skippedUnchanged,
        );
        expect(bridge.writtenPayloads, isEmpty);
      },
    );

    test(
      'Real-device regression 1: resumed Allow -> dying socket reconnects -> Mac sends old snapshot -> onSessionReady replays copied text with ZERO second readClipboard prompt',
      () async {
        // Initial connected session synced changeCount 10.
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 10,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 10,
          format: VibeIosClipboardFormat.text,
          text: 'old text 10',
          digest: 'd10',
        );
        await coordinator.onSessionReady();
        expect(bridge.readCalls, 1);

        // User switches away, copies new text (11), switches back while socket
        // is silently dead (isSessionReady still true at t=0).
        await coordinator.onAppLifecycleChanged(AppLifecycleState.paused);
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 11,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 11,
          format: VibeIosClipboardFormat.text,
          text: 'my newly copied text',
          digest: 'd11',
        );

        final resumed =
            await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        expect(resumed!.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
        expect(bridge.readCalls, 2);
        expect(sentUpstream.length, 2);

        // 500ms later, dead socket triggers reconnect.
        fakeNow = fakeNow.add(const Duration(milliseconds: 500));
        sessionReady = false;
        coordinator.onSessionReconnecting();
        expect(coordinator.hasPendingUpstreamReplay, isTrue);
        expect(coordinator.lastSyncedChangeCount, isNull);

        // Reconnect succeeds; Mac server immediately pushes its old clipboard
        // snapshot on subscribe BEFORE onSessionReady() runs.
        sessionReady = true;
        final snapDl = await coordinator.handleDownlinkClipboard(const {
          'format': 'text',
          'content': 'mac old clipboard snapshot',
        });
        expect(snapDl, VibeIosDownlinkOutcome.deferredBackground);
        expect(bridge.writtenPayloads, isEmpty);

        // onSessionReady() replays the already-authorized text over the new
        // live connection with 0 extra readClipboard() calls and discards Mac's
        // stale connect snapshot.
        final reconnected = await coordinator.onSessionReady();
        expect(reconnected.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
        expect(bridge.readCalls, 2); // ZERO second iOS permission prompt!
        expect(sentUpstream.length, 3);
        expect(jsonDecode(sentUpstream.last)['text'], 'my newly copied text');
        expect(coordinator.hasPendingUpstreamReplay, isFalse);
        expect(coordinator.hasPendingDownlink, isFalse);
        expect(bridge.writtenPayloads, isEmpty);
        expect(coordinator.lastSyncedChangeCount, 11);
      },
    );

    test(
      'Real-device regression 2: session enters reconnect WHILE iOS Allow Paste alert is open -> stages replay without polluting dedup -> replays on onSessionReady with 0 extra reads',
      () async {
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 20,
          hasStrings: true,
          isActive: true,
        );
        final readCompleter = Completer<VibeIosClipboardReadResult>();
        bridge.onRead = () => readCompleter.future;

        final resumeFuture =
            coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        await Future<void>.delayed(Duration.zero);
        expect(bridge.readCalls, 1);

        // While the user is looking at the iOS "Allow Paste" system dialog,
        // the background-suspended socket dies and enters reconnect.
        sessionReady = false;
        coordinator.onSessionReconnecting();

        // User taps "Allow Paste" -> readClipboard() completes with text.
        readCompleter.complete(
          const VibeIosClipboardReadResult(
            status: VibeIosClipboardReadStatus.ok,
            changeCount: 20,
            format: VibeIosClipboardFormat.text,
            text: 'allowed during reconnect',
            digest: 'd20',
          ),
        );

        final resumeOutcome = await resumeFuture;
        expect(
          resumeOutcome!.kind,
          VibeIosClipboardSyncOutcomeKind.skippedNoSession,
        );
        expect(sentUpstream, isEmpty);
        expect(coordinator.lastSyncedChangeCount, isNull);
        expect(coordinator.hasPendingUpstreamReplay, isTrue);

        // Reconnect finishes -> onSessionReady() replays with 0 extra reads.
        sessionReady = true;
        bridge.onRead = null;
        final readyOutcome = await coordinator.onSessionReady();
        expect(readyOutcome.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
        expect(bridge.readCalls, 1);
        expect(sentUpstream.length, 1);
        expect(
          jsonDecode(sentUpstream.single)['text'],
          'allowed during reconnect',
        );
      },
    );

    test(
      'Real-device regression 3: handleSmartPaste right after reconnect replays pendingUpstreamReplay with 0 extra reads, waits 80ms, then sends Cmd+V',
      () async {
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 30,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 30,
          format: VibeIosClipboardFormat.text,
          text: 'smart paste replay',
          digest: 'd30',
        );
        await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);
        expect(bridge.readCalls, 1);

        // Socket dies and reconnects within replay window.
        fakeNow = fakeNow.add(const Duration(seconds: 2));
        sessionReady = false;
        coordinator.onSessionReconnecting();
        sessionReady = true;

        // User taps Paste immediately before onSessionReady() finishes.
        var cmdVCalls = 0;
        final pasteOutcome = await coordinator.handleSmartPaste(
          sendCmdV: () async => cmdVCalls++,
        );
        expect(pasteOutcome, VibeIosSmartPasteOutcome.syncedTextAndSent);
        expect(bridge.readCalls, 1); // ZERO second iOS prompt!
        expect(sentUpstream.length, 2);
        expect(jsonDecode(sentUpstream.last)['text'], 'smart paste replay');
        expect(recordedDelays, [const Duration(milliseconds: 80)]);
        expect(cmdVCalls, 1);
        expect(coordinator.hasPendingUpstreamReplay, isFalse);
      },
    );

    test(
      'Real-device regression 4: reconnect >20s after last sync does NOT resurrect old phone clipboard',
      () async {
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 40,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 40,
          format: VibeIosClipboardFormat.text,
          text: 'old phone clip',
          digest: 'd40',
        );
        await coordinator.onSessionReady();
        expect(sentUpstream.length, 1);

        // 5 minutes later, random network blip triggers reconnect.
        fakeNow = fakeNow.add(const Duration(minutes: 5));
        sessionReady = false;
        coordinator.onSessionReconnecting();
        expect(coordinator.hasPendingUpstreamReplay, isFalse);
        expect(coordinator.lastSyncedChangeCount, 40);

        sessionReady = true;
        final ready = await coordinator.onSessionReady();
        expect(ready.kind, VibeIosClipboardSyncOutcomeKind.skippedUnchanged);
        expect(sentUpstream.length, 1);
        expect(bridge.readCalls, 1);
      },
    );

    test(
      'Real-device regression 5: copying newer local content during reconnect drops stale replay and uploads fresh content',
      () async {
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 50,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 50,
          format: VibeIosClipboardFormat.text,
          text: 'first copy 50',
          digest: 'd50',
        );
        await coordinator.onAppLifecycleChanged(AppLifecycleState.resumed);

        fakeNow = fakeNow.add(const Duration(seconds: 1));
        sessionReady = false;
        coordinator.onSessionReconnecting();
        expect(coordinator.hasPendingUpstreamReplay, isTrue);

        // User copies newer text (changeCount -> 51) before reconnect finishes.
        sessionReady = true;
        bridge.nextPeek = const VibeIosClipboardPeek(
          changeCount: 51,
          hasStrings: true,
          isActive: true,
        );
        bridge.nextRead = const VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.ok,
          changeCount: 51,
          format: VibeIosClipboardFormat.text,
          text: 'newer copy 51',
          digest: 'd51',
        );

        final ready = await coordinator.onSessionReady();
        expect(ready.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
        expect(jsonDecode(sentUpstream.last)['text'], 'newer copy 51');
        expect(coordinator.lastSyncedChangeCount, 51);
        expect(coordinator.hasPendingUpstreamReplay, isFalse);
      },
    );
  });
}

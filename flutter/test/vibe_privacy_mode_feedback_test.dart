import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common.dart'
    show DialogBuilder, OverlayDialogManager, SessionID;
import 'package:flutter_hbb/common/shared_state.dart' show PrivacyModeState;
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart'
    show VibeToastTone;
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart'
    show ConnType, FFI, FfiModel, resolveVibePrivacyModeNotice;
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _RecordedToast {
  const _RecordedToast(this.text, this.tone, this.duration);

  final String text;
  final VibeToastTone tone;
  final Duration duration;
}

class _StubInputModel extends Fake implements InputModel {
  int relativeMouseResetCount = 0;

  @override
  bool setRelativeMouseMode(bool enable) {
    if (!enable) {
      relativeMouseResetCount++;
    }
    return enable;
  }
}

class _RecordingOverlayDialogManager extends OverlayDialogManager {
  int showCalls = 0;
  int showLoadingCalls = 0;

  @override
  Future<T?> show<T>(
    DialogBuilder builder, {
    String? tag,
    bool clickMaskDismiss = false,
    bool backDismiss = true,
    bool useAnimation = true,
    bool forceGlobal = false,
  }) async {
    showCalls++;
    return null;
  }

  @override
  String showLoading(
    String text, {
    VoidCallback? onCancel,
    bool showCancel = true,
    bool clickMaskDismiss = false,
    String? tag,
    Uint8List? coverBytes,
    ValueListenable<Uint8List?>? coverBytesListenable,
  }) {
    showLoadingCalls++;
    return tag ?? 'loading';
  }
}

class _FakePrivacyFFI implements FFI {
  _FakePrivacyFFI({this.id = 'privacy-test-peer'});

  @override
  String id;

  @override
  final SessionID sessionId = const Uuid().v4obj();

  @override
  ConnType connType = ConnType.defaultConn;

  @override
  bool closed = false;

  @override
  bool initialForceRelay = false;

  final _RecordingOverlayDialogManager recordingDialogManager =
      _RecordingOverlayDialogManager();

  @override
  OverlayDialogManager get dialogManager => recordingDialogManager;

  final _StubInputModel stubInputModel = _StubInputModel();

  @override
  InputModel get inputModel => stubInputModel;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const peerId = 'privacy-test-peer';
  late _FakePrivacyFFI ffi;
  late FfiModel model;
  late DateTime now;
  late List<_RecordedToast> toasts;

  setUp(() {
    VibeL10n.setTestLocale(VibeLocale.zhCn);
    PrivacyModeState.init(peerId);
    ffi = _FakePrivacyFFI(id: peerId);
    model = ffi.ffiModel;
    now = DateTime(2026, 12, 30, 12, 0, 0);
    toasts = [];
    model.privacyClock = () => now;
    model.privacyToastHandler = (
      String text, {
      required VibeToastTone tone,
      required Duration duration,
    }) {
      toasts.add(_RecordedToast(text, tone, duration));
    };
  });

  tearDown(() {
    model.dispose();
    PrivacyModeState.delete(peerId);
    VibeL10n.setTestLocale(null);
  });

  group('PM1.2 · Privacy mode state sync & non-blocking VibeGlass feedback', () {
    test(
        'automatic connect & reconnect sync updates PrivacyModeState silently with zero toast or modal',
        () {
      expect(PrivacyModeState.find(peerId).value, isEmpty);

      model.applyPrivacyModeSync(
        peerId,
        isOn: true,
        implKey: 'privacy_mode_impl_macos',
      );
      expect(PrivacyModeState.find(peerId).value, 'privacy_mode_impl_macos');
      expect(toasts, isEmpty);
      expect(ffi.recordingDialogManager.showCalls, 0);

      // Empty implKey falls back cleanly so shield state never drops to off.
      model.applyPrivacyModeSync(peerId, isOn: true, implKey: '');
      expect(PrivacyModeState.find(peerId).value, 'privacy_mode_impl_mag');
      expect(toasts, isEmpty);

      // Passive sync off without manual intent also stays silent.
      model.applyPrivacyModeSync(peerId, isOn: false);
      expect(PrivacyModeState.find(peerId).value, isEmpty);
      expect(toasts, isEmpty);
      expect(ffi.recordingDialogManager.showCalls, 0);
    });

    test(
        'manual toggle ON/OFF consumes short-lived intent and shows 2s VibeGlass toast in zh & en',
        () {
      // zh: manual ON
      model.recordManualPrivacyToggleIntent(true);
      now = now.add(const Duration(milliseconds: 300));
      model.applyPrivacyModeSync(
        peerId,
        isOn: true,
        implKey: 'privacy_mode_impl_macos',
      );
      expect(PrivacyModeState.find(peerId).value, 'privacy_mode_impl_macos');
      expect(toasts.length, 1);
      expect(toasts.single.text, VibeL10n.zhCn.privacyToastEnabled);
      expect(toasts.single.tone, VibeToastTone.success);
      expect(toasts.single.duration, const Duration(seconds: 2));
      expect(ffi.recordingDialogManager.showCalls, 0);

      // Duplicate sync after intent was already consumed stays silent.
      model.applyPrivacyModeSync(
        peerId,
        isOn: true,
        implKey: 'privacy_mode_impl_macos',
      );
      expect(toasts.length, 1);

      // en: manual OFF
      VibeL10n.setTestLocale(VibeLocale.en);
      toasts.clear();
      model.recordManualPrivacyToggleIntent(false);
      now = now.add(const Duration(seconds: 1));
      model.applyPrivacyModeSync(peerId, isOn: false);
      expect(PrivacyModeState.find(peerId).value, isEmpty);
      expect(toasts.length, 1);
      expect(toasts.single.text, VibeL10n.en.privacyToastDisabled);
      expect(toasts.single.tone, VibeToastTone.neutral);
      expect(toasts.single.duration, const Duration(seconds: 2));
    });

    test(
        'expired manual intent (> 5s TTL) or mismatched state does not emit false toast',
        () {
      // Expired intent
      model.recordManualPrivacyToggleIntent(true);
      now = now.add(const Duration(seconds: 6));
      model.applyPrivacyModeSync(
        peerId,
        isOn: true,
        implKey: 'privacy_mode_impl_macos',
      );
      expect(PrivacyModeState.find(peerId).value, 'privacy_mode_impl_macos');
      expect(toasts, isEmpty);

      // Mismatched sync (manual ON intent followed by server syncing OFF on failure)
      model.recordManualPrivacyToggleIntent(true);
      now = now.add(const Duration(milliseconds: 500));
      model.applyPrivacyModeSync(peerId, isOn: false);
      expect(PrivacyModeState.find(peerId).value, isEmpty);
      expect(toasts, isEmpty);
    });

    test(
        'reconnect / clear / disconnect clears manual intent so post-handover sync stays silent',
        () {
      model.recordManualPrivacyToggleIntent(true);
      model.scheduleVibeTransientReconnect(
        ffi.sessionId,
        ffi.dialogManager,
        delaySeconds: 10,
        reasonText: 'Reset by the peer',
        preferRelay: false,
      );
      model.resetReconnectOnConnected();

      // Post-reconnect atomic handover sends PrvOnSucceeded -> silent sync.
      model.applyPrivacyModeSync(
        peerId,
        isOn: true,
        implKey: 'privacy_mode_impl_macos',
      );
      expect(PrivacyModeState.find(peerId).value, 'privacy_mode_impl_macos');
      expect(toasts, isEmpty);

      // clear() also clears pending manual intent.
      model.recordManualPrivacyToggleIntent(false);
      model.clear();
      model.applyPrivacyModeSync(peerId, isOn: false);
      expect(toasts, isEmpty);
    });

    test(
        'handleMsgBox(title: Privacy mode) silently ignores legacy Enter/Exit messages',
        () {
      for (final legacyText in ['Enter privacy mode', 'Exit privacy mode']) {
        model.handleMsgBox(
          {
            'type': 'custom-nocancel',
            'title': 'Privacy mode',
            'text': legacyText,
            'link': '',
          },
          ffi.sessionId,
          peerId,
        );
      }
      expect(toasts, isEmpty);
      expect(ffi.recordingDialogManager.showCalls, 0);
    });

    test(
        'handleMsgBox(title: Privacy mode) routes real errors & peer exit to immediate non-blocking toast and clears manual intent',
        () {
      final cases = <(String, String, VibeToastTone)>[
        (
          'Peer exit',
          VibeL10n.zhCn.privacyToastPeerExited,
          VibeToastTone.warning,
        ),
        (
          'Turned off',
          VibeL10n.zhCn.privacyToastTurnedOff,
          VibeToastTone.warning,
        ),
        ('Peer denied', VibeL10n.zhCn.privacyToastDenied, VibeToastTone.error),
        (
          'Unsupported',
          VibeL10n.zhCn.privacyToastUnsupported,
          VibeToastTone.error,
        ),
        ('Failed', VibeL10n.zhCn.privacyToastEnableFailed, VibeToastTone.error),
        (
          'Failed to turn off',
          VibeL10n.zhCn.privacyToastDisableFailed,
          VibeToastTone.error,
        ),
      ];

      for (final (rawText, expectedMsg, expectedTone) in cases) {
        toasts.clear();
        model.recordManualPrivacyToggleIntent(true);
        model.handleMsgBox(
          {
            'type': 'custom-error',
            'title': 'Privacy mode',
            'text': rawText,
            'link': '',
          },
          ffi.sessionId,
          peerId,
        );

        // Immediate non-blocking toast — zero 3000ms delay, zero modal dialog.
        expect(toasts.length, 1, reason: 'rawText=$rawText');
        expect(toasts.single.text, expectedMsg, reason: 'rawText=$rawText');
        expect(toasts.single.tone, expectedTone, reason: 'rawText=$rawText');
        expect(ffi.recordingDialogManager.showCalls, 0);

        // Pending manual intent was cleared by the error.
        toasts.clear();
        model.applyPrivacyModeSync(
          peerId,
          isOn: true,
          implKey: 'privacy_mode_impl_macos',
        );
        expect(toasts, isEmpty);
      }

      // English localization sanity check.
      final enNotice = resolveVibePrivacyModeNotice('Peer exit', VibeL10n.en);
      expect(enNotice?.message, VibeL10n.en.privacyToastPeerExited);
      expect(enNotice?.tone, VibeToastTone.warning);
    });

    test(
        'session-alive guard suppresses privacy toasts & dialogs after session closes',
        () {
      model.recordManualPrivacyToggleIntent(true);
      ffi.closed = true;

      model.handleMsgBox(
        {
          'type': 'custom-error',
          'title': 'Privacy mode',
          'text': 'Peer exit',
          'link': '',
        },
        ffi.sessionId,
        peerId,
      );
      model.applyPrivacyModeSync(
        peerId,
        isOn: true,
        implKey: 'privacy_mode_impl_macos',
      );

      expect(toasts, isEmpty);
      expect(ffi.recordingDialogManager.showCalls, 0);
      expect(PrivacyModeState.find(peerId).value, isEmpty);
    });
  });
}
